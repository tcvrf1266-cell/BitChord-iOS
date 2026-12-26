import Accelerate
import AVFoundation
import XCTest
@testable import Playback

/// Where a FLAC's audio really sits on its timeline, by each way of reading it. The karaoke voice
/// is decoded beside the player and mixed back by source frame, so both have to agree to the
/// sample: the tests write audio in which every moment is recognisable and look each stretch up
/// in it.
@MainActor
final class FLACTimelineTests: EngineTestCase {
    private static let rate = 96_000.0

    /// Real playback and long searches in an unoptimised build: more than the default minute on a
    /// slow simulator.
    override func setUp() async throws {
        try await super.setUp()
        executionTimeAllowance = 180
    }

    /// White noise, so any 2,048 samples of it are found in one place only. Loud and quiet
    /// stretches alternate, so the file's bit rate varies as a song's does: a seek by average bit
    /// rate would land beside the target.
    private func reference(seconds: Double, rate: Double = FLACTimelineTests.rate) -> [Float] {
        var state: UInt32 = 0x2545_F491
        return (0..<Int(seconds * rate)).map { index in
            state ^= state << 13
            state ^= state >> 17
            state ^= state << 5
            let level: Float = (index / 300_000) % 2 == 0 ? 0.4 : 0.004
            return (Float(state >> 16) / 32_768 - 1) * level
        }
    }

    private func write(_ samples: [Float], name: String, seekTable: Bool, rate: Double = FLACTimelineTests.rate) throws -> URL {
        let url = directory.appendingPathComponent("\(name).flac")
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatFLAC, AVSampleRateKey: rate, AVNumberOfChannelsKey: 2, AVEncoderBitDepthHintKey: 24]
        do {
            let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(samples.count)))
            buffer.frameLength = AVAudioFrameCount(samples.count)
            for channel in 0..<2 {
                samples.withUnsafeBufferPointer { buffer.floatChannelData![channel].update(from: $0.baseAddress!, count: samples.count) }
            }
            try file.write(from: buffer)
        }
        if !seekTable { try Self.keepOnlyStreamInfo(url) }
        return url
    }

    /// Drops every metadata block but STREAMINFO: many streamed FLACs carry no seek table.
    private static func keepOnlyStreamInfo(_ url: URL) throws {
        let data = [UInt8](try Data(contentsOf: url))
        XCTAssertEqual(Array(data[0..<4]), Array("fLaC".utf8))
        var at = 4
        var kinds: [UInt8] = []
        while true {
            let header = data[at]
            kinds.append(header & 0x7F)
            at += 4 + Int(data[at + 1]) << 16 + Int(data[at + 2]) << 8 + Int(data[at + 3])
            if header & 0x80 != 0 { break }
        }
        print("FLAC metadata blocks written: \(kinds)")
        var out = Array(data[0..<42])
        out[4] = 0x80
        out += data[at...]
        try Data(out).write(to: url)
    }

    /// How far `piece`, said to start at `frame`, sits from where it is in `reference`: 0 when the
    /// timeline is right, positive when the audio is from later in the song. Nil when not found.
    private func lag(of piece: ArraySlice<Float>, at frame: Int, in reference: [Float], reach: Int = 40_000) -> (lag: Int, match: Float)? {
        let piece = Array(piece.prefix(2_048))
        guard piece.count == 2_048 else { return nil }
        var energy: Float = 0
        vDSP_svesq(piece, 1, &energy, 2_048)
        guard energy > 0 else { return nil }
        var best: (lag: Int, match: Float)?
        reference.withUnsafeBufferPointer { samples in
            for lag in -reach...reach {
                let at = frame + lag
                guard at >= 0, at + 2_048 <= samples.count else { continue }
                var dot: Float = 0
                var other: Float = 0
                vDSP_dotpr(piece, 1, samples.baseAddress! + at, 1, &dot, 2_048)
                vDSP_svesq(samples.baseAddress! + at, 1, &other, 2_048)
                let match = dot / max((energy * other).squareRoot(), 1e-12)
                if match > (best?.match ?? 0) { best = (lag, match) }
            }
        }
        return best
    }

    private func describe(_ found: (lag: Int, match: Float)?) -> String {
        found.map { String(format: "%+d frames (%.1f ms), match %.3f", $0.lag, Double($0.lag) / Self.rate * 1000, $0.match) } ?? "not found"
    }

    /// AVAssetReader over a time range, as the karaoke job and the Automix decoder read.
    private func readerPiece(_ url: URL, from seconds: Double, precise: Bool) async throws -> (frame: Int, samples: [Float]) {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: precise])
        let track = try await asset.loadTracks(withMediaType: .audio).first
        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = CMTimeRange(start: CMTime(seconds: seconds, preferredTimescale: 192_000), duration: CMTime(seconds: 0.5, preferredTimescale: 192_000))
        let output = AVAssetReaderTrackOutput(track: try XCTUnwrap(track), outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMIsFloatKey: true, AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false,
        ])
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        var first: Int?
        var samples: [Float] = []
        while let sample = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(sample) else { continue }
            let frames = CMSampleBufferGetNumSamples(sample)
            if first == nil { first = Int((CMSampleBufferGetPresentationTimeStamp(sample).seconds * Self.rate).rounded()) }
            var data = [Float](repeating: 0, count: frames * 2)
            data.withUnsafeMutableBytes { _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!) }
            for frame in 0..<frames { samples.append(data[2 * frame]) }
        }
        return (try XCTUnwrap(first), samples)
    }

    private func filePiece(_ url: URL, from seconds: Double) throws -> (frame: Int, samples: [Float]) {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let frame = Int(seconds * Self.rate)
        file.framePosition = AVAudioFramePosition(frame)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 48_000))
        try file.read(into: buffer, frameCount: 48_000)
        return (frame, Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength))))
    }

    func testReadingAStretchFromTheMiddle() async throws {
        let samples = reference(seconds: 30)
        for seekTable in [true, false] {
            let url = try write(samples, name: "stretch-\(seekTable)", seekTable: seekTable)
            for seconds in [4.37, 12.9, 21.61] {
                // Precise timing asked for: without it the reader starts up to seconds beside.
                let read = try await readerPiece(url, from: seconds, precise: true)
                let foundRead = lag(of: read.samples[...], at: read.frame, in: samples)
                XCTAssertEqual(foundRead?.lag, 0, "AVAssetReader, seek table \(seekTable), from \(seconds) s: \(describe(foundRead))")
                let piece = try filePiece(url, from: seconds)
                let found = lag(of: piece.samples[...], at: piece.frame, in: samples)
                XCTAssertEqual(found?.lag, 0, "AVAudioFile, seek table \(seekTable), from \(seconds) s: \(describe(found))")
            }
        }
    }

    /// The tap gets the right audio but not the right time for it: the source frame a buffer is
    /// said to start at is off by tens of milliseconds, differently with the tap there from the
    /// start and put in while the song plays (what opening the karaoke slider does). What the
    /// karaoke voice relies on is that it stays the same for as long as the item plays, and small
    /// enough to be searched for (KaraokeStemJob's ± 0.6 s).
    func testThePlayersTimesAreOffByASteadyAmount() async throws {
        try await playAndCheck(rate: 96_000)
    }

    func testThePlayersTimesAreOffByASteadyAmountAtCDRate() async throws {
        try await playAndCheck(rate: 44_100)
    }

    private func playAndCheck(rate: Double) async throws {
        let samples = reference(seconds: 30, rate: rate)
        let url = try write(samples, name: "play", seekTable: true, rate: rate)
        let sought = Int(17 * rate)
        for tapFromTheStart in [true, false] {
            let item = PlayableItem.file(url, id: "play-\(tapFromTheStart)")
            let h = harness(queue: [item])
            h.processors.values.forEach { $0.alters = tapFromTheStart; $0.keepsAudio = true }
            h.engine.load(item, playWhenReady: true)
            await waitUntil("playing", timeout: 10) { h.engine.isPlaying && h.engine.position > 1.5 }
            let processor = try XCTUnwrap(h.processors[h.engine.activeDeckID])
            if !tapFromTheStart {
                h.processors.values.forEach { $0.alters = true }
                h.engine.audioProcessingDidChange()
            }
            await waitUntil("audio through the tap", timeout: 15) { processor.kept.count > 60 }
            check(processor.kept, in: samples, "\(Int(rate)) Hz, played from the top, tap from the start \(tapFromTheStart)")

            processor.dropKept()
            h.engine.seek(to: 17.3)
            await waitUntil("playing after the seek", timeout: 10) { h.engine.isPlaying && h.engine.position > 17.8 }
            let after = try XCTUnwrap(h.processors[h.engine.activeDeckID])
            await waitUntil("audio through the tap", timeout: 15) { after.kept.filter { $0.frame > sought }.count > 60 }
            check(after.kept.filter { $0.frame > sought }, in: samples, "\(Int(rate)) Hz, after a seek, tap from the start \(tapFromTheStart)")
            h.engine.shutdown()
        }
    }

    private func check(_ kept: [(frame: Int, samples: [Float])], in reference: [Float], _ what: String) {
        var lags: [Int] = []
        for index in [2, kept.count / 2, kept.count - 3] where kept.indices.contains(index) {
            // Buffers can be shorter than the piece looked up: join what follows on.
            var joined: [Float] = []
            var next = kept[index].frame
            for buffer in kept[index...] where buffer.frame == next && joined.count < 2_048 {
                joined += buffer.samples
                next += buffer.samples.count
            }
            guard joined.count >= 2_048 else { continue }
            guard let found = lag(of: joined[...], at: kept[index].frame, in: reference, reach: 40_000), found.match > 0.99 else {
                XCTFail("\(what): not found within 40,000 frames")
                continue
            }
            lags.append(found.lag)
        }
        print("TIMELINE player \(what): \(lags)")
        XCTAssertGreaterThan(lags.count, 1, what)
        XCTAssertEqual(Set(lags).count, 1, "\(what): \(lags)")
    }
}

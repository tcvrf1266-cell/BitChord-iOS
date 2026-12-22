import AudioDSP
import AVFoundation
import BitChordCore
import Playback
import XCTest
@testable import BitChord

/// The separated voice has to sound with the song to the sample. The times the player gives its
/// tap are off by tens of milliseconds (FLACTimelineTests), so the job measures by how much from
/// what the player really played.
@MainActor
final class KaraokeAlignmentTests: XCTestCase {
    private static let rate = 96_000.0

    /// Real playback and unoptimised signal work: more than the minute a test gets by default on a
    /// slow simulator.
    override func setUp() async throws {
        try await super.setUp()
        executionTimeAllowance = 180
    }

    /// Noise with the top taken off, as in music (the search looks at every other frame): every
    /// moment of it is found in one place only.
    private func noise(seconds: Double) -> [Float] {
        var state: UInt32 = 0x2545_F491
        let white = (0..<Int(seconds * Self.rate)).map { _ -> Int in
            state ^= state << 13
            state ^= state >> 17
            state ^= state << 5
            return Int(state >> 16) - 32_768
        }
        var sum = 0
        return white.indices.map { index in
            sum += white[index]
            if index >= 8 { sum -= white[index - 8] }
            return Float(sum) / (8 * 32_768) * 0.8
        }
    }

    func testTheLagIsFoundWellBeyondWhatAPlayerIsOffBy() throws {
        let song = noise(seconds: 2)
        let start = 80_000
        for offset in [8_192, -5_633, 0, 40_001] {
            let player = Array(song[(start + offset)..<(start + offset + 32_768)])
            let found = try XCTUnwrap(KaraokeStemJob.bestLag(player: player, playerStart: start, mine: song, mineStart: 0, step: 2, search: 57_600))
            XCTAssertEqual(found.offset, offset)
            XCTAssertGreaterThan(found.match, 0.999)
        }
    }

    /// A 96 kHz FLAC as the listener plays it, the slider already off the centre, then a seek.
    /// Each time the offset measured puts the job's audio exactly under the player's.
    func testTheOffsetPutsTheVoiceUnderWhatThePlayerPlays() async throws {
        try await playAndCheck(sliderFirst: true)
    }

    /// The same with the slider moved while the song plays with no tap: the player's times are off
    /// by another amount then.
    func testTheOffsetIsRightWithTheSliderMovedMidSong() async throws {
        try await playAndCheck(sliderFirst: false)
    }

    private func playAndCheck(sliderFirst: Bool) async throws {
        let song = noise(seconds: 30)
        let url = makeTemporaryDirectory(self).appending(path: "song.flac")
        do {
            let settings: [String: Any] = [AVFormatIDKey: kAudioFormatFLAC, AVSampleRateKey: Self.rate, AVNumberOfChannelsKey: 2, AVEncoderBitDepthHintKey: 24]
            let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
            let audio = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(song.count)))
            audio.frameLength = AVAudioFrameCount(song.count)
            for channel in 0..<2 {
                song.withUnsafeBufferPointer { audio.floatChannelData![channel].update(from: $0.baseAddress!, count: song.count) }
            }
            try file.write(from: audio)
        }
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let loaded = try await asset.loadTracks(withMediaType: .audio).first
        let track = try XCTUnwrap(loaded)

        let processors = [AudioDSPProcessor(facts: StreamFactsBook()), AudioDSPProcessor(facts: StreamFactsBook())]
        let engine = AudioPlayerEngine(configuration: AudioPlayerEngine.Configuration(
            audioProcessorFactory: { deck in processors[deck == .a ? 0 : 1] },
            integratesWithSystem: false, scansAheadForSilence: false, positionUpdateInterval: 0.05, sampleInterval: 0.5
        ))
        defer { engine.shutdown() }
        for processor in processors { processor.apply(AudioDSPSettings(), automix: false) }
        if sliderFirst { processors.forEach { $0.setKaraokeBalance(0.5) } }
        engine.load(PlayableItem(song: Song(videoId: "karaokeTrack1", title: "t", artist: "a"), source: .file(url)), playWhenReady: true)
        await wait("playing", engine) { engine.isPlaying && engine.position > 1 }
        if !sliderFirst {
            processors.forEach { $0.setKaraokeBalance(0.5) }
            engine.audioProcessingDidChange()
        }
        // Both stretches are played first and measured after: measuring takes seconds in a debug
        // build, and the song would play on meanwhile.
        let fromTheTop = await playedInto(processors, "from the top", engine)
        engine.seek(to: 17.3)
        await wait("playing after the seek", engine) { engine.isPlaying && engine.position > 17.6 }
        let afterTheSeek = await playedInto(processors, "after a seek", engine)
        engine.pause()
        try await check("from the top", fromTheTop, song, asset, track)
        try await check("after a seek", afterTheSeek, song, asset, track)
    }

    /// A stem holding what the player played last, taken from the deck again when it is full.
    private func playedInto(_ processors: [AudioDSPProcessor], _ what: String, _ engine: AudioPlayerEngine) async -> VocalStemBuffer {
        let stem = VocalStemBuffer(sampleRate: Self.rate, frameCount: Int(30 * Self.rate))
        // Offered until taken, as the job does: a tap just put in hasn't begun the song yet.
        await wait("what the player played, \(what)", engine) {
            processors.forEach { $0.setKaraokeStem(stem, forTrack: "karaokeTrack1") }
            return stem.readProbe() != nil
        }
        processors.forEach { $0.setKaraokeStem(nil, forTrack: nil) }
        return stem
    }

    private func check(_ what: String, _ stem: VocalStemBuffer, _ song: [Float], _ asset: AVAsset, _ track: AVAssetTrack) async throws {
        let started = Date()
        let check = await Task.detached { KaraokeStemJob.measureAlignment(buffer: stem, asset: asset, track: track) }.value
        guard case .measured(let offset, let match, _) = check else { return XCTFail("\(what): nothing measured") }
        print("ALIGNMENT \(what): \(offset) frames, match \(match), measured in \(Date().timeIntervalSince(started)) s")
        XCTAssertGreaterThan(match, 0.99, "\(what): offset \(offset)")

        let probe = try XCTUnwrap(stem.readProbe())
        let worst = probe.samples.prefix(4_096).enumerated().map { abs($0.element - song[probe.start + offset + $0.offset]) }.max() ?? 1
        XCTAssertLessThan(worst, 0.001, "\(what): the song \(offset) frames on is what was played")

        // In step: the quick look around the offset agrees.
        let again = await Task.detached { KaraokeStemJob.measureAlignment(buffer: stem, asset: asset, track: track, near: offset) }.value
        guard case .measured(let near, let nearMatch, _) = again else { return XCTFail("\(what): nothing measured again") }
        XCTAssertEqual(near, offset, what)
        XCTAssertGreaterThan(nearMatch, 0.99, what)
    }

    private func wait(_ what: String, _ engine: AudioPlayerEngine, timeout: TimeInterval = 15, _ condition: @escaping @MainActor () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else { return XCTFail("timed out waiting for: \(what); at \(engine.position) s of \(engine.duration), playing \(engine.isPlaying), buffering \(engine.isBuffering), ended \(engine.hasEnded)") }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
    }
}

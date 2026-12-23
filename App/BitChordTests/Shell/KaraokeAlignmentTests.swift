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
        let opened = await Task.detached {
            KaraokeSongReader.open(url: url, asset: asset, track: track, playable: 30, indexed: false, onlyFromTheTop: false)
        }.value
        let (reader, note) = try XCTUnwrap(opened)
        print("READING \(reader.method.logName): \(note)")
        XCTAssertNotEqual(reader.method, .fromTheTop, note)

        let processors = [AudioDSPProcessor(facts: StreamFactsBook()), AudioDSPProcessor(facts: StreamFactsBook())]
        let recorders = processors.map(TapRecorder.init)
        let engine = AudioPlayerEngine(configuration: AudioPlayerEngine.Configuration(
            audioProcessorFactory: { deck in recorders[deck == .a ? 0 : 1] },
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
        for recorder in recorders { recorder.printTimeline(against: song, rate: Self.rate) }
        try await check("from the top", fromTheTop, song, reader)
        try await check("after a seek", afterTheSeek, song, reader)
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

    private func check(_ what: String, _ stem: VocalStemBuffer, _ song: [Float], _ reader: KaraokeSongReader) async throws {
        let started = Date()
        let check = await Task.detached { KaraokeStemJob.measureAlignment(buffer: stem, reader: reader) }.value
        guard case .measured(let offset, let match, _) = check else { return XCTFail("\(what): nothing measured") }
        print("ALIGNMENT \(what): \(offset) frames, match \(match), measured in \(Date().timeIntervalSince(started)) s")
        XCTAssertGreaterThan(match, 0.99, "\(what): offset \(offset)")

        let probe = try XCTUnwrap(stem.readProbe())
        let worst = probe.samples.prefix(4_096).enumerated().map { abs($0.element - song[probe.start + offset + $0.offset]) }.max() ?? 1
        XCTAssertLessThan(worst, 0.001, "\(what): the song \(offset) frames on is what was played")

        // In step: the quick look around the offset agrees.
        let again = await Task.detached { KaraokeStemJob.measureAlignment(buffer: stem, reader: reader, near: offset) }.value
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

/// Passes a deck's audio on to its processor and keeps the start of every block with the time the
/// player gave it, to see afterwards which part of the song each block really was.
private final class TapRecorder: PlaybackAudioProcessor, @unchecked Sendable {
    private let inner: AudioDSPProcessor
    private let lock = NSLock()
    private var blocks: [(position: Int64?, count: Int64?, frames: Int, head: [Float])] = []

    init(_ inner: AudioDSPProcessor) { self.inner = inner }

    func process(_ buffers: UnsafeMutableAudioBufferListPointer, frameCount: Int, format: AudioTapFormat, timing: AudioTapTiming) {
        if let data = buffers.first?.mData?.assumingMemoryBound(to: Float.self) {
            let head = Array(UnsafeBufferPointer(start: data, count: min(frameCount, 1_024)))
            lock.withLock { blocks.append((timing.sourceFramePosition, timing.sourceFrameCount, frameCount, head)) }
        }
        inner.process(buffers, frameCount: frameCount, format: format, timing: timing)
    }

    /// One line for every block whose time or audio doesn't carry on from the block before.
    func printTimeline(against song: [Float], rate: Double) {
        let blocks = lock.withLock { self.blocks }
        var last: (position: Int64, audio: Int?, frames: Int)?
        for (index, block) in blocks.enumerated() {
            guard let position = block.position else {
                print("TAP \(index): no time, \(block.frames) frames")
                continue
            }
            let reach = 30_000
            let from = min(max(0, Int(position) - reach), song.count), to = max(from, min(song.count, Int(position) + block.head.count + reach))
            let found = KaraokeStemJob.bestLag(player: block.head, playerStart: Int(position), mine: Array(song[from..<to]), mineStart: from, step: 2, search: reach)
            let audio = found.flatMap { $0.match > 0.98 ? Int(position) + $0.offset : nil }
            let timeStep = last.map { position - $0.position - Int64($0.frames) }
            let audioStep = last.flatMap { last in last.audio.flatMap { before in audio.map { $0 - before - last.frames } } }
            if timeStep != 0 || audioStep != 0 {
                print("TAP \(index): time \(position) (step \(timeStep.map(String.init) ?? "-"), covers \(block.count ?? -1)), audio \(audio.map(String.init) ?? "?") "
                      + "(step \(audioStep.map(String.init) ?? "-")), \(block.frames) frames, match \(found?.match ?? 0), peak \(block.head.map(abs).max() ?? 0)")
            }
            last = (position, audio, block.frames)
        }
        print("TAP \(blocks.count) blocks")
    }

    func prepare(format: AudioTapFormat, maximumFrames: Int) { inner.prepare(format: format, maximumFrames: maximumFrames) }
    func beginItem(_ item: PlayableItem, loudnessDb: Double?) { inner.beginItem(item, loudnessDb: loudnessDb) }
    func setTransitionFilter(_ cutoffs: TransitionFilterCutoffs) { inner.setTransitionFilter(cutoffs) }
    func reset() { inner.reset() }
    func altersSignal(for item: PlayableItem, loudnessDb: Double?) -> Bool { inner.altersSignal(for: item, loudnessDb: loudnessDb) }
}

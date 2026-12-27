import AudioCache
import AVFoundation
import XCTest
@testable import Playback

/// A copy that goes silent for want of bytes hands over to one that can play (the freezes of
/// 'Kickstart My Heart', 2026-12-26, and 'Jump', 2026-12-25).
@MainActor
final class QuickerCopyTests: EngineTestCase {
    private typealias Source = ShortEndTests.GatedSource

    override func setUp() async throws {
        try await super.setUp()
        executionTimeAllowance = 180
    }

    /// A 30 s FLAC of which only the first quarter has arrived, until the source's gate opens.
    private func arrivingFLAC(id: String) throws -> (item: PlayableItem, source: Source) {
        let url = directory.appendingPathComponent("\(id).flac")
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatFLAC, AVSampleRateKey: 44_100.0, AVNumberOfChannelsKey: 2, AVEncoderBitDepthHintKey: 16]
        // In a scope: the file is finished when it closes.
        do {
            let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
            let frames = AVAudioFrameCount(30 * 44_100)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames))
            buffer.frameLength = frames
            // Noise, so every second of it takes as many bytes as the next.
            var state: UInt32 = 0x2545_F491
            for index in 0..<Int(frames) {
                state ^= state << 13
                state ^= state >> 17
                state ^= state << 5
                for channel in 0..<2 { buffer.floatChannelData![channel][index] = (Float(state >> 16) / 32_768 - 1) * 0.2 }
            }
            try file.write(from: buffer)
        }
        let data = try Data(contentsOf: url)
        let source = Source(data: data, gate: data.count / 4, knownDuration: nil, mimeType: "audio/flac")
        let cache = try AudioStreamCache(configuration: .init(directory: directory.appendingPathComponent("cache-\(id)"),
                                                              networkRetryDelays: [], availableCapacity: { _ in nil }))
        let item = PlayableItem(id: id, title: "A", artist: "A", duration: 30, source: .asset {
            cache.makeAsset(for: AudioCacheKey(rawValue: id), source: source)
        })
        return (item, source)
    }

    func testASeekWaitingForItsBytesGoesOverToTheCopyThatCanPlay() async throws {
        let (song, _) = try arrivingFLAC(id: "waiting")
        let lighter = try tone(30, frequency: 440, name: "waiting-lighter")
        let h = harness(queue: [song])
        h.engine.quickerCopy = { item in
            guard item.id == song.id else { return nil }
            return { lighter }
        }
        h.engine.load(song, playWhenReady: true)
        await waitUntil("playing", timeout: 20) { h.engine.isPlaying && h.engine.position > 0.3 }

        h.engine.seek(to: 20)

        await waitUntil("the lighter copy plays", timeout: 20) { h.engine.currentItem?.id == lighter.id && h.engine.isPlaying }
        XCTAssertGreaterThanOrEqual(h.engine.position, 19.9, "where the listener asked")
        XCTAssertLessThan(h.engine.position, 23)
        XCTAssertNil(h.engine.lastError)
    }

    /// With no other copy within reach (a tunnel) the song isn't touched: it goes on when its bytes come,
    /// at the last place asked for. The player held to the first seek used to swallow every later one.
    func testWithNoOtherCopyALaterSeekStillCounts() async throws {
        let (song, source) = try arrivingFLAC(id: "alone")
        let h = harness(queue: [song])
        var asked = 0
        h.engine.quickerCopy = { _ in
            asked += 1
            return nil
        }
        h.engine.load(song, playWhenReady: true)
        await waitUntil("playing", timeout: 20) { h.engine.isPlaying && h.engine.position > 0.3 }
        h.engine.seek(to: 20)
        await waitUntil("another copy was asked for", timeout: 15) { asked > 0 }

        h.engine.seek(to: 12)
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(h.engine.currentItem?.id, song.id)
        source.openGate()

        await waitUntil("playing from the later seek", timeout: 40) { h.engine.isPlaying && h.engine.position > 12.3 }
        XCTAssertLessThan(h.engine.position, 16)
        XCTAssertEqual(h.engine.currentItem?.id, song.id)
        XCTAssertNil(h.engine.lastError)
    }

    /// A seek made before the song is on the deck: it was lost, and the song started from the top. Sounding
    /// there, it mustn't be taken for silent either.
    func testASeekMadeWhileTheSongOpensIsTakenUp() async throws {
        let (song, source) = try arrivingFLAC(id: "opening")
        source.openGate()
        for item in [song, try tone(30, frequency: 440, name: "opening-tone")] {
            let h = harness(queue: [item])
            var asked = 0
            h.engine.quickerCopy = { _ in
                asked += 1
                return nil
            }
            h.engine.load(item, playWhenReady: true)
            h.engine.seek(to: 12)
            XCTAssertEqual(h.engine.position, 12, accuracy: 0.01)
            await waitUntil("playing from there", timeout: 20) { h.engine.isPlaying && h.engine.position > 12.3 }
            XCTAssertLessThan(h.engine.position, 15, item.id)
            let before = asked
            try await Task.sleep(for: .seconds(4))
            XCTAssertEqual(asked, before, "it plays: no other copy is wanted")
            h.engine.stop()
        }
    }

    /// The player is given a song to open at a cue only once the audio up to it is on disk: its player
    /// service waited for the bytes instead, and ended itself with every player in the app (five times
    /// on 2026-12-25, in the car).
    func testASongIsArmedAtItsCueOnlyOnceItsBytesAreThere() async throws {
        let first = try tone(30, frequency: 440, name: "cue-first")
        let (second, source) = try arrivingFLAC(id: "cue-second")
        let h = harness(queue: [first, second])
        let planner = FixedPlanner(spec: TransitionSpec(startTime: 6, overlap: 1.5, incomingCueTime: 10))
        h.engine.transitionPlanner = planner
        h.engine.automixEnabled = true
        h.engine.load(first, playWhenReady: true)
        await waitUntil("armed", timeout: 20) { h.engine.crossfade.armedIncomingID == second.id }
        try await Task.sleep(for: .seconds(3))
        XCTAssertNil(h.engine.standby.current, "the player hasn't been given it")
        XCTAssertTrue(h.engine.isPlaying)

        source.openGate()

        await waitUntil("mixed in at its cue", timeout: 20) { h.engine.currentItem?.id == second.id && h.engine.isPlaying }
        XCTAssertGreaterThanOrEqual(h.engine.position, 9.8)
        XCTAssertEqual(h.delegate.changes.last?.reason, .crossfade)
        XCTAssertNil(h.engine.lastError)
    }

    func testTheBytesAnArmWaitsForReachPastItsCue() {
        XCTAssertEqual(AudioPlayerEngine.fraction(before: 10, of: 200), 17.5 / 200, accuracy: 0.0001)
        XCTAssertEqual(AudioPlayerEngine.fraction(before: 26, of: 30), 1)
        XCTAssertEqual(AudioPlayerEngine.fraction(before: 26, of: 0), 1)
    }

    func testASongThatRunsOutOfBytesGoesOverToTheCopyThatCanPlay() async throws {
        let (song, _) = try arrivingFLAC(id: "dry")
        let lighter = try tone(30, frequency: 440, name: "dry-lighter")
        let h = harness(queue: [song])
        h.engine.quickerCopy = { item in
            guard item.id == song.id else { return nil }
            return { lighter }
        }
        h.engine.load(song, playWhenReady: true)

        await waitUntil("the lighter copy plays", timeout: 40) { h.engine.currentItem?.id == lighter.id && h.engine.isPlaying }
        XCTAssertGreaterThan(h.engine.position, 4, "it carries on where the first copy stopped")
        XCTAssertLessThan(h.engine.position, 12)
    }

    func testAPausedSeekLeavesTheCopyAlone() async throws {
        let (song, _) = try arrivingFLAC(id: "paused")
        let h = harness(queue: [song])
        var asked = 0
        h.engine.quickerCopy = { _ in
            asked += 1
            return nil
        }
        h.engine.load(song, playWhenReady: true)
        await waitUntil("playing", timeout: 20) { h.engine.isPlaying }
        h.engine.pause()
        h.engine.seek(to: 20)
        try await Task.sleep(for: .seconds(4))
        XCTAssertEqual(asked, 0, "nobody is waiting for it")

        h.engine.play()
        await waitUntil("asked for once it is wanted", timeout: 10) { asked > 0 }
    }
}

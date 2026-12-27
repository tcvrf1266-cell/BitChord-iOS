import AVFoundation
import BitChordCore
import XCTest
@testable import Playback

/// Error recovery on the engine: a failed item is retried at its position through the injected
/// re-resolve closure, a permanently unplayable one is skipped, a vanished download is streamed.
@MainActor
final class PlaybackRecoveryEngineTests: EngineTestCase {
    struct AgeGated: PermanentPlaybackError {
        var verdict: String { "age-restricted" }
    }

    /// A file that claims to be audio and isn't.
    func garbage(_ name: String) throws -> URL {
        let url = directory.appendingPathComponent("\(name).m4a")
        try Data(repeating: 0x5A, count: 4_096).write(to: url)
        return url
    }

    func testAFailedItemIsRetriedThroughTheRecoveryClosure() async throws {
        let good = try ToneFile.tone(4, in: directory, name: "recover-good")
        let bad = try garbage("recover-bad")
        let item = PlayableItem(id: "recover", title: "R", artist: "A", source: .asset { AVURLAsset(url: bad) })
        let h = harness(queue: [item])
        var reasons: [RecoveryReason] = []
        h.engine.sourceRecovery = { failed, reason in
            XCTAssertEqual(failed.id, "recover")
            reasons.append(reason)
            return .file(good)
        }
        h.engine.load(item, playWhenReady: true)
        await waitUntil("recovered and playing") { h.engine.isPlaying }
        XCTAssertEqual(reasons, [.retry(attempt: 1)])
        XCTAssertEqual(h.delegate.failures.count, 1)
        XCTAssertEqual(h.delegate.failures.first?.willRetry, true)
        XCTAssertEqual(h.delegate.failures.first?.error.itemID, "recover")
        XCTAssertEqual(h.delegate.changes.map(\.reason), [.requested], "a retry is not a new item")
        XCTAssertEqual(h.engine.currentItem?.id, "recover")
        XCTAssertNil(h.engine.lastError, "the error comes off once the retry plays")
    }

    /// iOS 27 posted one decode failure 21 times within 0.4 s: each spent a retry, and the song was
    /// given up while the first one waited.
    func testOneFailureReportedManyTimesSpendsOneRetry() async throws {
        let item = PlayableItem(id: "repeated", title: "R", artist: "A", source: .file(try ToneFile.tone(6, in: directory, name: "recover-repeated")))
        let h = harness(queue: [item])
        h.engine.load(item, playWhenReady: true)
        await waitUntil("playing") { h.engine.isPlaying }
        let playing = try XCTUnwrap(h.engine.active.current?.playerItem)
        let error = NSError(domain: AVFoundationErrorDomain, code: -11821)
        for _ in 0..<21 {
            NotificationCenter.default.post(name: AVPlayerItem.failedToPlayToEndTimeNotification, object: playing,
                                            userInfo: [AVPlayerItemFailedToPlayToEndTimeErrorKey: error])
        }
        XCTAssertEqual(h.delegate.failures.map(\.willRetry), [true])
        XCTAssertEqual(h.delegate.failures.first?.error.attempt, 1)
    }

    /// A failure that was the connection's is told apart from one that was the file's, so the app
    /// keeps the copies on disk in full.
    func testARetryAfterANetworkFaultSaysSo() async throws {
        let good = try ToneFile.tone(4, in: directory, name: "recover-network")
        let item = PlayableItem(id: "network", title: "N", artist: "A", source: .asset { throw URLError(.networkConnectionLost) })
        let h = harness(queue: [item])
        var reasons: [RecoveryReason] = []
        h.engine.sourceRecovery = { _, reason in
            reasons.append(reason)
            return .file(good)
        }
        h.engine.load(item, playWhenReady: true)
        await waitUntil("recovered and playing") { h.engine.isPlaying }
        XCTAssertEqual(reasons, [.retry(attempt: 1, networkFault: true)])
    }

    /// The song is loaded again while a retry waits its moment: the retry stands down.
    func testARetryStandsDownWhenTheSongWasLoadedAgain() async throws {
        let good = try ToneFile.tone(4, in: directory, name: "recover-again")
        let bad = PlayableItem(id: "again", title: "N", artist: "A", source: .asset { throw URLError(.networkConnectionLost) })
        let h = harness(queue: [bad])
        var asked = 0
        h.engine.sourceRecovery = { _, _ in
            asked += 1
            return nil
        }
        h.engine.load(bad, playWhenReady: true)
        await waitUntil("failed once") { h.delegate.failures.count == 1 }
        h.engine.load(PlayableItem(id: "again", title: "N", artist: "A", source: .file(good)), playWhenReady: false)

        await pause(for: RecoveryLedger.recoveryDelay + 1)
        XCTAssertEqual(asked, 0)
        XCTAssertNotNil(h.engine.deck(h.engine.activeDeckID).current, "the new load stays on the deck")
    }

    func testTheRetryResumesWhereTheStreamDied() async throws {
        let good = try ToneFile.tone(8, in: directory, name: "recover-position")
        let bad = try garbage("recover-position-bad")
        let item = PlayableItem(id: "recover-pos", title: "R", artist: "A", source: .asset { AVURLAsset(url: bad) })
        let h = harness(queue: [item])
        h.engine.sourceRecovery = { _, _ in .file(good) }
        h.engine.load(item, startingAt: 3, playWhenReady: true)
        await waitUntil("playing") { h.engine.isPlaying }
        XCTAssertGreaterThanOrEqual(h.engine.position, 2.9, "a retry sounds like a hiccup, not the song starting over")
    }

    /// Finding a failed song's copy again can take seconds. A seek made meanwhile went to the player
    /// that had failed, and the song came back where it had stopped.
    func testASeekMadeWhileARetryWaitsIsWhereTheSongComesBack() async throws {
        let good = try ToneFile.tone(12, in: directory, name: "recover-sought")
        let bad = try garbage("recover-sought-bad")
        let item = PlayableItem(id: "recover-sought", title: "R", artist: "A", source: .asset { AVURLAsset(url: bad) })
        let h = harness(queue: [item])
        h.engine.sourceRecovery = { [weak engine = h.engine] _, _ in
            engine?.seek(to: 8)
            return .file(good)
        }
        h.engine.load(item, startingAt: 3, playWhenReady: true)
        await waitUntil("failed once") { h.delegate.failures.count == 1 }
        h.engine.seek(to: 6)
        XCTAssertEqual(h.engine.position, 6, accuracy: 0.01, "the bar stays where it was put")
        await waitUntil("playing") { h.engine.isPlaying }
        XCTAssertGreaterThanOrEqual(h.engine.position, 7.9, "the last seek made before the song came back counts")
        XCTAssertNil(h.engine.retryWait)
    }

    func testAnItemThatKeepsFailingIsSkippedAfterTwoRetries() async throws {
        let bad = try garbage("recover-dead")
        let dead = PlayableItem(id: "dead", title: "D", artist: "A", source: .asset { AVURLAsset(url: bad) })
        let next = try tone(3, name: "recover-next")
        let h = harness(queue: [dead, next])
        var attempts: [RecoveryReason] = []
        h.engine.sourceRecovery = { _, reason in
            attempts.append(reason)
            return nil // no alternative: the item's own factory is opened again
        }
        h.engine.load(dead, playWhenReady: true)
        await waitUntil("moved past it", timeout: 6) { h.engine.currentItem?.id == next.id }
        XCTAssertEqual(attempts, [.retry(attempt: 1), .retry(attempt: 2)])
        XCTAssertEqual(h.delegate.failures.map(\.willRetry), [true, true, false])
        guard case .skippedUnplayable = h.delegate.changes.last?.reason else {
            return XCTFail("expected a skip, got \(String(describing: h.delegate.changes.last?.reason))")
        }
        await waitUntil("next playing") { h.engine.isPlaying }
        XCTAssertTrue(h.engine.playWhenReady, "an error doesn't clear the intent to play")
    }

    func testAPermanentVerdictSkipsAtOnce() async throws {
        let blocked = PlayableItem(id: "blocked", title: "B", artist: "A", source: .asset { throw AgeGated() })
        let next = try tone(3, name: "recover-after-verdict")
        let h = harness(queue: [blocked, next])
        var asked = 0
        h.engine.sourceRecovery = { _, _ in
            asked += 1
            return nil
        }
        h.engine.load(blocked, playWhenReady: true)
        await waitUntil("skipped", timeout: 4) { h.engine.currentItem?.id == next.id }
        XCTAssertEqual(asked, 0, "no retry for a track that can never play")
        XCTAssertEqual(h.delegate.failures.count, 1)
        XCTAssertEqual(h.delegate.failures.first?.willRetry, false)
        XCTAssertEqual(h.delegate.failures.first?.error.isPermanent, true)
        XCTAssertEqual(h.delegate.changes.last?.reason, .skippedUnplayable(reason: "age-restricted"))
    }

    func testAPermanentFailureWithNothingAfterItParksWithTheErrorShowing() async throws {
        let blocked = PlayableItem(id: "blocked-last", title: "B", artist: "A", source: .asset { throw AgeGated() })
        let h = harness(queue: [blocked])
        h.engine.load(blocked, playWhenReady: true)
        await waitUntil("failed") { h.engine.lastError != nil && !h.engine.isBuffering }
        XCTAssertEqual(h.engine.lastError?.isPermanent, true)
        XCTAssertTrue(h.engine.lastError?.message.contains("age-restricted") ?? false)
        XCTAssertEqual(h.engine.currentItem?.id, "blocked-last")
    }

    /// A song that dies for good midway stays put with a play button, and one tap opens it again.
    func testASongThatDiesMidwayIsParkedPausedAndOneTapReopensIt() async throws {
        let good = try ToneFile.tone(6, in: directory, name: "recover-parked")
        let offline = LockedBox(false)
        let item = PlayableItem(id: "parked", title: "P", artist: "A", source: .asset {
            if offline.value { throw URLError(.notConnectedToInternet) }
            return AVURLAsset(url: good)
        })
        let next = try tone(3, name: "recover-parked-next")
        let h = harness(queue: [item, next])
        h.engine.load(item, playWhenReady: true)
        await waitUntil("playing") { h.engine.isPlaying && h.engine.position > 0.5 }
        offline.value = true
        h.engine.deck(h.engine.activeDeckID).clear()
        h.engine.handleFailure(itemID: item.id, error: URLError(.networkConnectionLost))

        await waitUntil("given up on", timeout: 10) { h.delegate.failures.contains { !$0.willRetry } }
        XCTAssertEqual(h.engine.currentItem?.id, item.id, "a track that was playing stays put")
        XCTAssertFalse(h.engine.playWhenReady, "the button offers play over the silence")
        XCTAssertNotNil(h.engine.lastError, "the failure shows")

        offline.value = false
        h.engine.togglePlayPause()
        await waitUntil("playing again") { h.engine.isPlaying }
        XCTAssertGreaterThan(h.engine.position, 0.4, "from where it stopped")
    }

    func testAVanishedDownloadIsStreamedInstead() async throws {
        let stream = try ToneFile.tone(3, in: directory, name: "recover-stream")
        let missing = directory.appendingPathComponent("gone.m4a")
        let item = PlayableItem(id: "downloaded", title: "D", artist: "A", source: .file(missing))
        let h = harness(queue: [item])
        var reasons: [RecoveryReason] = []
        h.engine.sourceRecovery = { _, reason in
            reasons.append(reason)
            guard case .missingLocalFile = reason else { return nil }
            return .stream { ResolvedStream(url: stream, origin: .youtube, mimeType: "audio/x-caf") }
        }
        h.engine.load(item, playWhenReady: true)
        await waitUntil("streaming") { h.engine.isPlaying }
        XCTAssertEqual(reasons, [.missingLocalFile(missing)])
        XCTAssertEqual(h.engine.currentItem?.id, "downloaded")
    }
}

/// Stats for nerds as measured off the playing item.
@MainActor
final class PlaybackStatsEngineTests: EngineTestCase {
    func testAnAACFileReportsItsCodecRateAndBitrate() async throws {
        let url = try ToneFile.write([.tone(frequency: 440, seconds: 3)], to: directory, name: "stats-aac", container: .aac(bitrate: 128_000))
        let item = PlayableItem(id: "stats-aac", title: "S", artist: "A", source: .file(url), declaredFormat: StreamFormat(codec: "aac", kbps: 128))
        let h = harness(queue: [item])
        h.engine.load(item, playWhenReady: true)
        await waitUntil("stats sampled") { h.engine.stats?.itemID == item.id && h.engine.stats?.codec != nil }
        let stats = try XCTUnwrap(h.engine.stats)
        XCTAssertEqual(stats.codec, "aac")
        XCTAssertEqual(stats.sampleRateHz, 44_100)
        XCTAssertEqual(stats.channels, 2)
        // The container's average rate: what the encoder actually spent, which on a pure sine is
        // far below the 128 kbps it was asked for.
        let rate = try XCTUnwrap(stats.estimatedBitrateKbps)
        XCTAssertGreaterThan(rate, 8)
        XCTAssertLessThanOrEqual(rate, 160)
        XCTAssertEqual(stats.declared?.kbps, 128)
        XCTAssertNotNil(stats.bitrateKbps)
    }

    func testAPCMFileShowsTheLosslessDataRate() async throws {
        let item = try tone(3, name: "stats-pcm")
        let h = harness(queue: [item])
        h.engine.load(item, playWhenReady: false)
        await waitUntil("stats sampled") { h.engine.stats?.codec != nil }
        let stats = try XCTUnwrap(h.engine.stats)
        XCTAssertEqual(stats.codec, "lpcm")
        XCTAssertEqual(stats.bitDepth, 32)
        XCTAssertEqual(stats.bitrateKbps, 44_100 * 2 * 32 / 1_000)
        XCTAssertEqual(stats.measuredFormat.sampleRateHz, 44_100)
    }

    func testStatsAreDroppedWhenTheItemChanges() async throws {
        let first = try tone(3, name: "stats-first")
        let second = try tone(3, frequency: 550, name: "stats-second")
        let h = harness(queue: [first, second])
        h.engine.load(first, playWhenReady: false)
        await waitUntil("stats") { h.engine.stats?.itemID == first.id }
        h.engine.load(second, playWhenReady: false)
        XCTAssertNil(h.engine.stats, "never the previous track's numbers under the new title")
        await waitUntil("new stats") { h.engine.stats?.itemID == second.id }
    }

    func testCodecNamesFollowTheContainer() {
        XCTAssertEqual(PlaybackStatsSampler.codecName(kAudioFormatMPEG4AAC_HE), "aac")
        XCTAssertEqual(PlaybackStatsSampler.codecName(kAudioFormatFLAC), "flac")
        XCTAssertEqual(PlaybackStatsSampler.codecName(kAudioFormatAppleLossless), "alac")
        XCTAssertEqual(PlaybackStatsSampler.codecName(kAudioFormatEnhancedAC3), "ec-3")
        XCTAssertEqual(PlaybackStatsSampler.codecName(kAudioFormatOpus), "opus")
    }
}

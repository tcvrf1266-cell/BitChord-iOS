import XCTest
import BitChordCore
import BitChordTestSupport
@testable import AudioCache

/// Downloads for other tracks leave the link to the one playing while it has only seconds in hand
/// (see `AudioStreamCache.setTrackNeedingLink(_:)`).
final class PlayingTrackFirstTests: XCTestCase {
    private let playing = AudioCacheKey.youtube(videoId: "playing")
    private let next = AudioCacheKey.youtube(videoId: "next")

    func testAReadAheadWaitsUntilThePlayingTrackHasItsAudio() async throws {
        let cache = try makeCache()
        let needing = Needing("playing")
        await cache.setTrackNeedingLink { needing.track }
        let source = MemoryAudioSource(patternData(count: 3_000_000))

        let ahead = Task { await cache.warmRange(next, source: source, range: 0..<2_000_000) }
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(source.reads, [], "nothing asked for while the playing track needs the link")

        needing.track = nil
        await ahead.value
        let held = await cache.cachedPrefixBytes(of: next)
        XCTAssertEqual(held, 2_000_000)
    }

    func testARunningReadAheadStopsAndCarriesOnFromTheSameByte() async throws {
        let cache = try makeCache()
        let needing = Needing(nil)
        await cache.setTrackNeedingLink { needing.track }
        let body = patternData(count: 4_000_000)
        let source = SlowLinkSource(body, latency: .milliseconds(5), bytesPerSecond: 1_500_000)

        _ = try await cache.store.contentInfo(for: next, source: source)
        let ahead = Task { try await cache.store.fill(self.next, range: 0..<4_000_000, source: source) }
        await eventually { await cache.store.cachedBytes(self.next, position: 0, length: 4_000_000) > 0 || !source.reads.isEmpty }
        try await Task.sleep(for: .milliseconds(400))
        needing.track = "playing"
        await eventually { !(await cache.store.isFetching(self.next)) }
        let stoppedAt = await cache.cachedPrefixBytes(of: next)
        XCTAssertGreaterThan(stoppedAt, 0, "what arrived is kept")
        XCTAssertLessThan(stoppedAt, 4_000_000)
        let asked = source.reads.count
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(source.reads.count, asked, "nothing more until the playing track is well supplied")

        needing.track = nil
        try await ahead.value
        let read = try await readThroughCache(cache, key: next, source: source, range: 0..<4_000_000)
        XCTAssertEqual(read, body)
        XCTAssertEqual(source.reads.dropFirst(asked).first?.lowerBound, stoppedAt, "it went on from where it stopped")
    }

    func testThePlayingTracksOwnReadsNeverWait() async throws {
        let cache = try makeCache()
        await cache.setTrackNeedingLink { "playing" }
        let source = MemoryAudioSource(patternData(count: 500_000))
        for key in [playing, .substitute(videoId: "playing", atmosAllowed: true), .substitute(videoId: "playing", atmosAllowed: true, lossless: false)] {
            let givesWay = await cache.store.givesWay(key, player: true)
            XCTAssertFalse(givesWay, "\(key)")
        }
        // Another copy of the same song, for an analysis or an upgrade, does.
        let analysis = await cache.store.givesWay(playing, player: false)
        XCTAssertTrue(analysis)
        _ = try await cache.store.contentInfo(for: playing, source: source)
        try await cache.store.fill(playing, range: 0..<500_000, source: source, player: true)
        let held = await cache.cachedPrefixBytes(of: playing)
        XCTAssertEqual(held, 500_000)
    }

    func testAWaitEndsWhenItIsCancelled() async throws {
        let cache = try makeCache()
        await cache.setTrackNeedingLink { "playing" }
        let source = MemoryAudioSource(patternData(count: 500_000))
        _ = try await cache.store.contentInfo(for: next, source: source)
        let ahead = Task { try await cache.store.fill(self.next, range: 0..<500_000, source: source) }
        try await Task.sleep(for: .milliseconds(100))
        ahead.cancel()
        do {
            try await ahead.value
            XCTFail("a cancelled fill throws")
        } catch {
            XCTAssertTrue(AudioCacheStore.isCancellation(error))
        }
        XCTAssertEqual(source.reads, [])
    }
}

private final class Needing: @unchecked Sendable {
    private let lock = NSLock()
    private var current: String?
    init(_ track: String?) { current = track }
    var track: String? {
        get { lock.withLock { current } }
        set { lock.withLock { current = newValue } }
    }
}

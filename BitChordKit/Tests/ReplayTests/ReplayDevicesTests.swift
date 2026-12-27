import BitChordCore
import XCTest
@testable import Replay

/// Listening from several devices adds up to one Replay, and never twice.
final class ReplayDevicesTests: XCTestCase {
    private typealias Shard = ReplayListeningStats.Shard

    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "replay-devices-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func day(_ day: Int, month: Int = 8) -> Date {
        utc.date(from: DateComponents(year: 2026, month: month, day: day, hour: 12))!
    }

    private func makeStats(_ root: URL) -> ReplayListeningStats {
        ReplayListeningStats(store: JSONFileStore(directory: root.appending(path: "own")),
                             others: JSONFileStore(directory: root.appending(path: "others")),
                             now: { [utc] in utc.date(from: DateComponents(year: 2026, month: 8, day: 20))! }, calendar: utc)
    }

    private func song(_ id: String) -> Song { Song(videoId: id, title: id, artist: "Artist \(id)", thumbnailUrl: nil) }

    func testTheOtherDevicesPlaysAreAddedOnReadingAndOnlyOnce() throws {
        let phone = makeStats(try folder()), tablet = makeStats(try folder())
        phone.record(song("a"), playedMs: 60_000, countsAsPlay: true, at: day(3))
        tablet.record(song("a"), playedMs: 30_000, countsAsPlay: true, at: day(4))
        tablet.record(song("b"), playedMs: 10_000, countsAsPlay: false, at: day(4, month: 7))
        tablet.flush()

        for _ in 0..<3 {
            for month in tablet.ownMonths().keys {
                try phone.setOther(Shard(device: "tablet", month: month), XCTUnwrap(tablet.ownBucket(month)))
            }
        }
        let year = phone.summary(for: .thisYear)
        XCTAssertEqual(year.totalMs, 100_000)
        XCTAssertEqual(year.totalPlays, 2)
        XCTAssertEqual(year.songs.first?.song.videoId, "a")
        XCTAssertEqual(year.songs.first?.ms, 90_000)
        XCTAssertEqual(phone.months().map(\.key), ["2026-07", "2026-08"])
        XCTAssertEqual(Array(phone.ownMonths().keys), ["2026-08"], "the tablet's months never enter this device's files")
        XCTAssertEqual(phone.exportAll().first { $0.month == "2026-08" }?.totalMs, 90_000)
    }

    func testAnUnchangedMonthAlwaysReadsTheSame() throws {
        let root = try folder()
        let stats = makeStats(root)
        for id in ["c", "a", "b", "e", "d"] { stats.record(song(id), playedMs: 1_000, countsAsPlay: true, at: day(3)) }
        stats.flush()
        let first = try JSONFileStore.makeEncoder().encode(stats.ownBucket("2026-08"))
        let again = makeStats(root)
        again.record(song("a"), playedMs: 0, countsAsPlay: false, at: day(3))
        XCTAssertEqual(try JSONFileStore.makeEncoder().encode(again.ownBucket("2026-08")), first)
    }

    func testMovingToAnotherPhoneFilesTheOldMonthsUnderTheOldOne() throws {
        let stats = makeStats(try folder())
        stats.record(song("a"), playedMs: 60_000, countsAsPlay: true, at: day(3))
        try stats.handOwnMonths(to: "old")
        XCTAssertTrue(stats.ownMonths().isEmpty)
        XCTAssertEqual(stats.otherShards(), [Shard(device: "old", month: "2026-08")])
        stats.record(song("a"), playedMs: 5_000, countsAsPlay: false, at: day(4))
        XCTAssertEqual(stats.summary(for: .thisYear).totalMs, 65_000)
    }

    func testAnImportOnlyFillsMonthsNobodyKnows() throws {
        let stats = makeStats(try folder())
        stats.record(song("a"), playedMs: 60_000, countsAsPlay: true, at: day(3))
        try stats.setOther(Shard(device: "tablet", month: "2026-07"), ReplayStoredBucket(month: "2026-07", days: [1: 7_000]))
        let added = try stats.importMissing([ReplayStoredBucket(month: "2026-06", days: [1: 1_000]),
                                             ReplayStoredBucket(month: "2026-07", days: [1: 9_000]),
                                             ReplayStoredBucket(month: "2026-08", days: [1: 9_000])])
        XCTAssertEqual(added, 1)
        XCTAssertEqual(stats.exportAll().map(\.totalMs), [1_000, 7_000, 60_000])
    }

    // MARK: Two copies of one device's month

    func testACopyPutBackFromAnOlderBackupIsBroughtUpNotAdded() throws {
        let root = try folder()
        let stats = makeStats(root)
        stats.record(song("a"), playedMs: 60_000, countsAsPlay: true, at: day(3))
        stats.record(song("b"), playedMs: 40_000, countsAsPlay: true, at: day(5))
        stats.flush()
        let full = try XCTUnwrap(stats.ownBucket("2026-08"))

        let restored = makeStats(try folder())
        restored.record(song("a"), playedMs: 60_000, countsAsPlay: true, at: day(3))
        restored.record(song("c"), playedMs: 1_000, countsAsPlay: false, at: day(9))
        restored.raiseOwn(to: full)
        restored.raiseOwn(to: full)
        let summary = restored.summary(for: .thisYear)
        XCTAssertEqual(summary.totalMs, 101_000)
        XCTAssertEqual(summary.totalPlays, 2)
        XCTAssertEqual(restored.ownBucket("2026-08")?.totalMs, 101_000)
        XCTAssertEqual(summary.artists.reduce(0) { $0 + $1.ms }, 101_000)
    }

    func testMonthsRecordedWithoutDaysKeepTheirTotals() {
        let old = ReplayStoredBucket(month: "2026-01", tracks: [ReplayTrackEntry(id: "a", ms: 500, plays: 3)])
        let same = old.raised(to: old)
        XCTAssertEqual(same.tracks.first?.ms, 500)
        XCTAssertEqual(same.tracks.first?.plays, 3)
    }

    // MARK: What moves

    private func shared(_ device: String, _ month: String, _ ms: Int64, _ hash: String = "h") -> ReplaySharedMonth {
        ReplaySharedMonth(shard: Shard(device: device, month: month), ms: ms, hash: hash)
    }

    func testOnlyWhatDiffersMoves() {
        let plan = ReplayDevicePlan(
            device: "me",
            own: [shared("me", "2026-08", 50, "new"), shared("me", "2026-07", 10), shared("me", "2026-06", 1, "restarted")],
            held: [shared("tab", "2026-08", 5, "old"), shared("tab", "2026-07", 5), shared("gone", "2026-05", 9)],
            shared: [shared("me", "2026-08", 40, "old"), shared("me", "2026-07", 10), shared("me", "2026-06", 30),
                     shared("tab", "2026-08", 6, "new"), shared("tab", "2026-07", 5), shared("mac", "2026-08", 1),
                     shared("mac", "2020-01", 1)],
            oldest: "2023-09")
        XCTAssertEqual(plan.send, [Shard(device: "me", month: "2026-08"), Shard(device: "gone", month: "2026-05")])
        XCTAssertEqual(plan.fetch, [Shard(device: "tab", month: "2026-08"), Shard(device: "mac", month: "2026-08")])
        XCTAssertEqual(plan.recover, [Shard(device: "me", month: "2026-06")])
    }

    func testAStaleSharedCopyOfAnotherDeviceIsNotTaken() {
        let plan = ReplayDevicePlan(device: "me", own: [], held: [shared("tab", "2026-08", 9, "new")],
                                    shared: [shared("tab", "2026-08", 5, "old")], oldest: "2023-09")
        XCTAssertEqual(plan.send, [Shard(device: "tab", month: "2026-08")])
        XCTAssertTrue(plan.fetch.isEmpty)
    }
}

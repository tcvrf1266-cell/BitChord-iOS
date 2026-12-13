import XCTest
@testable import Playback

/// The playing deck left turned down with no transition running.
final class QuietWatchTests: XCTestCase {
    private let anchor = NSObject()
    private let other = NSObject()

    private func reading(_ wall: TimeInterval, gain: Float = 1, lowPassHz: Float = 20_000,
                         unattended: Bool = true, item: NSObject? = nil) -> QuietWatch.Reading {
        QuietWatch.Reading(wall: wall, gain: gain, lowPassHz: lowPassHz, unattended: unattended,
                           item: ObjectIdentifier(item ?? anchor))
    }

    /// Feeds quarter-second ticks of the same reading from `start` to `end`; returns the reports.
    private func run(from start: TimeInterval, to end: TimeInterval, gain: Float, lowPassHz: Float = 20_000,
                     unattended: Bool = true, watch: inout QuietWatch) -> [QuietWatch.Report] {
        var reports: [QuietWatch.Report] = []
        var wall: TimeInterval = start
        while wall <= end {
            if let report = watch.feed(reading(wall, gain: gain, lowPassHz: lowPassHz, unattended: unattended)) {
                reports.append(report)
            }
            wall += 0.25
        }
        return reports
    }

    func testFullGainIsNeverReported() {
        var watch = QuietWatch()
        XCTAssertEqual(run(from: 0, to: 10, gain: 1, watch: &watch), [])
    }

    func testAShortFadeInIsNotReported() {
        var watch = QuietWatch()
        let quiet: [QuietWatch.Report] = run(from: 0, to: 1, gain: 0, watch: &watch)
        let loud: [QuietWatch.Report] = run(from: 1.25, to: 3, gain: 1, watch: &watch)
        XCTAssertEqual(quiet + loud, [])
    }

    func testAGainLeftAtZeroIsReportedOnceAndItsEndToo() {
        var watch = QuietWatch()
        let quiet: [QuietWatch.Report] = run(from: 0, to: 4, gain: 0, watch: &watch)
        XCTAssertEqual(quiet, [.began(lasted: 1.5)])
        let loud: [QuietWatch.Report] = run(from: 4.25, to: 5, gain: 1, watch: &watch)
        XCTAssertEqual(loud, [.ended(lasted: 4.25)])
    }

    func testAMuffledFilterCountsAsQuiet() {
        var watch = QuietWatch()
        let reports: [QuietWatch.Report] = run(from: 0, to: 2, gain: 1, lowPassHz: 100, watch: &watch)
        XCTAssertEqual(reports, [.began(lasted: 1.5)])
    }

    func testATransitionTurningTheGainDownIsNotReported() {
        var watch = QuietWatch()
        XCTAssertEqual(run(from: 0, to: 6, gain: 0, unattended: false, watch: &watch), [])
    }

    func testANewItemStartsAFreshCount() {
        var watch = QuietWatch()
        let first: [QuietWatch.Report] = run(from: 0, to: 1.25, gain: 0, watch: &watch)
        XCTAssertEqual(first, [])
        // A new item, still quiet: the count starts again rather than reporting at once.
        XCTAssertNil(watch.feed(reading(1.5, gain: 0, item: other)))
        XCTAssertNil(watch.feed(reading(2.5, gain: 0, item: other)))
        XCTAssertEqual(watch.feed(reading(3.0, gain: 0, item: other)), .began(lasted: 1.5))
    }
}

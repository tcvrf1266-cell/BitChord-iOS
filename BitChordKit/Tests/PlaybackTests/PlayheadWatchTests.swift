import XCTest
@testable import Playback

/// Audio not heard while the player says it plays: the playhead falling behind the wall clock.
final class PlayheadWatchTests: XCTestCase {
    private let item = ObjectIdentifier(NSObject())

    /// Feeds ticks `(wall, media)` with the same item, rate and steadiness; returns the hiccups.
    private func feed(_ ticks: [(TimeInterval, TimeInterval)], rate: Float = 1, watch: inout PlayheadWatch) -> [PlayheadWatch.Hiccup] {
        ticks.compactMap { wall, media in
            watch.feed(.init(wall: wall, media: media, rate: rate, steady: true, item: item))
        }
    }

    /// A quarter-second tick that keeps time, from `start` for `count` ticks.
    private func even(from wall: TimeInterval, media: TimeInterval, count: Int) -> [(TimeInterval, TimeInterval)] {
        (0..<count).map { (wall + Double($0) * 0.25, media + Double($0) * 0.25) }
    }

    func testAPlayheadThatKeepsTimeIsQuiet() {
        var watch = PlayheadWatch()
        XCTAssertEqual(feed(even(from: 100, media: 10, count: 40), watch: &watch), [])
    }

    func testJitterInTheReadingsIsNotAHiccup() {
        var watch = PlayheadWatch()
        let ticks = (0..<40).map { i -> (TimeInterval, TimeInterval) in
            (100 + Double(i) * 0.25 + (i % 2 == 0 ? 0.03 : 0), 10 + Double(i) * 0.25)
        }
        XCTAssertEqual(feed(ticks, watch: &watch), [])
    }

    func testAPlayheadThatStandsStillWhilePlayingIsOneHiccupReportedWhenItMovesAgain() {
        var watch = PlayheadWatch()
        var ticks = even(from: 100, media: 10, count: 4)            // 100.00 … 100.75 → 10.00 … 10.75
        ticks.append((101.25, 10.85))                               // 0.5 s of wall, 0.1 s of audio
        ticks.append((101.50, 10.85))                               // stuck for another tick
        ticks += even(from: 101.75, media: 11.10, count: 4)         // running again
        let hiccups = feed(ticks, watch: &watch)
        XCTAssertEqual(hiccups.count, 1)
        let hiccup = try? XCTUnwrap(hiccups.first)
        XCTAssertEqual(hiccup?.lost ?? 0, 0.65, accuracy: 0.001, "0.4 s lost over the first tick, 0.25 s over the second")
        XCTAssertEqual(hiccup?.at ?? 0, 10.75, accuracy: 0.001, "where the playhead stood when it stopped keeping time")
        XCTAssertEqual(hiccup?.span ?? 0, 0.75, accuracy: 0.001)
    }

    func testAShortLossIsBelowTheReport() {
        var watch = PlayheadWatch()
        var ticks = even(from: 100, media: 10, count: 4)
        ticks.append((101.0, 10.93))   // 0.07 s behind: over the tick tolerance, under the report
        ticks += even(from: 101.25, media: 11.18, count: 4)
        XCTAssertEqual(feed(ticks, watch: &watch), [])
    }

    func testAPlayerWhoseClockHasNotStartedIsNotAHiccup() {
        // "clock started 370ms after the player said it was playing": the first readings stand still.
        var watch = PlayheadWatch()
        var ticks: [(TimeInterval, TimeInterval)] = [(100, 0), (100.25, 0), (100.5, 0.12)]
        ticks += even(from: 100.75, media: 0.37, count: 8)
        XCTAssertEqual(feed(ticks, watch: &watch), [])
    }

    func testTheRateIsWhatTheWallClockIsComparedAt() {
        var watch = PlayheadWatch()
        let slow: [(TimeInterval, TimeInterval)] = (0..<20).map { (step: Int) -> (TimeInterval, TimeInterval) in
            let wall: TimeInterval = Double(step) * 0.25
            return (100 + wall, 10 + wall * 0.9785)
        }
        XCTAssertEqual(feed(slow, rate: 0.9785, watch: &watch), [], "an Automix tempo match is not lost time")
    }

    func testASeekOrAPauseStartsTheComparisonOver() {
        var watch = PlayheadWatch()
        _ = feed(even(from: 100, media: 10, count: 4), watch: &watch)
        // A seek the deck flags: not steady, then playing far away.
        XCTAssertNil(watch.feed(.init(wall: 101.0, media: 10.75, rate: 1, steady: false, item: item)))
        XCTAssertEqual(feed(even(from: 101.25, media: 200, count: 8), watch: &watch), [])
        // A jump the deck did not flag is not read as audio either.
        XCTAssertEqual(feed([(103.25, 50), (103.5, 50.25), (103.75, 50.5)], watch: &watch), [])
    }

    func testANewItemStartsTheComparisonOver() {
        var watch = PlayheadWatch()
        _ = feed(even(from: 100, media: 100, count: 4), watch: &watch)
        let other = ObjectIdentifier(NSObject())
        XCTAssertNil(watch.feed(.init(wall: 101.0, media: 0, rate: 1, steady: true, item: other)))
        XCTAssertNil(watch.feed(.init(wall: 101.25, media: 0.25, rate: 1, steady: true, item: other)))
    }

    func testTimeLostJustBeforeAPauseIsStillReported() {
        var watch = PlayheadWatch()
        var ticks = even(from: 100, media: 10, count: 4)
        ticks.append((101.25, 10.80))
        XCTAssertEqual(feed(ticks, watch: &watch), [])
        let hiccup = watch.feed(.init(wall: 101.5, media: 10.80, rate: 1, steady: false, item: item))
        XCTAssertEqual(hiccup?.lost ?? 0, 0.45, accuracy: 0.001)
    }

    func testAGapInTheTicksSaysNothing() {
        // A frozen main thread or a suspended app: the ticks resume seconds later with the audio
        // having played on; nothing reliable to compare.
        var watch = PlayheadWatch()
        var ticks = even(from: 100, media: 10, count: 4)
        ticks.append((110, 11))
        ticks += even(from: 110.25, media: 11.25, count: 4)
        XCTAssertEqual(feed(ticks, watch: &watch), [])
    }
}

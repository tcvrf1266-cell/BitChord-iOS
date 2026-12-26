import XCTest
@testable import Playback

/// Audio not heard while the player says it plays: the playhead falling behind the wall clock.
final class PlayheadWatchTests: XCTestCase {
    // Kept alive: the identifier of a freed object can be handed to the next one, and two items
    // would then look like the same one.
    private let itemObject = NSObject()
    private lazy var item = ObjectIdentifier(itemObject)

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

    /// On the phone (1.11.82, Bluetooth) the losses came as a pair half a second apart: one
    /// stutter, reported once.
    func testLossesCloseTogetherAreOneHiccup() {
        var watch = PlayheadWatch()
        var ticks: [(TimeInterval, TimeInterval)] = even(from: 100, media: 10, count: 4) // last: 100.75 → 10.75
        ticks.append((101.0, 10.75))                                                       // 0.25 s lost
        ticks.append((101.25, 11.0))                                                       // keeps time
        ticks.append((101.5, 11.05))                                                       // 0.2 s lost
        ticks.append((101.75, 11.10))                                                      // 0.2 s lost
        ticks += even(from: 102.0, media: 11.35, count: 5)
        let hiccups: [PlayheadWatch.Hiccup] = feed(ticks, watch: &watch)
        XCTAssertEqual(hiccups.count, 1)
        XCTAssertEqual(hiccups.first?.lost ?? 0, 0.65, accuracy: 0.001)
        XCTAssertEqual(hiccups.first?.at ?? 0, 10.75, accuracy: 0.001)
        XCTAssertEqual(hiccups.first?.span ?? 0, 1.0, accuracy: 0.001, "from 100.75 to the last tick that lost time")
    }

    /// An Automix tempo ramp moves the rate a little every tick: still compared, at the mean rate.
    func testATempoRampIsComparedAtTheMeanRate() {
        var watch = PlayheadWatch()
        var wall: TimeInterval = 100
        var media: TimeInterval = 10
        var rate: Float = 1.02
        var hiccups: [PlayheadWatch.Hiccup] = []
        for _ in 0..<20 {
            if let hiccup = watch.feed(.init(wall: wall, media: media, rate: rate, steady: true, item: item)) {
                hiccups.append(hiccup)
            }
            let next: Float = max(rate - 0.004, 1)
            media += 0.25 * Double(rate + next) / 2
            wall += 0.25
            rate = next
        }
        XCTAssertEqual(hiccups, [], "a ramp that keeps time is quiet")

        // The same ramp with the playhead standing still for half a second is caught.
        var stuck = PlayheadWatch()
        wall = 200
        media = 10
        rate = 1.02
        for step in 0..<20 {
            if let hiccup = stuck.feed(.init(wall: wall, media: media, rate: rate, steady: true, item: item)) {
                hiccups.append(hiccup)
            }
            let next: Float = max(rate - 0.004, 1)
            if step != 6, step != 7 { media += 0.25 * Double(rate + next) / 2 }
            wall += 0.25
            rate = next
        }
        XCTAssertEqual(hiccups.count, 1)
        XCTAssertEqual(hiccups.first?.lost ?? 0, 0.5, accuracy: 0.02)
    }

    /// The 1.11.137 log: 50 ms lost at every quarter-second step of a tempo ease, each under the
    /// tick tolerance, 0.8 s in all.
    func testSmallLossesThatAddUpAreOneHiccup() {
        var watch = PlayheadWatch()
        var ticks = even(from: 100, media: 10, count: 4)            // last: 100.75 → 10.75
        for step in 1...16 {
            let steps = Double(step)
            ticks.append((100.75 + steps * 0.25, 10.75 + steps * 0.2))
        }
        ticks += even(from: 105.0, media: 14.2, count: 24)
        let hiccups = feed(ticks, watch: &watch)
        XCTAssertEqual(hiccups.count, 1)
        XCTAssertEqual(hiccups.first?.inPieces, true)
        XCTAssertGreaterThan(hiccups.first?.lost ?? 0, 0.6)
        XCTAssertLessThan(hiccups.first?.lost ?? 1, 0.85)
    }

    /// A Bluetooth clock running a tenth of a percent slow is not audio lost.
    func testAClockSlightlyOffIsQuiet() {
        var watch = PlayheadWatch()
        let ticks = (0..<400).map { (step: Int) -> (TimeInterval, TimeInterval) in
            let wall: TimeInterval = Double(step) * 0.25
            return (100 + wall, 10 + wall * 0.999)
        }
        XCTAssertEqual(feed(ticks, watch: &watch), [])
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

    /// The playhead stepping back while steady is seconds heard twice: kept once for the deck to
    /// log, and not read as audio lost.
    func testAStepBackWhilePlayingIsABackJump() {
        var watch = PlayheadWatch()
        XCTAssertEqual(feed(even(from: 100, media: 50, count: 8), watch: &watch), [])
        XCTAssertNil(watch.takeBackJump())
        XCTAssertEqual(feed([(102.0, 47.0), (102.25, 47.25), (102.5, 47.5)], watch: &watch), [])
        let jump = watch.takeBackJump()
        XCTAssertEqual(jump?.from ?? 0, 51.75, accuracy: 0.001)
        XCTAssertEqual(jump?.to ?? 0, 47.0, accuracy: 0.001)
        XCTAssertNil(watch.takeBackJump(), "taken twice")
    }

    /// Jitter, a flagged seek and a new item are not back jumps.
    func testOnlyAnUnflaggedStepBackOnTheSameItemIsABackJump() {
        var watch = PlayheadWatch()
        _ = feed(even(from: 100, media: 50, count: 4), watch: &watch)
        _ = feed([(101.0, 50.45)], watch: &watch)
        XCTAssertNil(watch.takeBackJump(), "a 0.3 s step, under the threshold")
        XCTAssertNil(watch.feed(.init(wall: 101.25, media: 51.0, rate: 1, steady: false, item: item)))
        _ = feed([(101.5, 20.0)], watch: &watch)
        XCTAssertNil(watch.takeBackJump(), "the tick after a flagged seek")
        _ = feed(even(from: 101.75, media: 20.25, count: 4), watch: &watch)
        let otherObject = NSObject()
        let other = ObjectIdentifier(otherObject)
        XCTAssertNil(watch.feed(.init(wall: 102.75, media: 0, rate: 1, steady: true, item: other)))
        XCTAssertNil(watch.takeBackJump(), "a new item")
        withExtendedLifetime(otherObject) {}
    }

    func testANewItemStartsTheComparisonOver() {
        var watch = PlayheadWatch()
        _ = feed(even(from: 100, media: 100, count: 4), watch: &watch)
        let otherObject = NSObject()
        let other = ObjectIdentifier(otherObject)
        XCTAssertNil(watch.feed(.init(wall: 101.0, media: 0, rate: 1, steady: true, item: other)))
        XCTAssertNil(watch.feed(.init(wall: 101.25, media: 0.25, rate: 1, steady: true, item: other)))
        withExtendedLifetime(otherObject) {}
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

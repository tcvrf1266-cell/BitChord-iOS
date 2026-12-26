import XCTest
@testable import Playback

/// A song standing at its end with no word from the player (13 s of silence in the car, 2026-12-26).
final class EndWatchTests: XCTestCase {
    private let itemObject = NSObject()
    private lazy var item = ObjectIdentifier(itemObject)

    /// When the watch speaks up, over readings every quarter second.
    private func firstReport(_ readings: Int = 60, step: TimeInterval = 0.25, playing: Bool = true, end: TimeInterval? = 294.24,
                             position: (Int) -> TimeInterval) -> [Int] {
        var watch = EndWatch()
        return (0..<readings).filter {
            watch.feed(wall: 1_000 + Double($0) * step, position: position($0), end: end, item: item, playing: playing)
        }
    }

    func testASongStandingAtItsEndIsReportedOnceAfterTwoSeconds() {
        // Four readings of music, then the end.
        XCTAssertEqual(firstReport { min(293.24 + Double($0) * 0.25, 294.215) }, [12])
    }

    func testASongStillPlayingItsLastSecondsIsLeftAlone() {
        XCTAssertEqual(firstReport(40, step: 0.01) { 294 + Double($0) * 0.005 }, [])
    }

    func testAStandstillAnywhereElseIsNotAnEnd() {
        XCTAssertEqual(firstReport { _ in 153.335 }, [])
        XCTAssertEqual(firstReport(end: nil) { _ in 294.215 }, [])
    }

    func testAPauseOrAWaitAtTheEndIsNotAnEnd() {
        XCTAssertEqual(firstReport(playing: false) { _ in 294.215 }, [])
    }

    /// One long gap between readings is a suspended app, not two seconds of standing still.
    func testASuspensionDoesNotCountAsStanding() {
        XCTAssertEqual(firstReport(3, step: 60) { _ in 294.215 }, [])
    }
}

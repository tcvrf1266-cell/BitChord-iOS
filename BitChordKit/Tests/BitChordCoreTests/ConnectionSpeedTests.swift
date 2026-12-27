import XCTest
@testable import BitChordCore

/// What the transfers say about the connection.
final class ConnectionSpeedTests: XCTestCase {
    /// The fastest recent sample is the link's speed: one slow server doesn't drag it down.
    func testTheEstimateIsTheFastestRecentSampleOnThatConnection() {
        let speed = ConnectionSpeed()
        let now = Date()
        speed.record(bytes: 1_000_000, seconds: 1, cellular: false, at: now) // 8 Mbit/s
        XCTAssertNil(speed.estimateKbps(cellular: false, now: now), "one transfer is too easily a fluke")
        speed.record(bytes: 1_000_000, seconds: 4, cellular: false, at: now) // 2 Mbit/s
        XCTAssertEqual(speed.estimateKbps(cellular: false, now: now) ?? 0, 8_000, accuracy: 0.5)
        XCTAssertNil(speed.estimateKbps(cellular: true, now: now), "nothing measured on mobile data")
    }

    /// Old samples stop speaking for the connection; tiny or instant ones never did.
    func testOldTinyAndInstantTransfersDontCount() {
        let speed = ConnectionSpeed()
        let now = Date()
        let old = now.addingTimeInterval(-(ConnectionSpeed.window + 1))
        speed.record(bytes: 1_000_000, seconds: 1, cellular: false, at: old)
        speed.record(bytes: 1_000_000, seconds: 1, cellular: false, at: old)
        speed.record(bytes: 10_000, seconds: 1, cellular: false, at: now)
        speed.record(bytes: 1_000_000, seconds: 0.001, cellular: false, at: now)
        XCTAssertNil(speed.estimateKbps(cellular: false, now: now))
    }

    /// YouTube's media hosts pace downloads on purpose.
    func testYouTubesMediaHostsAreLeftOut() {
        XCTAssertTrue(ConnectionSpeed.isPacedHost("rr3---sn-hpa7zns7.googlevideo.com"))
        XCTAssertFalse(ConnectionSpeed.isPacedHost("bitchord-addon.example.org"))
        XCTAssertFalse(ConnectionSpeed.isPacedHost(nil))
    }

    func testObserversHearOfEverySample() {
        let speed = ConnectionSpeed()
        let heard = expectation(description: "the observer heard the sample")
        let token = speed.observe { heard.fulfill() }
        speed.record(bytes: 1_000_000, seconds: 1, cellular: false)
        wait(for: [heard], timeout: 1)
        speed.stopObserving(token)
    }
}

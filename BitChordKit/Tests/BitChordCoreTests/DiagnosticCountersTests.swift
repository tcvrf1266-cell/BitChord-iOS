import XCTest
@testable import BitChordCore

final class DiagnosticCountersTests: XCTestCase {
    func testCountsAddUpAndReadInKeyOrder() {
        let counters = DiagnosticCounters()
        XCTAssertEqual(counters.summary(), "none")
        counters.bump(DiagnosticCounter.stall)
        counters.bump(DiagnosticCounter.hiccup, by: 3)
        counters.bump(DiagnosticCounter.stall)
        XCTAssertEqual(counters.value(DiagnosticCounter.stall), 2)
        XCTAssertEqual(counters.summary(), "audio.hiccup 3, audio.stall 2")
        counters.reset()
        XCTAssertEqual(counters.value(DiagnosticCounter.stall), 0)
    }

    func testBumpsFromManyThreadsAreAllCounted() {
        let counters = DiagnosticCounters()
        DispatchQueue.concurrentPerform(iterations: 1_000) { _ in counters.bump("x") }
        XCTAssertEqual(counters.value("x"), 1_000)
    }

    func testTheNetworkReadsTheWayTheLogPrintsIt() {
        XCTAssertEqual(NetworkStatus.offline.logDescription, "offline")
        XCTAssertEqual(NetworkStatus.wifi.logDescription, "wifi")
        XCTAssertEqual(NetworkStatus.cellular.logDescription, "cellular (expensive)")
        XCTAssertEqual(NetworkStatus(interface: .wifi, isExpensive: true, isConstrained: true).logDescription,
                       "wifi (expensive, Low Data Mode)")
    }
}

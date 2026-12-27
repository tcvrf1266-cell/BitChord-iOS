import XCTest
import BitChordCore
import BitChordTestSupport
@testable import PlaybackPolicy

/// "Adapt to the connection": the ceiling chosen for the network, lowered while the connection
/// measures too slow for it, never raised above it.
final class AdaptiveQualityTests: XCTestCase {
    /// Straight down to what the speed carries; back up only well past a floor.
    func testARungIsDroppedAtItsFloorAndClimbedBackOnlyWellPastIt() {
        XCTAssertEqual(AdaptiveQuality.cap(forKbps: 45_000, current: nil), .lossless)
        XCTAssertEqual(AdaptiveQuality.cap(forKbps: 2_000, current: nil), .high, "too slow for FLAC")
        XCTAssertEqual(AdaptiveQuality.cap(forKbps: 500, current: nil), .medium)
        XCTAssertEqual(AdaptiveQuality.cap(forKbps: 120, current: nil), .low)
        // Held at High, 3.5 Mbit/s is past the lossless floor but not by enough to climb back.
        XCTAssertEqual(AdaptiveQuality.cap(forKbps: 3_500, current: .high), .high)
        XCTAssertEqual(AdaptiveQuality.cap(forKbps: 4_600, current: .high), .lossless)
        // Unlimited, the same 3.5 Mbit/s keeps lossless.
        XCTAssertEqual(AdaptiveQuality.cap(forKbps: 3_500, current: .lossless), .lossless)
    }

    /// Before anything is measured on mobile data, the radio stands in for the signal.
    func testTheRadioStandsInForTheSignal() {
        XCTAssertEqual(AdaptiveQuality.cap(forRadio: "CTRadioAccessTechnologyEdge"), .low)
        XCTAssertEqual(AdaptiveQuality.cap(forRadio: "CTRadioAccessTechnologyHSDPA"), .high)
        XCTAssertNil(AdaptiveQuality.cap(forRadio: "CTRadioAccessTechnologyLTE"))
        XCTAssertNil(AdaptiveQuality.cap(forRadio: "CTRadioAccessTechnologyNR"))
        XCTAssertNil(AdaptiveQuality.cap(forRadio: nil))
    }

    /// The choice is the most it ever streams: a fast connection doesn't lift High to lossless,
    /// a slow one holds Lossless at what it carries, and turning it off puts the choice back.
    func testTheCeilingIsLoweredForASlowConnectionAndNeverRaised() {
        let speed = ConnectionSpeed()
        let network = FakeNetworkMonitor(.wifi)
        let ceiling = PlaybackQualityCeiling(network: network, wifi: .lossless, cellular: .high, adaptive: true, speed: speed)
        XCTAssertEqual(ceiling.effectiveQuality, .lossless, "nothing measured: the choice stands")

        for _ in 0..<2 { speed.record(bytes: 2_000_000, seconds: 10, cellular: false) } // 1.6 Mbit/s
        XCTAssertEqual(ceiling.effectiveQuality, .high)
        XCTAssertEqual(ceiling.adaptiveReading.cap, .high)
        XCTAssertEqual(ceiling.currentRequest.permittedSources, [.jioSaavn, .youtube], "a weak link isn't given an addon to wait on")

        ceiling.setAdaptive(false)
        XCTAssertEqual(ceiling.effectiveQuality, .lossless)

        ceiling.setAdaptive(true)
        network.send(.cellular)
        XCTAssertEqual(ceiling.effectiveQuality, .high, "Wi-Fi's samples say nothing about mobile data")
        XCTAssertTrue(ceiling.currentRequest.permits(.addon), "High as chosen keeps the addons")
        for _ in 0..<2 { speed.record(bytes: 2_000_000, seconds: 0.1, cellular: true) } // 160 Mbit/s
        XCTAssertEqual(ceiling.effectiveQuality, .high, "never above the choice")
    }

    /// On mobile data with nothing measured, an old radio holds the ceiling down.
    func testAnOldRadioHoldsTheCeilingUntilSomethingIsMeasured() {
        let speed = ConnectionSpeed()
        let ceiling = PlaybackQualityCeiling(network: FakeNetworkMonitor(.cellular), wifi: .lossless, cellular: .lossless,
                                             adaptive: true, speed: speed, radioTechnology: { "CTRadioAccessTechnologyEdge" })
        XCTAssertEqual(ceiling.effectiveQuality, .low)
        for _ in 0..<2 { speed.record(bytes: 2_000_000, seconds: 0.5, cellular: true) } // 32 Mbit/s
        XCTAssertEqual(ceiling.effectiveQuality, .lossless, "measured, the radio doesn't matter")
    }

    /// "Audio first": the extras pause on a connection too slow for the audio and them together,
    /// and come back only well past the line.
    func testAudioFirstPausesTheExtrasBeforeTheAudioHasToDrop() {
        let wifi = NetworkStatus.wifi
        XCTAssertFalse(AudioFirstPolicy.pausesExtras(status: wifi, kbps: 40_000, wanted: .lossless, pausedNow: false))
        XCTAssertTrue(AudioFirstPolicy.pausesExtras(status: wifi, kbps: 4_000, wanted: .lossless, pausedNow: false),
                      "enough for FLAC alone, not for FLAC and a canvas")
        XCTAssertTrue(AudioFirstPolicy.pausesExtras(status: wifi, kbps: 6_000, wanted: .lossless, pausedNow: true),
                      "back only well past the line")
        XCTAssertFalse(AudioFirstPolicy.pausesExtras(status: wifi, kbps: nil, wanted: .lossless, pausedNow: false),
                       "nothing measured changes nothing")
        XCTAssertTrue(AudioFirstPolicy.pausesExtras(status: NetworkStatus(interface: .wifi, isConstrained: true), kbps: nil,
                                                    wanted: .lossless, pausedNow: false), "Low Data Mode")
        XCTAssertFalse(AudioFirstPolicy.pausesExtras(status: .offline, kbps: 100, wanted: .lossless, pausedNow: true))
    }
}

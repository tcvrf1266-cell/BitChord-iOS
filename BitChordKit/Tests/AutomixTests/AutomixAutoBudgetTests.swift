import XCTest
@testable import Automix

/// The automatic performance mode: the lightest level that lands before the transition, within
/// what the phone's temperature, power mode, battery and cores allow.
final class AutomixAutoBudgetTests: XCTestCase {
    private let cool = AutomixDeviceConditions()

    private func choose(
        _ available: Double?,
        pass: AutomixAnalysisJob.Pass = .whole,
        seconds: Double = 240,
        conditions: AutomixDeviceConditions = AutomixDeviceConditions(),
        pace: AutomixAnalysisPace = AutomixAnalysisPace()
    ) -> AutomixAutoBudget.Choice {
        AutomixAutoBudget.choose(
            for: AutomixAnalysisJob(pass: pass, trackSeconds: seconds, secondsAvailable: available),
            conditions: conditions,
            pace: pace
        )
    }

    /// Minutes to spare take one thread; seconds take more, as many as the time needs.
    func testTheLevelFollowsTheTimeLeftBeforeTheMix() {
        // With nothing measured, a whole pass is planned at 12 s (efficient), 7.8 s, 6 s.
        XCTAssertEqual(choose(90).budget, .efficient)
        XCTAssertEqual(choose(15).budget, .balanced)
        XCTAssertEqual(choose(12).budget, .performance)
        let late = choose(4)
        XCTAssertEqual(late.budget, .performance, "short of time: everything the phone may give")
        XCTAssertTrue(late.reason.hasPrefix("short of time"))
        XCTAssertEqual(choose(10, pass: .head).budget, .efficient, "a head pass is the lighter job")
    }

    /// A hot phone, Low Power Mode, a low battery off the charger and few cores cap the level.
    func testHeatPowerBatteryAndCoresCapTheLevel() {
        XCTAssertEqual(choose(4, conditions: AutomixDeviceConditions(thermal: .serious)).budget, .efficient)
        XCTAssertEqual(choose(4, conditions: AutomixDeviceConditions(thermal: .critical)).budget, .efficient)
        XCTAssertEqual(choose(4, conditions: AutomixDeviceConditions(thermal: .fair)).budget, .balanced)
        XCTAssertEqual(choose(4, conditions: AutomixDeviceConditions(lowPowerMode: true)).budget, .balanced)
        XCTAssertEqual(choose(4, conditions: AutomixDeviceConditions(batteryLevel: 0.15)).budget, .balanced)
        XCTAssertEqual(choose(4, conditions: AutomixDeviceConditions(batteryLevel: 0.15, charging: true)).budget, .performance,
                       "plugged in, the charge doesn't matter")
        XCTAssertEqual(choose(4, conditions: AutomixDeviceConditions(processorCount: 4)).budget, .balanced)
        XCTAssertTrue(choose(4, conditions: AutomixDeviceConditions(thermal: .serious)).reason.contains("phone hot"))
        // A cap never makes a light choice heavier.
        XCTAssertEqual(choose(90, conditions: AutomixDeviceConditions(lowPowerMode: true)).budget, .efficient)
    }

    /// With no transition time known, the old default stands, capped like any other choice.
    func testNoKnownDeadlineMeansBalanced() {
        XCTAssertEqual(choose(nil, conditions: cool).budget, .balanced)
        XCTAssertEqual(choose(nil, conditions: AutomixDeviceConditions(thermal: .serious)).budget, .efficient)
    }

    /// The estimates become this phone's own: a fast phone keeps the light level where the prior
    /// would have reached for every thread.
    func testThePaceIsLearnedFromThisPhone() {
        let pace = AutomixAnalysisPace()
        XCTAssertEqual(choose(8, pace: pace).budget, .performance, "the prior is pessimistic")

        pace.record(.whole, trackSeconds: 240, budget: .efficient, seconds: 2)
        XCTAssertEqual(pace.estimate(.whole, trackSeconds: 240, budget: .efficient), 2, accuracy: 1e-9)
        XCTAssertEqual(pace.estimate(.whole, trackSeconds: 240, budget: .balanced), 1.3, accuracy: 1e-9,
                       "an unmeasured level is scaled from the nearest measured one")
        pace.record(.whole, trackSeconds: 240, budget: .efficient, seconds: 4)
        XCTAssertEqual(pace.estimate(.whole, trackSeconds: 240, budget: .efficient), 2.6, accuracy: 1e-9)
        XCTAssertEqual(pace.estimate(.whole, trackSeconds: 480, budget: .efficient), 2.6 * 1.4, accuracy: 1e-9,
                       "a longer track takes longer to decode")
        XCTAssertEqual(pace.estimate(.head, trackSeconds: 480, budget: .efficient), 4, accuracy: 1e-9,
                       "the head pass is timed apart")
        XCTAssertEqual(choose(8, pace: pace).budget, .efficient)
    }

    /// Analysis is late once the transition can begin: up to the widest overlap plus the music the
    /// policy may skip before the end.
    func testTheDeadlineIsTheEarliestTheTransitionCanBegin() {
        XCTAssertEqual(AutomixAutoBudget.transitionLead, 28)
        XCTAssertEqual(AutomixAutoBudget.secondsUntilTransition(position: 60, duration: 240), 152)
        XCTAssertEqual(AutomixAutoBudget.secondsUntilTransition(position: 230, duration: 240), 0)
        XCTAssertNil(AutomixAutoBudget.secondsUntilTransition(position: 0, duration: 0))
        XCTAssertNil(AutomixAutoBudget.secondsUntilTransition(position: 0, duration: .infinity))
    }
}

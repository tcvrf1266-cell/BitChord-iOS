import XCTest
@testable import BitChord

/// Replay's busiest hour, in the clock of the language in use.
final class ReplayHourTests: XCTestCase {
    private var savedOverride: String?

    override func setUp() {
        super.setUp()
        savedOverride = LanguageBundle.override
    }

    override func tearDown() {
        LanguageBundle.override = savedOverride
        super.tearDown()
    }

    /// Italian used to say "3 di sera" for an afternoon and "verso le mezzanotte".
    func testItalianCountsTheHoursTo24() {
        LanguageBundle.override = "it"
        XCTAssertEqual(ReplayText.hour(15), "15:00")
        XCTAssertEqual(ReplayText.hour(0), "0:00")
        XCTAssertEqual(L10n.listenMostAround(ReplayText.hour(15)), "Ascolti soprattutto verso le 15:00.")
    }

    func testEnglishKeepsAMAndPM() {
        LanguageBundle.override = "en"
        XCTAssertEqual(ReplayText.hour(15), "3 PM")
        XCTAssertEqual(ReplayText.hour(9), "9 AM")
        XCTAssertEqual(ReplayText.hour(0), "midnight")
        XCTAssertEqual(ReplayText.hour(12), "midday")
    }
}

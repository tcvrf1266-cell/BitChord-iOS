import XCTest

/// Verifies Settings > Sources, driven the way a user does it: an addon kept pressed offers its
/// address and its removal, though the list is in edit mode for its grips. Run it from the folder
/// that holds `BitChord.xcworkspace`:
/// `xcodebuild test -workspace BitChord.xcworkspace -scheme BitChord -testPlan BitChordE2E
/// -destination 'platform=iOS Simulator,name=iPhone 16' -only-testing:BitChordUITests/SourcesVerifyTests`.
final class SourcesVerifyTests: XCTestCase {
    func testAnAddonKeptPressedCanBeRemoved() throws {
        continueAfterFailure = false
        // A minute, unless asked: the launch alone can take that on GitHub's machines.
        executionTimeAllowance = 900
        let app = launchForVerify(["-app_language_override", "it", "-AppleLanguages", "(it)", "-AppleLocale", "it_IT",
                                   "-accountDemo", "-sourcesDemo"])
        Thread.sleep(forTimeInterval: 3)
        XCUIDevice.shared.system.open(try XCTUnwrap(URL(string: "bitchord://sources")))
        let addon = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Muzo Data 2")).firstMatch
        XCTAssertTrue(addon.waitForExistence(timeout: 30), "the demo addons are not in the list")
        let other = app.switches["Muzo Data"]
        let gone = app.switches["Muzo Data 2"]
        XCTAssertTrue(gone.waitForExistence(timeout: 10), "no switch on the addon's row")
        capture(app, "1-sources")

        // Left of the switch, on the row itself.
        gone.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5)).withOffset(CGVector(dx: -120, dy: 0)).press(forDuration: 1)
        let remove = app.buttons["Rimuovi questa sorgente"].firstMatch
        XCTAssertTrue(remove.waitForExistence(timeout: 10), "keeping the addon pressed opened no menu")
        XCTAssertTrue(app.buttons["Modifica l’indirizzo"].firstMatch.exists)
        capture(app, "2-menu")
        remove.tap()

        let confirm = app.alerts.buttons["Rimuovi questa sorgente"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 10), "removing asks first")
        capture(app, "3-question")
        confirm.tap()
        XCTAssertTrue(gone.waitForNonExistence(timeout: 10), "the addon is still in the list")
        XCTAssertTrue(other.exists, "the other addon stays")
        capture(app, "4-removed")
    }
}

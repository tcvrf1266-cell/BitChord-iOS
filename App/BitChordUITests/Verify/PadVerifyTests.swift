import XCTest

/// What only an iPad has: the playlists beside the pages, and the shortcuts of a keyboard. Run it
/// from GitHub: Tests, with `plan` BitChordE2E, `only` BitChordUITests/PadVerifyTests and an iPad
/// as `device`. Songs come from the live YouTube Music, the playlists from the demo account.
final class PadVerifyTests: XCTestCase {
    private static let arguments = ["-app_language_override", "it", "-AppleLanguages", "(it)", "-AppleLocale", "it_IT", "-collectionsDemo"]

    override func setUpWithError() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "an iPad's")
        continueAfterFailure = true
        executionTimeAllowance = 900
    }

    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
        super.tearDown()
    }

    @MainActor
    func testThePlaylistsAtTheSide() {
        let app = launchForVerify(Self.arguments)
        let rows = app.descendants(matching: .any).matching(identifier: "sidebar.playlist")
        XCTAssertTrue(rows.element(boundBy: 1).waitForExistence(timeout: 30), "no playlists beside the page")
        Thread.sleep(forTimeInterval: 4)
        capture(app, "1-portrait")
        rows.element(boundBy: 0).tap()
        Thread.sleep(forTimeInterval: 5)
        capture(app, "2-first-playlist")
        rows.element(boundBy: 1).tap()
        Thread.sleep(forTimeInterval: 5)
        capture(app, "3-second-playlist")
        XCTAssertTrue(rows.element(boundBy: 1).isSelected, "the open playlist is not marked")
        rows.element(boundBy: 1).press(forDuration: 0.9)
        Thread.sleep(forTimeInterval: 2)
        capture(app, "4-held")
        app.typeKey("[", modifierFlags: .command)
        Thread.sleep(forTimeInterval: 2)
        XCUIDevice.shared.orientation = .landscapeLeft
        Thread.sleep(forTimeInterval: 3)
        capture(app, "5-landscape")
        app.typeKey("4", modifierFlags: .command)
        Thread.sleep(forTimeInterval: 4)
        capture(app, "6-landscape-library")
    }

    /// Named to run second: on GitHub's Macs a simulator just started takes over half a minute to
    /// answer what is on screen, and XCTest gives up on it.
    @MainActor
    func testWithAKeyboard() {
        let app = launchForVerify(Self.arguments)
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        Thread.sleep(forTimeInterval: 10)
        let playlists = app.descendants(matching: .any).matching(identifier: "sidebar.playlist").firstMatch
        XCTAssertTrue(playlists.waitForExistence(timeout: 60), "the app has not drawn its pages")
        let field = app.textFields["search.field"]
        // On a slow simulator the first key after a launch has gone missing: the count says so.
        var presses = 0
        repeat {
            app.typeKey("f", modifierFlags: .command)
            presses += 1
        } while !field.waitForExistence(timeout: 10) && presses < 3
        XCTContext.runActivity(named: "Cmd+F pressed \(presses) times") { _ in }
        XCTAssertTrue(field.exists, "Cmd+F did not open the search")
        // The space bar still writes a space, and the arrows still move in the text.
        field.typeText("pino daniele quando")
        app.typeKey(" ", modifierFlags: [])
        app.typeKey("x", modifierFlags: [])
        XCTAssertTrue(waits(for: { field.value as? String == "pino daniele quando x" }), "typed: \(field.value ?? "")")
        app.typeKey(XCUIKeyboardKey.delete, modifierFlags: [])
        field.typeText("\n")
        capture(app, "7-search")

        let row = app.descendants(matching: .any).matching(identifier: "songRow").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 30), "no song found")
        row.tap()
        let title = app.staticTexts["miniPlayer.title"]
        let button = app.buttons["miniPlayer.playPause"]
        // A spinner stands in its place while the song loads.
        XCTAssertTrue(button.waitForExistence(timeout: 120), "nothing plays")
        XCTAssertTrue(waits(for: { button.exists && button.label == "Pausa" }), "the song is not playing")
        app.typeKey(" ", modifierFlags: [])
        XCTAssertTrue(waits(for: { button.exists && button.label != "Pausa" }), "the space bar did not pause")
        app.typeKey(" ", modifierFlags: [])
        XCTAssertTrue(waits(for: { button.exists && button.label == "Pausa" }), "the space bar did not play again")
        let first = title.label
        app.typeKey(XCUIKeyboardKey.rightArrow, modifierFlags: [])
        XCTAssertTrue(waits(for: { title.label != first }), "the arrow did not change song")
        capture(app, "8-next-song")
        app.typeKey("l", modifierFlags: .command)
        Thread.sleep(forTimeInterval: 5)
        capture(app, "9-player")
    }

    @MainActor
    private func waits(for condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(30)
        while Date() < end {
            if condition() { return true }
            Thread.sleep(forTimeInterval: 0.5)
        }
        return false
    }
}

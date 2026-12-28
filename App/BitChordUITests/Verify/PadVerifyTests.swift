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

    /// What is typed stays the text's: the space bar and the arrows only drive the player elsewhere.
    @MainActor
    func testTypingOnAKeyboard() {
        let app = launchForVerify(Self.arguments)
        // Nothing is asked of the Home meanwhile: on GitHub's Macs reading it whole right after a
        // launch takes longer than XCTest waits.
        Thread.sleep(forTimeInterval: 20)
        // The first key of a launch went missing in two runs of three; Esc does nothing here.
        app.typeKey(XCUIKeyboardKey.escape, modifierFlags: [])
        let field = app.textFields["search.field"]
        var presses = 0
        repeat {
            app.typeKey("f", modifierFlags: .command)
            presses += 1
        } while !field.waitForExistence(timeout: 10) && presses < 3
        XCTContext.runActivity(named: "Cmd+F pressed \(presses) times") { _ in }
        XCTAssertTrue(field.exists, "Cmd+F did not open the search")
        field.typeText("ab")
        app.typeKey(" ", modifierFlags: [])
        app.typeKey("c", modifierFlags: [])
        expect("ab c", in: field, after: "the space bar")
        app.typeKey(XCUIKeyboardKey.leftArrow, modifierFlags: [])
        app.typeKey("d", modifierFlags: [])
        expect("ab dc", in: field, after: "the left arrow")
        app.typeKey(XCUIKeyboardKey.rightArrow, modifierFlags: [])
        app.typeKey("e", modifierFlags: [])
        expect("ab dce", in: field, after: "the right arrow")
        // As text: a simulator ignores the key itself, whatever menu the app has.
        field.typeText(XCUIKeyboardKey.delete.rawValue)
        expect("ab dc", in: field, after: "the delete key")
        capture(app, "7-typed")
    }

    @MainActor
    func testWithAKeyboardWhilePlaying() {
        let app = launchForVerify(Self.arguments + ["-browseOpen", "search:pino+daniele+quando"])
        let field = app.textFields["search.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 60), "the search did not open")
        // Return runs the search and lets go of the field, which would keep the space bar.
        field.tap()
        field.typeText("\n")
        let row = app.descendants(matching: .any).matching(identifier: "songRow").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 90), "no song found")
        let title = app.staticTexts["miniPlayer.title"]
        // YouTube seldom gives GitHub's Macs a song, so it may stay at the spinner: what counts is
        // whether the player wants to play.
        let paused = app.buttons.matching(identifier: "miniPlayer.playPause").matching(NSPredicate(format: "label == %@", "Riproduci")).firstMatch
        let wanting = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier == 'miniPlayer.loading' OR (identifier == 'miniPlayer.playPause' AND label == 'Pausa')")).firstMatch
        row.tap()
        XCTAssertTrue(wanting.waitForExistence(timeout: 30), "the song did not start")
        app.typeKey(" ", modifierFlags: [])
        XCTAssertTrue(paused.waitForExistence(timeout: 15), "the space bar did not pause")
        app.typeKey(" ", modifierFlags: [])
        XCTAssertTrue(wanting.waitForExistence(timeout: 15), "the space bar did not play again")
        capture(app, "8-playing")
        let first = title.label
        app.typeKey(XCUIKeyboardKey.rightArrow, modifierFlags: [])
        XCTAssertTrue(waits(for: { title.label != first }), "the arrow did not change song")
        app.typeKey("l", modifierFlags: .command)
        Thread.sleep(forTimeInterval: 5)
        capture(app, "9-player")
    }

    /// TEMPORARY: how often a Cmd key goes missing, the app's own against the system's Select All.
    @MainActor
    func testCmdKeysGoMissing() {
        let app = launchForVerify(Self.arguments + ["-browseOpen", "recents"])
        let field = app.textFields["search.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 60))
        field.tap()
        var system = "", own = ""
        for turn in 0..<8 {
            field.typeText("abc")
            app.typeKey("a", modifierFlags: .command)
            app.typeKey(turn % 2 == 0 ? "x" : "y", modifierFlags: [])
            Thread.sleep(forTimeInterval: 1)
            let value = field.value as? String ?? ""
            system += value.count == 1 ? "." : "L"
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: value.count))
        }
        XCTContext.runActivity(named: "KEYS Cmd+A: \(system)") { _ in }
        for turn in 0..<12 {
            let name = turn % 2 == 0 ? "Radio" : "Libreria"
            app.typeKey(turn % 2 == 0 ? "3" : "4", modifierFlags: .command)
            let tab = app.buttons.matching(NSPredicate(format: "label == %@ AND selected == true", name)).firstMatch
            own += tab.waitForExistence(timeout: 8) ? "." : "L"
        }
        XCTContext.runActivity(named: "KEYS Cmd+3/4: \(own)") { _ in }
        capture(app, "keys")
    }

    @MainActor
    private func expect(_ text: String, in field: XCUIElement, after key: String) {
        XCTAssertTrue(waits(for: { field.value as? String == text }), "after \(key): \(field.value ?? "")")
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

import XCTest

/// Photographs every main screen in Italian, for a review by eye: nothing here judges what is
/// drawn, and a step whose element is missing is passed over, so one missing button does not cost
/// the rest of the pictures. Run it from GitHub: Tests, with `plan` BitChordE2E, `only`
/// BitChordUITests/ScreenTourTests, and `device` for an iPad; the pictures are in the result bundle.
/// Pages come from the live YouTube Music; accounts, downloads, Replay and parties are the demos.
final class ScreenTourTests: XCTestCase {
    private static let italian = ["-app_language_override", "it", "-AppleLanguages", "(it)", "-AppleLocale", "it_IT"]

    override func setUp() {
        super.setUp()
        continueAfterFailure = true
        executionTimeAllowance = 900
        XCUIDevice.shared.orientation = .portrait
    }

    // MARK: - Tabs

    func testTabs() {
        let app = tour(["-collectionsDemo", "-accountDemo"])
        let home = element(app, "shelfCard")
        _ = home.waitForExistence(timeout: 25)
        settle(3)
        capture(app, "01-home-top")
        app.swipeUp()
        settle(2)
        capture(app, "02-home-below")
        for (index, name) in ["03-explore", "04-radio", "05-library", "06-search"].enumerated() {
            let tab = self.tab(app, index + 1)
            guard tab.waitForExistence(timeout: 5) else { continue }
            tab.tap()
            settle(6)
            capture(app, name)
            if index < 3 {
                app.swipeUp()
                settle(1)
                capture(app, name + "-below")
            }
        }
    }

    func testSignedOut() {
        let app = tour([])
        settle(12)
        capture(app, "10-signed-out-home")
        visit(app, "history", "11-signed-out-history")
        visit(app, "downloads", "12-downloads-empty")
        visit(app, "replay", "13-replay-empty")
        visit(app, "listen-together", "14-party-signed-out")
        visit(app, "account", "15-account-signed-out")
        let library = self.tab(app, 3)
        if library.waitForExistence(timeout: 5) { library.tap() }
        settle(4)
        capture(app, "16-signed-out-library")
    }

    // MARK: - Search and pages

    func testSearchAndPages() {
        let app = tour(["-collectionsDemo", "-browseOpen", "search:pino+daniele"])
        let row = element(app, "songRow")
        _ = row.waitForExistence(timeout: 30)
        settle(2)
        capture(app, "20-search-results")
        if row.exists {
            row.press(forDuration: 0.9)
            settle(2)
            capture(app, "21-song-menu")
            app.swipeUp()
            settle(1)
            capture(app, "22-song-menu-below")
            app.swipeDown(velocity: .fast)
            app.swipeDown(velocity: .fast)
            settle(1)
        }
        for (filter, name) in [("ALBUMS", "23-album"), ("ARTISTS", "25-artist")] {
            let pill = element(app, "search.filter.\(filter)")
            guard pill.waitForExistence(timeout: 5), pill.isHittable else { continue }
            pill.tap()
            let result = element(app, "browseRow")
            guard result.waitForExistence(timeout: 15) else { continue }
            result.tap()
            settle(7)
            capture(app, name)
            app.swipeUp()
            settle(1)
            capture(app, name + "-below")
            if name == "23-album" { captureSelection(app) }
            app.navigationBars.buttons.element(boundBy: 0).tap()
            settle(1)
        }
    }

    /// The page's menu, and two of its songs picked.
    private func captureSelection(_ app: XCUIApplication) {
        app.swipeDown(velocity: .fast)
        settle(1)
        let more = element(app, "detail.more")
        guard more.waitForExistence(timeout: 5), more.isHittable else { return }
        more.tap()
        settle(2)
        capture(app, "24-album-menu")
        let select = element(app, "browseActions.select")
        guard select.waitForExistence(timeout: 5) else { return }
        select.tap()
        settle(2)
        app.swipeUp()
        settle(1)
        let rows = app.descendants(matching: .any).matching(identifier: "songRow").allElementsBoundByIndex.filter(\.isHittable)
        rows.prefix(2).forEach { $0.tap() }
        settle(1)
        capture(app, "24-album-selection")
    }

    /// The history under its days and searched, and the recent searches cleared by one tap.
    func testHistoryAndUndo() {
        let app = tour(["-collectionsDemo"])
        settle(3)
        visit(app, "history", "26-history")
        let find = app.textFields["history.search"]
        if find.waitForExistence(timeout: 5) {
            find.tap()
            find.typeText("one more")
            settle(1)
            capture(app, "26-history-search")
        }
        let search = tab(app, 4)
        guard search.waitForExistence(timeout: 5), search.isHittable else { return }
        search.tap()
        let field = app.textFields["search.field"]
        guard field.waitForExistence(timeout: 10) else { return }
        field.tap()
        field.typeText("pino daniele\n")
        settle(5)
        field.tap()
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 14))
        let clear = element(app, "search.clearHistory")
        guard clear.waitForExistence(timeout: 5) else { return capture(app, "27-recent-searches") }
        clear.tap()
        settle(1)
        capture(app, "27-recent-searches-cleared")
    }

    // MARK: - Settings

    func testSettings() {
        let app = tour(["-accountDemo"])
        settle(3)
        visit(app, "settings", "30-settings-00")
        app.swipeUp()
        settle(1)
        capture(app, "30-settings-01")
        let pages = ["audioQuality", "playback", "downloads", "theme", "player", "coversAndLyrics", "content", "storage", "yourData", "advanced"]
        for (index, page) in pages.enumerated() {
            let name = String(format: "31-settings-%02d-%@", index, page)
            visit(app, "settings/\(page)", name)
            app.swipeUp()
            settle(1)
            capture(app, name + "-below")
        }
    }

    func testSettingsPages() {
        let app = tour(["-accountDemo"])
        settle(3)
        visit(app, "sources", "40-sources")
        app.swipeUp()
        settle(1)
        capture(app, "41-sources-below")
        visit(app, "equalizer", "42-equalizer")
        app.swipeUp()
        settle(1)
        capture(app, "43-equalizer-below")
        visit(app, "account", "44-account")
        app.swipeUp()
        settle(1)
        capture(app, "45-account-below")
    }

    // MARK: - Downloads, Replay, parties

    func testDownloads() {
        var app = tour(["-downloadsDemo"])
        settle(3)
        visit(app, "downloads", "50-downloads")
        app = tour(["-downloadsDemo", "-downloadsOpen", "manager"])
        settle(3)
        visit(app, "downloads", "51-download-manager")
        app = tour(["-downloadsDemo", "-downloadsOpen", "select"])
        settle(3)
        visit(app, "downloads", "52-downloads-select")
        app = tour(["-downloadsDemo", "-downloadsOpen", "albums"])
        settle(3)
        visit(app, "downloads", "53-downloads-albums")
    }

    func testReplay() {
        var app = tour(["-socialDemo", "replay"])
        settle(3)
        visit(app, "replay", "60-replay")
        app.swipeUp()
        settle(1)
        capture(app, "61-replay-below")
        app.swipeUp()
        settle(1)
        capture(app, "62-replay-end")
        app = tour(["-socialDemo", "replay", "-socialOpen", "story:1"])
        settle(3)
        visit(app, "replay", "63-replay-story")
    }

    func testParties() {
        var app = tour(["-socialDemo", "landing"])
        settle(3)
        visit(app, "listen-together", "70-party-landing")
        app = tour(["-socialDemo", "party"])
        settle(3)
        visit(app, "listen-together", "71-party-host")
        app.swipeUp()
        settle(1)
        capture(app, "72-party-host-below")
    }

    // MARK: - Player

    func testPlayer() {
        let app = tour(["-collectionsDemo", "-browseOpen", "search:pino+daniele+quando"])
        let row = element(app, "songRow")
        guard row.waitForExistence(timeout: 30) else { return capture(app, "80-no-results") }
        row.tap()
        let mini = element(app, "miniPlayer")
        guard mini.waitForExistence(timeout: 20) else { return capture(app, "80-no-mini-player") }
        settle(3)
        capture(app, "80-mini-player")
        mini.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.5)).tap()
        settle(6)
        capture(app, "81-player")
        for (id, name) in [("nowPlaying.lyrics", "82-player-lyrics"), ("nowPlaying.queue", "83-player-queue")] {
            let button = element(app, id)
            guard button.exists, button.isHittable else { continue }
            button.tap()
            settle(5)
            capture(app, name)
            if button.exists, button.isHittable { button.tap() }
            settle(1)
        }
        for (id, name) in [("nowPlaying.more", "84-player-menu"), ("nowPlaying.output", "85-player-output")] {
            let button = element(app, id)
            guard button.exists, button.isHittable else { continue }
            button.tap()
            settle(3)
            capture(app, name)
            app.swipeDown(velocity: .fast)
            settle(2)
        }
    }

    func testLandscapePlayer() {
        let app = tour(["-collectionsDemo", "-browseOpen", "search:pino+daniele+quando"])
        let row = element(app, "songRow")
        guard row.waitForExistence(timeout: 30) else { return }
        row.tap()
        let mini = element(app, "miniPlayer")
        guard mini.waitForExistence(timeout: 20) else { return }
        XCUIDevice.shared.orientation = .landscapeLeft
        settle(3)
        capture(app, "90-landscape-search")
        mini.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.5)).tap()
        settle(5)
        capture(app, "91-landscape-player")
        XCUIDevice.shared.orientation = .portrait
    }

    // MARK: - Helpers

    private func tour(_ arguments: [String]) -> XCUIApplication {
        launchForVerify(Self.italian + arguments)
    }

    /// A tab by its place. An iPad has them in a bar at the top, which is no tab bar to XCTest:
    /// there they are found by name.
    private func tab(_ app: XCUIApplication, _ index: Int) -> XCUIElement {
        if app.tabBars.firstMatch.exists { return app.tabBars.buttons.element(boundBy: index) }
        return app.buttons[["Home", "Esplora", "Radio", "Libreria", "Cerca"][index]].firstMatch
    }

    private func element(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    /// Opens `bitchord://<page>` in the running app and photographs it.
    private func visit(_ app: XCUIApplication, _ page: String, _ name: String) {
        guard let url = URL(string: "bitchord://\(page)") else { return }
        XCUIDevice.shared.system.open(url)
        settle(5)
        capture(app, name)
    }

    private func settle(_ seconds: TimeInterval) {
        Thread.sleep(forTimeInterval: seconds)
    }
}

import BitChordCore
import Sources
import XCTest
@testable import BitChord

/// The Settings search as an Italian listener uses it: everyday words, more than one of them.
final class SettingsSearchWordsTests: XCTestCase {
    private var savedOverride: String?

    override func setUp() {
        super.setUp()
        savedOverride = LanguageBundle.override
        LanguageBundle.override = "it"
    }

    override func tearDown() {
        LanguageBundle.override = savedOverride
        super.tearDown()
    }

    private func found(_ query: String) -> Set<SettingsRowID> {
        Set(SettingsCatalog.groups(visibility: .init(), search: SettingsSearch(query)).flatMap { $0.rows.map(\.id) })
    }

    func testEverydayItalianWordsFindTheirSetting() {
        let expected: [(String, SettingsRowID)] = [
            ("bassi", .equalizer), ("tema scuro", .theme), ("dati mobili", .onMobileData), ("dissolvenza", .crossfade),
            ("spegnimento", .sleepTimerFadeOut), ("spazio", .clearSongCache), ("statistiche", .replay), ("backup", .exportData),
            ("logo", .appIcon), ("inglese", .appLanguage), ("parole", .syncedLyrics), ("timer", .sleepTimerFadeOut),
        ]
        for (query, row) in expected { XCTAssertTrue(found(query).contains(row), query) }
    }

    /// The words may sit apart, in another order, with a preposition between them.
    func testEveryWordHasToMatchButNotSideBySide() {
        XCTAssertTrue(found("cache svuota").contains(.clearSongCache))
        XCTAssertTrue(found("qualità dei download").contains(.downloadQuality))
        XCTAssertTrue(found("svuota la cache").contains(.clearSongCache))
        XCTAssertTrue(found("cache zzqx").isEmpty, "one word that is nowhere leaves nothing")
    }

    func testAccentsAreOptional() {
        XCTAssertEqual(found("qualita"), found("qualità"))
        XCTAssertFalse(found("qualita").isEmpty)
    }

    func testSmallWordsAndApostrophesDoNotCount() {
        XCTAssertTrue(found("lingua dell'app").contains(.appLanguage))
        XCTAssertTrue(found("i testi").contains(.syncedLyrics))
        XCTAssertFalse(found("di").isEmpty, "on its own a small word is still looked for")
    }

    func testAShortQueryStillSearches() {
        XCTAssertTrue(found("eq").contains(.equalizer))
        XCTAssertTrue(found("3d").contains(.spatialAudio))
    }
}

/// Lines of the Settings pages that used to stay in English.
@MainActor
final class SettingsItalianLinesTests: XCTestCase {
    func testWhatASourceOffersIsSaidInItalian() {
        let saved = LanguageBundle.override
        defer { LanguageBundle.override = saved }
        LanguageBundle.override = "it"
        XCTAssertEqual(SourcesModel.statusLine(SourceConfig(kind: .youtube), health: nil), "Compresso · Catalogo completo · Radio")
    }

    /// "Configura Spotify Canvas" had its explanation written, and nowhere to read it.
    func testSpotifyCanvasHasItsExplanation() throws {
        let info = try XCTUnwrap(SettingsRowID.spotifyCanvas.info)
        XCTAssertNotNil(info.details)
        XCTAssertNotNil(info.tip)
    }
}

import AudioCache
import BitChordCore
import SwiftUI
import XCTest
@testable import BitChord

/// PORTING §2.11 "Settings screen with search": the rows, their order, and the filter.
@MainActor
final class SettingsSearchTests: XCTestCase {
    private func ids(_ groups: [SettingsGroupSpec]) -> [SettingsRowID] { groups.flatMap { $0.rows.map(\.id) } }

    /// The PORTING done criterion.
    func testSearchingCrossfadeFindsTheSetting() {
        let groups = SettingsCatalog.groups(visibility: SettingsVisibility(), search: SettingsSearch("crossfade"))
        XCTAssertTrue(ids(groups).contains(.crossfade))
        // Automix answers too: "crossfade" is one of its keywords.
        XCTAssertTrue(ids(groups).contains(.automix))
        XCTAssertEqual(groups.map(\.header), [L10n.playback])
    }

    func testSearchingForTheDirectSourceStreamFindsItByTitleOrByWhatItDoes() {
        for query in ["direct source", "lossless", "fallback"] {
            let groups = SettingsCatalog.groups(visibility: .init(), search: SettingsSearch(query))
            XCTAssertTrue(ids(groups).contains(.directSourceStream), query)
        }
    }

    func testAQueryIsTrimmedAndCaseInsensitive() {
        XCTAssertEqual(ids(SettingsCatalog.groups(visibility: .init(), search: SettingsSearch("  CROSSFADE "))),
                       ids(SettingsCatalog.groups(visibility: .init(), search: SettingsSearch("crossfade"))))
    }

    func testABlankQueryShowsEveryGroupInOrder() {
        let groups = SettingsCatalog.groups(visibility: .init(), search: SettingsSearch(""))
        XCTAssertEqual(groups.map(\.id), ["account", "audioQuality", "downloads", "playback", "queue", "theme", "player", "covers", "lyrics",
                                          "content", "storage", "yourData", "language", "advanced", "quiz"])
        func rows(_ id: String) -> [SettingsRowID] { groups.first { $0.id == id }?.rows.map(\.id) ?? [] }
        XCTAssertEqual(rows("account"), [.account, .listenTogether, .connectDevices])
        XCTAssertEqual(rows("audioQuality"), [.source, .onWifi, .onMobileData, .adaptiveQuality, .dolbyAtmos, .directSourceStream])
        XCTAssertEqual(rows("playback").last, .equalizer)
        XCTAssertEqual(rows("storage"), [.songCacheLimit, .clearSongCache, .clearImageCache])
        XCTAssertEqual(rows("yourData"), [.settingsSync, .replay, .workOutGenres, .exportData, .importData])
    }

    /// Every setting is on exactly one page or on the first screen, and every page is reached from there.
    func testTheFirstScreenLeadsToEverySetting() {
        let all = SettingsVisibility(automix: true, automixNewerPlanner: true, pureBlack: true, karaokeModel: true, profileSync: true, connectDevices: true,
                                     playlistSidebar: true)
        let groups = SettingsCatalog.allGroups(visibility: all)
        XCTAssertEqual(Set(ids(groups)).count, ids(groups).count, "a row listed twice")
        let entries = SettingsCatalog.rootSections.flatMap(\.entries)
        XCTAssertEqual(entries.count, Set(entries).count)
        for page in SettingsPage.allCases {
            XCTAssertTrue(entries.contains(.page(page)), page.rawValue)
            XCTAssertFalse(SettingsCatalog.groups(on: page, visibility: all).isEmpty, page.rawValue)
        }
        for group in groups where group.page == nil { XCTAssertTrue(entries.contains(.group(group.id)), group.id) }
    }

    /// The headings the rows had when Settings was one list, and the pages' own names, find them.
    func testTheOldHeadingsStillFindTheirRows() {
        func found(_ query: String) -> [SettingsRowID] { ids(SettingsCatalog.groups(visibility: .init(), search: SettingsSearch(query))) }
        for row in [SettingsRowID.theme, .playerTheme, .animatedCoverArt, .syncedLyrics] {
            XCTAssertTrue(found(L10n.appearance).contains(row), row.rawValue)
        }
        XCTAssertTrue(found(L10n.miscellaneous).contains(.playNextOnSwipe))
        XCTAssertTrue(found(L10n.settingsPageCoversLyrics).contains(.lyricsSources))
    }

    func testALinkOpensAPageOfSettings() throws {
        XCTAssertEqual(DeepLink.parse(try XCTUnwrap(URL(string: "bitchord://settings/storage"))), .route(.settingsPage(.storage)))
        XCTAssertEqual(DeepLink.parse(try XCTUnwrap(URL(string: "bitchord://settings"))), .route(.settings))
        XCTAssertEqual(DeepLink.parse(try XCTUnwrap(URL(string: "bitchord://settings/nowhere"))), .route(.settings))
    }

    func testEveryPageRenders() {
        let app = makeSettingsTestApp(settings: makeSettingsTestSettings())
        for page in SettingsPage.allCases {
            settingsHostAndLayOut(NavigationStack { SettingsScreen(page: page) }.settingsTestEnvironment(app))
        }
    }

    /// Searching a group's header turns up the group entire.
    func testAHeaderMatchesEveryRowUnderIt() {
        let groups = SettingsCatalog.groups(visibility: .init(), search: SettingsSearch(L10n.storage))
        XCTAssertEqual(groups.first { $0.id == "storage" }?.rows.count, 3)
    }

    func testCrossfadeGoesWhileAutomixIsOn() {
        let groups = SettingsCatalog.groups(visibility: SettingsVisibility(automix: true), search: SettingsSearch(""))
        XCTAssertFalse(ids(groups).contains(.crossfade))
        XCTAssertTrue(ids(groups).contains(.automix))
    }

    func testTheBlendLengthFollowsTheNewerAutomixAndBothHaveTheirExplanation() throws {
        XCTAssertFalse(makeSettingsTestSettings().automixNewerPlanner, "the mixes of today until the listener picks the others")
        func shown(_ visibility: SettingsVisibility) -> [SettingsRowID] {
            ids(SettingsCatalog.groups(visibility: visibility, search: SettingsSearch("")))
        }
        XCTAssertFalse(shown(.init(automixNewerPlanner: true)).contains(.automixNewerPlanner), "nothing to choose with Automix off")
        XCTAssertFalse(shown(.init(automix: true)).contains(.automixMixBars))
        let rows = shown(.init(automix: true, automixNewerPlanner: true))
        let at = try XCTUnwrap(rows.firstIndex(of: .automixMixBars))
        XCTAssertEqual(rows[at - 1], .automixNewerPlanner)
        for row in [SettingsRowID.automixNewerPlanner, .automixMixBars] {
            let info = try XCTUnwrap(row.info, row.rawValue)
            XCTAssertNotNil(info.details, row.rawValue)
            XCTAssertNotNil(info.tip, row.rawValue)
        }
    }

    /// With animated covers off the Spotify row is gone, but its keyword still finds the switch
    /// that brings it back.
    func testAHiddenRowsKeywordFindsTheSwitchThatShowsIt() throws {
        let hidden = SettingsCatalog.groups(visibility: SettingsVisibility(animatedCanvas: false), search: SettingsSearch("spotify"))
        XCTAssertTrue(ids(hidden).contains(.animatedCoverArt))
        XCTAssertFalse(ids(hidden).contains(.spotifyCanvas))
        let shown = SettingsCatalog.groups(visibility: SettingsVisibility(animatedCanvas: true), search: SettingsSearch("spotify"))
        let rows = shown.flatMap(\.rows)
        let at = try XCTUnwrap(rows.firstIndex { $0.id == .animatedCoverArt })
        XCTAssertEqual(rows.dropFirst(at + 1).prefix(2).map(\.id), [.spotifyCanvas, .disableSpotifyCanvas])
        XCTAssertTrue(rows[at + 1].isSubRow)
    }

    func testTheKaraokeModelsRowSitsUnderItsSwitchAndHasItsExplanation() throws {
        XCTAssertFalse(ids(SettingsCatalog.groups(visibility: .init(), search: SettingsSearch(""))).contains(.karaokeHighQuality))
        let shown = ids(SettingsCatalog.groups(visibility: SettingsVisibility(karaokeModel: true), search: SettingsSearch("")))
        let at = try XCTUnwrap(shown.firstIndex(of: .karaokeHighQuality))
        XCTAssertEqual(shown[at - 1], .karaokeSeparation)
        let info = try XCTUnwrap(SettingsRowID.karaokeHighQuality.info)
        XCTAssertNotNil(info.details)
        XCTAssertNotNil(info.tip)
    }

    func testTheProfileRowReplacesTheSettingsSyncOnceConnectedAndHasItsExplanation() throws {
        XCTAssertFalse(ids(SettingsCatalog.groups(visibility: .init(), search: SettingsSearch(""))).contains(.profileSync))
        let connected = ids(SettingsCatalog.groups(visibility: SettingsVisibility(profileSync: true, settingsSync: false), search: SettingsSearch("")))
        XCTAssertTrue(connected.contains(.profileSync))
        XCTAssertFalse(connected.contains(.settingsSync))
        let info = try XCTUnwrap(SettingsRowID.profileSync.info)
        XCTAssertNotNil(info.details)
        XCTAssertNotNil(info.tip)
    }

    func testTheListOfOtherDevicesFollowsItsSwitchAndBothHaveTheirExplanation() throws {
        XCTAssertFalse(makeSettingsTestSettings().connectDevices, "nothing looks at the network until it is asked to")
        XCTAssertFalse(ids(SettingsCatalog.groups(visibility: .init(), search: SettingsSearch(""))).contains(.connectDeviceList))
        let shown = ids(SettingsCatalog.groups(visibility: SettingsVisibility(connectDevices: true), search: SettingsSearch("")))
        let at = try XCTUnwrap(shown.firstIndex(of: .connectDeviceList))
        XCTAssertEqual(shown[at - 1], .connectDevices)
        for row in [SettingsRowID.connectDevices, .connectDeviceList] {
            let info = try XCTUnwrap(row.info, row.rawValue)
            XCTAssertNotNil(info.details, row.rawValue)
            XCTAssertNotNil(info.tip, row.rawValue)
        }
    }

    func testLyricsRowsFollowSyncedLyrics() {
        let off = ids(SettingsCatalog.groups(visibility: SettingsVisibility(syncedLyrics: false), search: SettingsSearch("")))
        XCTAssertFalse(off.contains(.lyricsSources))
        XCTAssertFalse(off.contains(.translationLanguage))
        let on = ids(SettingsCatalog.groups(visibility: SettingsVisibility(syncedLyrics: true), search: SettingsSearch("")))
        XCTAssertTrue(on.contains(.lyricsSources))
    }

    func testNothingMatchingLeavesNoGroups() {
        XCTAssertTrue(SettingsCatalog.groups(visibility: .init(), search: SettingsSearch("zzqx")).isEmpty)
    }

    /// Android-only rows (PORTING §3) are not offered on iOS.
    func testAndroidOnlyRowsAreNotListed() {
        for query in ["usb", "pcm", "refresh rate", "liquid glass", "music folder"] {
            XCTAssertTrue(SettingsCatalog.groups(visibility: .init(), search: SettingsSearch(query)).isEmpty, query)
        }
    }

    func testTheScreenRendersFilteredAndUnfiltered() {
        let settings = makeSettingsTestSettings()
        let app = makeSettingsTestApp(settings: settings)
        settingsHostAndLayOut(NavigationStack { SettingsScreen() }.settingsTestEnvironment(app))
        settings.smartFadeEnabled = true
        settings.themeMode = .light
        settingsHostAndLayOut(NavigationStack { SettingsScreen() }.settingsTestEnvironment(app), size: CGSize(width: 820, height: 1180))
    }
}

/// PORTING §2.11 "Theme": System / Light / Dark, reduce animation and blur, full-screen cover art.
@MainActor
final class SettingsThemeTests: XCTestCase {
    func testTheThemeRowOffersSystemLightAndDarkAndLightForcesLight() {
        XCTAssertEqual(ThemeMode.allCases.map(\.settingsLabel), [L10n.system, L10n.light, L10n.dark])
        let settings = makeSettingsTestSettings()
        settings.themeMode = .light
        XCTAssertEqual(settings.themeMode.colorScheme, .light)
        settings.themeMode = .system
        XCTAssertNil(settings.themeMode.colorScheme)
    }

    func testTheThemePageCarriesTheThemeSwitches() {
        let theme = SettingsCatalog.groups(on: .theme, visibility: .init()).flatMap(\.rows).map(\.id)
        XCTAssertEqual(theme, [.theme, .pureBlack, .tabLayout, .accentPalette, .reduceAnimation, .reduceDynamicBlur, .appIcon])
        XCTAssertTrue(SettingsCatalog.groups(on: .theme, visibility: .init(playlistSidebar: true)).flatMap(\.rows).map(\.id).contains(.playlistSidebar))
    }

    func testTheScreenRendersInDarkAndLight() {
        for mode in [ThemeMode.light, .dark] {
            let settings = makeSettingsTestSettings()
            settings.themeMode = mode
            let app = makeSettingsTestApp(settings: settings)
            settingsHostAndLayOut(NavigationStack { SettingsScreen() }
                .settingsTestEnvironment(app)
                .preferredColorScheme(mode.colorScheme))
        }
    }
}

/// PORTING §2.1 "Audio quality per network" (the settings side) and §2.6 "Download settings".
@MainActor
final class SettingsQualityTests: XCTestCase {
    func testTheCeilingInForceFollowsTheConnection() {
        let settings = makeSettingsTestSettings()
        settings.audioQualityWifi = .lossless
        settings.audioQualityCellular = .low
        XCTAssertEqual(SourcesModel.ceiling(settings: settings, metered: true), .low)
        XCTAssertEqual(SourcesModel.ceiling(settings: settings, metered: false), .lossless)
        // Offline reads as Wi-Fi, as Android's nullable metered flag did.
        XCTAssertEqual(SourcesModel.ceiling(settings: settings, metered: nil), .lossless)
        XCTAssertEqual(settings.effectiveAudioQuality(for: .cellular), .low)
        XCTAssertEqual(AudioQuality.low.maxKbps, 64)
    }

    func testTheQualitySheetsListBestFirstWithTheirCost() {
        XCTAssertEqual(AudioQuality.allCases.reversed().map(\.settingsLabel), [L10n.lossless, L10n.high, L10n.medium, L10n.low])
        XCTAssertEqual(DownloadQuality.allCases.reversed().map(\.settingsLabel), [L10n.lossless, L10n.high, L10n.standard])
        let details = AudioQuality.allCases.map(\.settingsDetail)
        XCTAssertEqual(Set(details).count, 4, "each rung says what sets it apart")
        XCTAssertTrue(details.allSatisfy { $0.contains("MB") && $0.contains("\n") })
    }

    func testWifiOnlyDownloadsWaitOnCellularAndSitsUnderDownloadQuality() {
        let settings = makeSettingsTestSettings()
        settings.wifiOnlyDownloads = true
        XCTAssertFalse(settings.downloadsAllowed(on: .cellular))
        XCTAssertTrue(settings.downloadsAllowed(on: .wifi))
        let downloads = SettingsCatalog.allGroups(visibility: .init()).first { $0.id == "downloads" }!
        XCTAssertEqual(downloads.rows.map(\.id), [.downloadQuality, .downloadWifiOnly, .downloadLikedSongs, .syncDownloadedPlaylists])
        XCTAssertTrue(downloads.rows[1].isSubRow)
    }

    func testThePickerSheetRenders() {
        settingsHostAndLayOut(SettingsChoiceSheet(
            symbol: "wifi", title: L10n.audioQuality, subtitle: L10n.audioQualityConnection(L10n.wifi),
            options: AudioQuality.allCases.map { SettingsChoice(value: $0, label: $0.settingsLabel, detail: $0.settingsDetail) },
            selected: .lossless, onSelect: { _ in }))
    }
}

/// PORTING §2.11 "Storage controls".
final class SongCacheLimitTests: XCTestCase {
    func testTheSliderRunsFrom512MBTo10GBIn512MBNotches() {
        XCTAssertEqual(SongCacheLimit.minMB, 512)
        XCTAssertEqual(SongCacheLimit.maxMB, 10_240)
        XCTAssertEqual(SongCacheLimit.stepMB, 512)
        XCTAssertEqual(SongCacheLimit.bytes(ofMegabytes: 20_000), AppSettings.maxAudioCacheLimitBytes)
        XCTAssertEqual(SongCacheLimit.bytes(ofMegabytes: 1), AppSettings.defaultAudioCacheLimitBytes)
    }

    func testSizesReadNaturally() {
        XCTAssertEqual(SongCacheLimit.format(megabytes: 512), "512 MB")
        XCTAssertEqual(SongCacheLimit.format(megabytes: 2_048), "2 GB")
        XCTAssertEqual(SongCacheLimit.format(megabytes: 2_560), "2.5 GB")
    }

    @MainActor
    func testALargeLimitWarns() {
        XCTAssertEqual(SongCacheLimit.subtitle(megabytes: 2_048), L10n.songCacheLimitSubtitle)
        XCTAssertEqual(SongCacheLimit.subtitle(megabytes: 4_096), L10n.songCacheLargeSubtitle("4 GB"))
    }

    /// What the slider writes is what the song cache then enforces.
    @MainActor
    func testTheLimitSettingIsWhatTheCacheFollows() async throws {
        let settings = makeSettingsTestSettings()
        let cache = try AudioStreamCache(configuration: .init(directory: makeTemporaryDirectory(self).appending(path: "cache"),
                                                              minimumFreeBytes: 0, availableCapacity: { _ in nil }))
        let follower = cache.followLimit(of: settings)
        defer { follower.cancel() }

        let wanted = SongCacheLimit.bytes(ofMegabytes: 3_072)
        XCTAssertNotEqual(wanted, AppSettings.defaultAudioCacheLimitBytes)
        settings.audioCacheLimitBytes = wanted
        var limit = await cache.usage().limitBytes
        for _ in 0..<100 where limit != wanted {
            try await Task.sleep(for: .milliseconds(50))
            limit = await cache.usage().limitBytes
        }
        XCTAssertEqual(limit, wanted)
    }
}

/// The search field's box went missing for seconds after coming back from Listen together; the page
/// now asks the bar for a layout pass once it has appeared.
@MainActor
final class SearchFieldRedrawTests: XCTestCase {
    private final class CountingSearchBar: UISearchBar {
        var layouts = 0
        override func setNeedsLayout() {
            layouts += 1
            super.setNeedsLayout()
        }
    }

    private final class CountingSearchController: UISearchController {
        let counting = CountingSearchBar()
        override var searchBar: UISearchBar { counting }
    }

    /// The page appearing is what triggers it, so drive the hook through a real appearance.
    func testAPageAppearingLaysTheSearchFieldOutAgain() {
        let page = UIViewController()
        let search = CountingSearchController(searchResultsController: nil)
        page.navigationItem.searchController = search
        let hook = SearchFieldRedraw.Controller()
        page.addChild(hook)
        page.view.addSubview(hook.view)
        hook.didMove(toParent: page)
        // On screen in a window, so the stack and the page are really showing when the hook appears.
        let navigation = UINavigationController(rootViewController: page)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = navigation
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        navigation.view.layoutIfNeeded()
        XCTAssertTrue(hook.navigationController === navigation, "the hook reaches the stack that holds the search field")
        let before = search.counting.layouts

        hook.beginAppearanceTransition(true, animated: false)
        hook.endAppearanceTransition()

        XCTAssertGreaterThan(search.counting.layouts, before)
    }

    /// The real page installs the hook: without `.background { SearchFieldRedraw() }` on Settings
    /// the appearance test above would still pass and the field would vanish again after a pop.
    func testTheSettingsPageInstallsTheSearchFieldRedraw() {
        let app = makeSettingsTestApp(settings: makeSettingsTestSettings())
        let host = settingsHostAndLayOut(NavigationStack { SettingsScreen() }.settingsTestEnvironment(app))
        func controllers(_ root: UIViewController) -> [UIViewController] {
            [root] + root.children.flatMap(controllers)
        }
        XCTAssertTrue(controllers(host).contains { $0 is SearchFieldRedraw.Controller },
                      "Settings no longer installs the search-field redraw")
    }

    func testRedrawingWithoutASearchFieldIsHarmless() {
        SearchFieldRedraw.redraw(in: UINavigationController(rootViewController: UIViewController()))
        SearchFieldRedraw.redraw(in: nil)
    }
}

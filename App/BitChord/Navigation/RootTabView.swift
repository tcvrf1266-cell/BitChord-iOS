import BitChordCore
import SwiftUI

// Ports the scaffold of MainActivity.kt: four tabs (FloatingBottomBar), each with its own page
// stack, the mini player riding above the tab bar, the queue-action toast, sheets over everything,
// and Now Playing rising from the mini player.

/// The app's tab shell.
struct RootTabView: View {
    @Environment(AppRouter.self) private var router
    @Environment(PlayerController.self) private var player
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(LikeState.self) private var likeState
    @Environment(SearchHistory.self) private var searchHistory
    @Environment(\.locale) private var locale
    @Environment(\.layoutDirection) private var layoutDirection
    @State private var downloadsReady = false
    /// Settings → Playlists beside the pages (iPad).
    @AppStorage(PlaylistSidebar.settingKey) private var sidebarWanted = true
    @State private var hasRoomForSidebar = false
    private var showsSidebar: Bool { sidebarWanted && hasRoomForSidebar }

    var body: some View {
        @Bindable var router = router
        // Settings → Tabs and sections: the listener's order, hidden tabs left off.
        let tabs = TabLayout.shared.visibleTabs
        shell(tabs)
        .onChange(of: tabs) { _, shown in
            // A tab put away while it was the one on screen hands over to the first one left.
            if !shown.contains(router.selectedTab), let first = shown.first { router.select(first) }
        }
        .onChange(of: router.selectedTab) { _, tab in
            // A deep link or shortcut to a hidden tab lands on the first shown one instead.
            if !tabs.contains(tab), let first = tabs.first { router.select(first) }
        }
        .sheet(item: router.nowPlaying.isPresented ? .constant(nil) : $router.sheet) { sheet in
            presented(SheetDestination(sheet: sheet))
        }
        .fullScreenCover(isPresented: router.nowPlaying.presentation) {
            // Not themed: the player is always dark, and a forced Light theme from here would
            // compete with its own `.preferredColorScheme(.dark)`.
            presented(NowPlayingScreen(), themed: false)
                // The tabs stay drawn under the player, so pulling it down shows them.
                .presentationBackground(.clear)
        }
        .onGeometryChange(for: CGFloat.self, of: { $0.size.height + $0.safeAreaInsets.top + $0.safeAreaInsets.bottom }) {
            router.nowPlaying.travel = $0
        }
        .onChange(of: player.currentSong == nil) { _, nothingLoaded in
            // The queue was cleared under an open player.
            if nothingLoaded { router.nowPlaying.close() }
        }
        .environment(\.downloadsReady, downloadsReady)
        // The account menu's answer for the identity requests act as (MainViewModel's
        // `loadAccount` after every identity change): the top bar's photo and the account card.
        .task(id: model.accounts.listenerKey) {
            guard model.accounts.isSignedIn, model.accounts.account == nil else { return }
            await model.accounts.refreshAccount()
        }
        .task {
            // AppModel opens the download manager a moment after launch, off the first frame; the
            // top bar's batch indicator reads it only after that.
            try? await Task.sleep(for: .seconds(2.5))
            downloadsReady = true
        }
        #if DEBUG
        .task { openAccountDebugTarget() }
        .dockProbe()
        #endif
    }

    @ViewBuilder
    private func shell(_ tabs: [AppTab]) -> some View {
        #if targetEnvironment(macCatalyst)
        MacTabs(tabs: tabs, selected: router.selectedTab) { tab in
            presented(TabStack(tab: tab).environment(\.downloadsReady, downloadsReady), themed: false)
        }
        .ignoresSafeArea()
        #else
        if UIDevice.current.userInterfaceIdiom == .pad {
            HStack(spacing: 0) {
                if showsSidebar { PlaylistSidebar() }
                tabView(tabs)
            }
            .onGeometryChange(for: Bool.self) { PlaylistSidebar.fits($0.size.width) } action: { hasRoomForSidebar = $0 }
            // The menu of shortcuts names the tabs, in the app's language.
            .onChange(of: tabs, initial: true) { UIMenuSystem.main.setNeedsRebuild() }
        } else {
            tabView(tabs)
        }
        #endif
    }

    #if !targetEnvironment(macCatalyst)
    private func tabView(_ tabs: [AppTab]) -> some View {
        TabView(selection: tabSelection) {
            ForEach(tabs) { tab in
                TabStack(tab: tab, isBesideSidebar: showsSidebar)
                    .tabItem { Label(tab.title, systemImage: tab.symbol) }
                    .tag(tab)
            }
        }
    }
    #endif

    /// A sheet or cover hung from the TabView, given the environment this view reads. On a Mac
    /// (Catalyst) such a presentation does not inherit it, and its first view reading `AppModel`
    /// stops the app. Passed on from what is here rather than rebuilt from `AppModel`, so a host
    /// that wires its own player or settings keeps them.
    private func presented<Content: View>(_ content: Content, themed: Bool = true) -> some View {
        content
            .environment(model)
            .environment(router)
            .environment(player)
            .environment(settings)
            .environment(likeState)
            .environment(searchHistory)
            .environment(\.locale, locale)
            .environment(\.layoutDirection, layoutDirection)
            // Light and Dark force the theme on presented screens too (Theme.kt).
            .preferredColorScheme(themed ? settings.themeMode.colorScheme : nil)
            .modifier(AccentPaletteTint(settings: settings))
            // Nero OLED: a themed sheet on black (an elevated sheet is otherwise dark grey). Not
            // the player, which keeps its clear cover so the tabs show as it is pulled down.
            .modifier(OLEDSheetBackground(enabled: themed))
    }

    #if DEBUG
    /// `-accountOpen …` (AccountDebugLaunch): the account pages open on the Home tab, stacked the
    /// way they are reached (Settings → Account & integrations → Discord).
    private func openAccountDebugTarget() {
        switch AccountDebugLaunch.target {
        case .account, .listenBrainzToken, .lastfmLogin:
            router.open(.settings)
            router.open(.account)
        case .discord, .discordToken, .discordStatus, .discordLogin:
            router.open(.settings)
            router.open(.account)
            router.open(.discord)
        case .profiles: router.present(.profileSwitcher)
        case .signIn: router.present(.googleSignIn)
        case .library: router.selectedTab = .library
        case nil: break
        }
    }
    #endif

    /// Goes through the router so re-selecting a tab pops it to its root and the Search tab
    /// focuses its field.
    private var tabSelection: Binding<AppTab> {
        Binding(
            get: { router.selectedTab },
            set: { tab in
                if tab != router.selectedTab { Haptics.shared.play(.select) }
                router.select(tab)
            }
        )
    }
}

/// One tab: its root screen in a NavigationStack over the router's path for it, with the mini
/// player and the queue notice inset above the tab bar so every page scrolls clear of them.
struct TabStack: View {
    let tab: AppTab
    /// The playlists are at its left (iPad).
    var isBesideSidebar = false
    @Environment(AppRouter.self) private var router
    /// Where the window ends and where the accessory starts, in global coordinates, so pages can
    /// end just above the mini player instead of guessing its height.
    @State private var windowBottom: CGFloat?
    @State private var accessoryTop: CGFloat?
    /// How tall the mini player stands above the tab bar (0 with nothing loaded).
    @State private var accessoryHeight: CGFloat = 0

    var body: some View {
        NavigationStack(path: pathBinding) {
            root
                .background { LargeTitleInset(inset: isBesideSidebar ? AppTheme.gutter : 0) }
                .appTopBar(TopBarPlacement(tab: tab, route: nil, path: router.path(for: tab)))
                .clearsBottomAccessory(accessoryHeight)
                .navigationDestination(for: AppRoute.self) { route in
                    RouteDestination(route: route)
                        .appTopBar(TopBarPlacement(tab: tab, route: route, path: router.path(for: tab)))
                        .clearsBottomAccessory(accessoryHeight)
                }
        }
        .environment(\.bottomAccessoryClearance, clearance)
        // Laid over the stack, with each page making room for it itself (clearsBottomAccessory): a
        // safe-area inset hung outside the NavigationStack reached SwiftUI's idea of a page's safe
        // area but not the scroll view UIKit draws inside each pushed page, so a list's last rows
        // ended behind the mini player (screenshots 2026-12-13).
        .overlay(alignment: .bottom) {
            BottomAccessory(tab: tab, top: $accessoryTop, height: $accessoryHeight)
        }
        .background {
            Color.clear
                .ignoresSafeArea()
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { windowBottom = $0 }
        }
    }

    private var clearance: CGFloat? {
        guard let windowBottom, let accessoryTop, windowBottom > accessoryTop else { return nil }
        return (windowBottom - accessoryTop).rounded()
    }

    private var pathBinding: Binding<[AppRoute]> {
        Binding(get: { router.path(for: tab) }, set: { router.setPath($0, for: tab) })
    }

    @ViewBuilder
    private var root: some View {
        switch tab {
        case .home: HomeScreen()
        case .explore: ExploreScreen()
        case .radio: RadioScreen()
        case .library: LibraryScreen()
        case .search: SearchScreen()
        }
    }
}

/// The queue notice and the mini player, stacked above the tab bar.
private struct BottomAccessory: View {
    let tab: AppTab
    /// The mini player's top edge, or the accessory's foot when nothing is loaded (global).
    @Binding var top: CGFloat?
    /// From the mini player's top edge to the accessory's foot: the room a page leaves for it.
    @Binding var height: CGFloat
    @Environment(PlayerController.self) private var player
    @State private var miniTop: CGFloat?
    @State private var base: CGFloat?

    /// The queue notice doesn't count: it comes and goes in seconds, and a page shouldn't jump
    /// for it.
    private var reportedTop: CGFloat? {
        player.currentSong != nil ? (miniTop ?? base) : base
    }

    var body: some View {
        VStack(spacing: 8) {
            if let notice = player.notice {
                QueueNoticeView(notice: notice)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .task(id: notice.id) {
                        do {
                            try await Task.sleep(for: .seconds(2.5))
                        } catch {
                            return
                        }
                        guard !Task.isCancelled, player.notice?.id == notice.id else { return }
                        withAnimation(.easeOut(duration: 0.25)) { player.notice = nil }
                    }
            }
            if player.currentSong != nil {
                MiniPlayer(tab: tab)
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { miniTop = $0 }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .padding(.bottom, player.currentSong == nil && player.notice == nil ? 0 : 8)
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { base = $0 }
        .onChange(of: reportedTop, initial: true) { _, value in
            if top != value { top = value }
            let room = max(0, ((base ?? 0) - (value ?? base ?? 0)).rounded())
            if height != room { height = room }
        }
        .onChange(of: base) { _, base in
            let room = max(0, ((base ?? 0) - (reportedTop ?? base ?? 0)).rounded())
            if height != room { height = room }
        }
        .animation(.spring(duration: 0.3), value: player.notice?.id)
        .animation(.spring(duration: 0.3), value: player.currentSong == nil)
    }
}

/// The screen for a pushed route.
struct RouteDestination: View {
    let route: AppRoute

    var body: some View {
        switch route {
        case .album(let browseId, let seed), .playlist(let browseId, let seed):
            AlbumPlaylistScreen(browseId: browseId, seed: seed)
                // One playlist can take another's place (AppRouter.showPlaylist): a new page then.
                .id(browseId)
        case .artist(let browseId, let seed):
            ArtistScreen(browseId: browseId, seed: seed)
        case .moodGenre(let moodGenre):
            MoodGenreScreen(moodGenre: moodGenre)
        case .history:
            HistoryScreen()
        case .offlineBackup:
            OfflineBackupScreen()
        case .folder(let folder):
            DownloadsScreen(folder: folder)
        case .networkLibrary(let kind):
            NetworkLibraryScreen(kind: kind)
        case .settings:
            SettingsScreen()
        case .settingsPage(let page):
            SettingsScreen(page: page)
        case .equalizer:
            EqualizerScreen()
        case .sources:
            SourcesScreen()
        case .account:
            AccountScreen()
        case .discord:
            DiscordScreen()
        case .listenTogether:
            ListenTogetherScreen()
        case .replay:
            ReplayScreen()
        case .libraryShowAll(let browseId, let title):
            LibraryShowAllScreen(browseId: browseId, title: title)
        case .spotifyLibrary:
            SpotifyLibraryScreen()
        case .spotifyPlaylist(let playlist):
            SpotifyPlaylistScreen(route: playlist)
        }
    }
}

/// The view for a sheet.
struct SheetDestination: View {
    let sheet: AppSheet

    var body: some View {
        switch sheet {
        case .songActions(let song):
            SongActionsSheet(song: song)
                .presentationDetents([.medium, .large])
        case .browseActions(let item):
            BrowseActionsSheet(item: item)
                .presentationDetents([.medium, .large])
        case .playlistPicker(let songs):
            PlaylistPickerSheet(songs: songs)
                .presentationDetents([.medium, .large])
        case .saveAsPlaylist(let songs):
            PlaylistPickerSheet(songs: songs, creating: true)
                .presentationDetents([.medium, .large])
        case .reorderPlaylist(let item):
            PlaylistReorderSheet(item: item)
        case .downloadManager:
            DownloadManagerSheet()
                .presentationDetents([.medium, .large])
        case .lyricsSources:
            LyricsSourcesSheet()
        case .lyricsProvider:
            LyricsProviderSheet()
                .presentationDetents([.medium, .large])
        case .lyricsOffset:
            LyricsOffsetSheet()
                .presentationDetents([.medium])
        case .translationLanguage:
            TranslationLanguageSheet()
        case .profileSwitcher:
            ProfileSwitcher()
                .presentationDetents([.medium, .large])
        case .googleSignIn:
            // Android covers the whole app; a full-height sheet is the iOS form of an in-app
            // sign-in page, and swiping it down is the back gesture that closed Android's.
            GoogleSignInScreen()
                .presentationDetents([.large])
        case .listeningQuiz:
            ListeningQuiz()
        case .profileSync:
            ProfileSyncSheet()
        case .connectDevices:
            ConnectDevicesSheet()
        case .partyInvite:
            NavigationStack { ListenTogetherScreen() }
        }
    }
}

extension View {
    /// Room at the foot of a tab's page for the mini player laid over it, as part of the page's own
    /// safe area: its lists and scroll views end above the mini player, and still scroll under it.
    func clearsBottomAccessory(_ height: CGFloat) -> some View {
        safeAreaInset(edge: .bottom, spacing: 0) {
            Color.clear
                .frame(height: height)
                .allowsHitTesting(false)
        }
    }
}

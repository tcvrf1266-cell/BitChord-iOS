import BitChordCore
import InnerTube
import PlaybackQueue
import SwiftUI

/// Home (ports ui/screens/HomeScreen.kt and how MainActivity.kt places it on the Home tab).
///
/// Top to bottom, as on Android: the page title ("Listen Now", here the navigation bar's large
/// title — the iOS form of a big in-list heading that hands over to the bar as it scrolls away),
/// the sign-in banner when signed out, then YouTube Music's shelves. "Recents" leads when signed
/// in, as a sideways row of four-track columns or big cards (toggled in its heading); otherwise the first
/// shelf is the big-card hero; every other shelf is a row of square cards. More shelves load as
/// the end nears, and pulling down refreshes in place.
///
/// Tapping a song card plays it as a one-off (MainActivity's `playRadio`: it plays, the listener's
/// queue follows, AutoPlay carries on); tapping any other card opens its page. Holding a card opens
/// the song or album/playlist menu (none for artists). There is no toolbar of its own: the shared
/// top bar is the only chrome.
struct HomeScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @State private var feed = HomeFeedModel()
    @State private var topPicks = TopPicksModel()
    /// The shelves on screen (by `feedKey`), so paging only runs while the tail is in view.
    @State private var onScreen: Set<String> = []
    @State private var contentWidth: CGFloat = UIScreen.main.bounds.width

    var body: some View {
        let state = feed.state
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if !model.accounts.isSignedIn {
                    SignInBanner { model.router.present(.googleSignIn) }
                        .padding(.bottom, 8)
                }
                // December's way into the year story (Android 1.10's Replay year button) is one of
                // the feed's blocks, placed by Settings → Tabs and sections; while the feed loads it
                // stays at the top where it always was.
                if state.value == nil, TabLayout.shared.homeBlocks(settings: settings).contains(.replay) {
                    ReplayYearHomeButton()
                }
                // Each state gets a container of its own. The shell's version switched states
                // inside one LazyVStack, skeletons as `ForEach(0..<4, id: \.self)` and shelves as
                // `ForEach(…, id: \.offset)`: the same ids, so the lazy stack kept the skeleton
                // rows it already had and Home stayed on its skeleton over a loaded feed.
                switch state {
                case .loading:
                    VStack(alignment: .leading, spacing: 0) {
                        if recentsLoading {
                            RecentsSkeleton(listLayout: settings.homeRecentsViewType == .list, width: contentWidth)
                            // Recents owns the leading layout while it loads, so the feed
                            // behind it starts with ordinary shelves rather than a hero.
                            FeedSkeleton(firstIsHero: false, width: contentWidth)
                        } else {
                            FeedSkeleton(width: contentWidth)
                        }
                    }
                    .transition(.opacity)
                case .error(let message):
                    BrowseMessage(message: message, actionTitle: L10n.retry) { reload() }
                    // The feed needs a connection; what's already on the device doesn't.
                    Button(DownloadsText.offlineBackup) { model.router.open(.offlineBackup) }
                        .buttonStyle(.borderedProminent)
                        .buttonBorderShape(.capsule)
                        .frame(maxWidth: .infinity)
                        .accessibilityIdentifier("home.offlineBackup")
                case .success(let shelves):
                    shelfList(visible(shelves), width: contentWidth)
                }
            }
            .padding(.bottom, 16)
        }
        .collectionsListBottomInset()
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            if width > 0 { contentWidth = width }
        }
        .boundedRefreshable {
            await feed.refresh(model.repository, listener: model.accounts.listenerKey, signedIn: model.accounts.isSignedIn)
        }
        .navigationTitle(L10n.listenNow)
        .navigationBarTitleDisplayMode(.large)
        .task {
            #if DEBUG
            if BrowseDebugLaunch.take("explore") != nil || BrowseDebugLaunch.target == "moodGenre" {
                model.router.select(.explore)
            } else if let query = BrowseDebugLaunch.take("search:") {
                model.router.select(.search)
                model.router.pendingSearch = AppRouter.PendingSearch(query: query, play: false)
            } else if BrowseDebugLaunch.target?.hasPrefix("typing:") == true {
                model.router.select(.search)
            } else if BrowseDebugLaunch.take("recents") != nil {
                for song in BrowseDebugLaunch.sampleRecents { model.searchHistory.record(SearchHistoryEntity(song: song)) }
                model.searchHistory.record(SearchHistoryEntity(item: BrowseItem(
                    browseId: "UC_kRDKYrUlrbtrSiyu5Tflg", title: "Daft Punk", subtitle: "", thumbnailUrl: nil, type: .artist)))
                model.router.select(.search)
            }
            #endif
        }
        .task(id: "\(model.accounts.listenerKey ?? "")|\(settings.hideTopPicks)") {
            // Top Picks keeps to its hour; built from the account's history, so signed in only.
            guard model.accounts.isSignedIn, !settings.hideTopPicks else { return }
            await topPicks.load(model.repository, listener: model.accounts.listenerKey)
        }
        .task(id: model.accounts.listenerKey) {
            // A different listener (sign-in, profile switch, sign-out) gets their own feed.
            guard !feed.isLoaded(for: model.accounts.listenerKey) else { return }
            reload()
        }
        // A container: without this the screen identifier lands on every child and hides theirs.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.home")
    }

    private func shelfList(_ shelves: [HomeShelf], width: CGFloat) -> some View {
        let recents = shelves.first(where: Self.isRecents)
        let rest = shelves.filter { !Self.isRecents($0) }
        // Settings → Tabs and sections: the blocks in the listener's order, hidden ones left out.
        let blocks = TabLayout.shared.homeBlocks(settings: settings)
        // The feed's lead shelf is the big hero unless Recents is drawn (or still on its way).
        let recentsDrawn = blocks.contains(.recents) && (recents != nil || recentsLoading)
        return LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(blocks) { block in
                switch block {
                case .replay:
                    ReplayYearHomeButton()
                case .pinned:
                    HomePinnedShelf()
                case .recents:
                    if let recents {
                        RecentShelf(shelf: recents, width: width,
                                    onOpen: { openItem($0, shelfTitle: recents.title) }, onMenu: openMenu)
                    } else if recentsLoading {
                        RecentsSkeleton(listLayout: settings.homeRecentsViewType == .list, width: width)
                    }
                case .topPicks:
                    topPicksRow
                case .moods:
                    FindYourMoodShelf { TopPicksPlayer.play($0, app: model) }
                case .feed:
                    feedShelves(rest, width: width, hero: !recentsDrawn)
                }
            }
            if feed.loadingMore {
                ShelfCardsSkeleton()
            }
        }
        .onChange(of: feed.loadingMore) { _, busy in
            // A page that settled with the tail still on screen asks for the next one straight
            // away (HomeScreen.kt restarts its check on `loadingMore`). Only with the tail in view:
            // asking whenever a page settled would walk the whole feed with the reader at the top.
            if !busy { loadMoreIfNearEnd() }
        }
        .onChange(of: feed.refreshing) { _, busy in
            if !busy { loadMoreIfNearEnd() }
        }
        .onChange(of: feed.continuation) { _, token in
            if token != nil { loadMoreIfNearEnd() }
        }
    }

    /// YouTube Music's shelves after Recents. Keyed by title, like HomeScreen.kt's
    /// `shelf.title + index`.
    private func feedShelves(_ shelves: [HomeShelf], width: CGFloat, hero: Bool) -> some View {
        ForEach(Array(shelves.enumerated()), id: \.element.feedKey) { index, shelf in
            shelfView(index: index, shelf: shelf, width: width, hero: hero)
                .onAppear {
                    onScreen.insert(shelf.feedKey)
                    // Re-checked for every shelf that comes into view rather than on the edge
                    // of "the tail is visible": a page that appends a shelf or two leaves the
                    // list still near its end, and must ask again (HomeScreen.kt).
                    loadMoreIfNearEnd()
                }
                .onDisappear { onScreen.remove(shelf.feedKey) }
                .prefetchingShelfCovers(after: index, in: shelves)
        }
    }

    @ViewBuilder
    private func shelfView(index: Int, shelf: HomeShelf, width: CGFloat, hero: Bool) -> some View {
        let open: (ShelfItem) -> Void = { item in openItem(item, shelfTitle: shelf.title) }
        if index == 0 && hero {
            HeroShelf(shelf: shelf, width: width, onOpen: open, onMenu: openMenu)
        } else {
            HomeShelfRow(shelf: shelf, onOpen: open, onMenu: openMenu)
        }
    }

    @ViewBuilder
    private var topPicksRow: some View {
        if !settings.hideTopPicks, let picks = topPicks.picks.map(recommendable), !picks.isEmpty {
            TopPicksShelf(picks: picks, listenerName: model.accounts.account?.name) { TopPicksPlayer.open($0, app: model) }
        } else if !settings.hideTopPicks && topPicks.loading {
            ShelfCardsSkeleton()
        }
    }

    private func recommendable(_ picks: [TopPick]) -> [TopPick] {
        let artists = MutedArtistsStore.shared.artists
        return artists.isEmpty ? picks : picks.filter {
            !artists.contains(name: $0.artistName, artistId: $0.artistBrowseId) && !($0.browseId != nil && artists.containsAny(of: $0.subtitle))
        }
    }

    private static func isRecents(_ shelf: HomeShelf) -> Bool {
        shelf.title.caseInsensitiveCompare(recentsTitle) == .orderedSame
    }

    /// Recents still on its way, unless the listener has hidden it.
    private var recentsLoading: Bool { feed.recentlyPlayedLoading && !settings.hideRecents }

    /// What Home draws of the feed, after Content Preferences.
    private func visible(_ shelves: [HomeShelf]) -> [HomeShelf] {
        var shelves = shelves
        if settings.hideRecents {
            shelves = shelves.filter { $0.title.caseInsensitiveCompare(Self.recentsTitle) != .orderedSame }
        }
        if settings.hideHomeVideos {
            // Videos out, and a shelf of nothing else with them (Android 1.10's `withoutVideos`).
            shelves = shelves.compactMap { shelf in
                var kept = shelf
                kept.items = shelf.items.filter { $0.isVideo != true }
                return kept.items.isEmpty ? nil : kept
            }
        }
        // What the listener hid from a long press (and a shelf left with nothing, with it).
        shelves = HiddenSongs.shared.visible(shelves)
        // And no suggestion of an artist they don't want; what they played themselves stays.
        let artists = MutedArtistsStore.shared.artists
        guard !artists.isEmpty else { return shelves }
        return shelves.flatMap { Self.isRecents($0) ? [$0] : artists.withoutMuted([$0]) }
    }

    /// The Recents shelf's title as the repository names it (HomeScreen.kt's `RECENTS_TITLE`).
    static let recentsTitle = "Recents"

    private func reload() {
        let catalog = model.repository
        let listener = model.accounts.listenerKey
        let signedIn = model.accounts.isSignedIn
        onScreen.removeAll()
        // Unstructured, like Android's viewModelScope: leaving the tab mid-load must not cancel
        // the requests and strand the page on its skeleton.
        Task { await feed.load(catalog, listener: listener, signedIn: signedIn) }
    }

    /// HomeScreen.kt's paging check: nothing in flight (a continuation page or a first-page
    /// request), a page left to ask for, and one of the last three shelves on screen.
    private func loadMoreIfNearEnd() {
        guard !feed.loadingMore, feed.continuation != nil, let shelves = feed.state.value else { return }
        guard shelves.suffix(3).contains(where: { onScreen.contains($0.feedKey) }) else { return }
        let catalog = model.repository
        Task { await feed.loadMore(catalog) }
    }

    /// MainActivity's Home `onItemClick`: a song card starts a one-off from itself; any other card
    /// opens its page.
    private func openItem(_ item: ShelfItem, shelfTitle: String) {
        BrowseNavigator(app: model).openCard(item, source: QueueSource(title: shelfTitle, type: .home))
    }

    /// MainActivity's `onShelfLongPress`.
    private func openMenu(_ item: ShelfItem) {
        BrowseNavigator(app: model).openCardMenu(item)
    }
}

extension HomeShelf {
    /// A shelf's identity in a feed: titles are unique there (the feed de-duplicates by title).
    var feedKey: String { title.lowercased() }
}

/// Common.kt's `SignInBanner`: a rounded panel inviting the guest to sign in.
struct SignInBanner: View {
    let onSignIn: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // Side by side as on Android; at the accessibility text sizes the button drops under the
        // text, or the pair runs off the screen's edge.
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            : AnyLayout(HStackLayout(spacing: 12))
        layout {
            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.signInYoutubeMusic)
                    .font(BrowseFont.title)
                    .foregroundStyle(.primary)
                Text(L10n.personalizedRecommendations)
                    .font(BrowseFont.body)
                    .foregroundStyle(.secondary)
                    .lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(L10n.signIn, action: onSignIn)
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .onTapGesture(perform: onSignIn)
        .padding(.horizontal, BrowseMetrics.gutter)
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { onSignIn() }
        .accessibilityIdentifier("home.signInBanner")
    }
}

/// Common.kt's `MessageState`: a centred line of text and, optionally, one action under it.
struct BrowseMessage: View {
    let message: String
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        VStack(spacing: 16) {
            Text(message)
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, BrowseMetrics.gutter + 12)
        .padding(.vertical, 48)
        .accessibilityIdentifier("browse.message")
    }
}

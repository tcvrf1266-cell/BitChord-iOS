import BitChordCore
import Downloads
import InnerTube
import Replay
import SwiftUI

/// The Library tab (ports ui/screens/LibraryScreen.kt, placed the way MainActivity.kt places it).
///
/// Top to bottom, as on Android: the page title; Replay — its headline cards once there is
/// listening to show, a single banner before that; the On device shelf (Downloads, Local music,
/// WebDAV, SMB, then every playlist downloaded whole); and then, signed out, the sign-in prompt —
/// or, signed in, the account's shelves: Playlists (always drawn, led by the New playlist tile,
/// pinned playlists first — Liked Music is one of its cards), Albums, Artists, Subscriptions… Each
/// row stops at five cards with "Show all" opening the rest as a grid. Holding a card opens its
/// menu; pull to refresh fetches the feed again. The History button, the download manager and the
/// account photo are the shared top bar's (Features/Account).
struct LibraryScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @State private var importingSpotify = false
    @State private var creatingWithAI = false
    /// A held Spotify card: no YouTube Music menu applies to it, so it gets its own (Pin to Home).
    @State private var heldSpotify: ShelfItem?

    private var store: CollectionsStore { CollectionsStore.shared(for: model) }

    var body: some View {
        let store = store
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                // Settings → Tabs and sections orders and hides these blocks.
                ForEach(TabLayout.shared.libraryBlocks) { block in
                    switch block {
                    case .replay:
                        ReplayEntry(cards: store.replayCards, holder: store.service.accountName,
                                    memberSince: store.replayMemberSince) { _ in
                            // Android opens Replay at the tapped card's chart (the banner: the intro). The
                            // shell's route carries no landing page yet — requested change in the
                            // Collections report: `.replay(landing: page)`.
                            model.router.open(.replay)
                        }
                    case .onDevice:
                        onDeviceShelf(store)
                    case .account:
                        accountBlock(store)
                    }
                }
            }
        }
        .collectionsListBottomInset()
        .navigationTitle(L10n.library)
        .navigationBarTitleDisplayMode(.large)
        .boundedRefreshable {
            async let replay: Void = store.loadReplay()
            if store.service.isSignedIn { await store.refreshLibrary() }
            await SpotifyPlaylistsFeed.shared.refreshIfNeeded(token: settings.spotifySpdcToken, library: model.spotifyLibrary, force: true)
            await replay
        }
        .task(id: store.service.listenerKey) {
            await store.loadLibraryIfNeeded()
            await store.libraryShown()
        }
        .task(id: settings.spotifySpdcToken) {
            await SpotifyPlaylistsFeed.shared.refreshIfNeeded(token: settings.spotifySpdcToken, library: model.spotifyLibrary)
        }
        .task { await store.loadReplay() }
        .spotifyPinDialog(held: $heldSpotify)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.library")
    }

    private func onDeviceShelf(_ store: CollectionsStore) -> some View {
        let onDevice = LibraryShelves.onDevice(settings: settings, downloadedPlaylists: store.service.downloadedPlaylists)
        return LibraryGridShelf(shelf: onDevice, onOpen: open, onLongPress: longPress) {
            showAll(onDevice)
        }
    }

    @ViewBuilder
    private func accountBlock(_ store: CollectionsStore) -> some View {
        if !store.service.isSignedIn {
            MessageState(message: L10n.librarySignInDescription, actionLabel: L10n.signIn) {
                model.router.present(.googleSignIn)
            }
        } else {
            switch store.library {
            case .loading:
                ForEach(0..<3, id: \.self) { _ in ShelfSkeleton().padding(.bottom, 26) }
            case .error(let message):
                MessageState(message: message, actionLabel: L10n.retry) {
                    Task { await store.loadLibrary() }
                }
            case .success(let page):
                accountShelves(page)
            }
        }
    }

    @ViewBuilder
    private func accountShelves(_ page: LibraryPage) -> some View {
        let pinned = settings.pinnedPlaylists
        let playlistsTitle = YTMusicRepository.playlistsShelfTitle
        // A fresh account has no Playlists shelf at all — and is the one most in need of the tile
        // that makes one, so the row is drawn either way.
        if !page.shelves.contains(where: { $0.title == playlistsTitle }) {
            playlistShelf(LibraryShelves.playlists(page, pinned: pinned), pinned: pinned)
        }
        ForEach(Array(page.shelves.enumerated()), id: \.element.title) { _, shelf in
            if shelf.title == playlistsTitle {
                playlistShelf(LibraryShelves.playlists(page, pinned: pinned), pinned: pinned)
            } else {
                // Albums and artists pinned in the Library lead their shelves, as playlists do.
                LibraryGridShelf(shelf: shelf.pinnedFirst(pinned), pinned: pinned, onOpen: open, onLongPress: longPress) { showAll(shelf) }
            }
        }
    }

    /// The one shelf that can be written to: it leads with the tile that creates a playlist.
    private func playlistShelf(_ shelf: HomeShelf, pinned: [String]) -> some View {
        LibraryGridShelf(shelf: shelf, pinned: pinned, onOpen: open, onLongPress: longPress, leading: {
            NewShelfCard(label: L10n.newPlaylist, subtitle: L10n.savedToYoutubeMusic) {
                model.router.present(.playlistPicker([]))
            }
            // A playlist described in words: the listener's own AI suggests it, YouTube Music plays it.
            NewShelfCard(label: L10n.aiPlaylistCard, subtitle: L10n.aiPlaylistCardSubtitle) {
                creatingWithAI = true
            }
            // Android 1.10: a Spotify playlist from its link, matched on YouTube Music. The signed-in
            // Spotify library's own playlists are cards of this shelf, not a folder of their own.
            NewShelfCard(label: L10n.importSpotify, subtitle: L10n.importSpotifySubtitle) {
                importingSpotify = true
            }
        }, onShowAll: { showAll(shelf) })
        .sheet(isPresented: $importingSpotify) { SpotifyImportSheet().oledSheetBackground() }
        .sheet(isPresented: $creatingWithAI) { AIPlaylistSheet().oledSheetBackground() }
    }

    private func open(_ item: ShelfItem) {
        if let route = LibraryShelves.route(for: item) { model.router.open(route) }
    }

    /// Holding a card (MainActivity's `onBrowseLongPress`): the album or playlist menu. A Spotify
    /// playlist, which no YouTube Music menu can act on, gets a menu of its own: pin to Home.
    private func longPress(_ item: ShelfItem) {
        if SpotifyPlaylistsFeed.isSpotify(item.browseId) {
            Haptics.shared.play(.tap)
            heldSpotify = item
            return
        }
        guard let browse = item.asBrowseItem(), browse.browseId != LocalBrowseID.offlineBackup else { return }
        Haptics.shared.play(.tap)
        model.router.present(.browseActions(browse))
    }

    private func showAll(_ shelf: HomeShelf) {
        model.router.open(.libraryShowAll(browseId: LibraryShelves.key(for: shelf), title: localizedLibraryShelfTitle(shelf.title)))
    }
}

/// Where the Library's shelves come from, shared with the "Show all" page.
enum LibraryShelves {
    /// "Show all" keys for the Library's own shelves; anything else a Show all page is handed is a
    /// real browse id (a Home shelf's "more").
    static let keyPrefix = "library:shelf:"

    static func key(for shelf: HomeShelf) -> String { keyPrefix + shelf.title }

    /// The Playlists shelf with the signed-in Spotify library's playlists after the account's own.
    @MainActor
    static func withSpotify(_ shelf: HomeShelf) -> HomeShelf {
        let spotify = SpotifyPlaylistsFeed.shared.shelfItems
        guard !spotify.isEmpty else { return shelf }
        var merged = shelf
        merged.items += spotify
        return merged
    }

    /// The Playlists shelf as it is shown: pinned ones first, then the signed-in Spotify library's.
    /// Empty for a fresh account, which has none.
    @MainActor
    static func playlists(_ page: LibraryPage, pinned: [String]) -> HomeShelf {
        let title = YTMusicRepository.playlistsShelfTitle
        let shelf = page.shelves.first { $0.title == title } ?? HomeShelf(title: title, items: [])
        return withSpotify(shelf.pinnedFirst(pinned))
    }

    /// The page a card opens; nil for one that opens none.
    @MainActor
    static func route(for item: ShelfItem) -> AppRoute? {
        if let id = item.browseId, let spotify = SpotifyPlaylistsFeed.shared.route(for: id) { return .spotifyPlaylist(spotify) }
        return item.asBrowseItem().map { AppRoute.browse($0.browseId, seed: $0) }
    }

    /// Each playlist downloaded whole.
    static func downloadedPlaylists(_ playlists: [SavedCollection]) -> [ShelfItem] {
        playlists.map { playlist in
            ShelfItem(title: playlist.title, subtitle: playlist.subtitle.isEmpty ? L10n.downloadedPlaylist : playlist.subtitle,
                      thumbnailUrl: playlist.thumbnailUrl, videoId: nil, browseId: LocalBrowseID.playlistPrefix + playlist.id)
        }
    }

    /// The On device shelf (LibraryScreen.kt): the two device folders, the two network shares
    /// (saying whether they are set up), then each playlist downloaded whole — billed with the
    /// credit it was downloaded with, which is also what its page reads its header from.
    @MainActor
    static func onDevice(settings: AppSettings, downloadedPlaylists: [SavedCollection]) -> HomeShelf {
        let remotes: [ShelfItem] = [
            ShelfItem(title: L10n.webdav, subtitle: settings.webdavUrl.isEmpty ? L10n.webdavNotConfigured : L10n.webdavSubtitle,
                      thumbnailUrl: nil, videoId: nil, browseId: LocalBrowseID.webDAV),
            ShelfItem(title: L10n.smb, subtitle: settings.smbHost.isEmpty || settings.smbShare.isEmpty ? L10n.smbNotConfigured : L10n.smbSubtitle,
                      thumbnailUrl: nil, videoId: nil, browseId: LocalBrowseID.smb),
        ]
        return HomeShelf(title: L10n.onDevice, items: [
            ShelfItem(title: L10n.downloads, subtitle: L10n.downloadedSongs, thumbnailUrl: nil, videoId: nil, browseId: LocalBrowseID.downloads),
            ShelfItem(title: L10n.localMusic, subtitle: L10n.audioFilesOnDevice, thumbnailUrl: nil, videoId: nil, browseId: LocalBrowseID.all),
            ShelfItem(title: DownloadsText.offlineBackup, subtitle: DownloadsText.offlineBackupSubtitle, thumbnailUrl: nil, videoId: nil,
                      browseId: LocalBrowseID.offlineBackup),
        ] + remotes + Self.downloadedPlaylists(downloadedPlaylists))
    }
}

/// A Library shelf (LibraryScreen.kt's LibraryGridShelf): the heading with "Show all" when more
/// than five slots' worth is there, and a sideways row of at most five cards — a leading card
/// counting against the cap.
struct LibraryGridShelf<Leading: View>: View {
    let shelf: HomeShelf
    var pinned: [String] = []
    let onOpen: (ShelfItem) -> Void
    let onLongPress: (ShelfItem) -> Void
    let leading: Leading?
    let onShowAll: () -> Void

    init(shelf: HomeShelf, pinned: [String] = [], onOpen: @escaping (ShelfItem) -> Void, onLongPress: @escaping (ShelfItem) -> Void,
         @ViewBuilder leading: () -> Leading, onShowAll: @escaping () -> Void) {
        self.shelf = shelf
        self.pinned = pinned
        self.onOpen = onOpen
        self.onLongPress = onLongPress
        self.leading = leading()
        self.onShowAll = onShowAll
    }

    var body: some View {
        let row = shelf.libraryRow(hasLeadingCard: leading != nil)
        VStack(alignment: .leading, spacing: 0) {
            CollectionsSectionHeader(title: localizedLibraryShelfTitle(shelf.title), subtitle: shelf.subtitle,
                                     onShowAll: row.showsShowAll ? onShowAll : nil)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: CollectionsMetrics.gridSpacing) {
                    if let leading { leading }
                    ForEach(Array(row.items.enumerated()), id: \.offset) { _, item in
                        LibraryShelfCard(item: item, isPinned: item.browseId.map(pinned.contains) ?? false)
                            .onTapGesture { onOpen(item) }
                            .onLongPressGesture(minimumDuration: 0.4) { onLongPress(item) }
                            .accessibilityAddTraits(.isButton)
                            .accessibilityIdentifier("libraryCard")
                    }
                }
                .padding(.horizontal, CollectionsMetrics.gutter)
            }
            .scrollClipDisabled()
        }
        .padding(.bottom, 26)
        // A container, so the heading's Show all and the cards keep their own identifiers.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("libraryShelf")
    }
}

extension LibraryGridShelf where Leading == EmptyView {
    init(shelf: HomeShelf, pinned: [String] = [], onOpen: @escaping (ShelfItem) -> Void, onLongPress: @escaping (ShelfItem) -> Void,
         onShowAll: @escaping () -> Void) {
        self.shelf = shelf
        self.pinned = pinned
        self.onOpen = onOpen
        self.onLongPress = onLongPress
        self.leading = nil
        self.onShowAll = onShowAll
    }
}

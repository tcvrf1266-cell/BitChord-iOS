import BitChordCore
import InnerTube
import PlaybackQueue
import SwiftUI

/// A shelf's "Show all" (ports LibraryScreen.kt's LibraryGridPage, with the sort button
/// MainActivity.kt puts in the bar on this page).
///
/// The same cards, at the grid width (as many columns as fit, two to five), run down the screen.
/// Pins are re-read live, so a pin toggled from this page's own long-press menu moves the card at
/// once; an explicit sort outranks the pins and orders the whole grid. The Playlists shelf keeps its
/// New playlist tile at the head of the grid.
///
/// A Library shelf's page starts with a search field over what it holds and a switch between the
/// grid and rows (Android 1.12), drawn like the Downloads folder's.
///
/// `browseId` is a Library shelf's key (`LibraryShelves.key(for:)`), read live from the library;
/// any other id — a Home shelf's "more" — is fetched as a feed of cards.
struct LibraryShowAllScreen: View {
    let browseId: String
    let title: String

    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @State private var remote: LoadState<[ShelfItem]> = .loading
    @State private var heldSpotify: ShelfItem?
    @State private var query = ""

    private var store: CollectionsStore { CollectionsStore.shared(for: model) }

    private var isLibraryShelf: Bool { browseId.hasPrefix(LibraryShelves.keyPrefix) }
    private var shelfTitle: String { String(browseId.dropFirst(LibraryShelves.keyPrefix.count)) }
    private var isPlaylists: Bool { isLibraryShelf && shelfTitle == YTMusicRepository.playlistsShelfTitle }

    /// The shelf as it stands now: the library's (or the on-device one), not a snapshot.
    private var shelf: LoadState<HomeShelf> {
        guard isLibraryShelf else {
            return remote.map { HomeShelf(title: title, items: $0) }
        }
        if shelfTitle == L10n.onDevice {
            return .success(LibraryShelves.onDevice(settings: settings, downloadedPlaylists: store.service.downloadedPlaylists))
        }
        switch store.library {
        case .success(let page):
            let shelf = page.shelves.first { $0.title == shelfTitle } ?? HomeShelf(title: shelfTitle, items: [])
            return .success(isPlaylists ? LibraryShelves.withSpotify(shelf) : shelf)
        case .loading: return .loading
        case .error(let message): return .error(message)
        }
    }

    var body: some View {
        GeometryReader { proxy in
            let available = proxy.size.width - CollectionsMetrics.gutter * 2
            let count = CollectionsMetrics.gridColumns(available: available)
            let columns = Array(repeating: GridItem(.flexible(), spacing: CollectionsMetrics.gridSpacing, alignment: .top), count: count)
            ScrollView {
                switch shelf {
                case .loading:
                    ListSkeleton()
                case .error(let message):
                    MessageState(message: message, actionLabel: L10n.retry) { Task { await reload() } }
                case .success(let loaded):
                    let sorted = loaded.pinnedFirst(settings.pinnedPlaylists).sortedForLibrary(settings.librarySort).matching(query)
                    if isLibraryShelf {
                        searchBar
                            .padding(.horizontal, CollectionsMetrics.gutter)
                            .padding(.top, 6)
                    }
                    if sorted.items.isEmpty, isSearching {
                        MessageState(message: L10n.noResults)
                    } else if isLibraryShelf, settings.libraryViewType == .list {
                        list(sorted.items)
                    } else {
                        grid(sorted.items, columns: columns)
                    }
                }
            }
            .scrollDismissesKeyboard(.immediately)
            .collectionsListBottomInset()
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .task { if !isLibraryShelf, remote.isLoading { await reload() } }
        .spotifyPinDialog(held: $heldSpotify)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.libraryShowAll")
    }

    private func grid(_ items: [ShelfItem], columns: [GridItem]) -> some View {
        LazyVGrid(columns: columns, spacing: 20) {
            if isPlaylists, !isSearching {
                NewShelfCard(label: L10n.newPlaylist, subtitle: L10n.savedToYoutubeMusic, width: nil, action: newPlaylist)
            }
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                LibraryShelfCard(item: item, width: nil, isPinned: isPinned(item))
                    .onTapGesture { open(item) }
                    .onLongPressGesture(minimumDuration: 0.4) { longPress(item) }
                    .accessibilityAddTraits(.isButton)
                    .accessibilityIdentifier("libraryCard")
                    .prefetchingCovers(after: index, in: items, pixels: ArtworkSize.card) { [$0.thumbnailUrl] }
            }
        }
        .padding(.horizontal, CollectionsMetrics.gutter)
        .padding(.vertical, 12)
    }

    private func list(_ items: [ShelfItem]) -> some View {
        LazyVStack(spacing: 0) {
            if isPlaylists, !isSearching { newPlaylistRow }
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                LibraryShelfRow(item: item, isPinned: isPinned(item))
                    .onTapGesture { open(item) }
                    .onLongPressGesture(minimumDuration: 0.4) { longPress(item) }
                    .accessibilityAddTraits(.isButton)
                    .accessibilityIdentifier("libraryRow")
                    .prefetchingCovers(after: index, in: items, pixels: ArtworkSize.card) { [$0.thumbnailUrl] }
            }
        }
        .padding(.horizontal, CollectionsMetrics.gutter)
        .padding(.vertical, 8)
    }

    private var isSearching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    private func isPinned(_ item: ShelfItem) -> Bool {
        item.browseId.map(settings.pinnedPlaylists.contains) ?? false
    }

    private func newPlaylist() {
        model.router.present(.playlistPicker([]))
    }

    /// Search and the grid/rows switch in one pill, as the Downloads folder has them; the sort
    /// button stays in the navigation bar.
    private var searchBar: some View {
        let isList = settings.libraryViewType == .list
        return HStack(spacing: 8) {
            Image(systemName: AppSymbol.search)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField(L10n.searchThisList, text: $query)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .accessibilityIdentifier("library.search")
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.clearSearch)
            }
            Button {
                Haptics.shared.play(.select)
                settings.libraryViewType = isList ? .grid : .list
            } label: {
                Image(systemName: isList ? AppSymbol.gridView : AppSymbol.listView)
                    .foregroundStyle(.secondary)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isList ? L10n.switchToGridView : L10n.switchToListView)
            .accessibilityIdentifier("library.viewType")
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .frame(minHeight: 44)
        .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
    }

    /// The New playlist tile, as the first row of the list.
    private var newPlaylistRow: some View {
        Button {
            Haptics.shared.play(.tap)
            newPlaylist()
        } label: {
            HStack(spacing: 12) {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color(.secondarySystemFill))
                    .frame(width: 56, height: 56)
                    .overlay {
                        Image(systemName: AppSymbol.plus)
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                    }
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.newPlaylist)
                        .font(CollectionsType.title)
                        .foregroundStyle(.primary)
                    Text(L10n.savedToYoutubeMusic)
                        .font(CollectionsType.bodySmall)
                        .foregroundStyle(.secondary)
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("library.newPlaylist")
    }

    private func reload() async {
        guard !isLibraryShelf else {
            await store.loadLibrary()
            return
        }
        remote = .loading
        do {
            let items = try await store.service.shelfItems(browseId)
            remote = items.isEmpty ? .error(L10n.noTracksHere) : .success(items)
        } catch {
            remote = .error(error.localizedDescription)
        }
    }

    private func open(_ item: ShelfItem) {
        if let videoId = item.videoId, !videoId.isEmpty {
            // A song card on a Home shelf's page starts a station off itself, as on Home.
            let song = Song(videoId: videoId, title: item.title, artist: InnerTubeParser.artistFromSubtitle(item.subtitle),
                            thumbnailUrl: item.thumbnailUrl)
            model.player.playSong(song, source: QueueSource(title: title, type: .home))
            return
        }
        if let id = item.browseId, let route = SpotifyPlaylistsFeed.shared.route(for: id) {
            model.router.open(.spotifyPlaylist(route))
            return
        }
        guard let browse = item.asBrowseItem() else { return }
        model.router.open(AppRoute.browse(browse.browseId, seed: browse))
    }

    private func longPress(_ item: ShelfItem) {
        if SpotifyPlaylistsFeed.isSpotify(item.browseId) {
            Haptics.shared.play(.tap)
            heldSpotify = item
            return
        }
        if let videoId = item.videoId, !videoId.isEmpty {
            model.router.present(.songActions(Song(videoId: videoId, title: item.title,
                                                   artist: InnerTubeParser.artistFromSubtitle(item.subtitle), thumbnailUrl: item.thumbnailUrl)))
            return
        }
        guard let browse = item.asBrowseItem() else { return }
        Haptics.shared.play(.tap)
        model.router.present(.browseActions(browse))
    }
}

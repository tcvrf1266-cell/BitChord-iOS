import BitChordCore
import PlaybackQueue
import SwiftUI

/// A Spotify playlist's menu: the same sheet, header and rows as every other playlist's
/// (BrowseActionsSheet). From a held card it offers what an in-app playlist's card does (Play,
/// Shuffle, Play next, Add to queue, Add to playlist, Download all, Open, Share, Pin, Pin to Home);
/// from the playlist's own page Play, Shuffle and Open are the buttons beside the one that opened it.
///
/// Rename, Reorder and Delete are not offered: the playlist lives on Spotify, which BitChord only
/// reads. "Save as playlist" makes the listener's own copy, which has all three; the sheet says so.
/// Every row closes the menu first: a card's songs may still have to be fetched and matched.
struct SpotifyActionsSheet: View {
    let route: SpotifyPlaylistRoute
    /// The page's matched songs when its More circle opened this; nil when a card was held.
    var songs: [Song]?

    @Environment(AppModel.self) private var model
    @Environment(PlayerController.self) private var player
    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss

    private var browseId: String { SpotifyPlaylistsFeed.browsePrefix + route.id }
    private var fromCard: Bool { songs == nil }
    private var item: BrowseItem {
        BrowseItem(browseId: browseId, title: route.name,
                   subtitle: route.owner.flatMap { $0.isEmpty ? nil : "Spotify · \($0)" } ?? "Spotify",
                   thumbnailUrl: route.imageUrl, type: .playlist)
    }
    private var source: QueueSource {
        QueueSource(title: route.name, type: .browse, id: "spotify:playlist:" + route.id)
    }
    private var store: CollectionsStore { CollectionsStore.shared(for: model) }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                BrowseSheetHeader(item: item, songCount: songs?.count ?? SpotifyPlaylistSongs.cached(route.id)?.count ?? 0)
                SheetDivider()
                rows
                Text(L10n.spotifyMenuReadOnlyNote)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20)
                    .padding(.top, 14)
            }
            .padding(.top, 12)
            .padding(.bottom, 24)
        }
        .scrollBounceBehavior(.basedOnSize)
        .presentationDragIndicator(.visible)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sheet.spotifyActions")
        .inAppLayoutDirection()
    }

    @ViewBuilder
    private var rows: some View {
        if fromCard {
            SheetActionRow(symbol: AppSymbol.play, label: L10n.play, identifier: "spotifyActions.play") {
                act { _ = player.play($0, startAt: 0, source: source) }
            }
            SheetActionRow(symbol: AppSymbol.shuffle, label: L10n.shuffle, identifier: "spotifyActions.shuffle") {
                act { _ = player.shufflePlay($0, source: source) }
            }
        }
        SheetActionRow(symbol: AppSymbol.playNext, label: L10n.playNext, identifier: "spotifyActions.playNext") {
            act { _ = player.playNext($0) }
        }
        SheetActionRow(symbol: AppSymbol.addToQueue, label: L10n.addToQueue, identifier: "spotifyActions.addToQueue") {
            act { _ = player.addToQueue($0) }
        }
        SheetActionRow(symbol: AppSymbol.playlistAdd, label: L10n.addToPlaylist, identifier: "spotifyActions.addToPlaylist") {
            act { tracks in model.router.presentAfterTransition(.playlistPicker(tracks)) }
        }
        SheetActionRow(symbol: AppSymbol.download, label: L10n.downloadAll, identifier: "spotifyActions.downloadAll") {
            act { store.downloadAll($0, item: item) }
        }
        if store.service.isSignedIn {
            SheetActionRow(symbol: "square.and.arrow.down.on.square", label: L10n.spotifySaveAsPlaylist, identifier: "spotifyActions.saveCopy") {
                let name = route.name
                act { tracks in
                    Task {
                        let saved = await store.createPlaylist(title: name, privacy: .private, songs: tracks)
                        player.notice = QueueNotice(message: saved == nil ? L10n.spotifySaveAsPlaylistFailed : L10n.spotifySavedAsPlaylist(name),
                                                    symbol: saved == nil ? AppSymbol.error : AppSymbol.check)
                    }
                }
            }
        }
        if fromCard {
            SheetActionRow(symbol: AppSymbol.chevronRight, label: DetailText.openLabel(of: .playlist), identifier: "spotifyActions.open") {
                close()
                model.router.open(.spotifyPlaylist(route))
            }
        }
        if let url = URL(string: "https://open.spotify.com/playlist/\(route.id)") {
            ShareLink(item: url, subject: Text(route.name)) {
                SheetActionRowLabel(symbol: AppSymbol.share, label: L10n.share)
            }
            .buttonStyle(SheetRowButtonStyle())
            .accessibilityIdentifier("spotifyActions.share")
        }
        let pinned = settings.pinnedPlaylists.contains(browseId)
        SheetActionRow(symbol: pinned ? "pin.slash" : AppSymbol.pin, label: pinned ? L10n.unpin : L10n.pin, identifier: "spotifyActions.pin") {
            let nowPinned = settings.togglePinnedPlaylist(browseId)
            if !nowPinned && !pinned {
                player.notice = QueueNotice(message: L10n.pinnedLibraryLimit(AppSettings.maxPinnedPlaylists), symbol: AppSymbol.pin)
            }
            close()
        }
        let onHome = HomePins.shared.contains(browseId)
        SheetActionRow(symbol: onHome ? "house.slash" : "house", label: onHome ? L10n.unpinFromHome : L10n.pinToHome,
                       identifier: "spotifyActions.pinHome") {
            if HomePins.shared.toggle(item) {
                player.notice = QueueNotice(message: onHome ? L10n.removedFromHome : L10n.pinnedToHome, symbol: "house")
            } else {
                player.notice = QueueNotice(message: L10n.homePinLimit(HomePins.limit), symbol: "house")
            }
            close()
        }
    }

    /// Closes the menu, then hands `action` the playlist's songs: the page's own when it opened
    /// this, otherwise fetched from Spotify and matched (said on the queue notice while it runs).
    private func act(_ action: @escaping @MainActor ([Song]) -> Void) {
        let known = songs
        let route = route
        let app = model
        let player = player
        close()
        Task { @MainActor in
            if let known, !known.isEmpty {
                action(known)
                return
            }
            if SpotifyPlaylistSongs.cached(route.id) == nil {
                player.notice = QueueNotice(message: L10n.spotifyPreparingSongs, symbol: "music.note.list")
            }
            do {
                let tracks = try await SpotifyPlaylistSongs.songs(for: route, app: app)
                guard !tracks.isEmpty else {
                    player.notice = QueueNotice(message: L10n.spotifyEmptyTracks, symbol: AppSymbol.error)
                    return
                }
                action(tracks)
            } catch is CancellationError {
                return
            } catch {
                player.notice = QueueNotice(message: error.localizedDescription, symbol: AppSymbol.error)
            }
        }
    }

    private func close() {
        dismiss()
    }

    /// The page a held card stands for, from what the Spotify library read this launch or, before
    /// that, from the card itself.
    static func route(for card: ShelfItem) -> SpotifyPlaylistRoute? {
        guard let browseId = card.browseId, SpotifyPlaylistsFeed.isSpotify(browseId) else { return nil }
        return SpotifyPlaylistsFeed.shared.route(for: browseId)
            ?? SpotifyPlaylistRoute(id: String(browseId.dropFirst(SpotifyPlaylistsFeed.browsePrefix.count)),
                                    name: card.title, owner: nil, imageUrl: card.thumbnailUrl)
    }
}

/// A Spotify playlist's songs matched on YouTube Music, kept for this launch so a second action on
/// the same playlist (or opening it after acting on its card) doesn't match everything again.
@MainActor
enum SpotifyPlaylistSongs {
    private static var matched: [String: [Song]] = [:]
    private static let parallelism = 6

    static func cached(_ playlistId: String) -> [Song]? { matched[playlistId] }

    /// What a fully matched playlist page found, kept for the menu.
    static func remember(_ songs: [Song], for playlistId: String) {
        guard !songs.isEmpty else { return }
        matched[playlistId] = songs
    }

    /// The playlist's songs in order, those that have no match left out.
    static func songs(for route: SpotifyPlaylistRoute, app: AppModel) async throws -> [Song] {
        if let known = matched[route.id] { return known }
        let tracks = try await app.spotifyLibrary.tracks(route.id)
        let repository = app.repository
        var found = [Song?](repeating: nil, count: tracks.count)
        await withTaskGroup(of: (Int, Song?).self) { group in
            var next = 0
            func enqueue() {
                guard next < tracks.count, !Task.isCancelled else { return }
                let index = next
                let track = tracks[index]
                next += 1
                group.addTask { (index, await SpotifyImporter.match(track, repository: repository)) }
            }
            for _ in 0..<parallelism { enqueue() }
            for await (index, song) in group {
                found[index] = song
                enqueue()
            }
        }
        try Task.checkCancellation()
        let songs = found.compactMap { $0 }
        remember(songs, for: route.id)
        return songs
    }
}

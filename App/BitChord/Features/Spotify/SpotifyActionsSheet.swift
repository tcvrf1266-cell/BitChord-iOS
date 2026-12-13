import BitChordCore
import PlaybackQueue
import SwiftUI

/// A Spotify playlist's menu: the same sheet, header and rows as every other playlist's
/// (BrowseActionsSheet), holding the rows that can act on a playlist BitChord only reads.
///
/// Held as a card (Library, its Show all, Home's pins) it offers Open, Share and Pin to Home; from
/// the playlist's own page, whose matched songs it is given, Play next and Add to queue too. The
/// account-only rows (Add to playlist, Download all, Rename, Delete) have nothing to act on here.
struct SpotifyActionsSheet: View {
    let route: SpotifyPlaylistRoute
    /// The page's matched songs when its More circle opened this; nil when a card was held.
    var songs: [Song]?

    @Environment(AppModel.self) private var model
    @Environment(PlayerController.self) private var player
    @Environment(\.dismiss) private var dismiss

    private var browseId: String { SpotifyPlaylistsFeed.browsePrefix + route.id }
    private var item: BrowseItem {
        BrowseItem(browseId: browseId, title: route.name,
                   subtitle: route.owner.flatMap { $0.isEmpty ? nil : "Spotify · \($0)" } ?? "Spotify",
                   thumbnailUrl: route.imageUrl, type: .playlist)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                BrowseSheetHeader(item: item, songCount: songs?.count ?? 0)
                SheetDivider()
                rows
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
        if let songs, !songs.isEmpty {
            SheetActionRow(symbol: AppSymbol.playNext, label: L10n.playNext, identifier: "spotifyActions.playNext") {
                dismiss()
                _ = player.playNext(songs)
            }
            SheetActionRow(symbol: AppSymbol.addToQueue, label: L10n.addToQueue, identifier: "spotifyActions.addToQueue") {
                dismiss()
                _ = player.addToQueue(songs)
            }
        }
        if songs == nil {
            SheetActionRow(symbol: AppSymbol.chevronRight, label: DetailText.openLabel(of: .playlist), identifier: "spotifyActions.open") {
                dismiss()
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
        let onHome = HomePins.shared.contains(browseId)
        SheetActionRow(symbol: onHome ? "house.slash" : "house", label: onHome ? L10n.unpinFromHome : L10n.pinToHome,
                       identifier: "spotifyActions.pinHome") {
            if HomePins.shared.toggle(item) {
                player.notice = QueueNotice(message: onHome ? L10n.removedFromHome : L10n.pinnedToHome, symbol: "house")
            } else {
                player.notice = QueueNotice(message: L10n.homePinLimit(HomePins.limit), symbol: "house")
            }
            dismiss()
        }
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

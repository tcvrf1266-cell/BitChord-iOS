import BitChordCore
import Observation
import PlaybackQueue
import SwiftUI

/// Something pinned to the top of Home from its long-press menu: a page to open (an album, a
/// playlist, an artist) or something to play (a song or a music video).
enum HomePin: Codable, Hashable, Sendable {
    case page(BrowseItem)
    case track(ShelfItem)

    /// What makes two pins the same pin.
    var key: String {
        switch self {
        case .page(let item): return item.browseId
        case .track(let card): return Self.trackKey(card.videoId ?? "")
        }
    }

    static func trackKey(_ videoId: String) -> String { "track:" + videoId }

    /// The pin as a card on the Pinned shelf.
    var card: ShelfItem {
        switch self {
        case .page(let item):
            return ShelfItem(title: item.title, subtitle: item.subtitle, thumbnailUrl: item.thumbnailUrl, videoId: nil, browseId: item.browseId)
        case .track(let card):
            return card
        }
    }
}

/// Albums, playlists, artists, songs and videos pinned to the top of Home from their long-press
/// menu, in pin order, on this device. Separate from the Library's pins, which order the Library
/// itself.
@MainActor @Observable
final class HomePins {
    static let shared = HomePins()
    /// A shelf's worth, with room for every kind.
    static let limit = 20
    private static let key = "home_pins_v2"
    /// Albums and playlists only, before songs, videos and artists could be pinned.
    private static let legacyKey = "home_pins_v1"

    private(set) var pins: [HomePin] = []
    @ObservationIgnored private let defaults: UserDefaults

    /// The pinned pages, for code that only deals in those.
    var items: [BrowseItem] {
        pins.compactMap { pin in
            if case .page(let item) = pin { return item }
            return nil
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        reload()
    }

    /// Reads the pins again, after the profile sync brought another device's.
    func reload() {
        if let data = defaults.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode([HomePin].self, from: data) {
            pins = saved
        } else if let data = defaults.data(forKey: Self.legacyKey),
                  let saved = try? JSONDecoder().decode([BrowseItem].self, from: data) {
            pins = saved.map(HomePin.page)
        } else {
            pins = []
        }
    }

    func contains(_ browseId: String) -> Bool {
        pins.contains { $0.key == browseId }
    }

    func containsTrack(_ videoId: String) -> Bool {
        pins.contains { $0.key == HomePin.trackKey(videoId) }
    }

    /// Pins the page, or unpins it when it is pinned already. False when a pin was refused at the
    /// limit: a pin made on purpose is never pushed out by a newer one.
    @discardableResult
    func toggle(_ item: BrowseItem) -> Bool {
        toggle(.page(item))
    }

    /// Pins a song or video (to play from Home), or unpins it.
    @discardableResult
    func toggle(track song: Song) -> Bool {
        toggle(.track(ShelfItem(title: song.title, subtitle: song.artist, thumbnailUrl: song.thumbnailUrl,
                                videoId: song.videoId, browseId: nil, isVideo: song.isVideo ? true : nil)))
    }

    @discardableResult
    func toggle(_ pin: HomePin) -> Bool {
        if let index = pins.firstIndex(where: { $0.key == pin.key }) {
            pins.remove(at: index)
            save()
            return true
        }
        guard pins.count < Self.limit else { return false }
        pins.append(pin)
        save()
        TrackLog.i("HomePins", "pinned \(pin.key) (\(pins.count) on Home)", about: nil)
        return true
    }

    private func save() {
        if let data = try? JSONEncoder().encode(pins) { defaults.set(data, forKey: Self.key) }
    }
}

/// The "Pinned" shelf at the top of Home: what was pinned there, opened (or played) with a tap and
/// given its own menu (Unpin among it) with a hold.
struct HomePinnedShelf: View {
    @Environment(AppModel.self) private var model
    @State private var heldSpotify: ShelfItem?
    private var pins: HomePins { .shared }

    var body: some View {
        if !pins.pins.isEmpty {
            HomeShelfRow(
                shelf: HomeShelf(title: L10n.pinnedOnHome, items: pins.pins.map(\.card)),
                onOpen: { open($0) },
                onMenu: { menu($0) }
            )
            .spotifyPinDialog(held: $heldSpotify)
        }
    }

    static func card(_ item: BrowseItem) -> ShelfItem {
        HomePin.page(item).card
    }

    /// The pinned page behind a card, with the type it was pinned as.
    private func page(for card: ShelfItem) -> BrowseItem? {
        guard card.videoId == nil, let browseId = card.browseId else { return nil }
        return pins.items.first { $0.browseId == browseId }
    }

    private func open(_ card: ShelfItem) {
        // A Spotify playlist opens its own page, from what was pinned if the Spotify library
        // hasn't been read yet this launch.
        if let browseId = card.browseId, SpotifyPlaylistsFeed.isSpotify(browseId) {
            let route = SpotifyPlaylistsFeed.shared.route(for: browseId)
                ?? SpotifyPlaylistRoute(id: String(browseId.dropFirst(SpotifyPlaylistsFeed.browsePrefix.count)),
                                        name: card.title, owner: nil, imageUrl: card.thumbnailUrl)
            model.router.open(.spotifyPlaylist(route))
            return
        }
        if let item = page(for: card) {
            model.router.open(AppRoute.item(item))
        } else {
            BrowseNavigator(app: model).openCard(card, source: QueueSource(title: L10n.pinnedOnHome, type: .home))
        }
    }

    private func menu(_ card: ShelfItem) {
        // A Spotify playlist gets its own menu, the same sheet with the rows that can act on it.
        if let item = page(for: card), SpotifyPlaylistsFeed.isSpotify(item.browseId) {
            Haptics.shared.play(.tap)
            heldSpotify = card
            return
        }
        if let item = page(for: card) {
            Haptics.shared.play(.tap)
            model.router.present(.browseActions(item))
        } else {
            BrowseNavigator(app: model).openCardMenu(card)
        }
    }
}


/// The menu a held Spotify playlist card opens (Library, its Show all, Home's pins): the same
/// sheet as every other playlist's, with the rows that can act on a Spotify playlist.
struct SpotifyPinDialog: ViewModifier {
    @Binding var held: ShelfItem?

    func body(content: Content) -> some View {
        content.sheet(isPresented: Binding(get: { held.flatMap(SpotifyActionsSheet.route(for:)) != nil },
                                           set: { if !$0 { held = nil } })) {
            if let card = held, let route = SpotifyActionsSheet.route(for: card) {
                SpotifyActionsSheet(route: route)
                    .presentationDetents([.medium, .large])
            }
        }
    }
}

extension View {
    func spotifyPinDialog(held: Binding<ShelfItem?>) -> some View {
        modifier(SpotifyPinDialog(held: held))
    }
}

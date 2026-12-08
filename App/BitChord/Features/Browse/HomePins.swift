import BitChordCore
import Observation
import SwiftUI

/// Albums and playlists pinned to the top of Home from their long-press menu, in pin order, on
/// this device. Separate from the Library's pins, which order the Library itself.
@MainActor @Observable
final class HomePins {
    static let shared = HomePins()
    /// One shelf's worth.
    static let limit = 10
    private static let key = "home_pins_v1"

    private(set) var items: [BrowseItem] = []
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode([BrowseItem].self, from: data) {
            items = saved
        }
    }

    func contains(_ browseId: String) -> Bool {
        items.contains { $0.browseId == browseId }
    }

    /// Pins `item`, or unpins it when it is pinned already. False when a pin was refused at the
    /// limit: a pin made on purpose is never pushed out by a newer one.
    @discardableResult
    func toggle(_ item: BrowseItem) -> Bool {
        if let index = items.firstIndex(where: { $0.browseId == item.browseId }) {
            items.remove(at: index)
            save()
            return true
        }
        guard items.count < Self.limit else { return false }
        items.append(item)
        save()
        TrackLog.i("HomePins", "pinned \(item.type) \(item.browseId) (\(items.count) on Home)", about: nil)
        return true
    }

    private func save() {
        if let data = try? JSONEncoder().encode(items) { defaults.set(data, forKey: Self.key) }
    }
}

/// The "Pinned" shelf at the top of Home: what was pinned there, opened with a tap and given its
/// own menu (Unpin among it) with a hold.
struct HomePinnedShelf: View {
    @Environment(AppModel.self) private var model
    private var pins: HomePins { .shared }

    var body: some View {
        if !pins.items.isEmpty {
            HomeShelfRow(
                shelf: HomeShelf(title: L10n.pinnedOnHome, items: pins.items.map(Self.card)),
                onOpen: { open($0) },
                onMenu: { menu($0) }
            )
        }
    }

    static func card(_ item: BrowseItem) -> ShelfItem {
        ShelfItem(title: item.title, subtitle: item.subtitle, thumbnailUrl: item.thumbnailUrl, videoId: nil, browseId: item.browseId)
    }

    private func pin(for card: ShelfItem) -> BrowseItem? {
        pins.items.first { $0.browseId == card.browseId }
    }

    private func open(_ card: ShelfItem) {
        guard let item = pin(for: card) else { return }
        model.router.open(AppRoute.item(item))
    }

    private func menu(_ card: ShelfItem) {
        guard let item = pin(for: card) else { return }
        Haptics.shared.play(.tap)
        model.router.present(.browseActions(item))
    }
}

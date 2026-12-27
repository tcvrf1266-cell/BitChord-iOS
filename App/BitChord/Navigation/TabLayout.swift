import BitChordCore
import Observation
import SwiftUI

/// Settings → Tabs and sections: the tab bar's order and which tabs it shows, and the order and
/// presence of the blocks on Home, Library and Explore. Kept on this device.
@MainActor @Observable
final class TabLayout {
    static let shared = TabLayout()

    /// Home's blocks, top to bottom. The feed is YouTube Music's own shelves, endless, so it can't
    /// be put away (nor anything put after it reached).
    enum HomeBlock: String, Codable, CaseIterable, Identifiable {
        case replay, pinned, recents, topPicks, moods, feed
        var id: String { rawValue }

        var title: String {
            switch self {
            case .replay: return L10n.replay
            case .pinned: return L10n.pinnedOnHome
            case .recents: return L10n.layoutRecents
            case .topPicks: return L10n.topPicksForYou
            case .moods: return L10n.findYourMood
            case .feed: return L10n.layoutRecommendations
            }
        }

        var symbol: String {
            switch self {
            case .replay: return "sparkles"
            case .pinned: return "pin"
            case .recents: return "clock.arrow.circlepath"
            case .topPicks: return "star"
            case .moods: return "face.smiling"
            case .feed: return "music.note.list"
            }
        }
    }

    /// Library's blocks, top to bottom.
    enum LibraryBlock: String, Codable, CaseIterable, Identifiable {
        case replay, onDevice, account
        var id: String { rawValue }

        var title: String {
            switch self {
            case .replay: return L10n.replay
            case .onDevice: return L10n.onDevice
            case .account: return L10n.layoutYourLibrary
            }
        }

        var symbol: String {
            switch self {
            case .replay: return "chart.bar"
            case .onDevice: return "iphone"
            case .account: return "person.crop.square"
            }
        }
    }

    struct Item<ID: Codable & Hashable>: Codable, Hashable {
        var id: ID
        var visible: Bool
    }

    private struct Stored: Codable {
        var tabs: [Item<AppTab>]
        var home: [Item<HomeBlock>]
        var library: [Item<LibraryBlock>]
        var explore: [Item<String>]
    }

    private(set) var tabs: [Item<AppTab>] = []
    private(set) var home: [Item<HomeBlock>] = []
    private(set) var library: [Item<LibraryBlock>] = []
    /// Explore's sections by title, as last seen: YouTube Music decides which there are.
    private(set) var explore: [Item<String>] = []

    private static let key = "tab_layout_v1"
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        reload()
    }

    /// Reads the layout again, after the profile sync brought another device's.
    func reload() {
        let saved = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(Stored.self, from: $0) }
        tabs = Self.completed(saved?.tabs ?? [], all: Self.defaultTabs)
        home = Self.completed(saved?.home ?? [], all: HomeBlock.allCases)
        library = Self.completed(saved?.library ?? [], all: LibraryBlock.allCases)
        explore = saved?.explore ?? []
    }

    /// The tab bar as it always was: Home, Explore, Radio, Library, Search.
    static let defaultTabs: [AppTab] = [.home, .explore, .radio, .library, .search]

    /// Home and Search are where the app starts and how anything is found: always on the bar.
    static func isRequired(_ tab: AppTab) -> Bool { tab == .home || tab == .search }

    /// A stored list with anything it lacks (a block added by a newer build) put back at its
    /// default place, visible, and anything it no longer knows dropped.
    private static func completed<ID: Codable & Hashable>(_ stored: [Item<ID>], all: [ID]) -> [Item<ID>] {
        var out = stored.filter { all.contains($0.id) }
        var seen = Set<ID>()
        out = out.filter { seen.insert($0.id).inserted }
        for (index, id) in all.enumerated() where !seen.contains(id) {
            out.insert(Item(id: id, visible: true), at: min(index, out.count))
        }
        return out
    }

    // MARK: Reading

    var visibleTabs: [AppTab] {
        tabs.filter { $0.visible || Self.isRequired($0.id) }.map(\.id)
    }

    /// Home's blocks to draw, in order. Recents, Top Picks and Find Your Mood answer to their own
    /// switches in Content preferences, which these rows share.
    func homeBlocks(settings: AppSettings) -> [HomeBlock] {
        home.filter { item in
            switch item.id {
            case .recents: return !settings.hideRecents
            case .topPicks: return !settings.hideTopPicks
            case .moods: return !settings.hideHomeMoods
            case .feed: return true
            case .replay, .pinned: return item.visible
            }
        }
        .map(\.id)
    }

    var libraryBlocks: [LibraryBlock] {
        library.filter { $0.visible || $0.id == .account }.map(\.id)
    }

    /// Explore's sections in the listener's order, hidden ones out; a section not seen before goes
    /// at the end, shown.
    func exploreSections(_ sections: [MoodGenreSection]) -> [MoodGenreSection] {
        guard !explore.isEmpty else { return sections }
        let rank = Dictionary(explore.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first })
        let hidden = Set(explore.filter { !$0.visible }.map(\.id))
        return sections.enumerated()
            .filter { !hidden.contains($0.element.title) }
            .sorted { (rank[$0.element.title] ?? Int.max, $0.offset) < (rank[$1.element.title] ?? Int.max, $1.offset) }
            .map(\.element)
    }

    // MARK: Writing

    /// Explore's titles as they loaded, so the editor can list them.
    func noteExploreSections(_ titles: [String]) {
        let known = Set(explore.map(\.id))
        let fresh = titles.filter { !known.contains($0) }
        guard !fresh.isEmpty else { return }
        explore += fresh.map { Item(id: $0, visible: true) }
        save()
    }

    func moveTabs(from source: IndexSet, to destination: Int) {
        tabs.move(fromOffsets: source, toOffset: destination)
        save()
    }

    func setTab(_ tab: AppTab, visible: Bool) {
        guard !Self.isRequired(tab), let index = tabs.firstIndex(where: { $0.id == tab }) else { return }
        tabs[index].visible = visible
        save()
    }

    func moveHome(from source: IndexSet, to destination: Int) {
        home.move(fromOffsets: source, toOffset: destination)
        // Nothing below the endless feed would ever scroll into view.
        if let feed = home.firstIndex(where: { $0.id == .feed }), feed != home.count - 1 {
            home.append(home.remove(at: feed))
        }
        save()
    }

    func setHome(_ block: HomeBlock, visible: Bool) {
        guard let index = home.firstIndex(where: { $0.id == block }) else { return }
        home[index].visible = visible
        save()
    }

    func moveLibrary(from source: IndexSet, to destination: Int) {
        library.move(fromOffsets: source, toOffset: destination)
        save()
    }

    func setLibrary(_ block: LibraryBlock, visible: Bool) {
        guard block != .account, let index = library.firstIndex(where: { $0.id == block }) else { return }
        library[index].visible = visible
        save()
    }

    func moveExplore(from source: IndexSet, to destination: Int) {
        explore.move(fromOffsets: source, toOffset: destination)
        save()
    }

    func setExplore(_ title: String, visible: Bool) {
        guard let index = explore.firstIndex(where: { $0.id == title }) else { return }
        explore[index].visible = visible
        save()
    }

    func reset() {
        tabs = Self.defaultTabs.map { Item(id: $0, visible: true) }
        home = HomeBlock.allCases.map { Item(id: $0, visible: true) }
        library = LibraryBlock.allCases.map { Item(id: $0, visible: true) }
        explore = explore.map { Item(id: $0.id, visible: true) }
        save()
    }

    private func save() {
        let stored = Stored(tabs: tabs, home: home, library: library, explore: explore)
        if let data = try? JSONEncoder().encode(stored) { defaults.set(data, forKey: Self.key) }
    }
}

/// The editor: every list in edit mode, so each row drags by its handle, with a switch to show or
/// hide it.
struct TabLayoutEditor: View {
    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss
    @State private var confirmingReset = false
    private var layout: TabLayout { .shared }

    var body: some View {
        @Bindable var settings = settings
        NavigationStack {
            List {
                Section {
                    ForEach(layout.tabs, id: \.id) { item in
                        row(symbol: item.id.symbol, title: item.id.title,
                            isOn: Binding(get: { item.visible || TabLayout.isRequired(item.id) },
                                          set: { layout.setTab(item.id, visible: $0) }),
                            locked: TabLayout.isRequired(item.id))
                    }
                    .onMove { layout.moveTabs(from: $0, to: $1) }
                } header: {
                    Text(L10n.layoutTabBar)
                } footer: {
                    Text(L10n.layoutTabBarFooter)
                }

                Section {
                    ForEach(layout.home, id: \.id) { item in
                        row(symbol: item.id.symbol, title: item.id.title, isOn: homeBinding(item, settings: settings),
                            locked: item.id == .feed)
                    }
                    .onMove { layout.moveHome(from: $0, to: $1) }
                } header: {
                    Text(L10n.home)
                } footer: {
                    Text(L10n.layoutHomeFooter)
                }

                Section {
                    ForEach(layout.library, id: \.id) { item in
                        row(symbol: item.id.symbol, title: item.id.title,
                            isOn: Binding(get: { item.visible || item.id == .account },
                                          set: { layout.setLibrary(item.id, visible: $0) }),
                            locked: item.id == .account)
                    }
                    .onMove { layout.moveLibrary(from: $0, to: $1) }
                } header: {
                    Text(L10n.library)
                }

                if !layout.explore.isEmpty {
                    Section {
                        ForEach(layout.explore, id: \.id) { item in
                            row(symbol: "square.grid.2x2", title: item.id,
                                isOn: Binding(get: { item.visible }, set: { layout.setExplore(item.id, visible: $0) }),
                                locked: false)
                        }
                        .onMove { layout.moveExplore(from: $0, to: $1) }
                    } header: {
                        Text(L10n.explore)
                    }
                }

                Section {
                    Button(L10n.resetToDefault, role: .destructive) { confirmingReset = true }
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle(L10n.layoutTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.done) { dismiss() }
                }
            }
            .confirmationDialog(L10n.resetToDefault, isPresented: $confirmingReset, titleVisibility: .visible) {
                Button(L10n.resetToDefault, role: .destructive) {
                    withAnimation {
                        layout.reset()
                        settings.hideRecents = false
                        settings.hideTopPicks = false
                        settings.hideHomeMoods = false
                    }
                }
                Button(L10n.cancel, role: .cancel) {}
            }
        }
    }

    private func homeBinding(_ item: TabLayout.Item<TabLayout.HomeBlock>, settings: AppSettings) -> Binding<Bool> {
        switch item.id {
        case .recents:
            return Binding(get: { !settings.hideRecents }, set: { settings.hideRecents = !$0 })
        case .topPicks:
            return Binding(get: { !settings.hideTopPicks }, set: { settings.hideTopPicks = !$0 })
        case .moods:
            return Binding(get: { !settings.hideHomeMoods }, set: { settings.hideHomeMoods = !$0 })
        case .feed:
            return .constant(true)
        case .replay, .pinned:
            return Binding(get: { item.visible }, set: { layout.setHome(item.id, visible: $0) })
        }
    }

    private func row(symbol: String, title: String, isOn: Binding<Bool>, locked: Bool) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .foregroundStyle(.tint)
                .frame(width: 26)
            Text(title)
                .lineLimit(1)
            Spacer(minLength: 8)
            Toggle("", isOn: isOn)
                .labelsHidden()
                .disabled(locked)
        }
        .deleteDisabled(true)
    }
}

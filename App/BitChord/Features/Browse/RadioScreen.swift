import BitChordCore
import InnerTube
import PlaybackQueue
import SwiftUI

/// The Radio tab (Android 1.10's MixesScreen.kt): YouTube Music's "Mixed for you" cards, laid out
/// the way Apple Music lays out its stations rather than as the web player's one undivided grid.
///
/// The page is one flat list of mixes, sorted here into three kinds by name (``MixGrouping``): the
/// handful of named mixes everyone gets as tiles, the listener's own My Mixes as a feature
/// carousel, and a shelf per mood. Every mix is made from an account's listening, so signed out
/// there is only the way in. A mix opens as the playlist it is. Pull to refresh.
struct RadioScreen: View {
    @Environment(AppModel.self) private var model
    @State private var radio = RadioModel()

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if !model.accounts.isSignedIn {
                        SignInBanner { model.router.present(.googleSignIn) }
                    } else {
                        switch radio.state {
                        case .loading:
                            FeedSkeleton(firstIsHero: false, width: proxy.size.width)
                        case .error(let message):
                            BrowseMessage(message: message, actionTitle: L10n.retry) { reload() }
                        case .success(let sections):
                            if sections.isEmpty {
                                BrowseMessage(message: L10n.mixesNone)
                            } else {
                                content(sections, width: proxy.size.width)
                            }
                        }
                    }
                }
                .padding(.bottom, 16)
            }
            .boundedRefreshable {
                guard model.accounts.isSignedIn else { return }
                await radio.load(model.repository, listener: model.accounts.listenerKey)
            }
        }
        // The last row scrolls clear of the mini player and the tab bar (on iPad too).
        .collectionsListBottomInset()
        .navigationTitle(L10n.radio)
        .navigationBarTitleDisplayMode(.large)
        .task(id: model.accounts.listenerKey) {
            // The mixes are one listener's: a sign-in or switch is a different set of them.
            guard model.accounts.isSignedIn, !radio.isLoaded(for: model.accounts.listenerKey) else { return }
            reload()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.radio")
    }

    @ViewBuilder
    private func content(_ sections: MixSections, width: CGFloat) -> some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            if !sections.stations.isEmpty {
                StationGrid(items: sections.stations, width: width, onOpen: open, onMenu: openMenu)
            }
            if !sections.yours.isEmpty {
                HeroShelf(shelf: HomeShelf(title: L10n.mixesYours, items: sections.yours), width: width,
                          onOpen: open, onMenu: openMenu)
            }
            // A shelf per mood, its Supermix first: Home's own shelf, so these rows read exactly
            // like the feed's.
            ForEach(sections.moods, id: \.key) { mood in
                HomeShelfRow(shelf: HomeShelf(title: mood.name, items: mood.items), onOpen: open, onMenu: openMenu)
            }
        }
    }

    private func reload() {
        let catalog = model.repository
        let listener = model.accounts.listenerKey
        // Unstructured, like Android's viewModelScope: leaving the tab mid-load can't strand the
        // skeleton.
        Task { await radio.load(catalog, listener: listener) }
    }

    private func open(_ item: ShelfItem) {
        BrowseNavigator(app: model).openCard(item, source: QueueSource(title: L10n.radio, type: .home))
    }

    private func openMenu(_ item: ShelfItem) {
        BrowseNavigator(app: model).openCardMenu(item)
    }
}

/// The page's state, kept across tab switches (MainViewModel's `mixes`).
@MainActor
@Observable
final class RadioModel {
    enum State {
        case loading
        case error(String)
        case success(MixSections)
    }

    private(set) var state: State = .loading
    private var loadedFor: String??

    /// Whether the mixes on screen are `listener`'s.
    func isLoaded(for listener: String?) -> Bool {
        if case .loading = state { return false }
        return loadedFor == .some(listener)
    }

    func load(_ repository: YTMusicRepository, listener: String?) async {
        if case .success = state {} else { state = .loading }
        loadedFor = .some(listener)
        do {
            let mixes = try await repository.mixedForYou()
            // A switch while this was in flight has already asked for the new listener's.
            guard loadedFor == .some(listener) else { return }
            state = .success(MixGrouping.group(mixes))
        } catch {
            guard loadedFor == .some(listener) else { return }
            let message = error.localizedDescription
            state = .error(message.isEmpty ? L10n.couldntLoadTracks : message)
        }
    }
}

/// A mood's mixes under one heading.
struct MoodMixes: Hashable {
    /// The mood's English name, lower-cased: stable across languages.
    var key: String
    /// The heading, in the language the mixes are shown in.
    var name: String
    var items: [ShelfItem]
}

/// The mixes sorted into the page's three kinds.
struct MixSections: Hashable {
    var stations: [ShelfItem]
    var yours: [ShelfItem]
    var moods: [MoodMixes]

    var isEmpty: Bool { stations.isEmpty && yours.isEmpty && moods.isEmpty }
}

/// MixesScreen.kt's `groupMixes`: sorts the "Mixed for you" cards by each one's English title,
/// which says what kind of mix it is in every language; the cards keep their own titles to show.
///
/// - The named mixes become the tiles, in a fixed order.
/// - A mood's mixes ("Feel Good Supermix", "Feel Good Mix 1", "Feel Good Mix 2") are gathered under
///   the name in front of them, in the order the page first names each mood.
/// - Everything else is the listener's own: the My Mixes, which YouTube titles by what they sound
///   like rather than by number.
enum MixGrouping {
    static let signatureMixes = [
        "my supermix", "discover mix", "new release mix", "replay mix", "archive mix", "liked music",
    ]

    static func group(_ mixes: [YTMusicRepository.KeyedMix]) -> MixSections {
        var seen = Set<String>()
        let unique = mixes.filter { seen.insert($0.item.browseId ?? $0.item.title).inserted }
        var stations: [(Int, ShelfItem)] = []
        var yours: [ShelfItem] = []
        var moodOrder: [String] = []
        var moods: [String: (english: String, members: [(Int, ShelfItem)])] = [:]
        func addMood(_ name: String, _ order: Int, _ item: ShelfItem) {
            let key = name.lowercased()
            if moods[key] == nil {
                moods[key] = (name, [])
                moodOrder.append(key)
            }
            moods[key]?.members.append((order, item))
        }
        for mix in unique {
            let title = mix.englishTitle.trimmingCharacters(in: .whitespaces)
            if let rank = signatureMixes.firstIndex(of: title.lowercased()) {
                stations.append((rank, mix.item))
            } else if let mood = supermixMood(title) {
                addMood(mood, 0, mix.item)
            } else if case let (mood, number)? = numberedMix(title), mood.caseInsensitiveCompare("My") != .orderedSame {
                addMood(mood, number, mix.item)
            } else {
                yours.append(mix.item)
            }
        }
        var englishByKey: [String: String] = [:]
        for mix in unique { englishByKey[mix.item.browseId ?? mix.item.title] = mix.englishTitle.trimmingCharacters(in: .whitespaces) }
        return MixSections(
            stations: stations.sorted { $0.0 < $1.0 }.map(\.1),
            yours: yours,
            moods: moodOrder.compactMap { key in
                guard let entry = moods[key] else { return nil }
                let sorted = entry.members.sorted { $0.0 < $1.0 }
                return MoodMixes(key: key, name: heading(entry.english, sorted, englishByKey), items: sorted.map(\.1))
            }
        )
    }

    /// "Feel Good Supermix" → "Feel Good".
    static func supermixMood(_ title: String) -> String? {
        let suffix = " supermix"
        guard title.lowercased().hasSuffix(suffix), title.count > suffix.count else { return nil }
        let mood = String(title.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
        return mood.isEmpty ? nil : mood
    }

    /// "Feel Good Mix 2" → ("Feel Good", 2).
    static func numberedMix(_ title: String) -> (String, Int)? {
        let digits = title.reversed().prefix { $0.isNumber }
        guard !digits.isEmpty, let number = Int(String(digits.reversed())) else { return nil }
        var rest = String(title.dropLast(digits.count)).trimmingCharacters(in: .whitespaces)
        guard rest.lowercased().hasSuffix(" mix") || rest.lowercased() == "mix" else { return nil }
        rest = String(rest.dropLast(3)).trimmingCharacters(in: .whitespaces)
        return rest.isEmpty ? nil : (rest, number)
    }

    /// A mood row's heading in the shown language: the English name when the mixes are shown in
    /// English, otherwise what the numbered mixes' shown titles have in common up to the number.
    private static func heading(_ english: String, _ members: [(Int, ShelfItem)], _ englishByKey: [String: String]) -> String {
        let shownInEnglish = members.allSatisfy { _, item in
            item.title.trimmingCharacters(in: .whitespaces) == englishByKey[item.browseId ?? item.title]
        }
        if shownInEnglish { return english }
        let numbered = members.filter { $0.0 > 0 }.map { $0.1.title.trimmingCharacters(in: .whitespaces) }
        var heading: String
        if numbered.count >= 2 {
            heading = numbered.dropFirst().reduce(numbered[0]) { String($0.commonPrefix(with: $1)) }
        } else if let only = numbered.first {
            heading = only
        } else {
            heading = members.first?.1.title.trimmingCharacters(in: .whitespaces) ?? ""
        }
        while let last = heading.last, !last.isLetter { heading.removeLast() }
        if heading.count >= 2 { return heading }
        return members.first?.1.title.trimmingCharacters(in: .whitespaces) ?? english
    }
}

/// The named mixes as square tiles, three across (six on a wide screen).
private struct StationGrid: View {
    let items: [ShelfItem]
    let width: CGFloat
    let onOpen: (ShelfItem) -> Void
    let onMenu: (ShelfItem) -> Void

    var body: some View {
        let count = width >= 600 ? 6 : 3
        let columns = Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: count)
        LazyVGrid(columns: columns, alignment: .leading, spacing: 14) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                Button { onOpen(item) } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        Color.clear
                            .aspectRatio(1, contentMode: .fit)
                            .overlay { ArtworkImage(item.thumbnailUrl, pixels: ArtworkSize.card, cornerRadius: 12) }
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        Text(item.title)
                            .font(BrowseFont.body.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .contextMenu { Button(L10n.more) { onMenu(item) } }
                .accessibilityIdentifier("radio.station")
            }
        }
        .padding(.horizontal, BrowseMetrics.gutter)
        .padding(.top, 8)
        .padding(.bottom, 26)
    }
}

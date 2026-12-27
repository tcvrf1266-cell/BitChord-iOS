import BitChordCore
import InnerTube
import PlaybackQueue
import SwiftUI

// Ports Android 1.9–1.10's "Top Picks for You" row (data/TopPicks.kt, ui/screens/TopPicksShelf.kt)
// and its "Find Your Mood" shelf, in a smaller form: artist faces are YouTube's own channel art
// (Android looks Apple Music's photos up), and an artist's station is the radio of their top song
// (iOS's artist page carries no header Mix/Shuffle targets).

/// What a Top Picks card is.
enum TopPickKind: String, Codable, Hashable {
    /// The newest single or album from one of the listener's top artists. Opens the release.
    case latestRelease
    /// The account's own station: YouTube's My Supermix.
    case personalStation
    /// A mood station, chosen for the time of day.
    case mood
    /// An artist and the people their fans also play.
    case artistAndSimilar
    /// One artist on their own, their songs shuffled.
    case featuredArtist
    /// YouTube's New Release Mix.
    case newReleaseMix
    /// Music the listener hasn't played yet: YouTube's Discover Mix.
    case discoveryStation
}

/// Apple Music's seven "Find Your Mood" stations, each played from one of YouTube Music's mood
/// categories (`params` is the category's id, the same in every language: `remote/youtube.json` has
/// the newest, and ``category`` finds it again once YouTube has changed it).
enum TopPickMood: String, Codable, Hashable, CaseIterable {
    case energy, relax, feelingBlue, feelGood, focus, heartbreak, love

    var params: String { RemoteValues.atLaunch.moods[category] ?? builtInParams }

    private var builtInParams: String {
        switch self {
        case .energy: return "ggMPOg1uX2lRZUZiMnNrQnJW"
        case .relax: return "ggMPOg1uX1JOQWZFeDByc2Jm"
        case .feelingBlue, .heartbreak: return "ggMPOg1uX3NISTh4UmtWcFgz"
        case .feelGood: return "ggMPOg1uXzZQbDB5eThLRTQ3"
        case .focus: return "ggMPOg1uX0NvNGNhWThMYWRh"
        case .love: return "ggMPOg1uX1JCQnB2QXVYVEIz"
        }
    }

    /// The category's English name on YouTube Music's Moods & genres page.
    var category: String {
        switch self {
        case .energy: return "Energize"
        case .relax: return "Chill"
        case .feelingBlue, .heartbreak: return "Sad"
        case .feelGood: return "Feel good"
        case .focus: return "Focus"
        case .love: return "Romance"
        }
    }

    /// Words that pick the shelves inside the category that fit, whose titles are asked for in English.
    var shelfWords: [String] {
        switch self {
        case .relax: return ["unwind", "peaceful", "relaxing", "laidback"]
        case .feelingBlue: return ["sad", "melanchol", "lonely"]
        case .heartbreak: return ["heartbreak", "breakup", "break-up", "broken", "heartache"]
        default: return []
        }
    }

    var title: String {
        switch self {
        case .energy: return L10n.moodEnergy
        case .relax: return L10n.moodRelax
        case .feelingBlue: return L10n.moodFeelingBlue
        case .feelGood: return L10n.moodFeelGood
        case .focus: return L10n.moodFocus
        case .heartbreak: return L10n.moodHeartbreak
        case .love: return L10n.moodLove
        }
    }

    var line: String {
        switch self {
        case .energy: return L10n.moodEnergyLine
        case .relax: return L10n.moodRelaxLine
        case .feelingBlue: return L10n.moodFeelingBlueLine
        case .feelGood: return L10n.moodFeelGoodLine
        case .focus: return L10n.moodFocusLine
        case .heartbreak: return L10n.moodHeartbreakLine
        case .love: return L10n.moodLoveLine
        }
    }

    var symbol: String {
        switch self {
        case .energy: return "bolt.fill"
        case .relax: return "leaf.fill"
        case .feelingBlue: return "cloud.rain.fill"
        case .feelGood: return "sun.max.fill"
        case .focus: return "scope"
        case .heartbreak: return "heart.slash.fill"
        case .love: return "heart.fill"
        }
    }

    var colors: [Color] {
        switch self {
        case .energy: return [Color(red: 1.0, green: 0.42, blue: 0.21), Color(red: 0.93, green: 0.13, blue: 0.36)]
        case .relax: return [Color(red: 0.31, green: 0.78, blue: 0.67), Color(red: 0.16, green: 0.45, blue: 0.62)]
        case .feelingBlue: return [Color(red: 0.36, green: 0.49, blue: 0.86), Color(red: 0.18, green: 0.2, blue: 0.5)]
        case .feelGood: return [Color(red: 1.0, green: 0.8, blue: 0.25), Color(red: 1.0, green: 0.5, blue: 0.2)]
        case .focus: return [Color(red: 0.55, green: 0.45, blue: 0.95), Color(red: 0.27, green: 0.2, blue: 0.62)]
        case .heartbreak: return [Color(red: 0.6, green: 0.3, blue: 0.55), Color(red: 0.25, green: 0.12, blue: 0.3)]
        case .love: return [Color(red: 1.0, green: 0.4, blue: 0.55), Color(red: 0.75, green: 0.1, blue: 0.35)]
        }
    }

    /// TopPicks.kt's `moodFor`: one suited to the hour most of the time, any of the seven otherwise.
    static func forHour(_ hour: Int) -> TopPickMood {
        let suited: [TopPickMood]
        switch hour {
        case 5...8: suited = [.energy, .feelGood, .focus]
        case 9...11: suited = [.focus, .feelGood, .energy]
        case 12...16: suited = [.feelGood, .focus, .energy, .relax]
        case 17...19: suited = [.energy, .feelGood, .relax]
        case 20...22: suited = [.love, .relax, .heartbreak, .feelGood]
        default: suited = [.relax, .feelingBlue, .heartbreak, .love]
        }
        return Double.random(in: 0..<1) < 0.7 ? suited.randomElement()! : allCases.randomElement()!
    }
}

/// One card of the row: what it shows and what a tap needs. The queue behind a station is fetched
/// on tap, never ahead of time.
struct TopPick: Codable, Hashable, Identifiable {
    var kind: TopPickKind
    var title = ""
    var subtitle = ""
    var artistName: String?
    var artistBrowseId: String?
    var images: [String] = []
    /// The page a release card opens.
    var browseId: String?
    /// A mix's playlist browse id (`VLRDTMAK…`).
    var playlistBrowseId: String?
    /// The track a radio station is seeded from.
    var seedVideoId: String?
    var mood: TopPickMood?
    /// Track ids a discovery station built off an artist leaves out (what was already played).
    var exclude: [String] = []

    var id: String { "\(kind.rawValue):\(browseId ?? playlistBrowseId ?? seedVideoId ?? artistBrowseId ?? mood?.rawValue ?? title)" }
}

/// Builds the row (TopPicks.kt's `build`), and the queue behind a card (its `queue`).
enum TopPicksBuilder {
    private struct ArtistRef { var name: String; var browseId: String }

    static func build(_ repository: YTMusicRepository, now: Date = Date()) async -> [TopPick] {
        async let historyTask: [Song] = (try? await repository.history()) ?? []
        async let mixesTask: [YTMusicRepository.KeyedMix] = (try? await repository.mixedForYou()) ?? []
        let history = await historyTask
        let ranked = weightedSample(Array(rankArtists(history).prefix(10)), count: 3)
        let pages: [(ArtistRef, ArtistPage)] = await withTaskGroup(of: (Int, ArtistPage?).self) { group in
            for (index, artist) in ranked.enumerated() {
                group.addTask { (index, try? await repository.artistPage(browseId: artist.browseId)) }
            }
            var found: [Int: ArtistPage] = [:]
            for await (index, page) in group { if let page { found[index] = page } }
            return ranked.enumerated().compactMap { index, artist in
                found[index].map { (ArtistRef(name: $0.name ?? artist.name, browseId: artist.browseId), $0) }
            }
        }
        let mixes = findMixes(await mixesTask)

        let lead = latestRelease(pages)
        var rest: [TopPick] = []
        if let supermix = mixes["supermix"] {
            rest.append(TopPick(kind: .personalStation, images: [supermix.thumbnailUrl].compactMap { $0 }, playlistBrowseId: supermix.browseId))
        } else if let seed = history.first {
            rest.append(TopPick(kind: .personalStation, images: [seed.thumbnailUrl].compactMap { $0 }, seedVideoId: seed.videoId))
        }
        let hour = Calendar.current.component(.hour, from: now)
        rest.append(TopPick(kind: .mood, mood: TopPickMood.forHour(hour)))
        if let first = pages.first, let card = andSimilar(first) { rest.append(card) }
        if pages.count > 1, let card = featured(pages[1]) { rest.append(card) }
        if let mix = mixes["new release"] {
            rest.append(TopPick(kind: .newReleaseMix, title: mix.title, subtitle: mix.subtitle,
                                images: [mix.thumbnailUrl].compactMap { $0 }, playlistBrowseId: mix.browseId))
        }
        if pages.count > 2, let card = andSimilar(pages[2]) { rest.append(card) }
        if let discover = mixes["discover"] {
            rest.append(TopPick(kind: .discoveryStation, images: [discover.thumbnailUrl].compactMap { $0 }, playlistBrowseId: discover.browseId))
        } else if let first = pages.first, let seed = first.1.songs.first {
            rest.append(TopPick(kind: .discoveryStation, artistName: first.0.name, images: [first.1.thumbnailUrl].compactMap { $0 },
                                seedVideoId: seed.videoId, exclude: history.prefix(200).map(\.videoId)))
        }
        return [lead].compactMap { $0 } + rest.shuffled()
    }

    /// The songs a station card plays. Not for a release card, which opens a page.
    static func queue(for pick: TopPick, repository: YTMusicRepository) async throws -> [Song] {
        switch pick.kind {
        case .mood:
            return try await moodQueue(pick.mood ?? .feelGood, repository: repository)
        case .featuredArtist:
            guard let browseId = pick.artistBrowseId else { return [] }
            let page = try await repository.artistPage(browseId: browseId)
            var songs = page.songs
            if let more = page.moreSongsBrowseId, let all = try? await repository.allSongs(browseId: more), !all.isEmpty {
                songs = all
            }
            return Array(songs.shuffled().prefix(60))
        default:
            var songs: [Song] = []
            if let playlist = pick.playlistBrowseId {
                songs = try await repository.browseSongs(browseId: playlist).songs
                if pick.kind != .newReleaseMix { songs.shuffle() }
            } else if let seed = pick.seedVideoId {
                songs = try await repository.radio(videoId: seed)
                if pick.kind == .discoveryStation {
                    let heard = Set(pick.exclude)
                    let seedArtist = pick.artistName?.lowercased()
                    let fresh = songs.filter { song in
                        !heard.contains(song.videoId) && !(seedArtist.map { song.artist.lowercased().contains($0) } ?? false)
                    }
                    if fresh.count >= 12 { songs = fresh.shuffled() }
                }
            }
            return songs
        }
    }

    /// A mood's station: a few playlists from the shelf of its category that fits it best, mixed.
    static func moodQueue(_ mood: TopPickMood, repository: YTMusicRepository) async throws -> [Song] {
        let shelves = try await repository.moodGenreShelves(named: mood.category, params: mood.params)
        func playlists(_ shelf: HomeShelf) -> [ShelfItem] { shelf.items.filter { $0.browseId?.hasPrefix("VL") == true } }
        let candidates = shelves.filter { !playlists($0).isEmpty }
        func score(_ shelf: HomeShelf) -> Int {
            let title = shelf.title.lowercased()
            return mood.shelfWords.filter { title.contains($0) }.count
        }
        guard let best = candidates.map(score).max(),
              let shelf = candidates.filter({ score($0) == best }).randomElement() else { return [] }
        let chosen = Array(playlists(shelf).prefix(6).shuffled().prefix(3))
        let songs = await withTaskGroup(of: [Song].self) { group in
            for item in chosen {
                group.addTask { (try? await repository.browseSongs(browseId: item.browseId ?? "").songs) ?? [] }
            }
            var all: [Song] = []
            for await batch in group { all += batch }
            return all
        }
        var seen = Set<String>()
        return Array(songs.filter { seen.insert($0.videoId).inserted }.shuffled().prefix(60))
    }

    // MARK: Cards

    private static func latestRelease(_ pages: [(ArtistRef, ArtistPage)]) -> TopPick? {
        struct Candidate { var rank: Int; var artist: String; var item: ShelfItem; var year: Int; var single: Bool }
        var candidates: [Candidate] = []
        for (rank, entry) in pages.enumerated() {
            for shelf in entry.1.sections {
                // Each release shelf is newest first, so only its lead card is a candidate.
                guard let item = shelf.items.first, item.browseId?.hasPrefix("MPRE") == true else { continue }
                candidates.append(Candidate(rank: rank, artist: entry.0.name, item: item, year: yearOf(item.subtitle),
                                            single: item.subtitle.components(separatedBy: " • ").contains { RowKind(word: $0) == .single }))
            }
        }
        // Newest year first; within a year a single wins, then the higher-ranked artist.
        guard let best = candidates.max(by: { a, b in
            if a.year != b.year { return a.year < b.year }
            if a.single != b.single { return !a.single }
            return a.rank > b.rank
        }) else { return nil }
        return TopPick(kind: .latestRelease, title: best.item.title, subtitle: best.item.subtitle, artistName: best.artist,
                       images: [best.item.thumbnailUrl].compactMap { $0 }, browseId: best.item.browseId)
    }

    private static func andSimilar(_ entry: (ArtistRef, ArtistPage)) -> TopPick? {
        let (artist, page) = entry
        guard let seed = page.songs.first else { return nil }
        let related = page.sections
            .first { shelf in !shelf.items.isEmpty && shelf.items.allSatisfy { $0.browseId?.hasPrefix("UC") == true } }?
            .items.filter { $0.browseId != artist.browseId }
            .compactMap(\.thumbnailUrl).prefix(2) ?? []
        return TopPick(kind: .artistAndSimilar, title: artist.name, artistName: artist.name, artistBrowseId: artist.browseId,
                       images: [page.thumbnailUrl].compactMap { $0 } + related, seedVideoId: seed.videoId)
    }

    private static func featured(_ entry: (ArtistRef, ArtistPage)) -> TopPick? {
        let (artist, page) = entry
        guard !page.songs.isEmpty else { return nil }
        return TopPick(kind: .featuredArtist, title: artist.name,
                       subtitle: page.monthlyListenerCount ?? page.subscriberCountText ?? "",
                       artistName: artist.name, artistBrowseId: artist.browseId, images: [page.thumbnailUrl].compactMap { $0 })
    }

    // MARK: Ranking

    /// The listener's artists by their YouTube history, the recent end weighing more.
    private static func rankArtists(_ history: [Song]) -> [ArtistRef] {
        var scores: [String: (name: String, score: Double)] = [:]
        var order: [String] = []
        for (index, song) in history.enumerated() {
            guard let id = song.artistId, id.hasPrefix("UC"), !song.artist.isEmpty,
                  song.artist.caseInsensitiveCompare("Various Artists") != .orderedSame else { continue }
            let recency = 1 - Double(index) / Double(max(history.count, 1))
            let name = song.artist.components(separatedBy: CharacterSet(charactersIn: ",&")).first?
                .trimmingCharacters(in: .whitespaces) ?? song.artist
            if scores[id] == nil { order.append(id) }
            scores[id, default: (name, 0)].score += 1 + recency * 0.5
        }
        return order.sorted { (scores[$0]?.score ?? 0) > (scores[$1]?.score ?? 0) }
            .compactMap { id in scores[id].map { ArtistRef(name: $0.name, browseId: id) } }
    }

    /// `count` of `ranked` at random, the higher an artist sits the likelier.
    private static func weightedSample<T>(_ ranked: [T], count: Int) -> [T] {
        var pool = Array(ranked.enumerated())
        var picked: [T] = []
        while picked.count < count, !pool.isEmpty {
            let weights = pool.map { Double(ranked.count - $0.offset) }
            var roll = Double.random(in: 0..<1) * weights.reduce(0, +)
            var chosen = 0
            for (index, weight) in weights.enumerated() {
                roll -= weight
                if roll <= 0 { chosen = index; break }
            }
            picked.append(pool.remove(at: chosen).element)
        }
        return picked
    }

    /// My Supermix, Discover Mix and New Release Mix off the Mixed for you page, by English title.
    private static func findMixes(_ mixes: [YTMusicRepository.KeyedMix]) -> [String: ShelfItem] {
        var found: [String: ShelfItem] = [:]
        for mix in mixes {
            guard let id = mix.item.browseId, id.replacingOccurrences(of: "VL", with: "").hasPrefix("RDTMAK") else { continue }
            let title = mix.englishTitle.lowercased()
            for key in ["supermix", "discover", "new release"] where title.contains(key) && found[key] == nil {
                found[key] = mix.item
            }
        }
        return found
    }

    private static func yearOf(_ subtitle: String) -> Int {
        let words = subtitle.components(separatedBy: CharacterSet.decimalDigits.inverted)
        return words.compactMap { Int($0) }.filter { (1900...2100).contains($0) }.last ?? 0
    }
}

/// The row's state, kept for the hour it was built in (MainViewModel's `topPicks`): a row lasts one
/// hour of the clock, and the first open in a new hour builds the next one while the last stays up.
@MainActor
@Observable
final class TopPicksModel {
    private struct Stored: Codable {
        var listener: String?
        var slot: String
        var picks: [TopPick]
    }

    private(set) var picks: [TopPick]?
    private(set) var loading = false
    private var slotShown: String?
    private var listenerShown: String??
    private var building = false

    private static var fileURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?.appendingPathComponent("top-picks.json")
    }

    private static func slot(_ now: Date = Date()) -> String {
        let parts = Calendar.current.dateComponents([.year, .month, .day, .hour], from: now)
        return String(format: "%04d-%02d-%02dT%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0, parts.hour ?? 0)
    }

    /// Puts a row on screen for `listener`: the stored one at once, and a new one if the hour turned.
    func load(_ repository: YTMusicRepository, listener: String?) async {
        let slot = Self.slot()
        if listenerShown != .some(listener) {
            listenerShown = .some(listener)
            picks = nil
            slotShown = nil
            if let url = Self.fileURL, let data = try? Data(contentsOf: url),
               let stored = try? JSONDecoder().decode(Stored.self, from: data),
               stored.listener == listener, !stored.picks.isEmpty {
                picks = stored.picks
                slotShown = stored.slot
            }
        }
        guard slotShown != slot, !building else { return }
        building = true
        loading = picks == nil
        let built = await TopPicksBuilder.build(repository)
        building = false
        loading = false
        guard listenerShown == .some(listener) else { return }
        if built.isEmpty {
            if picks == nil { picks = [] }
            return
        }
        picks = built
        slotShown = slot
        if let url = Self.fileURL, let data = try? JSONEncoder().encode(Stored(listener: listener, slot: slot, picks: built)) {
            try? data.write(to: url, options: .atomic)
        }
    }
}

/// Starts what a card or mood tile stands for.
@MainActor
enum TopPicksPlayer {
    static func open(_ pick: TopPick, app: AppModel) {
        Haptics.shared.play(.tap)
        if pick.kind == .latestRelease, let browseId = pick.browseId {
            let item = ShelfItem(title: pick.title, subtitle: pick.subtitle, thumbnailUrl: pick.images.first, videoId: nil, browseId: browseId)
            BrowseNavigator(app: app).openCard(item, source: QueueSource(title: L10n.topPicksForYou, type: .home))
            return
        }
        let repository = app.repository
        let player = app.player
        Task {
            let songs = (try? await TopPicksBuilder.queue(for: pick, repository: repository)) ?? []
            guard !songs.isEmpty else {
                player.notice = QueueNotice(message: L10n.couldntLoadTracks, symbol: AppSymbol.error)
                return
            }
            _ = player.play(songs, startAt: 0, source: QueueSource(title: L10n.topPicksForYou, type: .home))
        }
    }

    static func play(_ mood: TopPickMood, app: AppModel) {
        open(TopPick(kind: .mood, mood: mood), app: app)
    }
}

// MARK: - Views

/// The Top Picks row: tall cards with an eyebrow over the title (TopPicksShelf.kt).
struct TopPicksShelf: View {
    let picks: [TopPick]
    var listenerName: String?
    let onOpen: (TopPick) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            BrowseSectionHeader(title: L10n.topPicksForYou)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: BrowseMetrics.cardSpacing) {
                    ForEach(picks) { pick in
                        TopPickCard(pick: pick, listenerName: listenerName) { onOpen(pick) }
                    }
                }
                .padding(.horizontal, BrowseMetrics.gutter)
            }
        }
        .padding(.bottom, 22)
    }
}

private struct TopPickCard: View {
    let pick: TopPick
    let listenerName: String?
    let action: () -> Void

    private static let width: CGFloat = 220

    var body: some View {
        let text = cardText
        Button(action: action) {
            VStack(alignment: .leading, spacing: 0) {
                Text(text.eyebrow)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.bottom, 6)
                artwork
                    .frame(width: Self.width, height: Self.width)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                Text(text.title)
                    .font(BrowseFont.title)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .padding(.top, 10)
                if !text.subtitle.isEmpty {
                    Text(text.subtitle)
                        .font(BrowseFont.body)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(width: Self.width, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("topPick")
    }

    @ViewBuilder
    private var artwork: some View {
        switch pick.kind {
        case .mood:
            MoodArtwork(mood: pick.mood ?? .feelGood, large: true)
        case .artistAndSimilar, .featuredArtist:
            // Faces in circles over a wash of the main one.
            ZStack {
                ArtworkImage(pick.images.first, pixels: ArtworkSize.card, cornerRadius: 0)
                    .blur(radius: 30)
                    .overlay(Color.black.opacity(0.25))
                HStack(spacing: -24) {
                    ForEach(Array(pick.images.prefix(3).enumerated()), id: \.offset) { index, image in
                        ArtworkImage(image, pixels: ArtworkSize.card, cornerRadius: 0)
                            .frame(width: index == 0 ? 120 : 76, height: index == 0 ? 120 : 76)
                            .clipShape(Circle())
                            .overlay(Circle().strokeBorder(.white.opacity(0.85), lineWidth: 2))
                            .zIndex(Double(3 - index))
                    }
                }
            }
        default:
            ArtworkImage(pick.images.first, pixels: ArtworkSize.card, cornerRadius: 0)
        }
    }

    private var cardText: (eyebrow: String, title: String, subtitle: String) {
        let artist = pick.artistName ?? ""
        switch pick.kind {
        case .latestRelease:
            return (L10n.topPickNewFrom(artist), pick.title, ShelfLocalization.cardSubtitle(pick.subtitle))
        case .personalStation:
            let first = listenerName?.split(separator: " ").first.map(String.init)
            return (L10n.topPickMadeForYou, first.map(L10n.topPickNamedStation) ?? L10n.topPickYourStation, "")
        case .mood:
            let mood = pick.mood ?? .feelGood
            return (L10n.topPickMoodForYou, mood.title, mood.line)
        case .artistAndSimilar:
            return (L10n.topPickFeaturing(artist), L10n.topPickAndSimilar(artist), "")
        case .featuredArtist:
            return (L10n.topPickFeaturing(artist), pick.title, pick.subtitle)
        case .newReleaseMix:
            return (L10n.topPickMadeForYou, pick.title, pick.subtitle)
        case .discoveryStation:
            return (L10n.topPickMadeForYou, L10n.topPickDiscoveryStation, "")
        }
    }
}

/// A mood's artwork: its colours and symbol.
private struct MoodArtwork: View {
    let mood: TopPickMood
    var large = false

    var body: some View {
        LinearGradient(colors: mood.colors, startPoint: .topLeading, endPoint: .bottomTrailing)
            .overlay(alignment: .bottomLeading) {
                Image(systemName: mood.symbol)
                    .font(.system(size: large ? 64 : 34, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
                    .padding(large ? 20 : 12)
            }
            .overlay(alignment: .topLeading) {
                Text(mood.title)
                    .font(large ? .title2.weight(.bold) : .headline.weight(.bold))
                    .foregroundStyle(.white)
                    .lineLimit(mood.title.contains(" ") ? 2 : 1)
                    .minimumScaleFactor(0.75)
                    .padding(large ? 18 : 12)
            }
    }
}

/// Find Your Mood: the seven mood stations as tiles, after the lead shelf.
struct FindYourMoodShelf: View {
    let onPlay: (TopPickMood) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            BrowseSectionHeader(title: L10n.findYourMood)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: BrowseMetrics.cardSpacing) {
                    ForEach(TopPickMood.allCases, id: \.self) { mood in
                        Button { onPlay(mood) } label: {
                            MoodArtwork(mood: mood)
                                .frame(width: BrowseMetrics.shelfCardWidth, height: BrowseMetrics.shelfCardWidth)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(mood.title)
                    }
                }
                .padding(.horizontal, BrowseMetrics.gutter)
            }
        }
        .padding(.bottom, 22)
    }
}

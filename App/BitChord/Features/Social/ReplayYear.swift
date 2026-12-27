@preconcurrency import AVFoundation
import BitChordCore
import Replay
import StreamResolution
import SwiftUI

// Ports Android 1.10's Replay year story (ui/replay/year/): a button on Home through December that
// opens the year as a run of full-screen cards, each scored by a short clip from a song's best
// part. A smaller telling than Android's: the same cards in the same order, without its motion
// choreography or the share sheet (a screenshot of the summary card does that job).

// MARK: - The plan

/// The cards of the year story, in the order they are told: the small numbers first, then the
/// artist, then the song, then the year month by month, and the summary last.
enum YearSlide: Int, CaseIterable, Hashable {
    case opener, minutes, busiestDay, clock, genres, artistReveal, topArtists
    case songReveal, topSongs, albums, months, discovery, summary

    /// Where the card's palette sits on the colour wheel. Irregular steps: an even walk looks
    /// like a demo.
    var hue: Double {
        let hues: [Double] = [0, 40, 75, 120, 160, 205, 235, 270, 300, 330, 20, 100, 180]
        return hues[rawValue] / 360
    }
}

/// What the clock card says about when someone listens.
enum ListeningPersonality {
    case nightOwl, earlyBird, goldenHour, daytime, allDay

    var title: String {
        switch self {
        case .nightOwl: return L10n.replayYearNightOwl
        case .earlyBird: return L10n.replayYearEarlyBird
        case .goldenHour: return L10n.replayYearGoldenHour
        case .daytime: return L10n.replayYearDaytime
        case .allDay: return L10n.replayYearAllDay
        }
    }

    var detail: String {
        switch self {
        case .nightOwl: return L10n.replayYearNightOwlDetail
        case .earlyBird: return L10n.replayYearEarlyBirdDetail
        case .goldenHour: return L10n.replayYearGoldenHourDetail
        case .daytime: return L10n.replayYearDaytimeDetail
        case .allDay: return L10n.replayYearAllDayDetail
        }
    }

    var symbol: String {
        switch self {
        case .nightOwl: return "moon.stars.fill"
        case .earlyBird: return "sunrise.fill"
        case .goldenHour: return "sunset.fill"
        case .daytime: return "sun.max.fill"
        case .allDay: return "clock.fill"
        }
    }
}

/// Everything the story draws, worked out once when it opens (ReplayYearModel.kt's `ReplayYear`).
/// Each card's song is chosen here so the whole run is planned together: the number one is kept
/// for its own reveal, and neighbouring cards aren't scored by the same track.
struct ReplayYearPlan {
    let data: ReplayYearData
    let personality: ListeningPersonality?
    let slides: [YearSlide]
    let clips: [YearSlide: Song]

    private static let topReserved = 5

    init(_ data: ReplayYearData) {
        self.data = data
        let summary = data.summary
        let personality = Self.personality(summary.hourOfDay)
        self.personality = personality
        let slides = YearSlide.allCases.filter { slide in
            switch slide {
            case .busiestDay: return summary.busiestDay != nil && summary.busiestDayMs > 0
            case .clock: return personality != nil
            case .genres: return !summary.genres.isEmpty
            case .artistReveal: return !summary.artists.isEmpty
            case .topArtists: return summary.artists.count >= 3
            case .songReveal: return !summary.songs.isEmpty
            case .topSongs: return summary.songs.count >= 3
            case .albums: return summary.albums.count >= 3
            case .months: return data.monthTops.count >= 2
            default: return true
            }
        }
        self.slides = slides
        clips = Self.planClips(data, slides: slides)
    }

    /// The year the Home button offers on `today`: only in December, for the year that is ending.
    static func yearShown(today: Date, calendar: Calendar = .current) -> Int? {
        let parts = calendar.dateComponents([.year, .month], from: today)
        guard parts.month == 12, let year = parts.year else { return nil }
        return year
    }

    /// A label only when a stretch of the day clearly leads; anything more even is all day.
    static func personality(_ hours: [Int64]) -> ListeningPersonality? {
        let total = Double(hours.reduce(0, +))
        guard total > 0 else { return nil }
        func share(_ range: ClosedRange<Int>) -> Double {
            Double(range.reduce(Int64(0)) { $0 + ($1 < hours.count ? hours[$1] : 0) }) / total
        }
        let night = share(22...23) + share(0...3)
        if night >= 0.30 { return .nightOwl }
        if share(5...9) >= 0.30 { return .earlyBird }
        if share(17...21) >= 0.40 { return .goldenHour }
        if share(10...16) >= 0.50 { return .daytime }
        return .allDay
    }

    /// The song most played by `artist` (by the lead name of each credit), other than `avoid`.
    static func topSong(_ songs: [ReplayRankedSong], by artist: String, avoid: Set<String>) -> Song? {
        let want = artist.trimmingCharacters(in: .whitespaces).lowercased()
        return songs.first { ranked in
            !avoid.contains(ranked.song.videoId)
                && (replayLeadArtist(of: ranked.song.artist) ?? ranked.song.artist)
                    .trimmingCharacters(in: .whitespaces).lowercased() == want
        }?.song
    }

    private static func planClips(_ data: ReplayYearData, slides: [YearSlide]) -> [YearSlide: Song] {
        let summary = data.summary
        let songs = summary.songs
        let first = songs.first?.song
        let top = Set(songs.prefix(topReserved).map(\.song.videoId))
        var used = Set<String>()
        if let first { used.insert(first.videoId) }
        var planned: [YearSlide: Song] = [:]
        var decided = Set<YearSlide>()

        func claim(_ song: Song?) -> Song? {
            if let song { used.insert(song.videoId) }
            return song
        }
        func set(_ slide: YearSlide, _ song: Song?) {
            decided.insert(slide)
            if let song { planned[slide] = song }
        }
        // An artist whose only song is already taken still gets it, rather than silence.
        func by(_ artist: String?) -> Song? {
            guard let artist else { return nil }
            return topSong(songs, by: artist, avoid: used) ?? topSong(songs, by: artist, avoid: [])
        }
        let rest = songs.dropFirst(topReserved).map(\.song) + songs.dropFirst().prefix(topReserved - 1).reversed().map(\.song)
        func free(_ song: Song?) -> Song? {
            guard let song, !used.contains(song.videoId), !top.contains(song.videoId) else { return nil }
            return song
        }
        func next() -> Song? { claim(rest.first { !used.contains($0.videoId) }) }
        func prefer(_ song: Song?) -> Song? { claim(free(song)) ?? next() }

        set(.songReveal, first)
        set(.summary, first)
        set(.artistReveal, claim(by(summary.artists.first?.title)))
        set(.topArtists, claim(by(summary.artists.dropFirst().first?.title)))
        set(.topSongs, claim(songs.dropFirst().prefix(topReserved - 1).first { !used.contains($0.song.videoId) }?.song))
        if slides.contains(.busiestDay) { set(.busiestDay, prefer(data.busiestDaySong)) }
        if slides.contains(.albums) {
            let album = summary.albums.first?.title
            set(.albums, prefer(songs.first { $0.song.albumName == album && free($0.song) != nil }?.song))
        }
        if slides.contains(.months) {
            set(.months, prefer(data.monthTops.reversed().first { free($0.song.song) != nil }?.song.song))
        }
        for slide in slides where !decided.contains(slide) { set(slide, next()) }
        return planned.filter { slides.contains($0.key) }
    }
}

// MARK: - The soundtrack

/// One short clip per card, from its song's best part, faded in (YearClipPlayer). Played on a
/// player of its own so nothing reaches the queue, the history, next year's Replay or the
/// scrobblers. The app's own music is paused while the story is open.
@MainActor
final class ReplayYearClips {
    private let resolver: StreamResolver
    private var player: AVPlayer?
    private var loader: MusicVideoLoader?
    private var current: String?
    private var fade: Task<Void, Never>?
    private var streams: [String: ResolvedYouTubeStream] = [:]
    private var starts: [String: Int64] = [:]

    var muted = false {
        didSet { player?.volume = muted ? 0 : 1 }
    }

    init(resolver: StreamResolver) {
        self.resolver = resolver
    }

    /// Resolves the clips ahead, so a card's song is ready when it turns.
    func prepare(_ songs: [Song]) async {
        for song in songs {
            _ = await stream(for: song)
            _ = await start(for: song)
        }
    }

    func play(_ song: Song?) async {
        guard let song else {
            stop()
            current = nil
            return
        }
        guard song.videoId != current else { return }
        current = song.videoId
        guard let stream = await stream(for: song), current == song.videoId else { return }
        let startMs = await start(for: song)
        guard current == song.videoId else { return }
        stop()
        let loader = MusicVideoLoader(stream: stream)
        let asset = AVURLAsset(url: loader.assetURL)
        asset.resourceLoader.setDelegate(loader, queue: loader.queue)
        let player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
        player.volume = 0
        self.player = player
        self.loader = loader
        _ = await player.seek(to: CMTime(value: startMs, timescale: 1000))
        guard current == song.videoId, self.player === player else { return }
        player.play()
        fadeIn(player)
    }

    func stop() {
        fade?.cancel()
        fade = nil
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        loader?.cancelAll()
        loader = nil
    }

    private func fadeIn(_ player: AVPlayer) {
        fade?.cancel()
        fade = Task { @MainActor [weak self] in
            for step in 1...12 {
                try? await Task.sleep(for: .milliseconds(60))
                guard let self, !Task.isCancelled, self.player === player else { return }
                player.volume = self.muted ? 0 : Float(step) / 12
            }
        }
    }

    private func stream(for song: Song) async -> ResolvedYouTubeStream? {
        if let known = streams[song.videoId] { return known }
        guard BestPart.isYouTubeId(song.videoId), song.localUri == nil,
              let resolved = try? await resolver.resolve(song.videoId) else { return nil }
        streams[song.videoId] = resolved
        return resolved
    }

    private func start(for song: Song) async -> Int64 {
        if let known = starts[song.videoId] { return known }
        let heat = await BestPartStore.shared.heatmap(for: song.videoId)
        let ms = BestPart.pick(heat, lines: [], durationMs: Int64(song.durationMillis)).startMs
        starts[song.videoId] = ms
        return ms
    }
}

// MARK: - The story

struct ReplayYearStoryView: View {
    let plan: ReplayYearPlan
    let onClose: () -> Void

    @Environment(AppModel.self) private var app
    @State private var index = 0
    @State private var progress: Double = 0
    @State private var muted = false
    @State private var clips: ReplayYearClips?
    @State private var resumeMusic = false

    private static let slideSeconds: Double = 8

    private var summary: ReplaySummary { plan.data.summary }
    private var yearTitle: String { "Replay \(plan.data.year)" }

    var body: some View {
        let slide = plan.slides[index]
        ZStack {
            LinearGradient(
                colors: [
                    Color(hue: slide.hue, saturation: 0.72, brightness: 0.62),
                    Color(hue: (slide.hue + 0.08).truncatingRemainder(dividingBy: 1), saturation: 0.85, brightness: 0.2),
                ],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
            .ignoresSafeArea()
            .animation(.easeInOut(duration: 0.6), value: index)

            card(slide)
                .id(slide)
                .transition(.asymmetric(insertion: .opacity.combined(with: .scale(scale: 0.94)), removal: .opacity))
                .padding(.horizontal, 26)
                .padding(.top, 70)
                .padding(.bottom, 40)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .foregroundStyle(.white)

            // Tap the left third to go back, anywhere else to go on.
            GeometryReader { proxy in
                HStack(spacing: 0) {
                    Color.clear.contentShape(Rectangle())
                        .frame(width: proxy.size.width / 3)
                        .onTapGesture { go(-1) }
                    Color.clear.contentShape(Rectangle())
                        .onTapGesture { go(1) }
                }
            }
        }
        .overlay(alignment: .top) { topBar }
        .preferredColorScheme(.dark)
        .statusBarHidden()
        .task(id: index) { await run(slide) }
        .onAppear {
            resumeMusic = app.player.isPlaying
            if resumeMusic { app.player.pause() }
            let clips = ReplayYearClips(resolver: app.streamResolver)
            self.clips = clips
            let songs = plan.slides.compactMap { plan.clips[$0] }
            Task { await clips.prepare(songs) }
        }
        .onDisappear {
            clips?.stop()
            if resumeMusic { app.player.play() }
        }
    }

    private var topBar: some View {
        VStack(spacing: 10) {
            HStack(spacing: 4) {
                ForEach(plan.slides.indices, id: \.self) { i in
                    GeometryReader { proxy in
                        Capsule().fill(.white.opacity(0.3))
                            .overlay(alignment: .leading) {
                                Capsule().fill(.white)
                                    .frame(width: proxy.size.width * (i < index ? 1 : i == index ? progress : 0))
                            }
                    }
                    .frame(height: 3)
                }
            }
            HStack {
                Text(yearTitle).font(.subheadline.weight(.bold)).foregroundStyle(.white.opacity(0.85))
                Spacer()
                Button {
                    muted.toggle()
                    clips?.muted = muted
                } label: {
                    Image(systemName: muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.body.weight(.semibold))
                        .frame(width: 36, height: 36)
                }
                .accessibilityLabel(muted ? L10n.replayYearUnmute : L10n.replayYearMute)
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.body.weight(.bold))
                        .frame(width: 36, height: 36)
                }
                .accessibilityLabel(L10n.close)
            }
            .foregroundStyle(.white)
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
    }

    private func go(_ delta: Int) {
        let next = index + delta
        guard plan.slides.indices.contains(next) else {
            if delta > 0 { onClose() } else { progress = 0 }
            return
        }
        withAnimation(.easeInOut(duration: 0.35)) { index = next }
    }

    /// Plays the card's clip and runs its timer; the summary waits to be closed.
    private func run(_ slide: YearSlide) async {
        progress = 0
        let song = plan.clips[slide]
        if let clips { Task { await clips.play(song) } }
        let step = 0.05
        while progress < 1 {
            try? await Task.sleep(for: .seconds(step))
            if Task.isCancelled { return }
            progress = min(1, progress + step / Self.slideSeconds)
        }
        if slide != .summary { go(1) }
    }

    // MARK: Cards

    @ViewBuilder
    private func card(_ slide: YearSlide) -> some View {
        switch slide {
        case .opener: opener
        case .minutes: minutes
        case .busiestDay: busiestDay
        case .clock: clock
        case .genres: genres
        case .artistReveal: artistReveal
        case .topArtists: topArtists
        case .songReveal: songReveal
        case .topSongs: topSongs
        case .albums: albums
        case .months: months
        case .discovery: discovery
        case .summary: summaryCard
        }
    }

    private var opener: some View {
        VStack(alignment: .leading, spacing: 10) {
            Spacer()
            Text(L10n.replayYearOpenerStart).font(.title2.weight(.semibold))
            Text(yearTitle).font(.system(size: 56, weight: .heavy)).minimumScaleFactor(0.5).lineLimit(1)
            Text(L10n.replayYearOpenerEnd).font(.title2.weight(.semibold))
            Text(L10n.replayYearOpenerDetail).font(.body).opacity(0.75).padding(.top, 12)
            Spacer()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var minutes: some View {
        let total = Int(summary.totalMs / 60_000)
        let days = Double(summary.totalMs) / 86_400_000
        let hours = Double(summary.totalMs) / 3_600_000
        return VStack(alignment: .leading, spacing: 12) {
            Spacer()
            Text(L10n.replayYearMinutesStart).font(.title3.weight(.semibold))
            Text(total.formatted()).font(.system(size: 72, weight: .heavy)).minimumScaleFactor(0.4).lineLimit(1)
            Text(L10n.replayYearMinutesWord(total)).font(.title2.weight(.bold))
            Group {
                if days >= 1 {
                    Text("\(L10n.replayYearMinutesDaysStart) \(L10n.replayYearMinutesDaysValue(days.formatted(.number.precision(.fractionLength(0...1))))) \(L10n.replayYearMinutesDaysEnd)")
                } else {
                    Text("\(L10n.replayYearMinutesDaysStart) \(L10n.replayYearMinutesHoursValue(hours.formatted(.number.precision(.fractionLength(0...1))))) \(L10n.replayYearMinutesDaysEnd)")
                }
            }
            .font(.title3)
            .opacity(0.8)
            .padding(.top, 8)
            Spacer()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var busiestDay: some View {
        VStack(alignment: .leading, spacing: 12) {
            Spacer()
            Text(L10n.replayYearBusiestStart).font(.title3.weight(.semibold))
            Text(Self.dayTitle(summary.busiestDay)).font(.system(size: 52, weight: .heavy)).minimumScaleFactor(0.5).lineLimit(2)
            Text(L10n.replayYearBusiestMinutes(Int(summary.busiestDayMs / 60_000).formatted()))
                .font(.title3).opacity(0.85)
            if let song = plan.data.busiestDaySong {
                HStack(spacing: 12) {
                    ArtworkImage(song.thumbnailUrl, pixels: ArtworkSize.card, cornerRadius: 8)
                        .frame(width: 56, height: 56)
                    Text(L10n.replayYearBusiestSong(song.title)).font(.headline).lineLimit(2)
                }
                .padding(.top, 14)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var clock: some View {
        let hour = summary.peakHour ?? 0
        return VStack(alignment: .leading, spacing: 12) {
            Spacer()
            Text(L10n.replayYearClockStart).font(.title3.weight(.semibold))
            Text(Self.hourTitle(hour)).font(.system(size: 72, weight: .heavy)).minimumScaleFactor(0.5).lineLimit(1)
            if let personality = plan.personality {
                Label(personality.title, systemImage: personality.symbol)
                    .font(.title2.weight(.bold))
                    .padding(.top, 10)
                Text(personality.detail).font(.body).opacity(0.8)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var genres: some View {
        VStack(alignment: .leading, spacing: 14) {
            Spacer()
            Text(L10n.replayYearGenresStart).font(.title3.weight(.semibold))
            ForEach(Array(summary.genres.prefix(5).enumerated()), id: \.offset) { rank, genre in
                Text(genre.title.capitalized(with: ReplayText.locale))
                    .font(.system(size: rank == 0 ? 46 : 28, weight: rank == 0 ? .heavy : .bold))
                    .opacity(rank == 0 ? 1 : 0.8)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var artistReveal: some View {
        let artist = summary.artists.first
        return VStack(spacing: 16) {
            Spacer()
            Text(L10n.replayYearArtistStart).font(.title3.weight(.semibold)).frame(maxWidth: .infinity, alignment: .leading)
            ArtworkImage(artist?.artworkUrl, pixels: ArtworkSize.card, cornerRadius: 0)
                .frame(width: 220, height: 220)
                .clipShape(Circle())
                .shadow(radius: 20)
            Text(artist?.title ?? "").font(.system(size: 40, weight: .heavy)).multilineTextAlignment(.center)
                .minimumScaleFactor(0.5).lineLimit(2)
            Text(L10n.replayYearMinutesTogether(Int((artist?.ms ?? 0) / 60_000).formatted()))
                .font(.title3).opacity(0.85)
            Spacer()
        }
    }

    private var topArtists: some View {
        VStack(alignment: .leading, spacing: 14) {
            Spacer()
            Text(L10n.replayYearTopArtists).font(.title.weight(.heavy))
            ForEach(Array(summary.artists.prefix(5).enumerated()), id: \.offset) { rank, artist in
                HStack(spacing: 14) {
                    Text("\(rank + 1)").font(.title2.weight(.heavy)).frame(width: 28)
                    ArtworkImage(artist.artworkUrl, pixels: ArtworkSize.card, cornerRadius: 0)
                        .frame(width: 54, height: 54)
                        .clipShape(Circle())
                    VStack(alignment: .leading, spacing: 2) {
                        Text(artist.title).font(.headline).lineLimit(1)
                        Text("\(Int(artist.ms / 60_000).formatted()) \(L10n.replayYearMinutesWord(Int(artist.ms / 60_000)))")
                            .font(.subheadline).opacity(0.75)
                    }
                }
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var songReveal: some View {
        let top = summary.songs.first
        return VStack(spacing: 14) {
            Spacer()
            Text(L10n.replayYearSongStart).font(.title3.weight(.semibold)).frame(maxWidth: .infinity, alignment: .leading)
            ArtworkImage(top?.song.thumbnailUrl, pixels: ArtworkSize.card, cornerRadius: 14)
                .frame(width: 240, height: 240)
                .shadow(radius: 24)
            Text(top?.song.title ?? "").font(.system(size: 34, weight: .heavy)).multilineTextAlignment(.center)
                .minimumScaleFactor(0.5).lineLimit(2)
            Text(top?.song.artist ?? "").font(.title3).opacity(0.85)
            if let top {
                Text(L10n.replayYearPlayedTimes(top.plays, formatted: top.plays.formatted()))
                    .font(.headline).opacity(0.85)
            }
            Spacer()
        }
    }

    private var topSongs: some View {
        VStack(alignment: .leading, spacing: 14) {
            Spacer()
            Text(L10n.replayYearTopSongs).font(.title.weight(.heavy))
            ForEach(Array(summary.songs.dropFirst().prefix(4).enumerated()), id: \.offset) { rank, ranked in
                HStack(spacing: 14) {
                    Text("\(rank + 2)").font(.title2.weight(.heavy)).frame(width: 28)
                    ArtworkImage(ranked.song.thumbnailUrl, pixels: ArtworkSize.card, cornerRadius: 6)
                        .frame(width: 54, height: 54)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(ranked.song.title).font(.headline).lineLimit(1)
                        Text(ranked.song.artist).font(.subheadline).opacity(0.75).lineLimit(1)
                    }
                }
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var albums: some View {
        VStack(alignment: .leading, spacing: 16) {
            Spacer()
            Text(L10n.replayYearAlbums).font(.title.weight(.heavy))
            ForEach(Array(summary.albums.prefix(3).enumerated()), id: \.offset) { rank, album in
                HStack(spacing: 14) {
                    ArtworkImage(album.artworkUrl, pixels: ArtworkSize.card, cornerRadius: 8)
                        .frame(width: rank == 0 ? 96 : 70, height: rank == 0 ? 96 : 70)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(album.title).font(rank == 0 ? .title3.weight(.bold) : .headline).lineLimit(2)
                        Text(album.subtitle ?? "").font(.subheadline).opacity(0.75).lineLimit(1)
                    }
                }
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var months: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .top), count: 3)
        return VStack(alignment: .leading, spacing: 16) {
            Spacer()
            Text(L10n.replayYearMonths).font(.title.weight(.heavy))
            LazyVGrid(columns: columns, alignment: .leading, spacing: 12) {
                ForEach(plan.data.monthTops, id: \.month) { top in
                    VStack(alignment: .leading, spacing: 4) {
                        ArtworkImage(top.song.song.thumbnailUrl, pixels: ArtworkSize.card, cornerRadius: 6)
                            .aspectRatio(1, contentMode: .fit)
                        Text(Self.monthTitle(top.month)).font(.caption.weight(.heavy)).textCase(.uppercase).opacity(0.75)
                        Text(top.song.song.title).font(.caption.weight(.semibold)).lineLimit(1)
                    }
                }
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var discovery: some View {
        VStack(alignment: .leading, spacing: 14) {
            Spacer()
            Text(L10n.replayYearDiscoveryStart).font(.title3.weight(.semibold))
            stat(summary.distinctSongs, L10n.replayYearSongsWord(summary.distinctSongs))
            stat(summary.distinctArtists, L10n.replayYearArtistsWord(summary.distinctArtists))
            stat(summary.distinctAlbums, L10n.replayYearAlbumsWord(summary.distinctAlbums))
            Spacer()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func stat(_ value: Int, _ word: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(value.formatted()).font(.system(size: 54, weight: .heavy)).minimumScaleFactor(0.5).lineLimit(1)
            Text(word).font(.title2.weight(.bold)).opacity(0.85)
        }
    }

    private var summaryCard: some View {
        VStack(alignment: .leading, spacing: 18) {
            Spacer(minLength: 0)
            HStack(spacing: 16) {
                ArtworkImage(summary.artists.first?.artworkUrl ?? summary.songs.first?.song.thumbnailUrl,
                             pixels: ArtworkSize.card, cornerRadius: 0)
                    .frame(width: 96, height: 96)
                    .clipShape(Circle())
                Text(L10n.replayYearSummaryTitle(yearTitle)).font(.system(size: 30, weight: .heavy))
                    .minimumScaleFactor(0.5).lineLimit(2)
            }
            HStack(alignment: .top, spacing: 18) {
                summaryColumn(L10n.replayYearSummaryArtists, summary.artists.prefix(5).map(\.title))
                summaryColumn(L10n.replayYearSummarySongs, summary.songs.prefix(5).map(\.song.title))
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.replayYearSummaryMinutes).font(.caption.weight(.heavy)).textCase(.uppercase).opacity(0.7)
                Text(Int(summary.totalMs / 60_000).formatted()).font(.system(size: 44, weight: .heavy))
            }
            Spacer(minLength: 0)
        }
        .padding(22)
        .background(.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func summaryColumn(_ title: String, _ rows: [String]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption.weight(.heavy)).textCase(.uppercase).opacity(0.7)
            ForEach(Array(rows.enumerated()), id: \.offset) { rank, row in
                Text("\(rank + 1). \(row)").font(.subheadline.weight(.semibold)).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Text

    /// "14 March" for `"2026-03-14"`.
    private static func dayTitle(_ key: String?) -> String {
        guard let key else { return "" }
        let parser = DateFormatter()
        parser.calendar = Calendar(identifier: .gregorian)
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.dateFormat = "yyyy-MM-dd"
        guard let date = parser.date(from: key) else { return key }
        let formatter = DateFormatter()
        formatter.locale = ReplayText.locale
        formatter.setLocalizedDateFormatFromTemplate("dMMMM")
        return formatter.string(from: date)
    }

    /// "22:00", or "10 PM", in the reader's own clock.
    private static func hourTitle(_ hour: Int) -> String {
        var parts = DateComponents()
        parts.hour = hour
        parts.minute = 0
        guard let date = Calendar.current.date(from: parts) else { return "\(hour):00" }
        let formatter = DateFormatter()
        formatter.locale = ReplayText.locale
        formatter.setLocalizedDateFormatFromTemplate("j")
        return formatter.string(from: date)
    }

    /// "Mar" for March.
    private static func monthTitle(_ month: ReplayMonth) -> String {
        let formatter = DateFormatter()
        formatter.locale = ReplayText.locale
        let names = formatter.shortStandaloneMonthSymbols ?? []
        return names.indices.contains(month.month - 1) ? names[month.month - 1] : month.key
    }
}

// MARK: - The way in

/// The Home card that opens the year story: December only, and only once there is a year to tell.
struct ReplayYearHomeButton: View {
    @Environment(AppModel.self) private var app
    @State private var plan: ReplayYearPlan?
    @State private var showing = false

    var body: some View {
        Group {
            if let plan {
                Button { showing = true } label: { label(plan) }
                    .buttonStyle(.plain)
                    .padding(.horizontal, BrowseMetrics.gutter)
                    .padding(.top, 6)
                    .padding(.bottom, 20)
                    .accessibilityIdentifier("home.replayYear")
            }
        }
        .fullScreenCover(isPresented: $showing) {
            if let plan {
                ReplayYearStoryView(plan: plan) { showing = false }
                    .environment(app)
            }
        }
        .task {
            // A moment after Home appears: its first frame is the app opening, and a dozen month
            // files are not worth a dropped frame of it.
            guard let year = ReplayYearPlan.yearShown(today: Date()) else {
                plan = nil
                return
            }
            try? await Task.sleep(for: .milliseconds(900))
            let stats = app.replayStats
            let data = await Task.detached(priority: .utility) { stats.year(year) }.value
            guard !Task.isCancelled else { return }
            plan = data.summary.songs.isEmpty ? nil : ReplayYearPlan(data)
        }
    }

    private func label(_ plan: ReplayYearPlan) -> some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.replayYearOpen(String(plan.data.year)))
                    .font(.title3.weight(.heavy))
                    .lineLimit(2)
                Text(L10n.replayYearOpenerDetail)
                    .font(.subheadline)
                    .opacity(0.85)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            ArtworkImage(plan.data.summary.artists.first?.artworkUrl ?? plan.data.summary.songs.first?.song.thumbnailUrl,
                         pixels: ArtworkSize.card, cornerRadius: 0)
                .frame(width: 64, height: 64)
                .clipShape(Circle())
                .overlay(Circle().strokeBorder(.white.opacity(0.8), lineWidth: 2))
        }
        .foregroundStyle(.white)
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            LinearGradient(colors: [Color(hue: 0.92, saturation: 0.75, brightness: 0.85),
                                    Color(hue: 0.72, saturation: 0.8, brightness: 0.55)],
                           startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 20, style: .continuous)
        )
        .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

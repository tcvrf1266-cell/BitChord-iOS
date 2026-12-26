import BitChordCore
import Foundation
import InnerTube
import Replay
import Sources

/// Where a request stands, as the sheet shows it.
struct AIPlaylistProgress: Equatable, Sendable {
    /// The try under way.
    var attempt: AIPlaylistAttempt
    /// Its place among the tries planned, from 1.
    var number: Int
    var planned: Int
    /// Songs the AI has written so far, of the `asked`.
    var named = 0
    var asked: Int
    /// Whether the AI is still writing.
    var writing = true
    /// Suggestions looked up on YouTube Music so far, and how many were there.
    var checked = 0
    var found = 0
    /// Songs the playlist needs.
    var wanted: Int
    /// Earlier tries that failed, oldest first: "Gemini · gemini-pro-latest: busy".
    var failures: [String] = []

    /// Writing counts for half the bar and finding the songs for the rest, measured against what
    /// the playlist needs: the lookups stop once it is full.
    var fraction: Double {
        let written = writing ? min(Double(named) / Double(max(asked, 1)), 1) : 1
        return min(0.05 + 0.5 * written + 0.45 * min(Double(found) / Double(max(wanted, 1)), 1), 1)
    }
}

/// Turns a request into YouTube Music songs: asks the AI, finds each suggestion on YouTube Music
/// while the AI is still writing (six searches at a time, in the AI's order), and keeps as many as
/// the size asks for. A try that fails goes on to the next model or AI in the plan
/// (``AIPlaylistAccounts/plan()``).
struct AIPlaylistBuilder: Sendable {
    /// How long one suggestion's searches may take before it counts as not found: a search that
    /// hangs must not hold the playlist.
    static let matchTimeout: Duration = .seconds(20)
    /// Searches at a time: the lookups were four at a time and took 4.3 s for 30 songs.
    static let matchConcurrency = 6

    struct Outcome: Sendable {
        var draft: AIPlaylistDraft
        var songs: [Song]
        /// Suggestions that matched nothing on YouTube Music.
        var missed: [AISuggestedTrack]
        /// The try that made it.
        var attempt: AIPlaylistAttempt
    }

    let repository: YTMusicRepository
    var client = AIPlaylistClient()

    /// The playlist from the first try in `plan` that answers. A failure that another model or AI
    /// could get past (busy, too slow, out of credit, an unknown model) moves on, noted in the
    /// progress; one none could (a refusal, no connection) ends the request. A try refused for the
    /// quick-thinking setting is asked once more without it.
    func build(
        prompt: String,
        size: AIPlaylistSize,
        taste: AITasteProfile?,
        plan: [AIPlaylistAttempt],
        keys: [AIProvider: String],
        fast: Bool,
        progress: @escaping @Sendable (AIPlaylistProgress) async -> Void
    ) async throws -> Outcome {
        guard let firstTry = plan.first else { throw AIPlaylistError.noKey(.gemini) }
        var failures: [String] = []
        var skipped = Set<AIProvider>()
        var lastError = AIPlaylistError.noKey(firstTry.provider)
        for (index, attempt) in plan.enumerated() where !skipped.contains(attempt.provider) {
            guard let key = keys[attempt.provider] else {
                skipped.insert(attempt.provider)
                continue
            }
            try Task.checkCancellation()
            let start = AIPlaylistProgress(attempt: attempt, number: index + 1, planned: plan.count, asked: size.songsToAsk,
                                           wanted: size.songsWanted, failures: failures)
            var quick = fast
            while true {
                do {
                    // The tries after this one, for the top-up rounds to fall back on when this
                    // model gets busy part way (Gemini answered 503 on round 3 or 4 twice on
                    // 2026-12-12, and the playlist stopped at 118 and 65 of 200).
                    let fallbacks: [(AIPlaylistAttempt, String)] = plan.dropFirst(index + 1).compactMap { later in
                        guard !skipped.contains(later.provider), let laterKey = keys[later.provider] else { return nil }
                        return (later, laterKey)
                    }
                    return try await run(attempt, key: key, prompt: prompt, size: size, taste: taste, fast: quick,
                                         fallbacks: fallbacks, start: start, progress: progress)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    if Task.isCancelled { throw CancellationError() }
                    let failure = AIPlaylistError.from(error, stall: quick ? AIPlaylistClient.fastStallTimeout : AIPlaylistClient.stallTimeout)
                    if quick, case .http(400, _) = failure {
                        // Most likely the quick-thinking setting, which not every model takes.
                        TrackLog.w("AIPlaylist", "\(attempt.label) refused the request (\(failure.localizedDescription)); asking without quick thinking", about: nil)
                        quick = false
                        continue
                    }
                    lastError = failure
                    failures.append("\(attempt.label): \(failure.shortReason)")
                    let next = failure.next(for: attempt.provider)
                    TrackLog.w("AIPlaylist", "\(attempt.label) failed (\(failure.localizedDescription)); next: \(next)", about: nil)
                    switch next {
                    case .stop: throw failure
                    case .nextProvider: skipped.insert(attempt.provider)
                    case .nextModel: break
                    }
                }
                break
            }
        }
        throw lastError
    }

    /// One try: the AI's answer, looked up on YouTube Music as it arrives.
    private func run(
        _ attempt: AIPlaylistAttempt,
        key: String,
        prompt: String,
        size: AIPlaylistSize,
        taste: AITasteProfile?,
        fast: Bool,
        fallbacks: [(AIPlaylistAttempt, String)] = [],
        start: AIPlaylistProgress,
        progress: @escaping @Sendable (AIPlaylistProgress) async -> Void
    ) async throws -> Outcome {
        let reporter = AIProgressReporter(start, sink: progress)
        await reporter.update { _ in }
        let repository = repository
        let queue = AIMatchQueue(limit: Self.matchConcurrency, size: size, match: { track in
            await Self.match(track, repository: repository)
        }, onChange: { checked, found in
            await reporter.update { $0.checked = checked; $0.found = found }
        })
        let matching = ContinuousClock.now
        do {
            let draft = try await client.draft(
                provider: attempt.provider, key: key, model: attempt.model,
                system: AIPlaylistPrompt.system,
                user: AIPlaylistPrompt.user(prompt: prompt, size: size, taste: taste),
                wanted: size.songsWanted, fast: fast,
                onProgress: { named in await reporter.update { $0.named = named } },
                onTrack: { track in await queue.add(track) },
                stopEarly: { await queue.isSatisfied }
            )
            // Any song the streamed reading missed (it reads whole objects only) is looked up too.
            for track in draft.tracks { await queue.add(track) }
            await reporter.update { $0.writing = false; $0.named = max($0.named, draft.tracks.count) }
            try await settle(queue)
            var named = draft.tracks
            // Short of the size (asked for 200, an answer of 10 was taken as the playlist): ask the
            // same AI for the rest, a batch at a time, listing what is already in. Stops when full,
            // when a round finds nothing new, or after a few rounds; a later round that fails
            // keeps what the earlier ones found.
            var round = 1
            // Who the top-ups ask: this try's model first, then the later tries in the plan.
            var askers: [(AIPlaylistAttempt, String)] = [(attempt, key)] + fallbacks
            var retries = 0
            var barren = 0
            while round < Self.maxRounds, let next = askers.first {
                let (asker, askerKey) = next
                if await queue.isSatisfied { break }
                let found = await queue.result().songs
                let needed = size.songsStillNeeded(after: Self.unique(found))
                guard needed > 0 else { break }
                let ask = min(needed + max(3, needed / 4), AIPlaylistPrompt.maxPerRound)
                TrackLog.i("AIPlaylist", "round \(round + 1): \(found.count) songs so far, asking \(asker.label) for \(ask) more", about: nil)
                let before = found.count
                do {
                    let more = try await client.draft(
                        provider: asker.provider, key: askerKey, model: asker.model,
                        system: AIPlaylistPrompt.system,
                        user: AIPlaylistPrompt.user(prompt: prompt, size: size, taste: taste, more: ask, already: named),
                        wanted: ask, fast: fast && asker.provider == attempt.provider,
                        onProgress: { _ in },
                        onTrack: { track in await queue.add(track) },
                        stopEarly: { await queue.isSatisfied }
                    )
                    for track in more.tracks { await queue.add(track) }
                    named += more.tracks
                    try await settle(queue)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    if Task.isCancelled { throw CancellationError() }
                    let failure = AIPlaylistError.from(error, stall: AIPlaylistClient.fastStallTimeout)
                    // Busy is usually a spike of seconds: the same model once more after a pause,
                    // then the next one in the plan. Anything else goes straight to the next.
                    if case .unavailable = failure, retries < Self.busyRetries {
                        retries += 1
                        TrackLog.w("AIPlaylist", "round \(round + 1) failed (\(failure.localizedDescription)); "
                                   + "asking \(asker.label) again in \(Int(Self.busyPause.components.seconds)) s", about: nil)
                        try await Task.sleep(for: Self.busyPause)
                        continue
                    }
                    // A per-minute limit (Groq's tokens per minute) says how long to wait: a few
                    // seconds, after which the same model answers again. Waiting keeps the playlist
                    // from the AI the listener chose rather than handing its last rounds to another.
                    if case .rateLimited(let detail) = failure, retries < Self.limitRetries,
                       let wait = Self.waitHint(detail), wait <= Self.longestLimitWait {
                        retries += 1
                        TrackLog.w("AIPlaylist", "round \(round + 1) hit \(asker.label)'s per-minute limit; "
                                   + "asking it again in \(Int(wait.components.seconds) + 1) s", about: nil)
                        try await Task.sleep(for: wait + .seconds(1))
                        continue
                    }
                    retries = 0
                    askers.removeFirst()
                    TrackLog.w("AIPlaylist", "round \(round + 1) failed (\(failure.localizedDescription)); keeping \(before) songs, "
                               + (askers.first.map { "going on with \($0.0.label)" } ?? "no other AI left to ask"), about: nil)
                    continue
                }
                retries = 0
                let after = await queue.result().songs.count
                round += 1
                if after <= before {
                    // A model that has run out of ideas: the next one may still have some.
                    barren += 1
                    askers.removeFirst()
                    TrackLog.w("AIPlaylist", "round \(round) found nothing new at \(before) songs; "
                               + (askers.first.map { "going on with \($0.0.label)" } ?? "stopping"), about: nil)
                    if barren >= 2 { break }
                }
            }
            try Task.checkCancellation()
            let result = await queue.result()
            let songs = size.fit(Self.unique(result.songs))
            TrackLog.i("AIPlaylist", "matched \(result.found) of \(result.checked) looked up (\(named.count) suggested in \(round) round(s)) "
                       + "in \(TrackLog.ms(since: matching))ms from the first word; kept \(songs.count) of \(size.songsWanted) wanted; missed: "
                       + result.missed.prefix(5).map { "\($0.title) — \($0.artist)" }.joined(separator: "; "), about: nil)
            guard !songs.isEmpty else { throw AIPlaylistError.nothingFound }
            var whole = draft
            whole.tracks = named
            return Outcome(draft: whole, songs: songs, missed: result.missed, attempt: attempt)
        } catch {
            await queue.cancel()
            throw error
        }
    }

    /// Rounds of asking for one playlist: the first answer and up to this many minus one top-ups.
    /// 200 songs at 60 a round, with misses, take five or six.
    static let maxRounds = 10
    /// How often a busy model is asked again in one round, and the pause before each.
    static let busyRetries = 1
    /// Per-minute limit waits in a row for one model before the next one in the plan is asked.
    static let limitRetries = 3
    static let longestLimitWait: Duration = .seconds(30)

    /// The wait a rate-limit message names: "Please try again in 7.48s", "retry in 1m2.5s",
    /// "Please retry in 30s". Nil when it names none.
    static func waitHint(_ message: String) -> Duration? {
        let pattern = #"(?:try again|retry) in (?:(\d+)m)?(\d+(?:\.\d+)?)s"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let hit = regex.firstMatch(in: message, range: NSRange(message.startIndex..., in: message)) else { return nil }
        func group(_ index: Int) -> Double? {
            guard let range = Range(hit.range(at: index), in: message) else { return nil }
            return Double(message[range])
        }
        let seconds = (group(1) ?? 0) * 60 + (group(2) ?? 0)
        return seconds > 0 ? .milliseconds(Int((seconds * 1_000).rounded(.up))) : nil
    }
    static let busyPause: Duration = .seconds(4)

    private func settle(_ queue: AIMatchQueue) async throws {
        await withTaskCancellationHandler {
            await queue.settle()
        } onCancel: {
            Task { await queue.cancel() }
        }
        try Task.checkCancellation()
    }

    /// The YouTube Music song that is `track`: the best candidate by title and artist. A search's
    /// first song is taken only when it is by the same artist: an AI can name a song that doesn't
    /// exist, and an unrelated song is worse than a gap.
    static func match(_ track: AISuggestedTrack, repository: YTMusicRepository) async -> Song? {
        let target = TrackMatcher.Target(track.title, track.artist)
        var queries = TrackMatcher.queries(target)
        if queries.isEmpty { queries = [[track.title, track.artist].filter { !$0.isEmpty }.joined(separator: " ")] }
        for query in queries {
            if Task.isCancelled { return nil }
            guard let results = try? await repository.search(query: query, filter: .songs) else { continue }
            let candidates: [Song] = results.compactMap { result in
                if case let .track(song) = result { return song }
                return nil
            }
            if let best = TrackMatcher.best(candidates, target) { return best }
            if let first = candidates.first, !track.artist.isEmpty, TrackMatcher.sharesArtist(track.artist, first.artist) {
                return first
            }
        }
        return nil
    }

    /// `songs` in order with any repeat of a video id dropped.
    static func unique(_ songs: [Song]) -> [Song] {
        var seen = Set<String>()
        return songs.filter { seen.insert($0.videoId).inserted }
    }
}

/// Holds a try's progress and hands each change to the sheet.
private actor AIProgressReporter {
    private var snapshot: AIPlaylistProgress
    private let sink: @Sendable (AIPlaylistProgress) async -> Void

    init(_ start: AIPlaylistProgress, sink: @escaping @Sendable (AIPlaylistProgress) async -> Void) {
        snapshot = start
        self.sink = sink
    }

    func update(_ change: @Sendable (inout AIPlaylistProgress) -> Void) async {
        change(&snapshot)
        await sink(snapshot)
    }
}

/// Looks the AI's suggestions up on YouTube Music as they arrive: a few at a time, in the AI's
/// order, each song once. Stops searching as soon as the songs answered so far, in order, fill the
/// playlist: the rest are never needed.
actor AIMatchQueue {
    private enum Answer {
        case found(Song)
        case missed
    }

    private let limit: Int
    private let size: AIPlaylistSize
    private let match: @Sendable (AISuggestedTrack) async -> Song?
    private let onChange: @Sendable (_ checked: Int, _ found: Int) async -> Void
    private var keys: [String] = []
    private var tracks: [String: AISuggestedTrack] = [:]
    private var answers: [String: Answer] = [:]
    private var started = 0
    private var running = 0
    private var found = 0
    private var tasks: [Task<Void, Never>] = []
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var cancelled = false
    /// The playlist is full: nothing more is looked up.
    private(set) var isSatisfied = false

    init(limit: Int, size: AIPlaylistSize,
         match: @escaping @Sendable (AISuggestedTrack) async -> Song?,
         onChange: @escaping @Sendable (_ checked: Int, _ found: Int) async -> Void) {
        self.limit = max(limit, 1)
        self.size = size
        self.match = match
        self.onChange = onChange
    }

    /// The same song however the AI spelled its case or spacing.
    static func key(_ track: AISuggestedTrack) -> String {
        let title = track.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let artist = track.artist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return "\(title)|\(artist)"
    }

    func add(_ track: AISuggestedTrack) {
        guard !cancelled, !isSatisfied, !track.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let key = Self.key(track)
        guard tracks[key] == nil else { return }
        tracks[key] = track
        keys.append(key)
        pump()
    }

    private func pump() {
        while !cancelled, !isSatisfied, running < limit, started < keys.count {
            let key = keys[started]
            started += 1
            running += 1
            guard let track = tracks[key] else { continue }
            let match = match
            tasks.append(Task {
                let song = await withDeadline(AIPlaylistBuilder.matchTimeout) { await match(track) }
                await self.finish(key, song)
            })
        }
    }

    private func finish(_ key: String, _ song: Song?) async {
        running -= 1
        // A lookup cut short once the playlist was full says nothing about its song.
        guard !cancelled, !(isSatisfied && song == nil) else { return }
        answers[key] = song.map(Answer.found) ?? .missed
        if song != nil { found += 1 }
        if !isSatisfied, size.isSatisfied(by: settledSongs()) {
            isSatisfied = true
            for task in tasks { task.cancel() }
        }
        pump()
        wake()
        await onChange(answers.count, found)
    }

    /// The songs found for the suggestions answered so far in the AI's order, up to the first one
    /// still being looked up, without repeats.
    private func settledSongs() -> [Song] {
        var songs: [Song] = []
        var seen = Set<String>()
        for key in keys {
            guard let answer = answers[key] else { break }
            if case .found(let song) = answer, seen.insert(song.videoId).inserted { songs.append(song) }
        }
        return songs
    }

    /// Returns once the playlist is full, every suggestion is answered, or the queue is cancelled.
    func settle() async {
        while !cancelled, !isSatisfied, answers.count < keys.count {
            await withCheckedContinuation { waiters.append($0) }
        }
    }

    func cancel() {
        cancelled = true
        for task in tasks { task.cancel() }
        wake()
    }

    private func wake() {
        let woken = waiters
        waiters = []
        for waiter in woken { waiter.resume() }
    }

    /// The songs found in the AI's order, the suggestions not found, and the counts.
    func result() -> (songs: [Song], missed: [AISuggestedTrack], checked: Int, found: Int) {
        var songs: [Song] = []
        var missed: [AISuggestedTrack] = []
        for key in keys {
            switch answers[key] {
            case .found(let song)?: songs.append(song)
            case .missed?: if let track = tracks[key] { missed.append(track) }
            case nil: break
            }
        }
        return (songs, missed, answers.count, found)
    }
}

/// The listener's taste, from what this device recorded (Replay) and the account's liked songs.
enum AITasteReader {
    static let artists = 15
    static let recentArtists = 10
    static let genres = 8
    static let songs = 20
    static let liked = 25

    @MainActor
    static func read(app: AppModel) async -> AITasteProfile {
        let stats = app.replayStats
        // Merging the month files is disk work: off the main thread.
        let (allTime, month) = await Task.detached(priority: .userInitiated) {
            (stats.summary(for: .allTime), stats.summary(for: .thisMonth))
        }.value
        var liked: [Song] = []
        if app.accounts.isSignedIn {
            liked = (try? await app.repository.browseSongs(browseId: YTMusicRepository.likedMusicBrowseId).songs) ?? []
        }
        return profile(allTime: allTime, month: month, liked: liked)
    }

    static func profile(allTime: ReplaySummary, month: ReplaySummary, liked: [Song]) -> AITasteProfile {
        func line(_ song: Song) -> String { song.artist.isEmpty ? song.title : "\(song.title) — \(song.artist)" }
        let top = allTime.artists.prefix(Self.artists).map(\.title)
        return AITasteProfile(
            topArtists: top,
            recentArtists: month.artists.prefix(Self.recentArtists).map(\.title).filter { !top.contains($0) },
            topGenres: allTime.genres.prefix(Self.genres).map(\.title),
            topSongs: allTime.songs.prefix(Self.songs).map { line($0.song) },
            likedSongs: liked.prefix(Self.liked).map(line)
        )
    }
}

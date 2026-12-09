import BitChordCore
import Foundation
import InnerTube
import Replay
import Sources

/// Turns a request into YouTube Music songs: asks the AI, finds each suggestion on YouTube Music
/// (four searches at a time, in the AI's order), and keeps as many as the size asks for.
struct AIPlaylistBuilder: Sendable {
    enum Progress: Sendable, Equatable {
        /// The AI is writing: `named` songs so far of the `of` asked for.
        case asking(named: Int, of: Int)
        /// `done` suggestions looked up on YouTube Music, `found` of them there.
        case matching(done: Int, found: Int, of: Int)
    }

    /// How long one suggestion's searches may take before it counts as not found: a search that
    /// hangs must not hold the playlist.
    static let matchTimeout: Duration = .seconds(20)

    struct Outcome: Sendable {
        var draft: AIPlaylistDraft
        var songs: [Song]
        /// Suggestions that matched nothing on YouTube Music.
        var missed: [AISuggestedTrack]
    }

    let repository: YTMusicRepository
    var client = AIPlaylistClient()

    func build(
        prompt: String,
        size: AIPlaylistSize,
        taste: AITasteProfile?,
        provider: AIProvider,
        key: String,
        model: String,
        progress: @escaping @Sendable (Progress) async -> Void
    ) async throws -> Outcome {
        let asked = size.songsToAsk
        await progress(.asking(named: 0, of: asked))
        let draft = try await client.draft(provider: provider, key: key, model: model,
                                           system: AIPlaylistPrompt.system,
                                           user: AIPlaylistPrompt.user(prompt: prompt, size: size, taste: taste),
                                           wanted: size.songsWanted) { named in
            await progress(.asking(named: named, of: asked))
        }
        let tracks = draft.tracks
        let repository = repository
        let matching = ContinuousClock.now
        var matched = [Song?](repeating: nil, count: tracks.count)
        var finished = [Bool](repeating: false, count: tracks.count)
        var done = 0
        var found = 0
        await progress(.matching(done: 0, found: 0, of: tracks.count))
        await withTaskGroup(of: (Int, Song?).self) { group in
            var next = 0
            var settled = 0
            func enqueue() {
                guard next < tracks.count else { return }
                let index = next
                let track = tracks[index]
                next += 1
                group.addTask {
                    (index, await withDeadline(Self.matchTimeout) { await Self.match(track, repository: repository) })
                }
            }
            for _ in 0..<4 { enqueue() }
            for await (index, song) in group {
                matched[index] = song
                finished[index] = true
                done += 1
                if song != nil { found += 1 }
                await progress(.matching(done: done, found: found, of: tracks.count))
                // Once the suggestions answered so far, in order, already fill the playlist, the
                // rest needn't be searched.
                while settled < tracks.count, finished[settled] { settled += 1 }
                if size.isSatisfied(by: Self.unique(matched[0..<settled].compactMap { $0 })) {
                    group.cancelAll()
                    break
                }
                enqueue()
            }
        }
        let songs = size.fit(Self.unique(matched.compactMap { $0 }))
        let missed = tracks.indices.filter { finished[$0] && matched[$0] == nil }.map { tracks[$0] }
        TrackLog.i("AIPlaylist", "matched \(found) of \(done) looked up (\(tracks.count) suggested) in \(TrackLog.ms(since: matching))ms; "
                   + "kept \(songs.count); missed: \(missed.prefix(5).map { "\($0.title) — \($0.artist)" }.joined(separator: "; "))", about: nil)
        guard !songs.isEmpty else { throw AIPlaylistError.nothingFound }
        return Outcome(draft: draft, songs: songs, missed: missed)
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

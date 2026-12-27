import BitChordCore
import Foundation
import InnerTube
import PlaybackQueue

/// "Play X": Android's `MEDIA_PLAY_FROM_SEARCH` as MainActivity serves it (MusicLink.consume and the
/// `LinkRequest.Search(play = true)` / `LinkRequest.Resume` branches).
@MainActor
enum VoicePlayback {
    typealias SongSearch = @MainActor (String) async -> [Song]

    /// A spoken request is an instruction, so the best match starts playing (and AutoPlay carries
    /// on from it) rather than a list waiting on a phone in a pocket. If nothing matches, the
    /// results are a better answer than silence, so the app opens its search on the words. With
    /// nothing named ("play music"), what was playing carries on.
    static func play(request: String?, player: PlayerController, router: AppRouter, search: SongSearch) async -> SystemPlayOutcome {
        let query = request?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if query.isEmpty {
            // A cold start has already restored last session's queue (SystemAppAccess); this
            // covers a player that was emptied since.
            if player.currentSong == nil { _ = player.restore() }
            guard player.currentSong != nil else { return .nothingToPlay }
            player.play()
            return .resumed
        }
        let found = await search(query)
        if let top = found.first {
            // The runners-up tell a misheard title from a search that ranked the wrong song first.
            let others = found.dropFirst().prefix(3).map(described).joined(separator: ", ")
            TrackLog.d("Voice", "request '\(query)': playing \(described(top)), first of \(found.count) songs\(others.isEmpty ? "" : "; next \(others)")", about: top.videoId)
            player.playSong(top, source: QueueSource(title: L10n.search, type: .search))
            return .playing
        }
        TrackLog.d("Voice", "request '\(query)': no song matched; showing the search", about: nil)
        router.handle(.search(query: query, play: false), player: player) { _ in nil }
        return .showedSearch
    }

    /// The album and length tell two recordings of one song apart.
    private static func described(_ song: Song) -> String {
        let recording = [song.albumName, song.durationText].compactMap { $0 }.joined(separator: ", ")
        return "'\(song.title)' by \(song.artist)\(recording.isEmpty ? "" : " (\(recording))")"
    }

    /// Songs only, the way MainActivity searches for a spoken request (`SearchFilter.SONGS`). Unlike
    /// Android, the song that is exactly what was asked goes before whatever YouTube put first: see
    /// ``SongMatch/spokenChoice(for:in:)``.
    static func searchSongs(_ repository: YTMusicRepository) -> SongSearch {
        { query in
            var matches = (try? await repository.songMatches(query: query)) ?? []
            if let choice = SongMatch.spokenChoice(for: query, in: matches), choice > 0 {
                let first = matches[0], chosen = matches.remove(at: choice)
                matches.insert(chosen, at: 0)
                func plays(_ match: SongMatch) -> String { match.plays.map { "\($0) plays" } ?? "no count" }
                TrackLog.d("Voice", "request '\(query)': taking \(described(chosen.song)), \(plays(chosen)), number \(choice + 1) in YouTube's answer, over its first, \(described(first.song)), \(plays(first))", about: chosen.song.videoId)
            }
            return matches.map(\.song)
        }
    }
}

import BitChordCore
import Foundation
import Lyrics
import Observation

/// How late the lyrics show, for whichever song: the listener's delay for every song plus the
/// song's own (``SongLyricDelays``). Everything that places lyric times on the playback clock asks
/// here with the song it means: the panel, the strip, a tap on a line, the best part and Automix,
/// which asks once for each of its two songs. Karaoke reads no lyric times.
@MainActor
@Observable
final class LyricsDelay {
    @ObservationIgnored private let settings: AppSettings
    /// Which recording of a track plays, or nil when there is no telling.
    @ObservationIgnored var playingCopy: @MainActor (_ videoId: String) -> SongLyricDelays.Copy? = { _ in nil }
    /// How far apart a track's two copies were measured since the app opened: kept here too, for a
    /// delay set after the swap.
    @ObservationIgnored private var shifts: [String: Int] = [:]
    /// The stored text last read, so a frame doesn't parse it again.
    @ObservationIgnored private var parsed: (json: String, delays: SongLyricDelays) = ("", SongLyricDelays())

    init(settings: AppSettings) {
        self.settings = settings
    }

    /// The song's own delay with the lyrics of `source` (nil: the file's own words).
    func songMs(videoId: String, source: Lyrics.LyricsSource?) -> Int {
        guard delays.entry(videoId: videoId, source: Self.name(source)) != nil else { return 0 }
        return delays.delayMs(videoId: videoId, source: Self.name(source), playing: playingCopy(videoId))
    }

    /// Both delays together: what every reader applies.
    func totalMs(videoId: String?, source: Lyrics.LyricsSource?) -> Int {
        settings.lyricsOffsetMs + (videoId.map { songMs(videoId: $0, source: source) } ?? 0)
    }

    func setSong(_ ms: Int, videoId: String, source: Lyrics.LyricsSource?) {
        var changed = delays
        changed.set(ms, videoId: videoId, source: Self.name(source), playing: playingCopy(videoId), shift: shifts[videoId],
                    at: Int(Date().timeIntervalSince1970))
        store(changed)
    }

    /// The add-on's copy was found to hold the same music `shiftMs` later than YouTube's.
    func copiesMeasured(videoId: String, shiftMs: Int) {
        shifts[videoId] = shiftMs
        var changed = delays
        changed.setShift(shiftMs, videoId: videoId)
        guard changed != delays else { return }
        DebugLog.i("Lyrics", "delay \(videoId): the add-on's copy is \(shiftMs) ms later than YouTube's, so its delay there moves as much")
        store(changed)
    }

    /// How far (seconds) the copy playing runs ahead of YouTube's upload, whose picture a music
    /// video shows: 0 on YouTube's own sound, or when the two were never measured.
    func leadOverYouTube(videoId: String) -> Double {
        guard let shift = shifts[videoId], playingCopy(videoId) == .addon else { return 0 }
        return Double(shift) / 1_000
    }

    /// Both delays as the log tells them, once the listener is done setting them.
    func log(videoId: String, source: Lyrics.LyricsSource?) {
        DebugLog.i("Lyrics", "delay \(videoId): this song \(songMs(videoId: videoId, source: source)) ms with \(Self.name(source))"
            + " on \(playingCopy(videoId)?.rawValue ?? "an unknown copy"), every song \(settings.lyricsOffsetMs) ms")
    }

    private var delays: SongLyricDelays {
        let json = settings.songLyricsOffsets
        if parsed.json != json { parsed = (json, SongLyricDelays(json: json)) }
        return parsed.delays
    }

    private func store(_ changed: SongLyricDelays) {
        let json = changed.json
        if json != settings.songLyricsOffsets { settings.songLyricsOffsets = json }
    }

    private static func name(_ source: Lyrics.LyricsSource?) -> String { source?.rawValue ?? SongLyricDelays.ownLyrics }
}

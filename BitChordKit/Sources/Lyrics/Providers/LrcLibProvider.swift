import BitChordCore
import Foundation

/// Lyrics from LRCLIB — a free, key-less, community lyrics database.
///
/// Two calls: an exact `get` keyed on artist + title + duration, and a fuzzy `search` when
/// that misses or lacks word-level timing (YouTube Music titles carry "(From ...)" and
/// "| Official Video" noise that the exact endpoint won't match). Uses `hasWordSync` +
/// `lyricsfile` for word-by-word sync when published, falling back to `[mm:ss.xx]` LRC.
public struct LrcLibProvider: LyricsProvider {
    private static let base = "https://lrclib.net/api"
    /// Android sends these through the shared stream client, not the short lyrics deadline.
    private static let deadline: TimeInterval = 20
    /// Maximum duration offset (seconds) allowed when upgrading a line-synced exact hit to a search word-synced hit.
    private static let wordUpgradeToleranceSec = 2.0
    /// How far a record's length may be from the song's for its times to be used. Measured on LRCLIB
    /// (27 Dec 2026, 30 songs): up to 8 s apart two in three records keep within 2 s of each other,
    /// past that about half, and by tens of seconds when they don't.
    static let timingToleranceSec = 8.0

    private let http: LyricsHTTP

    public init(session: URLSession = BitChordHTTP.session) {
        http = LyricsHTTP(session: session)
    }

    public func lyrics(for request: LyricsProviderRequest) async throws -> LyricsProviderAnswer? {
        try await lyrics(title: request.title, artist: request.artist, durationMs: request.durationMs)?.answer
    }

    /// Synced lyrics for a track, preferring word-synced `lyricsfile` records over line-synced LRC.
    public func lyrics(title: String, artist: String, durationMs: Int) async throws -> [LyricLine]? {
        let cleanTitle = Self.clean(title)
        let cleanArtist = Self.clean(artist)
        let seconds = durationMs / 1000
        let wanted = RecordingName(title: cleanTitle, artist: cleanArtist)

        if let exact = await exactMatch(cleanTitle, cleanArtist, seconds) {
            if exact.contains(where: \.isWordSynced) {
                return exact
            }
            if let wordUpgrade = await bestSearchHit(cleanTitle, cleanArtist, seconds, wanted: wanted, maxWordUpgradeDistance: Self.wordUpgradeToleranceSec),
               wordUpgrade.contains(where: \.isWordSynced) {
                DebugLog.d("Lyrics", "LRCLIB: exact record has lines only; using a search hit's word timings")
                return wordUpgrade
            }
            return exact
        }
        return await bestSearchHit(cleanTitle, cleanArtist, seconds, wanted: wanted)
    }

    private func exactMatch(_ title: String, _ artist: String, _ seconds: Int) async -> [LyricLine]? {
        let url = LyricsURL.make(Self.base + "/get", [
            ("track_name", title), ("artist_name", artist), ("duration", String(seconds)),
        ])
        guard let body = await get(url) else { return nil }
        return Self.lines(inExactAnswer: body)
    }

    /// Fuzzy fallback: this song's records only, and of those the ones timed on a recording as long
    /// as this one, word-synced first, then closest in length. When every record is of another cut
    /// or take, the closest one's words are given without their times.
    private func bestSearchHit(
        _ title: String,
        _ artist: String,
        _ seconds: Int,
        wanted: RecordingName,
        maxWordUpgradeDistance: Double? = nil
    ) async -> [LyricLine]? {
        let url = LyricsURL.make(Self.base + "/search", [("track_name", title), ("artist_name", artist)])
        guard let body = await get(url) else { return nil }
        return Self.bestLines(inSearchAnswer: body, seconds: seconds, wanted: wanted, maxWordUpgradeDistance: maxWordUpgradeDistance)
    }

    private func get(_ url: URL?) async -> String? {
        await http.get(url, headers: ["User-Agent": LyricsHTTP.agent], deadline: Self.deadline)
    }

    static func syncedLyrics(inExactAnswer body: String) -> String? {
        guard let object = LyricsJSON.parse(body)?.object else { return nil }
        return object["syncedLyrics"]?.content
    }

    static func lines(inExactAnswer body: String) -> [LyricLine]? {
        guard let object = LyricsJSON.parse(body)?.object else { return nil }
        return parsedLines(in: object)
    }

    static func bestLines(
        inSearchAnswer body: String,
        seconds: Int,
        wanted: RecordingName,
        maxWordUpgradeDistance: Double? = nil
    ) -> [LyricLine]? {
        guard let hits = LyricsJSON.parse(body)?.array else { return nil }
        var candidates: [(distance: Double, lines: [LyricLine], wordSynced: Bool, otherTake: Bool)] = []
        for hit in hits.compactMap(\.object) {
            let name = RecordingName(title: hit["trackName"]?.content ?? "", artist: hit["artistName"]?.content ?? "")
            guard wanted.isSameSong(as: name), let lines = parsedLines(in: hit) else { continue }
            // An unknown length, on either side, says nothing against the record.
            let length = hit["duration"]?.double ?? 0
            let distance = seconds > 0 && length > 0 ? abs(length - Double(seconds)) : 0
            candidates.append((distance, lines, lines.contains(where: \.isWordSynced), wanted.isOtherTake(than: name)))
        }
        let fitting = candidates.filter { !$0.otherTake && $0.distance <= timingToleranceSec }
        let wordCandidates = fitting.filter(\.wordSynced)
        if let maxDist = maxWordUpgradeDistance {
            return wordCandidates.filter { $0.distance <= maxDist }.kMinBy(\.distance)?.lines
        }

        guard let closest = fitting.kMinBy(\.distance) else {
            guard let other = candidates.kMinBy(\.distance) else { return nil }
            DebugLog.d("Lyrics", "LRCLIB: only another \(other.otherTake ? "take" : "cut, \(Int(other.distance.rounded())) s apart"); its words without times")
            return other.lines.withoutTimes.nonEmpty
        }
        if let closeWord = wordCandidates.filter({ $0.distance <= closest.distance + wordUpgradeToleranceSec }).kMinBy(\.distance) {
            return closeWord.lines
        }
        return closest.lines
    }

    private static func parsedLines(in object: LyricsJSONObject) -> [LyricLine]? {
        if object["hasWordSync"] == .bool(true),
           let yaml = object["lyricsfile"]?.content,
           let wordLines = LyricsfileFormat.parse(yaml) {
            return wordLines
        }
        if let synced = object["syncedLyrics"]?.content, !synced.kIsBlank,
           let lineSynced = LRCFormat.parse(synced).nonEmpty {
            return lineSynced
        }
        if let yaml = object["lyricsfile"]?.content, !yaml.kIsBlank {
            return LyricsfileFormat.parse(yaml)
        }
        return nil
    }

    /// YouTube Music titles are noisy — "(From "Raees")", "| Official Video", "(Lyrical)" —
    /// and LRCLIB matches on the plain song name. "(Remix)" stays: it names another recording.
    static func clean(_ value: String) -> String {
        let cleaned = LyricsRegex(#"[ \t\n\x0B\f\r]+"#).replacing(
            in: noise.replacing(in: value, with: " ").kSubstringBefore(" | "),
            with: " "
        ).kTrimmed
        return cleaned.kIsBlank ? value : cleaned
    }

    private static let noise = LyricsRegex(
        #"\((?:from|feat\.?|official|lyrical|video|audio)[^)]*\)|\[[^\]]*\]|"#
            + #"\b(?:official (?:video|audio|music video)|lyrical|full song|4k video)\b"#,
        caseInsensitive: true
    )
}

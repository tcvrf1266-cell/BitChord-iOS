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

        if let exact = await exactMatch(cleanTitle, cleanArtist, seconds) {
            if exact.contains(where: \.isWordSynced) {
                return exact
            }
            if let wordUpgrade = await bestSearchHit(cleanTitle, cleanArtist, seconds, maxWordUpgradeDistance: Self.wordUpgradeToleranceSec),
               wordUpgrade.contains(where: \.isWordSynced) {
                DebugLog.d("Lyrics", "LRCLIB: exact record has lines only; using a search hit's word timings")
                return wordUpgrade
            }
            return exact
        }
        return await bestSearchHit(cleanTitle, cleanArtist, seconds)
    }

    private func exactMatch(_ title: String, _ artist: String, _ seconds: Int) async -> [LyricLine]? {
        let url = LyricsURL.make(Self.base + "/get", [
            ("track_name", title), ("artist_name", artist), ("duration", String(seconds)),
        ])
        guard let body = await get(url) else { return nil }
        return Self.lines(inExactAnswer: body)
    }

    /// Fuzzy fallback. Prefers word-synced hits near the target duration, then closest duration.
    private func bestSearchHit(
        _ title: String,
        _ artist: String,
        _ seconds: Int,
        maxWordUpgradeDistance: Double? = nil
    ) async -> [LyricLine]? {
        let url = LyricsURL.make(Self.base + "/search", [("track_name", title), ("artist_name", artist)])
        guard let body = await get(url) else { return nil }
        return Self.bestLines(inSearchAnswer: body, seconds: seconds, maxWordUpgradeDistance: maxWordUpgradeDistance)
    }

    private func get(_ url: URL?) async -> String? {
        await http.get(url, headers: ["User-Agent": LyricsHTTP.agent], deadline: Self.deadline)
    }

    static func syncedLyrics(inExactAnswer body: String) -> String? {
        guard let object = LyricsJSON.parse(body)?.object else { return nil }
        return object["syncedLyrics"]?.content
    }

    static func bestSyncedLyrics(inSearchAnswer body: String, seconds: Int) -> String? {
        guard let hits = LyricsJSON.parse(body)?.array else { return nil }
        let synced = hits.compactMap(\.object).filter { hit in
            guard let lyrics = hit["syncedLyrics"]?.content else { return false }
            return !lyrics.kIsBlank
        }
        return synced.kMinBy { abs(($0["duration"]?.double ?? 0) - Double(seconds)) }?["syncedLyrics"]?.content
    }

    static func lines(inExactAnswer body: String) -> [LyricLine]? {
        guard let object = LyricsJSON.parse(body)?.object else { return nil }
        return parsedLines(in: object)
    }

    static func bestLines(inSearchAnswer body: String, seconds: Int, maxWordUpgradeDistance: Double? = nil) -> [LyricLine]? {
        guard let hits = LyricsJSON.parse(body)?.array else { return nil }
        let candidates: [(object: LyricsJSONObject, distance: Double, lines: [LyricLine], wordSynced: Bool)] = hits
            .compactMap(\.object)
            .compactMap { hit in
                guard let parsed = parsedLines(in: hit) else { return nil }
                let dist = abs((hit["duration"]?.double ?? Double(seconds)) - Double(seconds))
                let wordSynced = parsed.contains(where: \.isWordSynced)
                return (hit, dist, parsed, wordSynced)
            }
        guard !candidates.isEmpty else { return nil }

        let wordCandidates = candidates.filter(\.wordSynced)
        if let maxDist = maxWordUpgradeDistance {
            return wordCandidates.filter { $0.distance <= maxDist }.kMinBy(\.distance)?.lines
        }

        let closestDist = candidates.map(\.distance).min() ?? .greatestFiniteMagnitude
        if let closeWord = wordCandidates.filter({ $0.distance <= closestDist + wordUpgradeToleranceSec && $0.distance <= 5.0 }).kMinBy(\.distance) {
            return closeWord.lines
        }
        return candidates.kMinBy(\.distance)?.lines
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
    /// and LRCLIB matches on the plain song name.
    static func clean(_ value: String) -> String {
        let cleaned = LyricsRegex(#"[ \t\n\x0B\f\r]+"#).replacing(
            in: noise.replacing(in: value, with: " ").kSubstringBefore(" | "),
            with: " "
        ).kTrimmed
        return cleaned.kIsBlank ? value : cleaned
    }

    private static let noise = LyricsRegex(
        #"\((?:from|feat\.?|official|lyrical|video|audio|remix)[^)]*\)|\[[^\]]*\]|"#
            + #"\b(?:official (?:video|audio|music video)|lyrical|full song|4k video)\b"#,
        caseInsensitive: true
    )
}

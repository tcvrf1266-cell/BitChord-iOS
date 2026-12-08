import BitChordCore
import Foundation
import Integrations
import Replay

// Ports what Android's ListeningRecorder (`enriched`) and ArtistFacts' worker do around the
// Replay: finds out what the queue didn't carry about a track, and fills in each artist's
// picture, page and genres.
//
// Most tracks reach the player with no album (a home card, a search hit, an AutoPlay suggestion),
// so the album chart would be empty for nearly everyone, and artist rows would have no page to
// open. The lookups run from the recorder's own ticks, so listening with the phone in a pocket
// is credited too, and never hold a sample back.

@MainActor
final class ReplayEnrichment {
    /// The gap between artist lookups (Android's `REQUEST_SPACING_MS`), so a backfill after an
    /// update doesn't hammer YouTube Music or MusicBrainz.
    static let requestSpacing: Duration = .milliseconds(1_500)
    private static let youTubeIdLength = 11

    private let stats: ReplayListeningStats
    private let facts: ReplayArtistFacts
    private let trackLinks: @Sendable (String) async throws -> Song
    private var extras: [String: Song] = [:]
    private var asked: Set<String> = []
    /// When a failed lookup may be tried again; a sample arrives every few seconds, so without a
    /// gap an offline device would make a request per tick.
    private var retryAt: [String: ContinuousClock.Instant] = [:]
    private let retryGap: Duration
    private var draining = false

    /// - `searchArtist`: the top hit of a YouTube Music artist search for the name.
    /// - `topTags`: the genres for the name, highest first; nil when they couldn't be asked for.
    init(
        stats: ReplayListeningStats,
        facts: ReplayArtistFacts,
        spacing: Duration = ReplayEnrichment.requestSpacing,
        retryGap: Duration = .seconds(60),
        trackLinks: @escaping @Sendable (String) async throws -> Song,
        searchArtist: @escaping @Sendable (String) async -> ReplayArtistCard?,
        topTags: @escaping @Sendable (String) async -> [String]?
    ) {
        self.stats = stats
        self.facts = facts
        self.trackLinks = trackLinks
        self.retryGap = retryGap
        facts.cardProvider = { name in
            try? await Task.sleep(for: spacing)
            return await searchArtist(name)
        }
        facts.tagProvider = { name in
            try? await Task.sleep(for: spacing)
            return await topTags(name)
        }
    }

    /// `song` with whatever the lookup has found so far.
    ///
    /// Returns the song unchanged while the request is in flight rather than holding the sample
    /// back: a few seconds filed without an album is a few seconds missing from the album chart,
    /// and waiting on the network would be a few seconds missing from everything.
    func enriched(_ song: Song) -> Song {
        if let extra = extras[song.videoId] {
            var filled = song
            filled.artistId = song.artistId ?? extra.artistId
            filled.albumId = song.albumId ?? extra.albumId
            filled.albumName = song.albumName ?? extra.albumName
            filled.thumbnailUrl = song.thumbnailUrl ?? extra.thumbnailUrl
            return filled
        }
        if song.albumName != nil && song.artistId != nil { return song }
        // Only tracks YouTube can answer for: a file on the device and an add-on's track carry
        // ids this endpoint has never heard of, and asking would be a failed request per play.
        if song.localUri != nil || song.videoId.count != Self.youTubeIdLength { return song }
        if let at = retryAt[song.videoId], ContinuousClock.now < at { return song }
        if asked.insert(song.videoId).inserted {
            let videoId = song.videoId
            Task {
                guard let found = try? await self.trackLinks(videoId) else {
                    // A failure is not an answer: forgotten, so a later sample asks again.
                    self.asked.remove(videoId)
                    self.retryAt[videoId] = .now + self.retryGap
                    return
                }
                self.extras[videoId] = found
                // Credits what was already banked for the track before the answer landed.
                self.stats.noteMetadata(found)
            }
        }
        return song
    }

    /// Looks up the artists the recorder has noticed, one at a time, when there are any waiting.
    func drainArtistsIfNeeded() {
        guard !draining, !facts.pendingArtists.isEmpty else { return }
        draining = true
        Task {
            await self.facts.resolvePending()
            self.draining = false
        }
    }
}

/// MusicBrainz's genres for an artist: where Replay's genre chart comes from. Free, no key, and
/// curated by its community (a genre is a tag MusicBrainz has accepted as one). Two requests per
/// artist, find it and then read its genres, a second apart as MusicBrainz asks of every client;
/// only the artist's name is sent.
enum MusicBrainzArtistGenres {
    static let endpoint = "https://musicbrainz.org/ws/2/artist"
    /// MusicBrainz allows one request a second on average from an address, and answers 503 past it.
    static let requestGap: Duration = .milliseconds(1_100)
    /// How sure the search has to be. An exact name scores 100.
    static let minimumScore = 90

    /// The artist the search found: its id, and the tags the search answer carries, most votes first.
    struct Candidate: Equatable {
        let id: String
        let tags: [String]
        let votes: Int
    }

    static func searchURL(artist: String) -> URL? {
        // A Lucene phrase: the name in quotes, its own quotes and backslashes escaped.
        let phrase = artist
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        var components = URLComponents(string: "\(endpoint)/")
        components?.queryItems = [
            URLQueryItem(name: "query", value: "artist:\"\(phrase)\""),
            URLQueryItem(name: "fmt", value: "json"),
            URLQueryItem(name: "limit", value: "10"),
        ]
        return components?.url
    }

    static func lookupURL(id: String) -> URL? {
        var components = URLComponents(string: "\(endpoint)/\(id)")
        components?.queryItems = [
            URLQueryItem(name: "inc", value: "genres"),
            URLQueryItem(name: "fmt", value: "json"),
        ]
        return components?.url
    }

    /// The artist in a search answer that is `artist`: by name or alias, ignoring case and accents,
    /// and scored high. When several share the name, the most tagged, which is usually the one
    /// people play. Nil when none is: a stranger's genres are worse than none.
    static func match(_ artist: String, in data: Data) -> Candidate? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let artists = json["artists"] as? [[String: Any]]
        else { return nil }
        func same(_ name: String) -> Bool {
            name.compare(artist, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }
        var best: Candidate?
        for entry in artists {
            guard let id = entry["id"] as? String, let name = entry["name"] as? String else { continue }
            // A number in today's answers, a string in the documentation's examples.
            let score = (entry["score"] as? Int) ?? Int(entry["score"] as? String ?? "") ?? 0
            let aliases = (entry["aliases"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
            guard score >= minimumScore, same(name) || aliases.contains(where: same) else { continue }
            let tags = votes(entry["tags"])
            let candidate = Candidate(id: id, tags: ranked(tags), votes: tags.reduce(0) { $0 + $1.count })
            if best.map({ candidate.votes > $0.votes }) ?? true { best = candidate }
        }
        return best
    }

    /// The genres in a lookup answer, most votes first.
    static func genres(in data: Data) -> [String] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        return ranked(votes(json["genres"]))
    }

    private static func votes(_ list: Any?) -> [(name: String, count: Int)] {
        (list as? [[String: Any]] ?? []).compactMap { item -> (name: String, count: Int)? in
            guard let name = item["name"] as? String else { return nil }
            return (name: name, count: item["count"] as? Int ?? 0)
        }
    }

    /// Most votes first; ties keep MusicBrainz's order.
    private static func ranked(_ items: [(name: String, count: Int)]) -> [String] {
        items.enumerated()
            .sorted { ($0.element.count, $1.offset) > ($1.element.count, $0.offset) }
            .map(\.element.name)
    }

    /// The artist's genres, most votes first: [] when MusicBrainz was asked and knows none (or
    /// doesn't know the artist), nil when it couldn't be asked (offline, or busy), so the artist is
    /// tried again later.
    static func fetch(artist: String, session: URLSession) async -> [String]? {
        guard let url = searchURL(artist: artist), let found = await get(url, session) else { return nil }
        guard let candidate = match(artist, in: found) else { return [] }
        try? await Task.sleep(for: requestGap)
        guard let detailURL = lookupURL(id: candidate.id), let detail = await get(detailURL, session) else {
            // The search's own tags are still MusicBrainz's word on the artist.
            return candidate.tags.isEmpty ? nil : candidate.tags
        }
        let curated = genres(in: detail)
        return curated.isEmpty ? candidate.tags : curated
    }

    private static func get(_ url: URL, _ session: URLSession) async -> Data? {
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue(BitChordHTTP.UserAgent.musicBrainz(), forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200
        else { return nil }
        return data
    }
}

/// Last.fm's `artist.getTopTags`, Android's genre source: asked only by a build that carries a
/// Last.fm key, for an artist MusicBrainz has no genre for.
enum LastFMArtistTags {
    static func url(artist: String, apiKey: String) -> URL? {
        var components = URLComponents(string: LastFMConfiguration.defaultEndpoint)
        components?.queryItems = [
            URLQueryItem(name: "method", value: "artist.gettoptags"),
            URLQueryItem(name: "artist", value: artist),
            URLQueryItem(name: "api_key", value: apiKey),
            URLQueryItem(name: "autocorrect", value: "1"),
            URLQueryItem(name: "format", value: "json"),
        ]
        return components?.url
    }

    /// The tag names in an answer, highest first; none for anything unreadable.
    static func names(in data: Data) -> [String] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tags = (json["toptags"] as? [String: Any])?["tag"] as? [[String: Any]]
        else { return [] }
        return tags.compactMap { $0["name"] as? String }
    }

    static func fetch(artist: String, apiKey: String, session: URLSession) async -> [String] {
        guard !apiKey.isEmpty, let url = LastFMArtistTags.url(artist: artist, apiKey: apiKey),
              let (data, response) = try? await session.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200
        else { return [] }
        return names(in: data)
    }
}

/// An artist's genres from both of Replay's sources.
enum ArtistGenreSources {
    /// The most genres kept for one artist.
    static let limit = 8

    /// Listener tags that name no genre: opinions, voices, decades, places, bookkeeping.
    static let notGenres: Set<String> = [
        "seen live", "favorite", "favorites", "favourite", "favourites", "my favorite", "love", "loved",
        "awesome", "beautiful", "amazing", "best", "cool", "female vocalists", "female vocalist",
        "male vocalists", "male vocalist", "female", "male", "singer-songwriter-ish", "spotify",
        "albums i own", "under 2000 listeners", "all", "music", "good", "sexy", "chill out favorites",
        "american", "british", "uk", "usa", "english", "italian", "french", "german", "spanish",
        "canadian", "australian", "swedish", "japanese", "korean", "brazilian", "irish", "scottish",
    ]

    /// MusicBrainz's genres first, then Last.fm's tags that are genres and not already there
    /// (compared without case, spaces or hyphens: "hip hop" is "Hip-Hop"). Nil only when
    /// MusicBrainz couldn't be asked and Last.fm had nothing, so the artist is tried again later.
    static func merge(musicBrainz: [String]?, lastFM: [String]) -> [String]? {
        let tags = lastFM.map { $0.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) }.filter(isGenre)
        guard musicBrainz != nil || !tags.isEmpty else { return nil }
        var seen = Set<String>()
        var out: [String] = []
        for genre in (musicBrainz ?? []) + tags {
            let key = normalized(genre)
            guard !key.isEmpty, seen.insert(key).inserted else { continue }
            out.append(genre)
            if out.count == limit { break }
        }
        return out
    }

    static func isGenre(_ tag: String) -> Bool {
        guard !tag.isEmpty, tag.count <= 30, !notGenres.contains(tag) else { return false }
        // "80s", "1990s", "00s", "2010": a time, not a sound.
        let digits = tag.filter(\.isNumber).count
        if digits > 0, digits + (tag.hasSuffix("s") ? 1 : 0) + (tag.hasPrefix("'") ? 1 : 0) >= tag.count { return false }
        return true
    }

    static func normalized(_ genre: String) -> String {
        genre.lowercased().filter { $0.isLetter || $0.isNumber }
    }
}

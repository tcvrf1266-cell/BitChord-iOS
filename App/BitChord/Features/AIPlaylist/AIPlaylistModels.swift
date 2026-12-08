import BitChordCore
import Foundation

// AI playlists: the listener describes a playlist in their own words, an AI of their choice
// (Gemini, ChatGPT or Claude, reached with their own API key) suggests the songs, and every
// suggestion is matched on YouTube Music before the playlist is saved to their library.

/// Which AI suggests the songs. Each is reached with the listener's own API key: a chat
/// subscription (ChatGPT Plus, Claude Pro, Gemini in Google One) can't be used by another app.
enum AIProvider: String, CaseIterable, Identifiable, Codable, Sendable {
    case gemini
    case openAI = "openai"
    case claude

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .gemini: return "Google Gemini"
        case .openAI: return "OpenAI (ChatGPT)"
        case .claude: return "Anthropic Claude"
        }
    }

    /// The short name used in sentences ("Asking Gemini…").
    var shortName: String {
        switch self {
        case .gemini: return "Gemini"
        case .openAI: return "ChatGPT"
        case .claude: return "Claude"
        }
    }

    /// The model used until the listener picks another. Gemini's `-latest` alias follows Google's
    /// newest Flash model (it has a free tier); the others are each provider's current models.
    var defaultModel: String {
        switch self {
        case .gemini: return "gemini-flash-latest"
        case .openAI: return "gpt-5.6-terra"
        case .claude: return "claude-opus-5-5"
        }
    }

    /// Where the listener makes a key.
    var keyPageURL: URL {
        switch self {
        case .gemini: return URL(string: "https://aistudio.google.com/apikey")!
        case .openAI: return URL(string: "https://platform.openai.com/api-keys")!
        case .claude: return URL(string: "https://platform.claude.com/settings/keys")!
        }
    }

    /// The Keychain item holding this provider's key.
    var keychainKey: String { "ai_playlist_key_\(rawValue)" }
}

/// How big a playlist to make: a number of songs, or about this many minutes.
enum AIPlaylistSize: Hashable, Sendable {
    case songs(Int)
    case minutes(Int)

    static let maxSongs = 100
    /// What one song is taken to last when only a running time was asked for.
    static let typicalSongSeconds = 210
    /// Counted for a song whose length YouTube Music didn't give.
    static let unknownSongSeconds = 210

    /// How many songs the playlist should end up with, roughly.
    var songsWanted: Int {
        switch self {
        case .songs(let count):
            return min(max(count, 1), Self.maxSongs)
        case .minutes(let minutes):
            let songs = (max(minutes, 1) * 60 + Self.typicalSongSeconds - 1) / Self.typicalSongSeconds
            return min(max(songs, 1), Self.maxSongs)
        }
    }

    /// How many songs to ask the AI for: a few more than needed, because some suggestions won't be
    /// found on YouTube Music.
    var songsToAsk: Int {
        let wanted = songsWanted
        return wanted + max(3, wanted / 4)
    }

    var targetSeconds: Int? {
        if case .minutes(let minutes) = self { return max(minutes, 1) * 60 }
        return nil
    }

    /// Whether `songs` (in order, already without repeats) are enough for this size.
    func isSatisfied(by songs: [Song]) -> Bool {
        switch self {
        case .songs:
            return songs.count >= songsWanted
        case .minutes:
            let target = Double(targetSeconds ?? 0)
            return Double(songs.reduce(0) { $0 + Self.seconds(of: $1) }) >= target * 0.97
        }
    }

    /// The playlist cut from `songs` (in order, already without repeats): the first so many songs,
    /// or as many as fill the running time without running much past it.
    func fit(_ songs: [Song]) -> [Song] {
        switch self {
        case .songs:
            return Array(songs.prefix(songsWanted))
        case .minutes:
            let target = targetSeconds ?? 0
            let allowance = max(90, target / 20)
            var kept: [Song] = []
            var total = 0
            for song in songs {
                if Double(total) >= Double(target) * 0.97 { break }
                let length = Self.seconds(of: song)
                // A long song that would overshoot is skipped for a shorter one further down.
                if total + length > target + allowance, !kept.isEmpty { continue }
                kept.append(song)
                total += length
            }
            return kept
        }
    }

    static func seconds(of song: Song) -> Int {
        let millis = song.durationMillis
        return millis > 0 ? millis / 1_000 : unknownSongSeconds
    }
}

/// One song the AI suggested, as it named it.
struct AISuggestedTrack: Codable, Hashable, Sendable {
    var title: String
    var artist: String
}

/// The AI's answer: a name for the playlist, a line about it, and the songs in playing order.
struct AIPlaylistDraft: Codable, Hashable, Sendable {
    var title: String
    var description: String
    var tracks: [AISuggestedTrack]

    init(title: String, description: String, tracks: [AISuggestedTrack]) {
        self.title = title
        self.description = description
        self.tracks = tracks
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
        description = try container.decodeIfPresent(String.self, forKey: .description) ?? ""
        tracks = try container.decode([AISuggestedTrack].self, forKey: .tracks)
    }

    /// Trimmed, without blank entries or the same song twice.
    func cleaned() -> AIPlaylistDraft {
        var seen = Set<String>()
        let kept = tracks.compactMap { track -> AISuggestedTrack? in
            let title = track.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let artist = track.artist.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { return nil }
            let key = "\(title.lowercased())|\(artist.lowercased())"
            guard seen.insert(key).inserted else { return nil }
            return AISuggestedTrack(title: title, artist: artist)
        }
        return AIPlaylistDraft(title: title.trimmingCharacters(in: .whitespacesAndNewlines),
                               description: description.trimmingCharacters(in: .whitespacesAndNewlines),
                               tracks: kept)
    }
}

/// What the listener plays, handed to the AI as context only when they allow it. Names only:
/// artists, genres and "title — artist" lines.
struct AITasteProfile: Hashable, Sendable {
    var topArtists: [String] = []
    var recentArtists: [String] = []
    var topGenres: [String] = []
    var topSongs: [String] = []
    var likedSongs: [String] = []

    var isEmpty: Bool {
        topArtists.isEmpty && recentArtists.isEmpty && topGenres.isEmpty && topSongs.isEmpty && likedSongs.isEmpty
    }

    /// The profile as lines for the prompt; empty lists are left out.
    var promptText: String {
        var lines: [String] = []
        func add(_ label: String, _ items: [String]) {
            guard !items.isEmpty else { return }
            lines.append("\(label): \(items.joined(separator: "; "))")
        }
        add("Most played artists", topArtists)
        add("Artists played most this month", recentArtists)
        add("Favourite genres", topGenres)
        add("Most played songs", topSongs)
        add("Liked songs", likedSongs)
        return lines.joined(separator: "\n")
    }
}

/// Why a playlist couldn't be made, in words the listener can act on.
enum AIPlaylistError: LocalizedError, Equatable {
    case noKey(AIProvider)
    case invalidKey(AIProvider, String)
    case rateLimited(String)
    case unavailable(String)
    case refused
    case truncated
    case badAnswer
    case http(Int, String)
    case nothingFound

    var errorDescription: String? {
        switch self {
        case .noKey(let provider): return L10n.aiErrorNoKey(provider.shortName)
        case .invalidKey(let provider, let detail): return L10n.aiErrorInvalidKey(provider.shortName, detail)
        case .rateLimited(let detail): return L10n.aiErrorRateLimited(detail)
        case .unavailable(let detail): return L10n.aiErrorUnavailable(detail)
        case .refused: return L10n.aiErrorRefused
        case .truncated: return L10n.aiErrorTruncated
        case .badAnswer: return L10n.aiErrorBadAnswer
        case .http(let status, let detail): return L10n.aiErrorHttp(status, detail)
        case .nothingFound: return L10n.aiErrorNothingFound
        }
    }
}

/// The words put to the AI, and how its answer is read back.
enum AIPlaylistPrompt {
    static let system = """
    You are the music curator inside BitChord, a YouTube Music player. Build one playlist from the \
    listener's request.

    Rules:
    - Suggest only real, released recordings that are likely to be on YouTube Music. Never invent \
    a song or an artist.
    - Give each song's title and its main artist exactly as credited, with nothing added: no \
    "official video", years, album names or numbering.
    - Follow every constraint in the request literally: genre, mood, era, language, tempo, and \
    instrumentation (for example voices only, a cappella, instrumental, no drums).
    - No song twice, and no more than three songs by one artist unless the request asks for an \
    artist.
    - Put the songs in an order that flows well as a playlist.
    - When a listening profile is given, use it to choose within the request: favour what fits \
    their taste and bring in artists they don't already play, unless the request asks for music \
    they know. The request always wins over the profile.
    - Write the playlist title (short) and the one-sentence description in the language of the \
    request.
    """

    /// The listener's request with the size and, when allowed, their listening profile.
    static func user(prompt: String, size: AIPlaylistSize, taste: AITasteProfile?) -> String {
        var parts: [String] = ["Request: \(prompt.trimmingCharacters(in: .whitespacesAndNewlines))"]
        switch size {
        case .songs:
            parts.append("Suggest \(size.songsToAsk) songs (the playlist needs \(size.songsWanted); a few extra cover songs that can't be found).")
        case .minutes(let minutes):
            parts.append("The playlist should last about \(minutes) minutes. Suggest \(size.songsToAsk) songs (about \(size.songsWanted) are needed; a few extra cover songs that can't be found).")
        }
        if let taste, !taste.isEmpty {
            parts.append("The listener's profile, from their listening history:\n\(taste.promptText)")
        }
        return parts.joined(separator: "\n\n")
    }

    /// The answer's shape as JSON Schema (Claude and OpenAI).
    static var jsonSchema: [String: Any] {
        let string: [String: Any] = ["type": "string"]
        let track: [String: Any] = [
            "type": "object",
            "properties": ["title": string, "artist": string] as [String: Any],
            "required": ["title", "artist"],
            "additionalProperties": false,
        ]
        let tracks: [String: Any] = ["type": "array", "items": track]
        let properties: [String: Any] = [
            "title": ["type": "string", "description": "A short name for the playlist"] as [String: Any],
            "description": ["type": "string", "description": "One sentence about the playlist"] as [String: Any],
            "tracks": tracks,
        ]
        return [
            "type": "object",
            "properties": properties,
            "required": ["title", "description", "tracks"],
            "additionalProperties": false,
        ]
    }

    /// The same shape in the OpenAPI subset Gemini's `responseSchema` reads.
    static var geminiSchema: [String: Any] {
        let string: [String: Any] = ["type": "STRING"]
        let track: [String: Any] = [
            "type": "OBJECT",
            "properties": ["title": string, "artist": string] as [String: Any],
            "required": ["title", "artist"],
            "propertyOrdering": ["title", "artist"],
        ]
        let tracks: [String: Any] = ["type": "ARRAY", "items": track]
        let properties: [String: Any] = ["title": string, "description": string, "tracks": tracks]
        return [
            "type": "OBJECT",
            "properties": properties,
            "required": ["title", "description", "tracks"],
            "propertyOrdering": ["title", "description", "tracks"],
        ]
    }

    /// What can be read out of an answer that broke off part way: the playlist's title and
    /// description if they were written, and every track object that was written whole. Nil when
    /// not one track was.
    static func salvage(_ text: String) -> AIPlaylistDraft? {
        let quoted = #""((?:[^"\\]|\\.)*)""#
        func unescape(_ raw: Substring) -> String {
            let json = "\"\(raw)\""
            return (try? JSONSerialization.jsonObject(with: Data(json.utf8), options: .fragmentsAllowed) as? String) ?? String(raw)
        }
        guard let trackPattern = try? Regex(#"\{\s*"title"\s*:\s*"# + quoted + #"\s*,\s*"artist"\s*:\s*"# + quoted + #"\s*\}"#) else {
            return nil
        }
        let tracks = text.matches(of: trackPattern).compactMap { match -> AISuggestedTrack? in
            guard match.output.count == 3, let title = match.output[1].substring, let artist = match.output[2].substring else { return nil }
            return AISuggestedTrack(title: unescape(title), artist: unescape(artist))
        }
        guard !tracks.isEmpty else { return nil }
        func field(_ name: String) -> String {
            guard let pattern = try? Regex(#"^\s*\{\s*(?:"[a-z]+"\s*:\s*"(?:[^"\\]|\\.)*"\s*,\s*)*""# + name + #""\s*:\s*"# + quoted),
                  let match = text.firstMatch(of: pattern), match.output.count == 2,
                  let value = match.output[1].substring else { return "" }
            return unescape(value)
        }
        let draft = AIPlaylistDraft(title: field("title"), description: field("description"), tracks: tracks).cleaned()
        return draft.tracks.isEmpty ? nil : draft
    }

    /// The draft in an answer's text. The JSON is asked for by schema; a stray code fence or a
    /// sentence around it is still read.
    static func parseDraft(_ text: String) throws -> AIPlaylistDraft {
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end,
              let draft = try? JSONDecoder().decode(AIPlaylistDraft.self, from: Data(text[start...end].utf8))
        else { throw AIPlaylistError.badAnswer }
        let cleaned = draft.cleaned()
        guard !cleaned.tracks.isEmpty else { throw AIPlaylistError.badAnswer }
        return cleaned
    }
}

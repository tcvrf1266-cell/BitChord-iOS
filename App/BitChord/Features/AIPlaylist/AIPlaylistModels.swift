import BitChordCore
import Foundation

// AI playlists: the listener describes a playlist in their own words, an AI of their choice
// (Gemini, ChatGPT or Claude, reached with their own API key) suggests the songs, and every
// suggestion is matched on YouTube Music before the playlist is saved to their library.

/// Which AI suggests the songs. Each is reached with the listener's own API key: a chat
/// subscription (ChatGPT Plus, Claude Pro, Gemini in Google One) can't be used by another app.
enum AIProvider: String, CaseIterable, Identifiable, Codable, Sendable {
    case gemini
    /// Groq's free tier (no card): open models on its own chips, behind an OpenAI-style API.
    case groq
    /// OpenRouter's free models (ids ending `:free`, no card), behind an OpenAI-style API.
    case openRouter = "openrouter"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .gemini: return "Google Gemini"
        case .groq: return "Groq"
        case .openRouter: return "OpenRouter"
        }
    }

    /// The short name used in sentences ("Asking Gemini…").
    var shortName: String {
        switch self {
        case .gemini: return "Gemini"
        case .groq: return "Groq"
        case .openRouter: return "OpenRouter"
        }
    }

    /// The models Automatic goes through when the key's own model list hasn't been read: the
    /// provider's strongest current model, then its faster and cheaper ones. Gemini's `-latest`
    /// aliases follow Google's newest model of each tier. Claude starts at Opus: Fable is stronger
    /// still but slower and twice the price, more than a playlist needs (it can be picked by hand).
    var curatedLadder: [String] {
        switch self {
        // Pro has had no free quota since late 2025 (every request answered 429 at once in the
        // logs of 2026-12-10), so Automatic starts at Flash; Pro can still be picked by hand.
        case .gemini: return ["gemini-flash-latest", "gemini-flash-lite-latest"]
        case .groq: return ["openai/gpt-oss-120b", "llama-3.3-70b-versatile", "openai/gpt-oss-20b"]
        case .openRouter: return ["deepseek/deepseek-chat-v3.1:free", "meta-llama/llama-3.3-70b-instruct:free", "openrouter/free"]
        }
    }

    /// The model Automatic tries first when nothing better is known.
    var defaultModel: String { curatedLadder[0] }

    /// What a key costs, in a sentence: Gemini has a free tier, the other two are paid per use,
    /// and no chat subscription (ChatGPT Plus, Claude Pro, Google One) covers the API.
    var pricing: String {
        switch self {
        case .gemini: return L10n.aiPricingGemini
        case .groq: return L10n.aiPricingGroq
        case .openRouter: return L10n.aiPricingOpenRouter
        }
    }

    /// Whether a key can be had and used without paying anything.
    var hasFreeTier: Bool { true }

    /// Where the listener makes a key.
    var keyPageURL: URL {
        switch self {
        case .gemini: return URL(string: "https://aistudio.google.com/apikey")!
        case .groq: return URL(string: "https://console.groq.com/keys")!
        case .openRouter: return URL(string: "https://openrouter.ai/settings/keys")!
        }
    }

    /// The Keychain item holding this provider's key.
    var keychainKey: String { "ai_playlist_key_\(rawValue)" }
}

/// How big a playlist to make: a number of songs, or about this many minutes.
enum AIPlaylistSize: Hashable, Sendable {
    case songs(Int)
    case minutes(Int)

    /// The most a request may ask for: about twelve hours of music, still one answer for every
    /// provider's output limit.
    static let maxSongs = 200
    static let maxMinutes = 600
    /// Past these a playlist counts as large: it takes minutes rather than seconds, uses more of a
    /// key's quota or credit, and more of its suggestions go unfound.
    static let largeSongs = 100
    static let largeMinutes = 360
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

    /// Whether this is a large request (see ``largeSongs``), which the sheet warns about.
    var isLarge: Bool {
        switch self {
        case .songs(let count): return count > Self.largeSongs
        case .minutes(let minutes): return minutes > Self.largeMinutes
        }
    }

    /// About how many more songs `songs` (in order, without repeats) need to fill this size: the
    /// next round's ask when an AI stopped short (asked for 200, it named 10).
    func songsStillNeeded(after songs: [Song]) -> Int {
        switch self {
        case .songs:
            return max(songsWanted - songs.count, 0)
        case .minutes:
            let target = Double(targetSeconds ?? 0) * 0.97
            let have = Double(songs.reduce(0) { $0 + Self.seconds(of: $1) })
            guard have < target else { return 0 }
            return Int(((target - have) / Double(Self.typicalSongSeconds)).rounded(.up))
        }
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
    /// Nothing arrived for this many seconds: a model overloaded or thinking far too long.
    case tooSlow(Int)
    /// The phone has no connection: no other model or AI would do better.
    case offline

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
        case .tooSlow(let seconds): return L10n.aiErrorTooSlow(seconds)
        case .offline: return L10n.aiErrorOffline
        }
    }

    /// A few words for the list of attempts the sheet shows ("busy", "no credit").
    var shortReason: String {
        switch self {
        case .noKey: return L10n.aiReasonNoKey
        case .invalidKey: return L10n.aiReasonKey
        case .rateLimited: return L10n.aiReasonLimit
        case .unavailable: return L10n.aiReasonBusy
        case .refused: return L10n.aiReasonRefused
        case .truncated, .badAnswer: return L10n.aiReasonBadAnswer
        case .http(let status, let detail):
            if status == 404 { return L10n.aiReasonNoModel }
            return Self.mentionsBilling(detail) || status == 402 ? L10n.aiReasonCredit : "HTTP \(status)"
        case .nothingFound: return L10n.aiReasonNothingFound
        case .tooSlow: return L10n.aiReasonSlow
        case .offline: return L10n.aiReasonOffline
        }
    }

    /// Where a request goes after this failure.
    enum Next: Equatable {
        /// Another model of the same AI may well answer: this one is busy, slow, unknown, or at its limit.
        case nextModel
        /// The key itself is the problem (refused, out of credit): no model of this AI will answer.
        case nextProvider
        /// Nothing else would do better: the request was refused, or the phone is offline.
        case stop
    }

    func next(for provider: AIProvider) -> Next {
        switch self {
        case .noKey, .invalidKey:
            return .nextProvider
        case .rateLimited(let detail):
            // Gemini counts its free quota per model, so another model still has room; OpenAI's
            // "insufficient_quota" is an account with no credit left.
            return provider != .gemini && Self.mentionsBilling(detail) ? .nextProvider : .nextModel
        case .http(let status, let detail):
            return status == 402 || Self.mentionsBilling(detail) ? .nextProvider : .nextModel
        case .unavailable, .truncated, .badAnswer, .tooSlow:
            return .nextModel
        case .refused, .nothingFound, .offline:
            return .stop
        }
    }

    /// Whether a provider's message is about money rather than load: no credit, billing, quota.
    static func mentionsBilling(_ text: String) -> Bool {
        let lower = text.lowercased()
        return ["credit", "billing", "insufficient_quota", "insufficient quota", "payment", "balance is too low"]
            .contains { lower.contains($0) }
    }

    /// Any error from an attempt as one of these: a dropped or idle connection becomes ``tooSlow``
    /// or ``offline``, anything else unknown a plain HTTP-style failure.
    static func from(_ error: Error, stall: TimeInterval) -> AIPlaylistError {
        if let known = error as? AIPlaylistError { return known }
        if let url = error as? URLError {
            switch url.code {
            case .timedOut: return .tooSlow(Int(stall))
            case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff: return .offline
            default: return .unavailable(url.localizedDescription)
            }
        }
        return .unavailable(error.localizedDescription)
    }
}

/// One try at a playlist: an AI and the model asked.
struct AIPlaylistAttempt: Hashable, Sendable {
    var provider: AIProvider
    var model: String

    /// "Gemini · gemini-flash-latest", for the sheet and the log.
    var label: String { "\(provider.shortName) · \(model)" }
}

/// The models Automatic goes through for one AI, best first, chosen from the models the key can
/// use: one per tier (the strongest model, then a faster one, then the fastest), newest first
/// within a tier. The listener's own pick, when they made one, goes before them all.
enum AIModelLadder {
    /// At most this many models of one AI are tried for one playlist.
    static let perProvider = 3

    static func ladder(for provider: AIProvider, chosen: String?, available: [String]) -> [String] {
        var picks: [String] = []
        if let chosen = chosen?.trimmingCharacters(in: .whitespacesAndNewlines), !chosen.isEmpty {
            picks.append(chosen)
        }
        let ranked = rank(provider, available)
        for model in ranked.isEmpty ? provider.curatedLadder : ranked where !picks.contains(model) {
            picks.append(model)
        }
        return Array(picks.prefix(perProvider))
    }

    private struct Candidate {
        var id: String
        var tier: Int
        var version: Double
        var alias: Bool
        var pinned: Bool
        var preview: Bool
    }

    /// The best model of each tier among `ids`, strongest tier first.
    static func rank(_ provider: AIProvider, _ ids: [String]) -> [String] {
        var best: [Int: Candidate] = [:]
        for id in Set(ids) {
            guard let candidate = candidate(provider, id) else { continue }
            if let held = best[candidate.tier], !isBetter(candidate, than: held) { continue }
            best[candidate.tier] = candidate
        }
        return best.keys.sorted().compactMap { best[$0]?.id }
    }

    private static func isBetter(_ a: Candidate, than b: Candidate) -> Bool {
        if a.alias != b.alias { return a.alias }
        if a.version != b.version { return a.version > b.version }
        if a.pinned != b.pinned { return !a.pinned }
        if a.preview != b.preview { return !a.preview }
        return a.id.count != b.id.count ? a.id.count < b.id.count : a.id < b.id
    }

    private static func candidate(_ provider: AIProvider, _ id: String) -> Candidate? {
        let lower = id.lowercased()
        let pinned = lower.firstMatch(of: #/\d{4}-?\d{2}-?\d{2}$|-\d{3}$/#) != nil
        let preview = lower.contains("preview") || lower.contains("-exp")
        switch provider {
        case .gemini:
            guard lower.hasPrefix("gemini") else { return nil }
            let skipped = ["image", "tts", "audio", "live", "embed", "robotics", "computer", "veo", "imagen",
                           "aqa", "learnlm", "gemma", "banana", "native", "lyria", "research", "customtools", "nano"]
            guard !skipped.contains(where: { lower.contains($0) }) else { return nil }
            // No free quota for Pro: Automatic leaves it out (it can be chosen by hand).
            guard !lower.contains("pro") else { return nil }
            let tier = lower.contains("lite") ? 2 : 1
            let alias = lower.hasSuffix("-latest")
            return Candidate(id: id, tier: tier, version: alias ? 1_000 : version(lower, after: "gemini-"),
                             alias: alias, pinned: pinned, preview: preview)
        case .groq:
            // Chat models only; gpt-oss writes long JSON reliably, then Llama 3.3, then the small ones.
            let skipped = ["whisper", "tts", "guard", "playai", "orpheus", "compound", "embed", "vision", "distil"]
            guard !skipped.contains(where: { lower.contains($0) }) else { return nil }
            // Anything else (allam-2-7b and the like) is too small to name 60 real songs: left out.
            let tier = lower.contains("gpt-oss-120b") ? 0 : lower.contains("llama-3.3-70b") || lower.contains("kimi") ? 1
                : lower.contains("gpt-oss") || lower.contains("qwen") || lower.contains("llama-4") ? 2 : nil
            guard let tier else { return nil }
            return Candidate(id: id, tier: tier, version: 0, alias: false, pinned: false, preview: preview)
        case .openRouter:
            // Only the free models: anything else spends credit.
            guard lower.hasSuffix(":free") || lower == "openrouter/free" else { return nil }
            // A named large model first: `openrouter/free` hands the request to any free model, and
            // one sat 350 s without naming a song (2026-12-12). Small models (1.7b and the like)
            // are left out.
            let tier = lower.contains("deepseek") ? 0
                : lower.contains("llama-3.3-70b") || lower.contains("qwen3") || lower.contains("gpt-oss") ? 1
                : lower == "openrouter/free" ? 2 : nil
            guard let tier else { return nil }
            return Candidate(id: id, tier: tier, version: 0, alias: false, pinned: false, preview: preview)
        }
    }

    /// The version number right after `prefix` ("5.6" in "gpt-5.6-terra"), 0 when there is none.
    static func version(_ id: String, after prefix: String) -> Double {
        guard id.hasPrefix(prefix) else { return 0 }
        let rest = id.dropFirst(prefix.count)
        guard let match = rest.prefixMatch(of: #/(\d+(?:\.\d+)?)/#) else { return 0 }
        return Double(match.output.1) ?? 0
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
    - Answer with one JSON object and nothing else, shaped exactly like \
    {"title": "…", "description": "…", "tracks": [{"title": "…", "artist": "…"}]}.
    """

    /// The listener's request with the size and, when allowed, their listening profile.
    static func user(prompt: String, size: AIPlaylistSize, taste: AITasteProfile?) -> String {
        user(prompt: prompt, size: size, taste: taste, more: nil, already: [])
    }

    /// The most songs named in one round of a later ask: long lists are where free models stop
    /// early, so a big playlist is filled a batch at a time.
    static let maxPerRound = 60
    /// Songs already chosen listed in a later round's ask, most recent last.
    static let maxListed = 150

    /// `more`: a later round, after the AI stopped short, asking for that many more songs and
    /// listing `already` so they aren't suggested again.
    static func user(prompt: String, size: AIPlaylistSize, taste: AITasteProfile?, more: Int?, already: [AISuggestedTrack]) -> String {
        var parts: [String] = ["Request: \(prompt.trimmingCharacters(in: .whitespacesAndNewlines))"]
        if let more {
            parts.append("The playlist isn't full yet. Suggest exactly \(more) MORE different songs that fit the request.")
            let listed = already.suffix(maxListed).map { "\($0.title) — \($0.artist)" }
            if !listed.isEmpty {
                parts.append("Already in the playlist (do not suggest any of these again):\n" + listed.joined(separator: "\n"))
            }
            if let taste, !taste.isEmpty {
                parts.append("The listener's profile, from their listening history:\n\(taste.promptText)")
            }
            return parts.joined(separator: "\n\n")
        }
        // A long list is asked for a batch at a time: asked for 250 at once, Gemini Flash-Lite
        // named 20 and stopped (2026-12-12); asked for 60, it named 60. The rest come in later
        // rounds (``AIPlaylistBuilder``).
        let first = min(size.songsToAsk, maxPerRound)
        let batched = first < size.songsToAsk
            ? " Start with these; more will be asked for in later rounds." : ""
        switch size {
        case .songs:
            parts.append("Suggest \(first) songs (the playlist needs \(size.songsWanted); a few extra cover songs that can't be found).\(batched)")
        case .minutes(let minutes):
            parts.append("The playlist should last about \(minutes) minutes. Suggest \(first) songs (about \(size.songsWanted) are needed; a few extra cover songs that can't be found).\(batched)")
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
    private static let quoted = #""((?:[^"\\]|\\.)*)""#

    /// A JSON string's raw contents, unescaped.
    private static func unescape(_ raw: Substring) -> String {
        let json = "\"\(raw)\""
        return (try? JSONSerialization.jsonObject(with: Data(json.utf8), options: .fragmentsAllowed) as? String) ?? String(raw)
    }

    /// The pattern of one whole track object, `{"title": "…", "artist": "…"}`.
    static func trackPattern() -> Regex<AnyRegexOutput>? {
        try? Regex(#"\{\s*"title"\s*:\s*"# + quoted + #"\s*,\s*"artist"\s*:\s*"# + quoted + #"\s*\}"#)
    }

    /// Every track object written whole in `text`, in order, and where the last one ends (nil
    /// when there is none), so a growing answer can be read on from there.
    static func tracks(in text: Substring, pattern: Regex<AnyRegexOutput>) -> (tracks: [AISuggestedTrack], end: String.Index?) {
        var tracks: [AISuggestedTrack] = []
        var end: String.Index?
        for match in text.matches(of: pattern) {
            end = match.range.upperBound
            guard match.output.count == 3, let title = match.output[1].substring, let artist = match.output[2].substring else { continue }
            tracks.append(AISuggestedTrack(title: unescape(title), artist: unescape(artist)))
        }
        return (tracks, end)
    }

    static func salvage(_ text: String) -> AIPlaylistDraft? {
        guard let trackPattern = trackPattern() else { return nil }
        let tracks = Self.tracks(in: text[...], pattern: trackPattern).tracks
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

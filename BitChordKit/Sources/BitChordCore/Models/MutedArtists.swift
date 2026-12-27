import Foundation

/// The artists the listener asked not to be recommended, and what counts as recommending them.
///
/// Out of Home, stations and AutoPlay go songs they are credited on, their releases and their own
/// card. Playlists stay, and so does everything the listener opens or searches for: this says "don't
/// bring them to me", not "hide them".
public struct MutedArtists: Hashable, Sendable {
    public struct Entry: Codable, Hashable, Sendable, Identifiable {
        public var name: String
        /// The artist's page, when the song or page named one: right even where two share a name.
        public var artistId: String?
        public var thumbnailUrl: String?
        public var mutedAt: Date

        public init(name: String, artistId: String? = nil, thumbnailUrl: String? = nil, mutedAt: Date = .now) {
            self.name = name
            self.artistId = artistId
            self.thumbnailUrl = thumbnailUrl
            self.mutedAt = mutedAt
        }

        public var id: String { MutedArtists.key(name) }
    }

    /// The most kept; past it the oldest go.
    public static let limit = 500

    /// Newest first.
    public private(set) var entries: [Entry]
    private var names: Set<String>
    private var ids: Set<String>

    public init(_ entries: [Entry] = []) {
        self.entries = entries
        names = Set(entries.map(\.id))
        ids = Set(entries.compactMap(\.artistId))
    }

    public var isEmpty: Bool { entries.isEmpty }

    /// Adds the artist, or refreshes the entry already there. A name with nothing in it is ignored.
    public mutating func mute(_ entry: Entry) {
        guard !entry.id.isEmpty else { return }
        self = MutedArtists(Array(([entry] + entries.filter { !$0.isSame(as: entry) }).prefix(Self.limit)))
    }

    public mutating func unmute(name: String, artistId: String? = nil) {
        let artist = Entry(name: name, artistId: artistId)
        self = MutedArtists(entries.filter { !$0.isSame(as: artist) })
    }

    /// Whether this one artist is muted, by page or by name.
    public func contains(name: String?, artistId: String? = nil) -> Bool {
        guard !isEmpty else { return false }
        if let artistId, ids.contains(artistId) { return true }
        return name.map { names.contains(Self.key($0)) } ?? false
    }

    /// Whether any of the artists in `credit` ("Future, Drake & Tems") is muted.
    public func containsAny(of credit: String) -> Bool {
        !isEmpty && !names.isDisjoint(with: Self.keys(ofCredit: credit))
    }

    public func mutes(_ song: Song) -> Bool {
        guard !isEmpty else { return false }
        if let id = song.artistId, ids.contains(id) { return true }
        return containsAny(of: song.artist)
    }

    /// A card on Home: the artist's own, a song or a release with them on it. A playlist never is.
    public func mutes(_ item: ShelfItem) -> Bool {
        guard !isEmpty else { return false }
        if item.videoId == nil {
            guard let page = item.browseId else { return false }
            if page.hasPrefix("UC") || page.hasPrefix("MPLA") { return contains(name: item.title, artistId: page) }
            guard page.hasPrefix("MPRE") || page.hasPrefix("FEmusic_library_privately_owned_release") else { return false }
        }
        return containsAny(of: item.subtitle)
    }

    /// `songs` without theirs; all of them when nothing else would be left, since then the station
    /// was theirs to begin with.
    public func withoutMuted(_ songs: [Song]) -> [Song] {
        guard !isEmpty else { return songs }
        let kept = songs.filter { !mutes($0) }
        return kept.isEmpty ? songs : kept
    }

    /// Shelves without their cards, and without a shelf left with none.
    public func withoutMuted(_ shelves: [HomeShelf]) -> [HomeShelf] {
        guard !isEmpty else { return shelves }
        return shelves.compactMap { shelf in
            var kept = shelf
            kept.items = shelf.items.filter { !mutes($0) }
            return kept.items.isEmpty && !shelf.items.isEmpty ? nil : kept
        }
    }

    /// A name as it is compared: no case, accents or punctuation, and without the " - Topic" and
    /// "VEVO" of YouTube's channels.
    static func key(_ name: String) -> String {
        var name = name.trimmingCharacters(in: .whitespaces)
        if name.lowercased().hasSuffix(" - topic") { name = String(name.dropLast(8)) }
        if name.count > 4, name.hasSuffix("VEVO") { name = String(name.dropLast(4)) }
        let folded = name.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        let words = folded.split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
        // A name of signs alone ("!!!") is still a name.
        return words.isEmpty ? folded.trimmingCharacters(in: .whitespaces) : words
    }

    /// Every artist a credit or a card's subtitle names: each part between "•", whole, then split at
    /// the commas and the "&"s, so "Simon & Garfunkel" is found both as it stands and as two.
    static func keys(ofCredit credit: String) -> Set<String> {
        var out: Set<String> = []
        for part in credit.split(whereSeparator: { $0 == "•" || $0 == "·" }) {
            out.insert(key(String(part)))
            for name in part.split(separator: ",") {
                out.insert(key(String(name)))
                for one in name.split(whereSeparator: { $0 == "&" || $0 == "＆" }) { out.insert(key(String(one))) }
            }
        }
        out.remove("")
        return out
    }
}

private extension MutedArtists.Entry {
    func isSame(as other: Self) -> Bool { id == other.id || (artistId != nil && artistId == other.artistId) }
}

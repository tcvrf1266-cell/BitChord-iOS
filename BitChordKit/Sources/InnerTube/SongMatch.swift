import BitChordCore
import Foundation

/// A song a search found, and how often YouTube Music says it was played, when the row says so.
public struct SongMatch: Hashable, Sendable {
    public var song: Song
    public var plays: Int?

    public init(song: Song, plays: Int?) {
        self.song = song
        self.plays = plays
    }

    /// Where the song to play for a spoken request is in `matches`, YouTube's best match first.
    ///
    /// The order alone can't be trusted. Signed in, "Iron Man, Black Sabbath" came back led by a live
    /// recording and "Billie Jean, Michael" by "Thriller (2003 Edit)", with the songs asked for third
    /// and fourth; on a screen one taps the right row, but nobody sees a list when asking Siri. So a row
    /// that is exactly what was asked comes first: its title is in the request, and what is left of the
    /// request names its artist. Without an artist in the request, only the artist YouTube put first
    /// counts, since any title has namesakes.
    ///
    /// Among those rows YouTube's earliest is taken, unless another was heard far more: an unofficial
    /// concert recording can be on sale under the original's very title and artist.
    ///
    /// When no row is exactly that, the request was misheard or asks for something of its own ("live",
    /// an album's name), and stays with what YouTube made of it.
    public static func spokenChoice(for request: String, in matches: [SongMatch]) -> Int? {
        guard let first = matches.first?.song else { return nil }
        let asked = words(request)
        let candidates: [Int]
        if Set(asked).isSubset(of: words(first.artist)) {
            // An artist alone: YouTube's first song of theirs, in its best-known recording.
            candidates = matches.indices.filter {
                words(matches[$0].song.title) == words(first.title) && sameArtist(matches[$0].song, first)
            }
        } else {
            let lengths = matches.map { titleLength(of: $0.song, in: asked, first: first) }
            // The longest: "Iron Man" also holds a song called "Man" by an artist called Iron.
            guard let longest = lengths.compactMap({ $0 }).max() else { return 0 }
            candidates = matches.indices.filter { lengths[$0] == longest }
        }
        guard let earliest = candidates.first,
              let favourite = candidates.max(by: { (matches[$0].plays ?? 0, $1) < (matches[$1].plays ?? 0, $0) }) else { return 0 }
        // Ten times: two releases of one recording share their count, and near ones are a matter of taste.
        let farMore = (matches[favourite].plays ?? 0) >= max(matches[earliest].plays ?? 0, 1) * 10
        return farMore ? favourite : earliest
    }

    /// How many of the `asked` words are `song`'s title, when the song is exactly what they ask for.
    private static func titleLength(of song: Song, in asked: [String], first: Song) -> Int? {
        let artist = Set(words(song.artist))
        // In full as well: "Stay (With Me)" has no guest called Me.
        for title in [words(song.title), words(plainTitle(song.title))] where !title.isEmpty {
            // The title comes before the artist ("Thriller di Michael Jackson") or after.
            var rests: [ArraySlice<String>] = []
            if asked.starts(with: title) { rests.append(asked.dropFirst(title.count)) }
            if asked.suffix(title.count) == title[...] { rests.append(asked.dropLast(title.count)) }
            for rest in rests {
                let named = rest.filter { !connectors.contains($0) }
                if named.isEmpty ? sameArtist(song, first) : artist.isSuperset(of: named) { return title.count }
            }
        }
        return nil
    }

    /// `title` without its notes about a remaster or the guests: those are still the song. "Live",
    /// "Remix", "2003 Edit" and any other word stay part of the title.
    private static func plainTitle(_ title: String) -> String {
        var plain = title
        for pattern in [#"\s*\(([^()]*)\)"#, #"\s*\[([^\[\]]*)\]"#, #"\s+[-–—]\s+([^()\[\]]*)$"#] {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            for match in regex.matches(in: plain, range: NSRange(plain.startIndex..., in: plain)).reversed() {
                guard let whole = Range(match.range, in: plain), let inner = Range(match.range(at: 1), in: plain) else { continue }
                let note = words(String(plain[inner]))
                let isRemaster = note.contains { $0.hasPrefix("remaster") }
                    && note.allSatisfy { $0.hasPrefix("remaster") || $0 == "version" || $0.allSatisfy(\.isNumber) }
                if isRemaster || note.first.map(guestWords.contains) == true { plain.removeSubrange(whole) }
            }
        }
        return plain
    }

    private static func sameArtist(_ a: Song, _ b: Song) -> Bool {
        if let one = a.artistId, let other = b.artistId { return one == other }
        return words(a.artist) == words(b.artist)
    }

    private static func words(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
    }

    /// What a note about the guests starts with, "with" as YouTube Music writes it in its languages.
    private static let guestWords: Set<String> = ["feat", "ft", "featuring", "with", "con", "mit", "avec"]

    /// What joins a title to its artist when spoken: "Thriller di Michael Jackson".
    private static let connectors: Set<String> = [
        "di", "dei", "degli", "del", "dello", "della", "delle", "dell", "da", "e", "by", "of", "the", "and",
    ]
}

extension InnerTubeParser {
    /// The songs of a search and their play counts.
    static func parseSongMatches(_ response: InnerTubeJSON) -> [SongMatch] {
        var plays: [String: Int] = [:]
        for row in collectRenderers(response, "musicResponsiveListItemRenderer") {
            guard let videoId = row.o("playlistItemData").s("videoId") else { continue }
            // The count has a column of its own, after the title and the credit.
            plays[videoId] = (row.a("flexColumns") ?? []).dropFirst(2).lazy.compactMap {
                playCount($0.o("musicResponsiveListItemFlexColumnRenderer").o("text").runs())
            }.first
        }
        return parseSearchSongs(response).map { SongMatch(song: $0, plays: plays[$0.videoId]) }
    }

    /// "267 Mln riproduzioni" as 267,000,000. Nil in a language whose counts aren't listed here.
    static func playCount(_ text: String) -> Int? {
        guard let regex = try? NSRegularExpression(
            pattern: #"^(\d+)(?:([.,])(\d+))?\s*(\p{L}*)\.?\s*(?:plays?|riproduzion[ei]|Wiedergaben?|reproducci(?:ón|ones)|lectures?)$"#,
            options: .caseInsensitive
        ), let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        func group(_ index: Int) -> String { Range(match.range(at: index), in: text).map { String(text[$0]) } ?? "" }
        let scale: Double
        switch group(4).lowercased() {
        // Without a magnitude the separator groups thousands: "52.055".
        case "": return Int(group(1) + group(3))
        case "k", "mila": scale = 1e3
        case "m", "mln", "mio": scale = 1e6
        case "b", "mld", "mrd", "md": scale = 1e9
        default: return nil
        }
        return Double("\(group(1)).\(group(3).isEmpty ? "0" : group(3))").map { Int(($0 * scale).rounded()) }
    }
}

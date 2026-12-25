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

    /// Where the song to play for a spoken request is in `matches`, best match first: YouTube's own
    /// first, unless the same title by the same artist is there in a recording heard far more.
    ///
    /// "Iron Man, Black Sabbath" once came back led by an unofficial concert recording, on sale as
    /// "Iron Man" by Black Sabbath like the original and with nothing in its name to tell them apart;
    /// on a screen the album gives it away, but nobody sees one when asking Siri.
    ///
    /// Only the recording is ever changed, never the title or the artist, so a request that was
    /// misheard stays with what YouTube made of it. And only when the request says nothing besides
    /// those two: "live" or an album's name asks for a recording of its own.
    public static func spokenChoice(for request: String, in matches: [SongMatch]) -> Int? {
        guard let first = matches.first else { return nil }
        let known = words("\(first.song.title) \(first.song.artist)")
        guard words(request).allSatisfy({ known.contains($0) || connectors.contains($0) }) else { return 0 }
        let title = words(first.song.title)
        guard !title.isEmpty else { return 0 }
        let best = matches.indices.dropFirst()
            .filter { words(matches[$0].song.title) == title && sameArtist(matches[$0].song, first.song) }
            .max { (matches[$0].plays ?? 0, $1) < (matches[$1].plays ?? 0, $0) }
        // Ten times: two releases of one recording share their count, and near ones are a matter of taste.
        guard let best, let plays = matches[best].plays, plays >= max(first.plays ?? 0, 1) * 10 else { return 0 }
        return best
    }

    private static func sameArtist(_ a: Song, _ b: Song) -> Bool {
        if let one = a.artistId, let other = b.artistId { return one == other }
        return words(a.artist) == words(b.artist)
    }

    private static func words(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
    }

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

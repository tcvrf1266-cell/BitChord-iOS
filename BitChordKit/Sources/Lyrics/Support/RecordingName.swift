import Foundation

/// A song's title and artist taken apart, so that what a lyrics database found can be told from
/// another song, or another recording of the same one, before its words are shown.
struct RecordingName {
    /// "Song (Live) - 2011 Remaster" → "song".
    let core: String
    /// The version words in the parts `core` leaves out: "live", "remix"…
    let versions: Set<String>
    let artists: Set<String>
    /// The other names in the title: what follows a " - ", what a bracket holds. An upload is often
    /// called "Artist - Title", and a song can carry its better known name in brackets.
    private let otherNames: Set<String>
    /// "Artist" of an "Artist - Title" upload, whose channel may be a label's.
    private let leadingArtist: String?

    init(title: String, artist: String) {
        let stripped = Self.bracketed.replacing(in: title, with: " ")
        let dash = Self.dash.firstMatch(in: stripped)
        let head = Self.normalized(dash.map { stripped.kSubstring(0, $0.start) } ?? stripped)
        let tail = dash.map { stripped.kSubstring(from: $0.end) }
        let brackets = Self.bracketed.allMatches(in: title).map(\.value)
        core = head.isEmpty ? Self.normalized(title) : head
        versions = Set(Self.normalized((brackets + [tail ?? ""]).joined(separator: " ")).split(separator: " ")
            .map(String.init).filter { Self.versionWords.contains($0) })
        artists = Set(Self.artistSeparators.split(artist).map(Self.normalized).filter { !$0.isEmpty })
        otherNames = Set((brackets + [tail ?? ""]).map(Self.normalized).filter { !$0.isEmpty })
        leadingArtist = tail == nil || head.isEmpty ? nil : head
    }

    /// Whether `other` is this very recording by name: same title, same version words, an artist in
    /// common. For an answer other sources will build on.
    func isSame(as other: RecordingName) -> Bool {
        other.core == core && other.versions == versions && (artists.isEmpty || !other.artists.isDisjoint(with: artists))
    }

    /// Whether `other` is this song, in whatever version: the titles agree, allowing for
    /// "Artist - Title" and a second name in brackets, and so do the artists where both are known.
    func isSameSong(as other: RecordingName) -> Bool {
        sharesTitle(with: other) && sharesArtist(with: other)
    }

    func sharesTitle(with other: RecordingName) -> Bool {
        core == other.core || other.otherNames.contains(core) || otherNames.contains(other.core)
    }

    /// Whether a name on one side is on the other. A channel counts for its artist ("QueenVEVO").
    func sharesArtist(with other: RecordingName) -> Bool {
        let mine = artists.union([leadingArtist].compactMap { $0 })
        let theirs = other.artists.union([other.leadingArtist].compactMap { $0 })
        guard !artists.isEmpty, !other.artists.isEmpty else { return true }
        if !mine.isDisjoint(with: theirs) { return true }
        return mine.contains { a in theirs.contains { b in Self.holds(a, b) || Self.holds(b, a) } }
    }

    /// Whether the two are sung differently: one is live, a remix, a cover… and the other isn't.
    /// "Edit", "version", "mix" and "extended" are left to the length: they are as often a label's
    /// word for the ordinary recording.
    func isOtherTake(than other: RecordingName) -> Bool {
        versions.subtracting(Self.lengthWords) != other.versions.subtracting(Self.lengthWords)
    }

    /// Whether a normalized name is in Latin letters, and so can be compared: a Chinese database may
    /// file a song under another script than YouTube's.
    static func isLatin(_ name: String) -> Bool { !name.isEmpty && name.unicodeScalars.allSatisfy { $0.value < 0x250 } }

    /// One name inside another run together, long enough not to be chance.
    private static func holds(_ long: String, _ short: String) -> Bool {
        let name = short.replacingOccurrences(of: " ", with: "")
        return name.count >= 4 && long.replacingOccurrences(of: " ", with: "").contains(name)
    }

    /// Lower case, accents and apostrophes off ("ROSÉ" is "rose", "Don't" is "dont"), and only
    /// letters and digits.
    static func normalized(_ value: String) -> String {
        let bare = String(String.UnicodeScalarView(
            value.decomposedStringWithCanonicalMapping.unicodeScalars.filter {
                $0.properties.generalCategory != .nonspacingMark && !apostrophes.contains($0)
            }
        )).lowercased()
        return String(bare.map { $0.isLetter || $0.isNumber ? $0 : " " })
            .split(separator: " ").joined(separator: " ")
    }

    private static let apostrophes: Set<Unicode.Scalar> = ["'", "\u{2019}", "\u{2018}", "`", "\u{B4}"]
    private static let bracketed = LyricsRegex(#"[(\[（][^)\]）]*[)\]）]"#)
    private static let dash = LyricsRegex(#"[ \t]+[-–—][ \t]+"#)
    /// YouTube Music joins the artists with its own language's "and".
    private static let artistSeparators = LyricsRegex(
        #"\s*(?:[()\[\]（）]|,|&|;|/|、|・|\s+(?:and|e|y|et|und|x|with|feat\.?|ft\.?)\s+)\s*"#,
        caseInsensitive: true
    )
    /// Bracket words that make it a different recording, not a different label.
    private static let versionWords: Set<String> = [
        "live", "remix", "remixed", "mix", "acoustic", "unplugged", "instrumental",
        "karaoke", "cappella", "acapella", "demo", "edit", "version", "cover",
        "sped", "slowed", "reverb", "nightcore", "lofi", "orchestral", "extended",
    ]
    private static let lengthWords: Set<String> = ["mix", "edit", "version", "extended"]
}

extension Array where Element == LyricLine {
    /// The words alone, for lyrics of the right song timed on another recording of it: shown
    /// without times they are right, and scrolled at the wrong moment they are not.
    var withoutTimes: [LyricLine] {
        let words = map { LyricLine(timeMs: 0, text: $0.isGap ? "" : $0.text) }
        let kept = words.enumerated().filter { index, line in !line.isGap || (index > 0 && !words[index - 1].isGap) }.map(\.element)
        return kept.last?.isGap == true ? Array(kept.dropLast()) : kept
    }
}

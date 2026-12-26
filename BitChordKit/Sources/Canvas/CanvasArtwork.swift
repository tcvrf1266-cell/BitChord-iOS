import Foundation

/// Which provider a clip came from — read by the player UI to decide whether the backdrop
/// should keep re-tinting itself off the clip as it loops rather than settling on its first
/// frame. Spotify's Canvas gets the periodic re-tint; the other three don't (Android:
/// `CanvasSource` in `data/canvas/CanvasArtwork.kt`).
public enum CanvasSource: String, Codable, Hashable, Sendable {
    case spotify = "SPOTIFY"
    case other = "OTHER"
}

/// A looping video that stands in for a track's cover art — what Spotify calls a Canvas
/// and Apple calls motion artwork (Android: `CanvasArtwork` in `data/canvas/CanvasArtwork.kt`).
///
/// `url` is what the player mounts; `fallbackUrl` is tried once if that errors, which is how
/// the Apple provider hands over a second rendition of the same clip when the preferred one
/// won't decode. The three metadata fields are not decoration: providers search by free text
/// and will happily return the wrong album's clip, so `matches` re-checks the answer against
/// what's playing.
///
/// Loop metadata for the UI: the clip is a short segment meant to repeat for the whole track.
/// Mount `playbackURLs[0]` in an `AVPlayerLayer` and loop it (`AVPlayerLooper` for MP4, or a
/// boundary-time observer seeking back to zero for HLS); fall to `playbackURLs[1]` on error.
public struct CanvasArtwork: Codable, Hashable, Sendable {
    public var url: String
    public var fallbackUrl: String?
    /// The 3:4 tall rendition, when the provider has one beside the square (Apple's motion
    /// artwork): never mounted by the player, only offered to the iOS lock screen's full-screen
    /// key.
    public var tallUrl: String?
    public var title: String?
    public var artist: String?
    public var album: String?
    public var source: CanvasSource
    /// The track asked about was filed under a release of its own name, and the provider's results
    /// hold no full album called that: the release is the song's single, and the clip of the album
    /// the song is on is the right one for it. Nil from a provider that can't tell.
    public var standsForSingle: Bool?

    public init(
        url: String,
        fallbackUrl: String? = nil,
        tallUrl: String? = nil,
        title: String? = nil,
        artist: String? = nil,
        album: String? = nil,
        source: CanvasSource = .other,
        standsForSingle: Bool? = nil
    ) {
        self.url = url
        self.fallbackUrl = fallbackUrl
        self.tallUrl = tallUrl
        self.title = title
        self.artist = artist
        self.album = album
        self.source = source
        self.standsForSingle = standsForSingle
    }

    /// Whether this clip really belongs to the track we asked about.
    ///
    /// Title and artists must match exactly once punctuation, case and accents are stripped —
    /// a near miss here is a different song by the same artist, which is the one failure mode
    /// users notice. A label's wording is not one: "Dreams (2004 Remaster)" is "Dreams", and
    /// "30 (Deluxe Edition)" is "30" (``CanvasText/sameTitle(_:_:)``, ``CanvasText/sameAlbum(_:_:)``).
    /// The album is only held to that standard when both sides know it:
    /// BitChord resolves a track's album asynchronously after the player opens, and a track
    /// queued from search may never get one, so requiring it outright would mean no canvas
    /// at all for most of a session.
    public func matches(title wantTitle: String, artist wantArtist: String, album wantAlbum: String?) -> Bool {
        let titleOk = title == nil || wantTitle.isBlankForCanvas ||
            CanvasText.sameTitle(title!, wantTitle)

        let titleArtists = wantArtist.canvasArtists
        let ourArtists = (artist ?? "").canvasArtists
        let artistOk = artist == nil || wantArtist.isBlankForCanvas ||
            (!titleArtists.isEmpty && !ourArtists.isEmpty &&
                titleArtists.allSatisfy { want in ourArtists.contains(want) })

        let albumOk = album.isNullOrBlankForCanvas || wantAlbum.isNullOrBlankForCanvas ||
            CanvasText.sameAlbum(album!, wantAlbum!) ||
            (standsForSingle == true && CanvasText.isNamedAfterSong(album: wantAlbum!, title: wantTitle))

        return titleOk && artistOk && albumOk
    }

    /// Apple serves motion artwork as HLS; Spotify, Tidal and the community index serve MP4.
    public var isHLS: Bool {
        url.lowercased().contains(".m3u8")
    }

    /// URLs to mount in order: the primary clip, then the fallback rendition when present.
    public var playbackURLs: [URL] {
        [url, fallbackUrl].compactMap { $0 }.compactMap(URL.init(string:))
    }
}

// MARK: - Text matching

extension String {
    /// Case, accents and punctuation all differ between YouTube Music, Apple and Tidal for
    /// the same release — "Beyoncé - CRAZY IN LOVE (feat. JAY-Z)" against "Beyonce Crazy in
    /// Love feat Jay Z". Fold all three away before comparing.
    var normalizedForCanvasMatch: String {
        folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .init(identifier: "en_US_POSIX"))
            .lowercased()
            .unicodeScalars.map { scalar in
                (CharacterSet.letters.contains(scalar) || CharacterSet.decimalDigits.contains(scalar) ||
                    CharacterSet.whitespaces.contains(scalar)) ? Character(scalar) : " "
            }.reduce(into: "") { $0.append($1) }
            .split(separator: " ", omittingEmptySubsequences: true)
            .joined(separator: " ")
    }

    /// One credit string into its individual artists. Every service picks its own separator —
    /// commas, ampersands, "feat.", a bare "x" between collaborators — so comparing the joined
    /// strings would fail on formatting alone.
    var canvasArtists: [String] {
        canvasSplitArtists(self)
    }

    var isBlankForCanvas: Bool {
        trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var isNullOrBlankForCanvas: Bool { isBlankForCanvas }
}

extension Optional where Wrapped == String {
    var isNullOrBlankForCanvas: Bool {
        switch self {
        case .none: return true
        case .some(let value): return value.isBlankForCanvas
        }
    }
}

func canvasSplitArtists(_ raw: String) -> [String] {
    CanvasText.artistSeparators.split(raw)
        .map { $0.normalizedForCanvasMatch }
        .filter { !$0.isBlankForCanvas }
}

enum CanvasText {
    /// `(?:\s*,\s*|\s*&\s*|\s+×\s+|\s+x\s+|\bfeat\.?\b|\bft\.?\b|\bfeaturing\b|\bwith\b)`,
    /// case-insensitive — the same separator set as Android's `ARTIST_SEPARATORS`.
    static let artistSeparators: NSRegularExpression = {
        try! NSRegularExpression(
            pattern: "(?:\\s*,\\s*|\\s*&\\s*|\\s+×\\s+|\\s+x\\s+|\\bfeat\\.?\\b|\\bft\\.?\\b|\\bfeaturing\\b|\\bwith\\b)",
            options: .caseInsensitive
        )
    }()

    /// YouTube Music titles carry packaging the catalogue services never see — "| Official
    /// Video", bracketed tags, "(Lyrical)". Searching with it finds nothing and matching
    /// against it rejects everything, so it comes off before either. Same treatment as the
    /// lyrics lookup gives it (Android: `CanvasRepository.cleaned`).
    static func cleanedTrackText(_ value: String) -> String {
        let withoutNoise = noise.stringByReplacingMatches(
            in: value, range: NSRange(value.startIndex..., in: value), withTemplate: " ")
        let beforePipe = withoutNoise.components(separatedBy: " | ").first ?? withoutNoise
        let collapsed = beforePipe.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return collapsed.isEmpty ? value : collapsed
    }

    // MARK: A label's wording

    /// The same song title, whatever the label added about its remaster or its guests. Live, Remix
    /// and any other word stay part of the title.
    static func sameTitle(_ one: String, _ other: String) -> Bool {
        same(one, other) { plain($0, noteWords: remasterWords, dropping: remasterNotes) }
    }

    /// The same for an album, whose deluxe and anniversary editions share their artwork.
    static func sameAlbum(_ one: String, _ other: String) -> Bool {
        same(one, other, plainAlbum)
    }

    /// Whether `album` is called what the song is: its single, or the album it gives the name to.
    static func isNamedAfterSong(album: String, title: String) -> Bool {
        plainAlbum(album) == plain(title, noteWords: remasterWords, dropping: remasterNotes)
    }

    /// Apple ends the name of every single and EP with what it is.
    static func isMarkedSingle(_ album: String) -> Bool {
        guard let dash = dashes(in: album).last else { return false }
        return releaseKinds.contains(album[dash.upperBound...].trimmingCharacters(in: .whitespaces).lowercased())
    }

    private static func same(_ one: String, _ other: String, _ plain: (String) -> String) -> Bool {
        one.normalizedForCanvasMatch == other.normalizedForCanvasMatch || plain(one) == plain(other)
    }

    private static func plainAlbum(_ album: String) -> String {
        var name = album
        if isMarkedSingle(album), let dash = dashes(in: album).last { name = String(album[..<dash.lowerBound]) }
        return plain(name, noteWords: remasterWords.union(editionWords), dropping: remasterNotes.union(editionNotes))
    }

    /// `name` without its bracketed or dashed notes, a note being one made only of `noteWords` and
    /// numbers with at least one of `dropping`: "(2012 Remaster)" goes, "(Live / 2012 Remaster)"
    /// stays. A bracket naming the guests or the film goes too. A name with nothing left is compared whole.
    private static func plain(_ name: String, noteWords: Set<String>, dropping: Set<String>) -> String {
        func isNote(_ text: Substring) -> Bool {
            let words = String(text).normalizedForCanvasMatch.split(separator: " ").map(String.init)
            return words.contains(where: dropping.contains) &&
                words.allSatisfy { noteWords.contains($0) || $0.first?.isNumber == true }
        }
        func isCredit(_ text: Substring) -> Bool {
            guard let first = String(text).normalizedForCanvasMatch.split(separator: " ").first else { return false }
            return ["feat", "ft", "featuring", "from"].contains(first)
        }
        var text = name
        for match in brackets.matches(in: name, range: NSRange(name.startIndex..., in: name)).reversed() {
            guard let whole = Range(match.range, in: name), let inside = Range(match.range(at: 1), in: name),
                  isNote(name[inside]) || isCredit(name[inside]) else { continue }
            text.replaceSubrange(whole, with: " ")
        }
        if let dash = dashes(in: text).first(where: { isNote(text[$0.upperBound...]) }) { text = String(text[..<dash.lowerBound]) }
        // "÷" has no letter to compare by.
        let left = text.normalizedForCanvasMatch
        if !left.isEmpty { return left }
        let bare = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return bare.isEmpty ? name.normalizedForCanvasMatch : bare
    }

    private static func dashes(in text: String) -> [Range<String.Index>] {
        dash.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { Range($0.range, in: text) }
    }

    private static let brackets = try! NSRegularExpression(pattern: "[(\\[]([^()\\[\\]]*)[)\\]]")
    private static let dash = try! NSRegularExpression(pattern: "\\s+[-–—]\\s+")
    private static let releaseKinds: Set<String> = ["single", "ep"]
    private static let remasterNotes: Set<String> = ["remaster", "remastered"]
    private static let remasterWords = remasterNotes.union(["digital", "digitally", "in", "the", "album", "version", "edition", "anniversary"])
    private static let editionNotes: Set<String> = ["deluxe", "expanded", "anniversary", "edition"]
    private static let editionWords = editionNotes.union(["super", "special", "limited", "collector", "collectors", "s", "box", "set", "bonus", "track", "tracks"])

    private static let noise: NSRegularExpression = {
        try! NSRegularExpression(
            pattern: "\\((?:from|official|lyrical|video|audio)[^)]*\\)|\\[[^\\]]*\\]|" +
                "\\b(?:official (?:video|audio|music video)|lyrical|full song|4k video)\\b",
            options: .caseInsensitive
        )
    }()
}

private extension NSRegularExpression {
    func split(_ string: String) -> [String] {
        let range = NSRange(string.startIndex..., in: string)
        var parts: [String] = []
        var start = string.startIndex
        for match in matches(in: string, range: range) {
            guard let matchRange = Range(match.range, in: string) else { continue }
            parts.append(String(string[start..<matchRange.lowerBound]))
            start = matchRange.upperBound
        }
        parts.append(String(string[start...]))
        return parts
    }
}

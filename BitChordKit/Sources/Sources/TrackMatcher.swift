import Foundation
import BitChordCore

// Ports data/sources/TrackMatcher.kt, rule for rule.

/// Decides whether one catalogue's track is the same recording as another's, and what to ask that
/// catalogue for in the first place.
///
/// Both failure modes are silent:
/// - **Too loose** and the wrong recording plays under the right title — a cover, a remix, an
///   hour-long loop — with nothing on screen to say so.
/// - **Too strict** and the source the user configured is quietly never used, which is what
///   a title with a `(From "<film>")` suffix and one credited singer does against a catalogue
///   holding the same audio under the bare title and both singers of the duet.
///
/// The way out of both is to be explicit about *which part of a title carries identity*. A title is
/// taken apart into its words (must agree exactly), its version markers — remix, live, acoustic
/// (must agree exactly, both directions) — and its context, everything thrown away with the
/// brackets (never a veto, only a tie-break). Artist and runtime are then checked against that.
public enum TrackMatcher {

    /// What a cross-source match is made on.
    public struct Target: Hashable, Sendable {
        public var title: String
        public var artist: String
        /// Runtime in whole seconds; nil when the queue row never carried one.
        public var durationSec: Int?
        /// Release name, when the queue knows it. Separates catalogue collisions.
        public var album: String?
        /// Explicit/clean edition; nil when the originating catalogue did not say.
        public var isExplicit: Bool?
        /// Music-video timing includes visual intros/outros that catalogue audio omits.
        public var isVideo: Bool
        /// The YouTube video this is a copy of, when it is one. An addon that files its catalogue
        /// under YouTube ids can be asked for it straight away, with no search (see
        /// ``DirectLookups``).
        public var youTubeId: String?

        public init(
            _ title: String,
            _ artist: String = "",
            durationSec: Int? = nil,
            album: String? = nil,
            isExplicit: Bool? = nil,
            isVideo: Bool = false,
            youTubeId: String? = nil
        ) {
            self.title = title
            self.artist = artist
            self.durationSec = durationSec
            self.album = album
            self.isExplicit = isExplicit
            self.isVideo = isVideo
            self.youTubeId = youTubeId.flatMap(TrackMatcher.youTubeId(of:))
        }
    }

    public static func targetOf(_ song: Song) -> Target {
        Target(
            song.title,
            song.artist,
            durationSec: secondsOf(song.durationText),
            album: song.albumName,
            isExplicit: song.isExplicit,
            isVideo: song.isVideo,
            youTubeId: song.videoId
        )
    }

    /// `id` when it is a YouTube video id (eleven of `A–Z a–z 0–9 - _`), nil for anything else — a
    /// source-backed track's packed key, a local file, an empty string.
    public static func youTubeId(of id: String) -> String? {
        guard id.utf8.count == 11, SourceRegistry.parseTrackKey(id) == nil else { return nil }
        let allowed = id.unicodeScalars.allSatisfy { scalar in
            switch scalar {
            case "A"..."Z", "a"..."z", "0"..."9", "-", "_": return true
            default: return false
            }
        }
        return allowed ? id : nil
    }

    // MARK: Asking

    /// What to put to a source's search box, best query first.
    ///
    /// The raw title is deliberately not one of them: a YouTube title carries the packaging —
    /// `Paniyon Sa (From "Satyamev Jayate")` — and handing that to a catalogue that lists the track
    /// as `Paniyon Sa` asks it to match on words it has never stored. The second query drops the
    /// artist, for catalogues that credit the composer or the film rather than the singer.
    ///
    /// A title printed in two scripts (`又三郎 - Matasaburo`) also asks for each half on its own,
    /// without the artist: a catalogue files the track under one script or the other, and the two
    /// together match neither (hajimAIM/BitChord-iOS 35650cdc).
    public static func queries(_ target: Target) -> [String] {
        let parts = parseTitle(target.title, artist: target.artist)
        let title = searchable(parts.words, parts.languageWords + parts.versions)
        if title.nonBlank == nil { return [] }
        let artist = primaryArtist(target.artist)
        var out = artist.nonBlank == nil ? [title] : ["\(title) \(artist)", title]
        out += parts.scriptHalves.map { searchable($0, parts.versions) }
        var seen = Set<String>()
        return out.filter { $0.nonBlank != nil && seen.insert($0).inserted }
    }

    /// The title with the packaging taken off, version markers kept.
    static func searchableTitle(_ title: String, artist: String = "") -> String {
        let parts = parseTitle(title, artist: artist)
        return searchable(parts.words, parts.languageWords + parts.versions)
    }

    private static func searchable(_ words: [String], _ versions: [String]) -> String {
        (words + versions).joined(separator: " ")
    }

    /// The first credited artist — who a catalogue most likely files the track under.
    static func primaryArtist(_ artist: String) -> String {
        (artistSeparators.split(artist.lowercased()).first ?? "").trimmingCharacters(in: .whitespaces)
    }

    /// Whether both credits name at least one of the same artists.
    public static func sharesArtist(_ wanted: String, _ got: String) -> Bool {
        let want = artistNames(wanted)
        let have = artistNames(got)
        return !want.isEmpty && !have.isEmpty && want.contains { w in have.contains { h in sameArtist(w, h) } }
    }

    // MARK: Judging

    /// The best of `candidates` that is genuinely `target`, or nil. Best, not first: a search
    /// answers with the single, the album cut, a sped-up edit and a karaoke version in whatever
    /// order the backend likes, and the runtime and fuller credit break that tie.
    public static func best(_ candidates: [Song], _ target: Target) -> Song? {
        ranked(candidates, target).first
    }

    /// The catalogue counterpart for a music-video upload the listener explicitly switched to audio.
    ///
    /// A video and its song can differ by well over a minute (intro, outro, dialogue), which the
    /// ordinary matcher must reject. Here an exact recording title, identical version markers and a
    /// shared artist establish the relationship; duration only ranks equivalent releases. A cover,
    /// remix or karaoke version still can't cross the switch.
    public static func bestOfficialAudioForVideo(_ candidates: [Song], _ target: Target) -> Song? {
        let wanted = parseTitle(target.title, artist: target.artist)
        guard !wanted.core.isEmpty else { return nil }
        let scored: [(Song, Int)] = candidates.compactMap { candidate in
            let got = parseTitle(candidate.title, artist: candidate.artist)
            guard sameTitle(wanted, got), wanted.versions == got.versions, wanted.languages == got.languages,
                  standsIn(title: target.title, artist: target.artist) == standsIn(title: candidate.title, artist: candidate.artist),
                  let artist = artistScore(target.artist, candidate.artist) else { return nil }
            var duration = 0
            if let expected = target.durationSec {
                duration = secondsOf(candidate.durationText).map { -abs(expected - $0) } ?? -120
            }
            return (candidate, artist * 1_000 + duration)
        }
        return stableSortedDescending(scored).first?.0
    }

    /// What a listener's own upload says it is: "John Coltrane - Blue Train", "Nefertiti by Miles
    /// Davis", sent in by someone who is neither. The row credits the uploader, so the artist has to
    /// be read from the title. Either half of a dash can be the artist, so both readings come back;
    /// ``sameRecording(_:_:)`` decides between them.
    public static func readingsOfTitle(_ target: Target) -> [Target] {
        func reading(_ title: String, _ artist: String) -> Target? {
            let title = title.trimmingCharacters(in: .whitespaces)
            // "Wynton Kelly Trio (Wes Montgomery)", "Charlie "Bird" Parker": neither is the name's.
            let artist = nickname.replacing(in: bracketed.replacing(in: artist, with: " "), with: " ").trimmingCharacters(in: .whitespaces)
            guard !parseTitle(title).core.isEmpty, !artistNames(artist).isEmpty, !sharesArtist(artist, target.artist) else { return nil }
            var read = target
            read.title = title
            read.artist = artist
            return read
        }
        let title = listNumber.replacing(in: target.title, with: "")
        let halves = uploadSeparator.split(title).filter { $0.nonBlank != nil }
        if halves.count == 2 {
            return [reading(halves[1], halves[0]), reading(halves[0], halves[1])].compactMap { $0 }
        }
        guard halves.count == 1, let by = title.range(of: " by ", options: [.caseInsensitive, .backwards]) else { return [] }
        return [reading(String(title[..<by.lowerBound]), String(title[by.upperBound...]))].compactMap { $0 }
    }

    /// The candidate that is the very recording a title reading names (``readingsOfTitle(_:)``), or
    /// nil. The uploader vouches for nothing, so everything has to agree: title, take, the artist by
    /// name, and the length to ``uploadDriftSec``, which is what tells one take of a jazz standard
    /// from the next.
    public static func sameRecording(_ candidates: [Song], _ reading: Target) -> Song? {
        ranked(candidates.filter {
            withinSeconds($0, reading, uploadDriftSec) && sharesArtist(reading.artist, $0.artist)
        }, reading).first
    }

    /// Every candidate that really is `target`, most confident first. The whole list rather than
    /// the winner: which copy to open is a quality question, and that belongs to
    /// ``SourceResolver``.
    public static func ranked(_ candidates: [Song], _ target: Target) -> [Song] {
        let scored: [(Song, Int)] = candidates.compactMap { candidate in
            score(candidate, target).map { (candidate, $0) }
        }
        // A runtime-identical cover is only a last-resort explanation for catalogues crediting the
        // same master differently. If the search also returned anything carrying the requested
        // artist, the different-artist rows leave contention — which also avoids opening their
        // stream URLs while a correct result waits.
        let credited = scored.filter { artistScore(target.artist, $0.0.artist) != nil }
        return stableSortedDescending(credited.isEmpty ? scored : credited).map(\.0)
    }

    /// How confident this is the same recording, or nil when it is not one. Nil is the common and
    /// safe answer: it costs a source its turn, and YouTube still plays what was asked for.
    public static func score(_ candidate: Song, _ target: Target) -> Int? {
        let wanted = parseTitle(target.title, artist: target.artist)
        let got = parseTitle(candidate.title, artist: candidate.artist)
        guard sameTitle(wanted, got),
              standsIn(title: target.title, artist: target.artist) == standsIn(title: candidate.title, artist: candidate.artist)
        else { return nil }
        // Both directions: the album cut must not land on the live take, nor the reverse. The release
        // can name the take instead of the row: a plain title on "(Karaoke Version)" is the karaoke,
        // and one on "Kalyani (Remix)" completes a request for the remix, never the other way round,
        // because "Party Mix 2024" says nothing about the song.
        let album = candidate.albumName?.nonBlank ?? ""
        let albumMarks = Set(parseTitle(album).versions).subtracting(noVocalTakes)
        let takes = Set(got.versions).union(albumMarks.intersection(wanted.versions)).union(noVocalAlbum(album))
        guard Set(wanted.versions) == takes, wanted.languages == got.languages else { return nil }

        let creditedArtist = artistScore(target.artist, candidate.artist)
        // A music video may carry a long visual intro. That drift is credible only when the row
        // names the same artist; duration must never make an unrelated artist into the song.
        guard let duration = durationScore(
            target.durationSec,
            secondsOf(candidate.durationText),
            allowVideoDrift: creditedArtist != nil
        ) else { return nil }

        let artist: Int
        if let creditedArtist {
            artist = creditedArtist
        } else if !target.isVideo, withinSeconds(candidate, target, creditOverrideSec) {
            // The credits name different people, sometimes because they describe the same
            // recording from different ends: YouTube Music may file a film song under the composer
            // who wrote it, and every store under the singer. A runtime agreeing to the second is
            // the same master; a cover or remix essentially never lands there. Only an exact
            // runtime may stand in, and never a music video's (a 3:30 track by one artist would
            // otherwise pass for another artist's 3:31 video of the same title).
            artist = creditsDisagree
        } else {
            return nil
        }
        guard let explicit = explicitScore(target.isExplicit, candidate.isExplicit) else { return nil }
        return base + artist + duration + albumScore(target.album, candidate.albumName) + explicit
            + contextScore(wanted, got)
    }

    /// Whether otherwise valid rows describe more than one release while the requested track gives
    /// no release to choose between them. JioSaavn has catalogue collisions where title and artist
    /// agree and the audio doesn't, and a different recording can be a second nearer in runtime.
    public static func hasConflictingAlbums(_ candidates: [Song], _ target: Target) -> Bool {
        if let album = target.album, album.nonBlank != nil { return false }
        let comparable = target.durationSec != nil
            ? candidates.filter { withinSeconds($0, target, durationLimitSec) }
            : candidates
        // No catalogue audio within the normal song window: an unlabelled music video with a long
        // intro. Release disagreement can't be resolved from that runtime and must not veto the
        // search's top same-artist result.
        if target.durationSec != nil, comparable.isEmpty { return false }
        return Set(comparable.compactMap { albumKey($0.albumName) }).count > 1
    }

    /// Resolves a JioSaavn release collision only when one close candidate is plainly more fully
    /// credited than every other (a film's original release names the whole vocal ensemble;
    /// compilations cut it down). A tie is not enough to guess on.
    public static func uniquelyMostCreditedCloseMatch(_ candidates: [Song], _ target: Target) -> Song? {
        let close = candidates.filter { withinSeconds($0, target, durationLimitSec) }
        guard close.count >= 2 else { return nil }
        let counted = close.map { ($0, artistNames($0.artist).count) }
        guard let top = counted.map(\.1).max(), top >= 2 else { return nil }
        let winners = counted.filter { $0.1 == top }
        return winners.count == 1 ? winners[0].0 : nil
    }

    /// Whether `candidate` states a runtime within `seconds` of `target`'s. Both halves are
    /// requirements: an unstated runtime is not a near miss, it is a candidate that can't be checked.
    public static func withinSeconds(_ candidate: Song, _ target: Target, _ seconds: Int) -> Bool {
        guard let wanted = target.durationSec, let got = secondsOf(candidate.durationText) else { return false }
        return abs(wanted - got) <= seconds
    }

    /// Yes/no, for the YouTube seed lookup behind autoplay and for tests.
    public static func matches(_ candidate: Song, title: String, artist: String, durationSec: Int? = nil) -> Bool {
        score(candidate, Target(title, artist, durationSec: durationSec)) != nil
    }

    /// Whether two runtimes differ by more than ``durationLimitSec`` — a cached or live stream that
    /// is a different edit from the requested catalogue track.
    public static func isSevereMismatch(expectedSec: Int?, actualSec: Int?) -> Bool {
        guard let expectedSec, let actualSec else { return false }
        return abs(actualSec - expectedSec) > durationLimitSec
    }

    // MARK: Title

    struct TitleParts: Hashable {
        /// The title proper, lowercased, one entry per word.
        var words: [String]
        /// `words` with everything but letters and digits removed — what identity is compared on.
        var core: String
        /// Markers meaning a different take: `remix`, `live`, `acoustic`. Sorted, like Kotlin's
        /// `sortedSetOf`, so the searchable title lists them in a stable order.
        var versions: [String]
        /// The language a take is labelled with, `(Spanish Version)` or `(Versione spagnola)`, as an
        /// ISO code: one song sung in two languages shares title, artist, album and length.
        var languages: Set<String> = []
        /// The label's own words, for the query.
        var languageWords: [String] = []
        /// Words dropped with the packaging. A tie-break hint, never a veto.
        var context: Set<String>
        /// The two halves of a title printed in two scripts — `又三郎 - Matasaburo` — each as its
        /// own words; empty for every other title. Japanese releases are filed under one script in
        /// one catalogue and the other in the next, so either half alone is the title.
        var scriptHalves: [[String]] = []

        /// `core` and the core of each `scriptHalves` entry: any of them is this title.
        var cores: Set<String> { Set([core] + scriptHalves.map { $0.joined() }) }
    }

    /// Whether two titles share a core: the whole title, or one script's half of it.
    private static func sameTitle(_ wanted: TitleParts, _ got: TitleParts) -> Bool {
        guard !wanted.core.isEmpty, !got.core.isEmpty else { return false }
        let theirs = got.cores
        return wanted.cores.contains { !$0.isEmpty && theirs.contains($0) }
    }

    /// The title words of `text`: letters and digits only, joining words dropped.
    private static func wordsOf(_ text: String) -> [String] {
        wordSplit.split(text).map(alnum).filter { !$0.isEmpty && !joiningWords.contains($0) }
    }

    static func parseTitle(_ raw: String, artist: String = "") -> TitleParts {
        var versions = Set<String>()
        var context = Set<String>()
        var languages: [(word: [String], code: String)] = []
        /// A dropped segment: a language label, or whatever ``classify(_:_:_:)`` makes of it.
        func file(_ segment: String) {
            if let label = languageLabel(segment) { languages.append(label) } else { classify(segment, &versions, &context) }
        }
        // `(part. Clara Lima)` is a guest credit as YouTube Music Brazil prints it, not a part of the song.
        var text = brazilianFeaturing.replacing(in: raw.lowercased().replacingOccurrences(of: "&", with: " and "), with: " ")

        // Bracketed asides, innermost first: `(From "Satyamev Jayate")`, `[Official Audio]`.
        for _ in 0..<bracketPasses {
            let matches = bracketed.regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
            if matches.isEmpty { break }
            var rebuilt = ""
            var cursor = text.startIndex
            for match in matches {
                guard let whole = Range(match.range, in: text), let inner = Range(match.range(at: 1), in: text) else { continue }
                rebuilt += text[cursor..<whole.lowerBound]
                file(String(text[inner]))
                rebuilt += " "
                cursor = whole.upperBound
            }
            rebuilt += text[cursor...]
            text = rebuilt
        }
        // An unbalanced bracket — a title truncated mid-aside — takes the rest of the line with it.
        if let open = text.firstIndex(where: { $0 == "(" || $0 == "[" }) {
            file(String(text[open...]))
            text = String(text[..<open])
        }

        // A title and its transliteration either side of a dash: `又三郎 - Matasaburo`. Recorded
        // before the dash pass below drops one of them, and only when one half is entirely Latin
        // and the other has no Latin letters at all: `Song - 2011 Remaster` is not this.
        let halves = dash.split(text)
            .map { wordsOf($0) }
            .filter { !$0.isEmpty && !isArtistName($0.joined(separator: " "), artist) }
        let scriptHalves = halves.count == 2 && Set(halves.map { scriptOf($0.joined()) }) == [.latin, .other]
            ? halves : []

        // Dash- and pipe-separated tails: "Paniyon Sa - Satyamev Jayate", "Song | Official Video".
        // The "Artist - Title" upload convention inverts it, so a head that is just the artist's
        // name hands over to the tail.
        for _ in 0..<dashPasses {
            guard let match = dash.firstMatch(in: text), let range = Range(match.range, in: text) else { break }
            let head = String(text[..<range.lowerBound])
            let tail = String(text[range.upperBound...])
            if isArtistName(head, artist) {
                classify(head, &versions, &context) // a name, never a language label ("English Teacher - …")
                text = tail
            } else {
                file(tail)
                text = head
            }
        }

        // A feat. credit belongs to the artist field wherever a catalogue prints it.
        text = featuring.replacing(in: text, with: " ")

        var words = wordsOf(text)
        // "Paniyon Sa Full Song", "Tum Hi Ho Audio": an unbracketed trailing label. Never stripped
        // to nothing — a track really called "Song" keeps its name. A take that can't be a title word
        // counts as one without brackets too: "Kizuna No Kiseki Instrumental".
        while words.count > 1, let last = words.last, trailingNoise.contains(last) || trailingTakes.contains(last) {
            if trailingTakes.contains(last) { versions.insert(last) }
            words.removeLast()
        }
        return TitleParts(words: words, core: foldLatin(words.joined()), versions: versions.sorted(),
                          languages: Set(languages.map(\.code)), languageWords: languages.first?.word ?? [], context: context,
                          scriptHalves: scriptHalves)
    }

    /// The missing voice or band an album declares for all its rows: "(Karaoke Version)", "[Instrumental]".
    /// Nothing for "Album + Instrumental" or "(Instrumental & Vocal)", which hold the sung one as well.
    private static func noVocalAlbum(_ album: String) -> Set<String> {
        var text = album.lowercased().replacingOccurrences(of: "&", with: " and ")
        var segments: [String] = []
        for _ in 0..<bracketPasses {
            for match in bracketed.regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                if let inner = Range(match.range(at: 1), in: text) { segments.append(String(text[inner])) }
            }
            text = bracketed.replacing(in: text, with: " ")
        }
        segments += dash.split(text).dropFirst()
        return segments.reduce(into: []) { takes, segment in
            let words = wordSplit.split(segment).map(alnum).filter { !$0.isEmpty }
            guard !segment.contains(where: { "+/,".contains($0) }), !words.contains(where: albumJoiningWords.contains) else { return }
            let named = zip(words, words.dropFirst()).contains { noVocalTakes.contains($0) && albumTakeLabels.contains($1) }
            guard named || words.allSatisfy({ noVocalTakes.contains($0) || albumTakeLabels.contains($0) }) else { return }
            takes.formUnion(noVocalTakes.intersection(words))
        }
    }

    /// The language a dropped segment names, when naming one is all it does: `Spanish Version`,
    /// `Versione spagnola`, `en español`, `Korean Ver.`. Nil for `French Montana Remix`.
    private static func languageLabel(_ segment: String) -> (word: [String], code: String)? {
        let words = wordSplit.split(segment.lowercased()).map { foldLatin(alnum($0)) }.filter { !$0.isEmpty }
        let codes = Set(words.compactMap { languageNames[$0] })
        guard codes.count == 1, let code = codes.first,
              words.allSatisfy({ languageNames[$0] != nil || languageLabelWords.contains($0) }) else { return nil }
        return (words, code)
    }

    /// Files one dropped segment under versions or context. A segment naming a take is identity;
    /// everything else is packaging. `Album Version`, `Radio Edit` and friends read like takes and
    /// describe the ordinary release.
    private static func classify(_ segment: String, _ versions: inout Set<String>, _ context: inout Set<String>) {
        let words = wordSplit.split(segment).map(alnum).filter { !$0.isEmpty }
        guard !words.isEmpty else { return }
        if neutralSegments.contains(words.joined()) { return }
        let marks = words.filter { versionWords.contains($0) }
        if !marks.isEmpty {
            versions.formUnion(marks)
            return
        }
        context.formUnion(words.filter { $0.count > 2 && !noiseWords.contains($0) })
    }

    /// Whether `text` is nothing but (part of) `artist` — the "Artist - Title" upload shape.
    private static func isArtistName(_ text: String, _ artist: String) -> Bool {
        guard artist.nonBlank != nil else { return false }
        let words = wordSplit.split(text).map(alnum).filter { !$0.isEmpty }
        guard !words.isEmpty else { return false }
        let credited = Set(
            wordSplit.split(artist.lowercased()).map(alnum).filter { !$0.isEmpty }
        )
        return words.allSatisfy { credited.contains($0) }
    }

    // MARK: Artist

    /// Points for the credit agreeing, nil when it disagrees. A partial credit must survive — a
    /// duet's "Atif Aslam" and "Atif Aslam, Tulsi Kumar" are one recording — and a side with no
    /// credit at all scores zero: there is nothing to disagree with.
    private static func artistScore(_ wanted: String, _ got: String) -> Int? {
        let want = artistNames(wanted)
        let have = artistNames(got)
        if want.isEmpty || have.isEmpty { return 0 }
        // "ヨルシカ" and "Yorushika" are one artist no letter-by-letter comparison can see: a credit
        // in one script against one in the other is no evidence either way, the zero a missing
        // credit scores.
        guard sharesArtist(wanted, got) else { return differentScripts(want, have) ? 0 : nil }
        return want == have ? artistExact : artistShared
    }

    /// Whether a row is somebody standing in for the artist it names: "Smooth Criminal (In The Style Of
    /// Michael Jackson)" by "Michael Jackson Karaoke's band". Such a credit holds the artist's whole
    /// name, so nothing else tells it from the real one.
    private static func standsIn(title: String, artist: String) -> Bool {
        standInTitle.contains(in: title) || standInArtist.contains(in: artist)
    }

    /// The credited artists, each as its own list of words, so containment is checked on whole
    /// names ("Queen" is not one of "Queensrÿche"'s artists). Single letters go: "A. R. Rahman" is
    /// "AR Rahman".
    static func artistNames(_ value: String) -> Set<[String]> {
        Set(
            artistSeparators.split(foldLatin(value.lowercased()))
                .map { name in
                    // Single letters go, but not a one-character name in a script whose
                    // characters are whole words.
                    wordSplit.split(name).map(alnum).filter { $0.count > 1 || scriptOf($0) == .other }
                }
                .filter { !$0.isEmpty }
        )
    }

    private static func sameArtist(_ a: [String], _ b: [String]) -> Bool { runOf(a, b) || runOf(b, a) }

    /// Latin letters without their accents, for comparing only: "Şımarık" and the "Simarik" an
    /// upload without a Turkish keyboard files it under are one title, and "Müslüm Gürses" is
    /// "Muslum Gurses" (Android 1.10.1, #1179). Turkish dotless ı has no decomposition, so it is
    /// mapped by hand. Latin only: other scripts carry vowels as combining marks (Hindi's matras),
    /// and dropping those would make different words equal. Queries keep the accents.
    static func foldLatin(_ text: String) -> String {
        var folded = String.UnicodeScalarView()
        for scalar in text.precomposedStringWithCanonicalMapping.unicodeScalars {
            if scalar == "\u{0131}" {
                folded.append("i")
            } else if isLatinLetter(scalar) {
                for piece in String(scalar).decomposedStringWithCanonicalMapping.unicodeScalars
                where piece.properties.generalCategory != .nonspacingMark {
                    folded.append(piece)
                }
            } else {
                folded.append(scalar)
            }
        }
        return String(folded)
    }

    /// Latin-1 Supplement through Latin Extended-B, and Latin Extended Additional: the blocks
    /// whose letters decompose into a base letter and its accents.
    private static func isLatinLetter(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x00C0...0x024F, 0x1E00...0x1EFF: return scalar.properties.isAlphabetic
        default: return false
        }
    }

    /// `word` reduced to what identity is compared on: its letters and digits, in any script
    /// (hajimAIM/BitChord-iOS 35650cdc). Keeping only a-z0-9, as this port did, erased every
    /// Japanese, Korean, Chinese, Cyrillic, ... character (a title in them became an empty query
    /// and no source was ever asked) and every accented letter ("Café" became "caf", so
    /// ``foldLatin(_:)`` never saw it). Accented Latin and full-width ASCII fold to plain ASCII;
    /// other scripts are kept as written.
    static func alnum(_ word: String) -> String {
        var out = ""
        for c in word where c.isLetter || c.isNumber {
            if c.isASCII { out.append(c) } else { out += fold(c) }
        }
        return out
    }

    private static func fold(_ c: Character) -> String {
        if let plain = latinLetters[c] { return plain }
        guard let first = c.unicodeScalars.first?.value else { return String(c) }
        switch first {
        case 0xFF01...0xFF5E:
            return String(c).folding(options: .widthInsensitive, locale: nil).lowercased()
        case 0x0000...0x024F, 0x1E00...0x1EFF:
            return foldLatin(String(c))
        default:
            return String(c)
        }
    }

    /// Latin letters no decomposition reaches: letters of their own, not accented ones.
    private static let latinLetters: [Character: String] = ["ø": "o", "ł": "l", "đ": "d", "ħ": "h"]

    enum Script: Hashable { case latin, other, mixed, none }

    /// Which script the letters of an already-``alnum(_:)``'d string are in. Digits don't count.
    static func scriptOf(_ text: String) -> Script {
        let latin = text.contains { $0.isLetter && $0.isASCII }
        let other = text.contains { $0.isLetter && !$0.isASCII }
        switch (latin, other) {
        case (true, true): return .mixed
        case (true, false): return .latin
        case (false, true): return .other
        case (false, false): return .none
        }
    }

    /// Whether one credit is written only in Latin letters and the other has none.
    private static func differentScripts(_ a: Set<[String]>, _ b: Set<[String]>) -> Bool {
        Set([scriptOf(a.flatMap { $0 }.joined()), scriptOf(b.flatMap { $0 }.joined())]) == [.latin, .other]
    }

    /// Whether `outer` contains `inner` as a run of whole words.
    private static func runOf(_ outer: [String], _ inner: [String]) -> Bool {
        guard !inner.isEmpty, inner.count <= outer.count else { return false }
        return (0...(outer.count - inner.count)).contains { Array(outer[$0..<($0 + inner.count)]) == inner }
    }

    // MARK: Duration, album, explicit

    /// Points for the runtimes agreeing, nil when too far apart to be the same recording. The
    /// strongest signal there is: it catches the ten-minute loop, the album-side upload, the snippet.
    private static func durationScore(_ wanted: Int?, _ got: Int?, allowVideoDrift: Bool) -> Int? {
        guard let wanted, let got else { return 0 }
        let drift = abs(wanted - got)
        if drift > durationLimitSec, allowVideoDrift, drift <= videoDurationLimitSec { return 0 }
        if drift > durationLimitSec { return nil }
        return drift <= durationTightSec ? durationTight : durationLoose
    }

    /// Exact release agreement outweighs a tight-versus-loose runtime, so the known album beats a
    /// different release one second closer. Disagreement is not a veto: compilations hold masters.
    private static func albumScore(_ wanted: String?, _ got: String?) -> Int {
        guard let want = albumKey(wanted), let have = albumKey(got) else { return 0 }
        return want == have ? albumExact : 0
    }

    /// Clean and uncensored editions can be otherwise identical. When both catalogues state the flag
    /// they must agree; an unknown side made no contradictory claim.
    private static func explicitScore(_ wanted: Bool?, _ got: Bool?) -> Int? {
        guard let wanted, let got else { return 0 }
        return wanted == got ? explicitExact : nil
    }

    /// Punctuation, spacing and a trailing edition label are formatting, not release identity.
    static func albumKey(_ value: String?) -> String? {
        var text = (value ?? "").lowercased().trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        for _ in 0..<bracketPasses { text = bracketed.replacing(in: text, with: " ") }
        let key = wordSplit.split(text)
            .map(alnum)
            .filter { !$0.isEmpty && !albumNoiseWords.contains($0) }
            .joined()
        return key.isEmpty ? nil : key
    }

    /// "3:45" or "1:02:03" as whole seconds; nil for anything else (and for zero).
    public static func secondsOf(_ text: String?) -> Int? {
        let seconds = DurationText.millis(from: text) / 1_000
        return seconds > 0 ? seconds : nil
    }

    /// "M:SS" for a runtime in seconds, as sources fill in `durationText`.
    static func durationText(_ seconds: Int) -> String {
        String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    /// A nudge when both listings mention the same film or album in their asides.
    private static func contextScore(_ wanted: TitleParts, _ got: TitleParts) -> Int {
        wanted.context.isDisjoint(with: got.context) ? 0 : contextShared
    }

    /// Kotlin's `sortedByDescending`, which is stable: equal scores keep their input order.
    private static func stableSortedDescending(_ scored: [(Song, Int)]) -> [(Song, Int)] {
        scored.enumerated()
            .sorted { $0.element.1 != $1.element.1 ? $0.element.1 > $1.element.1 : $0.offset < $1.offset }
            .map(\.element)
    }

    // MARK: Weights

    private static let base = 100
    private static let artistExact = 25
    private static let artistShared = 10
    /// A match the runtime vouched for rather than the credit: a penalty, so any properly credited
    /// candidate beats it.
    private static let creditsDisagree = -30
    /// How exactly runtimes must agree to stand in for a shared credit.
    private static let creditOverrideSec = 2
    private static let durationTight = 40
    private static let durationLoose = 15
    private static let albumExact = 35
    private static let explicitExact = 20
    private static let contextShared = 20
    /// Within this many seconds is the same master, allowing for trimmed silence.
    private static let durationTightSec = 3
    /// Past this, two tracks sharing a title are not sharing a recording.
    public static let durationLimitSec = 30
    /// How far a fan's upload may run from the release it was copied from: trimmed silence.
    static let uploadDriftSec = 3
    /// Visual intros/outros can make a video substantially longer than its audio master.
    private static let videoDurationLimitSec = 90
    private static let bracketPasses = 3
    private static let dashPasses = 3

    private static let bracketed = Pattern(#"[(\[]([^()\[\]]*)[)\]]"#)
    // U+3000 is the ideographic space Japanese titles use; U+FF0D a full-width hyphen.
    private static let dash = Pattern(#"[\s　]+[-–—|－]+[\s　]+"#)
    /// What an uploader puts between artist and title: a dash, or what became of one in a file name
    /// ("Oscar Peterson   Night Train", "Wes Montgomery_ Unit 7"). A hyphen with no space at all is
    /// part of a word.
    private static let uploadSeparator = Pattern(#"\s+[-–—|]+\s*|\s*[-–—|]+\s+|\s*－\s*|_\s+|\s{2,}"#)
    /// "Charlie "Bird" Parker".
    private static let nickname = Pattern(#"["“][^"“”]*["”]"#)
    /// "9. The Runaways - Cherry Bomb".
    private static let listNumber = Pattern(#"^\s*\d{1,3}[.)]\s+"#)
    private static let featuring = Pattern(#"\b(feat|ft|featuring|with)\b.*"#)
    private static let brazilianFeaturing =
        Pattern(#"[(\[]\s*part(?:\.\s+(?!(?:\d|(?:[ivx]+|one|two|three|four|five|six|seven|eight|nine|ten|uno|due|tre|quattro|cinque|sei|sette|otto|nove|dieci|um|uma|dois|duas|três|tres|quatro|cinco|seis|sete|oito|dez|dos|cuatro|siete|ocho|nueve|diez)\b|[a-z]\s*(?:$|[()\[\]–—|-])))|\s+(?:esp\.?|especial)\b)(?:(?!\s[-–—|]+\s)[^()\[\]])*[)\]]?|\bpart(?:\.\s+(?!(?:\d|(?:[ivx]+|one|two|three|four|five|six|seven|eight|nine|ten|uno|due|tre|quattro|cinque|sei|sette|otto|nove|dieci|um|uma|dois|duas|três|tres|quatro|cinco|seis|sete|oito|dez|dos|cuatro|siete|ocho|nueve|diez)\b|[a-z]\s*(?:$|[()\[\]–—|-])))|\s+(?:esp\.?|especial)\b)(?:(?!\s[-–—|]+\s)[^()\[\]])*"#)
    private static let standInTitle = Pattern(#"\b(in the style of|(made (famous|popular)|originally (performed|recorded|sung)) by|tribute to)\b"#, caseInsensitive: true)
    private static let standInArtist = Pattern(#"\b(karaoke\w*|tributes?)\b"#, caseInsensitive: true)
    private static let wordSplit = Pattern(#"[\s　.·]+"#)
    private static let artistSeparators =
        Pattern(#"\s*(?:[,&/;·|]|\band\b|\bx\b|\bvs\.?\b|\bfeat\.?\b|\bft\.?\b|\bfeaturing\b|\bwith\b)\s*"#)

    /// What makes a listing a different recording. On one side only, refused outright.
    private static let versionWords: Set<String> = [
        "remix", "remixes", "rmx", "refix", "flip", "bootleg", "mashup", "medley",
        "live", "concert", "unplugged", "acoustic", "instrumental", "karaoke",
        // A stem is not the song: "Vocals Only" carries the right title and artist.
        "vocals", "vocal", "acapella", "acappella", "backing", "stems", "stem",
        "cover", "demo", "reprise", "remake", "rework", "extended", "edit",
        "version", "mix", "dub", "vip", "session", "sessions",
        "sped", "slowed", "reverb", "nightcore", "lofi", "orchestral", "symphonic",
        "part", "pt", "chapter",
    ]

    /// Words a language label may carry besides the language.
    private static let languageLabelWords: Set<String> = [
        "version", "versione", "versao", "ver", "in", "en", "lingua", "language", "edition", "dubbed", "audio", "song",
    ]

    /// Languages as titles name them: in English, in Italian, and in the language itself.
    private static let languageNames: [String: String] = [
        "italian": "it", "italiano": "it", "italiana": "it",
        "english": "en", "inglese": "en", "ingles": "en", "inglesa": "en",
        "spanish": "es", "spagnolo": "es", "spagnola": "es", "espanol": "es", "espanola": "es", "castellano": "es",
        "french": "fr", "francese": "fr", "francais": "fr", "francaise": "fr",
        "german": "de", "tedesco": "de", "tedesca": "de", "deutsch": "de", "deutsche": "de",
        "portuguese": "pt", "portoghese": "pt", "portugues": "pt", "portuguesa": "pt",
        "arabic": "ar", "arabo": "ar", "araba": "ar",
        "japanese": "ja", "giapponese": "ja", "korean": "ko", "coreano": "ko", "coreana": "ko",
        "chinese": "zh", "cinese": "zh", "mandarin": "zh",
        "hindi": "hi", "tamil": "ta", "telugu": "te", "kannada": "kn", "malayalam": "ml", "punjabi": "pa",
        "marathi": "mr", "bengali": "bn", "bhojpuri": "bho", "gujarati": "gu", "urdu": "ur",
    ]

    /// Asides that read like a version and describe the ordinary release.
    private static let neutralSegments: Set<String> = [
        "albumversion", "originalversion", "originalmix", "singleversion",
        "radioversion", "radioedit", "stereoversion", "monoversion",
        "studioversion", "fullversion", "standardversion", "explicitversion",
        "deluxeversion", "originaltrack",
    ]

    /// Packaging words, worth nothing as a tie-break because everything has them.
    private static let noiseWords: Set<String> = [
        "official", "video", "audio", "lyrics", "lyric", "lyrical", "visualizer",
        "song", "songs", "full", "music", "the", "and", "from", "feat", "ft",
        "featuring", "with", "new", "latest", "free", "download", "remaster",
        "remastered", "explicit", "clean", "bonus", "track", "deluxe", "original",
        "album", "single", "hd", "hq", "4k", "mp3",
    ]

    private static let albumNoiseWords: Set<String> = [
        "album", "deluxe", "edition", "expanded", "remaster", "remastered",
        "version", "explicit", "clean", "bonus", "anniversary",
    ]

    /// Trailing labels an upload hangs on a title with no brackets to hold them.
    private static let trailingNoise: Set<String> = [
        "song", "songs", "video", "audio", "lyrics", "lyric", "lyrical",
        "official", "full", "hd", "hq", "4k", "mp3", "ost", "soundtrack",
    ]

    /// The version words that are a take even at the end of a title with no brackets. The others are
    /// title words often enough ("Let Me Live", "Take Cover").
    private static let trailingTakes: Set<String> = [
        "instrumental", "karaoke", "acapella", "acappella", "remix", "rmx", "nightcore",
    ]

    /// What an album adds to a take that is all of it: "Karaoke Version", "Instrumental Edition".
    private static let albumTakeLabels: Set<String> = [
        "version", "versions", "ver", "versione", "edition", "album", "track", "tracks", "only", "mix", "the",
    ]

    /// What an album says when a take is only a part of it: "with Instrumental".
    private static let albumJoiningWords: Set<String> = [
        "and", "with", "plus", "incl", "include", "includes", "including", "bonus", "e", "y", "con", "com",
    ]

    /// Takes with the voice, or the band, missing.
    private static let noVocalTakes: Set<String> = [
        "instrumental", "karaoke", "acapella", "acappella", "backing", "stems", "stem",
    ]

    /// Dropped from the core so "Jack and Jill" and "Jack & Jill" are one title.
    private static let joiningWords: Set<String> = ["and"]
}

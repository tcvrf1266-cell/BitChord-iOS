import Foundation

/// Plain and "enhanced" (A2) LRC: the reader every line-synced source shares (Android:
/// `LrcLib.parseLrc`) and the writer the download path embeds with (Android: `LrcWriter.kt`).
public enum LRCFormat {

    // MARK: Reading

    /// `[mm:ss.xx] words`. Metadata tags carry no timestamp and fall out on their own. A
    /// stamp with no words marks an instrumental break; those are kept, but only where the
    /// silence is long enough to be worth showing — otherwise the line would blink out
    /// between two sung phrases. A stamp with nothing after it closes the final line, so it
    /// always survives.
    ///
    /// Lines written by `enhancedLRC` come back word-synced, with their duet side.
    public static func parse(_ lrc: String) -> [LyricLine] {
        let all = rows(in: lrc).map { row in
            // Read timing before decoding so escaped angle brackets stay literal text.
            LyricLine(
                timeMs: row.timeMs,
                text: EnhancedLRC.decodeEntities(wordStamp.replacing(in: row.body, with: "")).kTrimmed,
                words: wordRuns(row.body, offset: row.offset),
                background: row.background,
                alignment: row.alignment
            )
        }

        let kept = all.enumerated().filter { index, line in
            if !line.isGap { return true }
            // A trailing stamp closes off the last line — that's the outro.
            guard let next = all.kGet(index + 1) else { return true }
            return next.timeMs - line.timeMs >= lyricMinGapMs
        }.map(\.element)

        // Nothing stands for the intro — LRC files start at the first sung word — so give
        // the run-up its own break when it's long enough.
        guard let first = kept.first else { return kept }
        if !first.isGap && first.timeMs >= lyricMinGapMs {
            return [LyricLine(timeMs: 0, text: "")] + kept
        }
        return kept
    }

    struct Row {
        let timeMs: Int
        let body: String
        /// The file's `[offset:]`, already in `timeMs` and still to be taken off the word stamps.
        let offset: Int
        let singer: String?
        var alignment: LyricAlignment
        var background: LyricLine?

        mutating func appendBacking(_ text: String, words: [LyricWord]) {
            let start = words.first?.startMs ?? timeMs
            if let earlier = background {
                // A partial word list would highlight the wrong characters in the combined text.
                background = LyricLine(timeMs: min(earlier.timeMs, start),
                                       text: earlier.text + " " + text,
                                       words: earlier.isWordSynced && !words.isEmpty ? earlier.words + words : [])
            } else {
                background = LyricLine(timeMs: start, text: text, words: words)
            }
        }
    }

    /// Both readers assign sides in playback order, including repeated chorus stamps.
    static func rows(in lrc: String) -> [Row] {
        let lines = lrc.kLines
        // `[offset:+500]`: the file's own correction in milliseconds, positive showing the words
        // earlier (razzsecdev/Auvio c34e55cc). Applied to line and word stamps alike; read the
        // stamps of a file that has one as they are, and every line is that far out.
        let offset = lines.lazy.compactMap { line in
            offsetTag.firstMatch(in: line).flatMap { Int($0.groupValues[1]) }
        }.first ?? 0
        var rows = [Row]()
        var leadStart = 0
        for line in lines {
            // Attach before sorting, while repeated stamps from one source row are contiguous.
            if let tag = backgroundTag.matchEntire(line.kTrimmed) {
                let body = tag.groupValues[1]
                let text = EnhancedLRC.decodeEntities(wordStamp.replacing(in: body, with: "")).kTrimmed
                guard leadStart < rows.count, !text.isEmpty else { continue }
                let words = wordRuns(body, offset: offset)
                let leads = leadStart..<rows.count
                if let start = words.first?.startMs {
                    // Absolute timing belongs to just one occurrence of a repeated chorus.
                    let owner = leads.filter { rows[$0].timeMs <= start }
                        .max { rows[$0].timeMs < rows[$1].timeMs } ?? leadStart
                    rows[owner].appendBacking(text, words: words)
                } else {
                    for index in leads { rows[index].appendBacking(text, words: []) }
                }
                continue
            }
            guard let first = stamp.firstMatch(in: line) else { continue }
            var stamps = [first]
            var end = first.end
            while let next = stamp.firstMatch(in: line, from: end),
                  line.kSubstring(end, next.start).kIsBlank {
                stamps.append(next)
                end = next.end
            }

            var body = line.kSubstring(from: end).kTrimmedStart
            let right = body.hasPrefix(alignmentMarker)
            if right { body = body.kSubstringAfter(alignmentMarker).kTrimmedStart }
            let voice = voiceTag.firstMatch(in: body)
            let singer = voice?.groupValues[1].lowercased()
            if let voice { body = body.kSubstring(from: voice.end).kTrimmedStart }
            leadStart = rows.count
            for match in stamps {
                let time = shifted(milliseconds(match.groupValues[1], match.groupValues[2], match.groupValues[3]), by: offset)
                rows.append(Row(timeMs: time, body: body, offset: offset, singer: singer, alignment: right ? .end : .start))
            }
        }
        rows.sort { $0.timeMs < $1.timeMs }
        guard rows.contains(where: { $0.singer != nil }) else { return rows }
        let sides = lineAlignments(singers: rows.map(\.singer), types: [:])
        for index in rows.indices where rows[index].singer != nil {
            rows[index].alignment = sides[index]
        }
        return rows
    }

    /// The `<mm:ss.xx>` runs of an "enhanced" A2 line, as words.
    ///
    /// Each run ends where the next one starts, which is why a line written by
    /// `enhancedLRC` closes with a bare stamp: that last one names no word, it just states
    /// where the previous one stopped. A run with no text is therefore a terminator rather
    /// than a word, here and in the files other A2 writers produce.
    ///
    /// Empty for a plain line, which is what keeps `isWordSynced` honest — a line-synced
    /// source stays line-synced through this.
    private static func wordRuns(_ body: String, offset: Int = 0) -> [LyricWord] {
        let marks = wordStamp.allMatches(in: body)
        if marks.isEmpty { return [] }
        let runs = marks.enumerated().map { index, mark -> (Int, String) in
            let until = marks.kGet(index + 1)?.start ?? body.kLength
            return (
                shifted(milliseconds(mark.groupValues[1], mark.groupValues[2], mark.groupValues[3]), by: offset),
                EnhancedLRC.decodeEntities(body.kSubstring(mark.end, until))
            )
        }
        let timed = runs.enumerated().map { index, run in
            let (startMs, text) = run
            // The next run's stamp is this word's end — including when that run is the
            // closing terminator, which is the only thing that gives the last word an end.
            let endMs = runs.kGet(index + 1)?.0 ?? startMs
            return LyricWord(startMs: startMs, endMs: max(endMs, startMs), text: text)
        }
        return LyricWord.mergedRuns(timed)
    }

    /// A stamp moved by the file's `[offset:]`, never before the start.
    static func shifted(_ ms: Int, by offset: Int) -> Int { max(0, ms - offset) }

    /// Two digits mean centiseconds, three mean milliseconds.
    static func milliseconds(_ minutes: String, _ seconds: String, _ fraction: String) -> Int {
        let fractionMs: Int = switch fraction.count {
        case 2: (Int(fraction) ?? 0) * 10
        case 3: Int(fraction) ?? 0
        default: 0
        }
        return (Int(minutes) ?? 0) * 60_000 + (Int(seconds) ?? 0) * 1_000 + fractionMs
    }

    // Three minute digits, not two: `stampText` writes `[100:00.00]` for a line past 99 minutes
    // rather than wrapping it, and a reader that couldn't take that back would lose the line.
    private static let offsetTag = LyricsRegex(#"^\s*\[offset:\s*([+-]?\d{1,9})\s*\]\s*$"#, caseInsensitive: true)
    private static let stamp = LyricsRegex(#"\[([0-9]{1,3}):([0-9]{2})[.:]([0-9]{2,3})\]"#)
    private static let backgroundTag = LyricsRegex(#"\[bg:(.*)\]"#, caseInsensitive: true)
    private static let voiceTag = LyricsRegex(#"^([vV][0-9]+):"#)
    private static let wordStamp = LyricsRegex(#"<([0-9]{1,3}):([0-9]{2})[.:]([0-9]{2,3})>"#)

    /// Marker that survives round-trip through file tags and signals RTL (`.end`) alignment.
    static let alignmentMarker = "<R>"

    // MARK: Writing

    /// The name of the container field the word-timed form is written to (MP4 freeform
    /// item, Vorbis comment, Matroska SimpleTag): this app's own, which other players ignore.
    public static let wordLyricsField = "BITCHORD_LYRICS"

    /// Parsed lines back into the text of an LRC file.
    ///
    /// **Word timings are deliberately dropped.** The way to keep them in a file is the
    /// "enhanced" A2 extension, and a reader that doesn't implement it does not ignore those
    /// stamps, it *shows* them. Line stamps degrade to plain text in the same reader; word
    /// stamps corrupt it. The file is for other players, so it gets the syntax they all read.
    ///
    /// Nothing writes the `[ti:]`/`[ar:]`/`[al:]` header tags either — the container's own
    /// title, artist and album fields already say all three.
    public static func lrc(from lines: [LyricLine]) -> String {
        if lines.isEmpty { return "" }
        // Plain unsynced lyrics have no timestamps — emit clean text rows.
        if !lines.contains(where: { $0.timeMs > 0 }) {
            return lines.map(\.flattenedText).joined(separator: "\n")
        }
        // Sorted here rather than assumed: one line of insurance against a file whose
        // stamps run backwards, which every reader renders as lyrics that jump about.
        return lines.kSortedBy(\.timeMs).map { stampText($0.timeMs) + $0.flattenedText }.joined(separator: "\n")
    }

    /// The same lines as `lrc`, with the word timings kept — the "enhanced" A2 extension.
    ///
    /// This does **not** replace `lrc`: a reader without A2 does not ignore a word stamp, it
    /// shows it. The two are written to different fields — plain LRC to the container's own
    /// lyrics field, where every other player looks, and this to `wordLyricsField`. That is
    /// what lets a downloaded song light up word by word offline.
    ///
    /// Empty when there are no word timings or duet sides to preserve. A bare closing
    /// stamp carries the end time of each word-synced line.
    public static func enhancedLRC(from lines: [LyricLine]) -> String {
        guard lines.contains(where: {
            $0.isWordSynced || $0.background?.isWordSynced == true || $0.alignment == .end
        }) else { return "" }
        return lines.kSortedBy(\.timeMs).map { stampText($0.timeMs) + $0.enhancedBody }.joined(separator: "\n")
    }

    /// `[mm:ss.xx]`, in centiseconds — the two-digit fraction, which has the widest support.
    ///
    /// Built from integers rather than `String(format:)`, which is not a style preference:
    /// the output has to be ASCII digits wherever the device is. Minutes are not wrapped at
    /// 99 — truncating would silently move the line.
    static func stampText(_ timeMs: Int) -> String { "[" + clock(timeMs) + "]" }

    /// The same clock inside angle brackets — one word's start, in A2.
    static func wordStampText(_ timeMs: Int) -> String { "<" + clock(timeMs) + ">" }

    private static func clock(_ timeMs: Int) -> String {
        // A negative stamp is not something to sort or write.
        let total = max(timeMs, 0)
        return pad(total / 60_000) + ":" + pad(total % 60_000 / 1_000) + "." + pad(total % 1_000 / 10)
    }

    private static func pad(_ value: Int) -> String {
        let digits = String(value)
        return digits.count < 2 ? String(repeating: "0", count: 2 - digits.count) + digits : digits
    }
}

extension LyricLine {
    /// The line as one row of text, answering vocal and all. `background` is a display
    /// split and LRC has no way to say that; a stamp of its own would put a second line into
    /// the file where the song has one, so it goes back on the end of the lead.
    fileprivate var flattenedText: String {
        guard let background else { return text }
        return (text + " " + background.text).kTrimmed
    }

    /// One line as stamped word runs, or its plain text when it has none. The answering
    /// vocal rides along on the end, keeping its own stamps.
    fileprivate var enhancedBody: String {
        let runs = timedRuns
        // A mixed sync can have a second singer on a line with no word stamps.
        var out = alignment == .end ? LRCFormat.alignmentMarker : ""
        if runs.isEmpty { return out + Self.escapedBody(flattenedText) }
        // Clamped to run forwards. A background vocal legitimately starts partway through
        // the lead it answers, so concatenating the two can hand us a stamp earlier than the
        // one before it — and a reader taking each run's end from the next one's start would
        // read that as a negative-length word.
        var previous = timeMs
        for (index, word) in runs.enumerated() {
            let start = max(word.startMs, previous)
            out += LRCFormat.wordStampText(start) + Self.escapedBody(word.text)
            if index != runs.count - 1 { out += " " }
            previous = start
        }
        out += LRCFormat.wordStampText(max(runs.map(\.endMs).max() ?? previous, previous))
        return out
    }

    /// Keep literal entities and stamp-like text intact when the private field is read back.
    private static func escapedBody(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
    }

    /// The line's words, the answering vocal's after them — or nothing, when the lead has no
    /// timings to anchor them to.
    private var timedRuns: [LyricWord] {
        if words.isEmpty { return [] }
        var answer = [LyricWord]()
        if let background {
            if !background.words.isEmpty {
                answer = background.words
            } else if !background.text.kIsBlank {
                answer = [LyricWord(startMs: background.timeMs, endMs: background.endMs, text: background.text)]
            }
        }
        return words + answer
    }
}

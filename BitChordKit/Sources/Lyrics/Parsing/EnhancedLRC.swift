import Foundation

/// Enhanced ("A2") LRC — a normal LRC line with a stamp in front of each word:
///
///     [00:27.39]<00:27.39>I <00:27.54>been <00:27.74>tryna <00:28.07>call
///
/// This is what Musixmatch's rich sync becomes, and it is what SimpMusic serves. Only
/// starts are written down, so each word runs until the next one begins, and the last word
/// of a line until the next line does.
enum EnhancedLRC {
    private static let word = LyricsRegex(#"<([0-9]{1,3}):([0-9]{2})[.:]([0-9]{2,3})>([^<]*)"#)
    private static let tailMs = 800

    /// Empty when `lrc` carries no word stamps — the caller can then fall back.
    static func parse(_ lrc: String) -> [LyricLine] {
        guard lrc.contains("<") else { return [] }
        let rows = LRCFormat.rows(in: lrc)
        let marks = rows.map { word.allMatches(in: $0.body) }
        guard marks.contains(where: { !$0.isEmpty }) else { return [] }

        return rows.enumerated().compactMap { index, row -> LyricLine? in
            let stamps = marks[index]
            guard let last = stamps.last else {
                let text = decodeEntities(row.body).kTrimmed
                return text.isEmpty ? nil : LyricLine(timeMs: row.timeMs, text: text, background: row.background, alignment: row.alignment)
            }
            // A word runs until the next one starts; the last runs until the next line does.
            // Without a next line — the closing word of the song — give it a beat rather than
            // zero, or its sweep never runs.
            let lineEnd = rows.kGet(index + 1)?.timeMs ?? (stamp(last, row.offset) + tailMs)

            let runs = stamps.enumerated().map { i, match -> LyricWord in
                let text = decodeEntities(match.groupValues[4])
                let start = stamp(match, row.offset)
                let end = stamps.kGet(i + 1).map { stamp($0, row.offset) } ?? lineEnd
                return LyricWord(startMs: start, endMs: max(end, start), text: text)
            }
            let words = LyricWord.mergedRuns(runs)
            guard let first = words.first else { return nil }
            return LyricLine(
                timeMs: min(row.timeMs, first.startMs),
                text: words.map(\.text).joined(separator: " "),
                words: words,
                background: row.background,
                alignment: row.alignment
            )
        }.withInstrumentalGaps()
    }

    private static func stamp(_ match: LyricsMatch, _ offset: Int) -> Int {
        LRCFormat.shifted(LRCFormat.milliseconds(match.groupValues[1], match.groupValues[2], match.groupValues[3]), by: offset)
    }

    /// Replace references in a single pass so even a numeric ampersand cannot trigger a second decode.
    static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        return entity.replacing(in: text) { match in
            switch match.value {
            case "&apos;": return "'"
            case "&quot;": return "\""
            case "&nbsp;": return " "
            case "&lt;": return "<"
            case "&gt;": return ">"
            case "&amp;": return "&"
            default:
                let hex = !match.groupValues[1].isEmpty
                let digits = match.groupValues[hex ? 1 : 2]
                guard let value = UInt32(digits, radix: hex ? 16 : 10),
                      let scalar = Unicode.Scalar(value) else { return match.value }
                return String(scalar)
            }
        }
    }

    private static let entity = LyricsRegex(#"&(?:apos|quot|nbsp|lt|gt|amp|#[xX]([0-9a-fA-F]+)|#([0-9]+));"#)
}

/// QQ/QRC and NetEase YRC: millisecond line and word ranges (Android: `KaraokeLrc`).
enum KaraokeLRC {
    private static let line = LyricsRegex(#"^\[([0-9]{1,8}),([0-9]{1,8})\](.*)$"#)
    private static let prefixWord = LyricsRegex(#"\(([0-9]{1,8}),([0-9]{1,8})(?:,[0-9]{1,8})?\)([^()]*)"#)
    private static let suffixWord = LyricsRegex(#"([^()]*)\(([0-9]{1,8}),([0-9]{1,8})(?:,[0-9]{1,8})?\)"#)
    private static let wordTime = LyricsRegex(#"\([0-9]{1,8},[0-9]{1,8}(?:,[0-9]{1,8})?\)"#)
    private static let content = LyricsRegex(#"LyricContent[ \t\n\x0B\f\r]*=[ \t\n\x0B\f\r]*"([^"]*)""#, caseInsensitive: true)

    static func looksLike(_ raw: String) -> Bool {
        lyricContent(raw).kLines.contains { source in
            guard let body = line.matchEntire(source.kTrimmed)?.groupValues[3] else { return false }
            return prefixWord.containsMatch(in: body) || suffixWord.containsMatch(in: body)
        }
    }

    static func parse(_ raw: String) -> [LyricLine] {
        let rows = lyricContent(raw).kLines.compactMap { source -> LyricLine? in
            guard let match = line.matchEntire(source.kTrimmed) else { return nil }
            let lineStart = Int(match.groupValues[1]) ?? 0
            let lineDuration = Int(match.groupValues[2]) ?? 0
            let body = match.groupValues[3]
            let prefixed = prefixWord.allMatches(in: body).compactMap {
                timedWord($0.groupValues[3], start: $0.groupValues[1], duration: $0.groupValues[2])
            }
            let suffixed = suffixWord.allMatches(in: body).compactMap {
                timedWord($0.groupValues[1], start: $0.groupValues[2], duration: $0.groupValues[3])
            }
            let prefixedLength = prefixed.reduce(0) { $0 + $1.text.kLength }
            let suffixedLength = suffixed.reduce(0) { $0 + $1.text.kLength }
            let words = LyricWord.mergedRuns(prefixedLength >= suffixedLength ? prefixed : suffixed)
            guard let first = words.first else { return nil }
            return LyricLine(
                timeMs: min(lineStart, first.startMs),
                text: EnhancedLRC.decodeEntities(wordTime.replacing(in: body, with: "")).kTrimmed,
                words: words,
                sungUntilMs: lineDuration > 0 ? lineStart + lineDuration : nil
            )
        }.filter { !$0.text.isEmpty }.kSortedBy(\.timeMs)
        return rows.withInstrumentalGaps()
    }

    private static func timedWord(_ text: String, start: String, duration: String) -> LyricWord? {
        let clean = EnhancedLRC.decodeEntities(text)
        if clean.isEmpty { return nil }
        let startMs = Int(start) ?? 0
        return LyricWord(startMs: startMs, endMs: startMs + (Int(duration) ?? 0), text: clean)
    }

    private static func lyricContent(_ raw: String) -> String {
        guard let found = content.firstMatch(in: raw)?.groupValues[1] else { return raw }
        return found
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")
    }
}

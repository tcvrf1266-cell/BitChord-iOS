// Parses LRCLIB YAML lyricsfile documents into word-synced and line-synced LyricLine sequences.
import Foundation

/// Parser for LRCLIB's YAML-based `lyricsfile` format (`lines[].text`, `start_ms`, `end_ms`, `words[]`).
public enum LyricsfileFormat {
    private static let tailMs = 800

    private struct DraftWord {
        var text: String?
        var startMs: Int?
        var endMs: Int?
    }

    private struct DraftLine {
        var text: String = ""
        var startMs: Int?
        var endMs: Int?
        var words: [DraftWord] = []
    }

    /// Parses a YAML `lyricsfile` string, returning nil when no usable timed lines exist.
    public static func parse(_ yaml: String) -> [LyricLine]? {
        let drafts = parseDraftLines(yaml).compactMap { line -> (startMs: Int, draft: DraftLine)? in
            guard let start = line.startMs else { return nil }
            return (start, line)
        }.kSortedBy(\.startMs).map(\.draft)

        // Blank rows mark silence gaps; removing them lets `withInstrumentalGaps()` emit one clean gap per break.
        let nonEmpty = drafts.filter { line in
            !line.text.kTrimmed.isEmpty || line.words.contains { !($0.text?.kTrimmed.isEmpty ?? true) }
        }
        guard !nonEmpty.isEmpty else { return nil }

        let built = nonEmpty.enumerated().compactMap { index, row -> LyricLine? in
            buildLine(row, nextStartMs: nonEmpty.kGet(index + 1)?.startMs)
        }
        return built.withInstrumentalGaps().nonEmpty
    }

    private static func buildLine(_ row: DraftLine, nextStartMs: Int?) -> LyricLine? {
        guard let rowStart = row.startMs else { return nil }
        let rawWords = row.words.compactMap { word -> (startMs: Int, endMs: Int?, text: String)? in
            guard let start = word.startMs,
                  let clean = word.text?.kTrimmed, !clean.isEmpty
            else { return nil }
            return (start, word.endMs, clean)
        }.kSortedBy(\.startMs)

        let words: [LyricWord] = rawWords.enumerated().map { idx, word in
            let nextWordStart = rawWords.kGet(idx + 1)?.startMs
            let fallbackEnd = nextWordStart
                ?? row.endMs.flatMap { $0 > word.startMs ? $0 : nil }
                ?? nextStartMs.flatMap { $0 > word.startMs ? $0 : nil }
                ?? (word.startMs + tailMs)
            let resolvedEnd = word.endMs ?? fallbackEnd
            return LyricWord(startMs: word.startMs, endMs: max(resolvedEnd, word.startMs), text: word.text)
        }

        let trimmedText = row.text.kTrimmed
        let lineText = trimmedText.isEmpty ? words.map(\.text).joined(separator: " ") : trimmedText
        guard !lineText.isEmpty else { return nil }

        let lineTimeMs = words.first.map { min(rowStart, $0.startMs) } ?? rowStart
        let lineEndMs = row.endMs.flatMap { $0 >= lineTimeMs ? $0 : nil }
        return LyricLine(
            timeMs: lineTimeMs,
            text: lineText,
            words: words,
            sungUntilMs: lineEndMs
        )
    }

    // MARK: - Minimal Indentation YAML Scanner

    private static func parseDraftLines(_ yaml: String) -> [DraftLine] {
        var lines: [DraftLine] = []
        var inLinesSection = false
        var lineItemIndent: Int?
        var lineFieldIndent: Int?
        var wordsHeaderIndent: Int?
        var wordItemIndent: Int?

        func commit(_ current: inout DraftLine?) {
            if let value = current { lines.append(value) }
            current = nil
        }

        var current: DraftLine?
        for raw in yaml.kLines {
            let trimmed = raw.kTrimmed
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            let indent = leadingSpaces(raw)

            if !inLinesSection {
                if indent == 0, let pair = splitKeyValue(trimmed), pair.key == "lines" {
                    inLinesSection = true
                }
                continue
            }

            if indent == 0, !trimmed.hasPrefix("-") {
                break
            }

            if let listIndent = lineItemIndent, indent < listIndent {
                break
            }

            if isListItem(trimmed), lineItemIndent == nil || indent == lineItemIndent {
                if lineItemIndent == nil { lineItemIndent = indent }
                commit(&current)
                current = DraftLine()
                wordsHeaderIndent = nil
                wordItemIndent = nil
                let afterDash = stripListMarker(trimmed)
                if let pair = splitKeyValue(afterDash) {
                    lineFieldIndent = indent + 2
                    applyLineField(pair, to: &current, wordsHeaderIndent: &wordsHeaderIndent, fieldIndent: indent + 2)
                } else {
                    lineFieldIndent = nil
                }
                continue
            }

            guard current != nil else { continue }

            if let wordsIndent = wordsHeaderIndent {
                if indent >= wordsIndent, isListItem(trimmed), wordItemIndent == nil || indent == wordItemIndent {
                    if wordItemIndent == nil { wordItemIndent = indent }
                    var word = DraftWord()
                    let afterDash = stripListMarker(trimmed)
                    if let pair = splitKeyValue(afterDash) {
                        applyWordField(pair, to: &word)
                    }
                    current?.words.append(word)
                    continue
                }
                if let itemIndent = wordItemIndent, indent > itemIndent, var lastWord = current?.words.popLast() {
                    if let pair = splitKeyValue(trimmed) {
                        applyWordField(pair, to: &lastWord)
                    }
                    current?.words.append(lastWord)
                    continue
                }
            }

            wordsHeaderIndent = nil
            wordItemIndent = nil
            if lineFieldIndent == nil || indent >= lineFieldIndent! {
                if let pair = splitKeyValue(trimmed) {
                    applyLineField(pair, to: &current, wordsHeaderIndent: &wordsHeaderIndent, fieldIndent: indent)
                }
            }
        }
        commit(&current)
        return lines
    }

    private static func applyLineField(
        _ pair: (key: String, value: String),
        to current: inout DraftLine?,
        wordsHeaderIndent: inout Int?,
        fieldIndent: Int
    ) {
        switch pair.key {
        case "text":
            current?.text = unquote(pair.value)
        case "start_ms":
            current?.startMs = parseInt(pair.value)
        case "end_ms":
            current?.endMs = parseInt(pair.value)
        case "words":
            if pair.value.kTrimmed.isEmpty { wordsHeaderIndent = fieldIndent }
        default:
            break
        }
    }

    private static func applyWordField(_ pair: (key: String, value: String), to word: inout DraftWord) {
        switch pair.key {
        case "text":
            word.text = unquote(pair.value)
        case "start_ms":
            word.startMs = parseInt(pair.value)
        case "end_ms":
            word.endMs = parseInt(pair.value)
        default:
            break
        }
    }

    private static func leadingSpaces(_ raw: String) -> Int {
        var count = 0
        for ch in raw {
            if ch == " " { count += 1 }
            else if ch == "\t" { count += 2 }
            else { break }
        }
        return count
    }

    private static func isListItem(_ trimmed: String) -> Bool {
        trimmed == "-" || trimmed.hasPrefix("- ")
    }

    private static func stripListMarker(_ trimmed: String) -> String {
        trimmed.hasPrefix("- ") ? String(trimmed.dropFirst(2)).kTrimmedStart : ""
    }

    private static func splitKeyValue(_ trimmed: String) -> (key: String, value: String)? {
        guard let colon = trimmed.firstIndex(of: ":") else { return nil }
        let after = trimmed.index(after: colon)
        guard after == trimmed.endIndex || trimmed[after] == " " || trimmed[after] == "\t" else { return nil }
        let key = String(trimmed[..<colon]).kTrimmed
        guard !key.isEmpty else { return nil }
        let value = after == trimmed.endIndex ? "" : String(trimmed[trimmed.index(after: colon)...]).kTrimmedStart
        return (key, value)
    }

    private static func parseInt(_ raw: String) -> Int? {
        let token = unquote(raw).kTrimmed
        if let direct = Int(token) { return direct }
        if let number = Double(token), number.isFinite { return Int(number) }
        return nil
    }

    private static func unquote(_ raw: String) -> String {
        let trimmed = raw.kTrimmed
        if trimmed.count >= 2, trimmed.hasPrefix("'"), trimmed.hasSuffix("'") {
            let inner = String(trimmed.dropFirst().dropLast())
            return inner.replacingOccurrences(of: "''", with: "'")
        }
        if trimmed.count >= 2, trimmed.hasPrefix("\""), trimmed.hasSuffix("\"") {
            let inner = String(trimmed.dropFirst().dropLast())
            return unescapeDoubleQuoted(inner)
        }
        return trimmed
    }

    private static func unescapeDoubleQuoted(_ input: String) -> String {
        var out = ""
        out.reserveCapacity(input.count)
        var i = input.startIndex
        while i < input.endIndex {
            let ch = input[i]
            if ch == "\\" {
                let next = input.index(after: i)
                if next < input.endIndex {
                    switch input[next] {
                    case "n": out.append("\n")
                    case "r": out.append("\r")
                    case "t": out.append("\t")
                    case "\"": out.append("\"")
                    case "\\": out.append("\\")
                    case "/": out.append("/")
                    default: out.append(input[next])
                    }
                    i = input.index(after: next)
                    continue
                }
            }
            out.append(ch)
            i = input.index(after: i)
        }
        return out
    }
}

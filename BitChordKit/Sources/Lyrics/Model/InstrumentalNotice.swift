import Foundation

/// The line a lyrics database puts where an instrumental's lyrics would be.
///
/// KuGou, QQ Music, NetEase and the services that relay them answer a track with no words with a
/// line such as "纯音乐，请欣赏" ("pure music, please enjoy") rather than with nothing, and that line
/// then shows in the player as if it were sung (Android 1.10.1, e0ce3161). An answer made only of
/// such notices is no lyrics at all: the sources behind it are still asked, and one already saved
/// on disk or inside a downloaded file is ignored the same way. The wordings beyond the original
/// "纯音乐…欣赏" (traditional script, "no lyrics yet", a bare "Instrumental") are from
/// ACOPS1206/BitChord-iOS e59f6004.
public enum InstrumentalNotice {
    /// Whole lines, with spaces, punctuation and symbols taken out, that are only a notice.
    private static let notices: Set<String> = [
        "纯音乐请欣赏", "纯音乐请您欣赏", "纯音乐请欣赏吧", "纯音乐无歌词", "纯音乐暂无歌词",
        "此歌曲为没有填词的纯音乐请您欣赏", "此歌曲为没有填词的纯音乐", "此歌曲没有填词",
        "暂无歌词", "暂无歌词请欣赏", "歌词暂缺", "没有歌词", "无歌词",
        "純音樂請欣賞", "純音樂請您欣賞", "此歌曲為沒有填詞的純音樂請您欣賞", "暫無歌詞",
        "instrumental", "instrumentalmusic", "puremusicpleaseenjoy",
    ]

    private static let pattern = LyricsRegex("纯音乐.*欣赏")

    /// Whether `text`, as one line, is only a notice. Short lines naming 纯音乐 / 純音樂 count too,
    /// since the services word it a few ways; a long line that mentions it does not.
    public static func matches(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if pattern.containsMatch(in: trimmed) { return true }
        let squeezed = trimmed.lowercased().unicodeScalars
            .filter {
                !CharacterSet.whitespacesAndNewlines.contains($0) && !CharacterSet.punctuationCharacters.contains($0)
                    && !CharacterSet.symbols.contains($0)
            }
            .reduce(into: "") { $0.unicodeScalars.append($1) }
        guard !squeezed.isEmpty else { return false }
        if notices.contains(squeezed) { return true }
        return squeezed.count <= 16 && (squeezed.contains("纯音乐") || squeezed.contains("純音樂"))
    }

    /// Whether every line with any text in it is a notice, and there is at least one.
    public static func isOnlyNotice(_ lines: [LyricLine]) -> Bool {
        let texts = lines.map(\.text).filter { !$0.kIsBlank }
        return !texts.isEmpty && texts.allSatisfy(matches)
    }
}

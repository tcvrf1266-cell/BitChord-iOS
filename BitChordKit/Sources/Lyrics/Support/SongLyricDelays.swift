import Foundation

/// The lyrics delay the listener gave single songs, on top of the one for every song.
///
/// A delay belongs to a song *and* the database its lyrics came from: another database's times are
/// other times, and a delay found for the first would put them out. It is stored under
/// `<videoId>|<LYRICS_SOURCE>` (``LyricsSource``'s raw value; ``ownLyrics`` for words read out of
/// the file).
///
/// One song can also play from two recordings of it, YouTube's upload and an add-on's file, whose
/// music starts about a tenth of a second apart at most in the logs. The copy the delay was set on
/// is kept with it, and how far apart the two are once that was measured, so the delay moves with
/// the copy.
///
/// Stored as JSON, shared by the iPhone, the PC and the TV:
/// `{"dQw4w9WgXcQ|LRCLIB":{"ms":-250,"copy":"youtube","shift":320,"at":1766850000}}`.
/// `copy` and `shift` may be missing. An entry that cannot be read is left out and the others stand.
public struct SongLyricDelays: Hashable, Sendable {
    /// Which recording of a song is playing.
    public enum Copy: String, Codable, Hashable, Sendable {
        case youtube
        case addon
    }

    public struct Entry: Codable, Hashable, Sendable {
        /// The delay as the listener set it, on `copy`: positive shows the lyrics later.
        public var ms: Int
        /// The copy that was playing then, when it was known.
        public var copy: Copy?
        /// How much later the same music comes on the add-on's copy than on YouTube's, once measured.
        public var shift: Int?
        /// When it was last set, seconds since 1970: the oldest go first when there are too many.
        public var at: Int

        public init(ms: Int, copy: Copy? = nil, shift: Int? = nil, at: Int = 0) {
            self.ms = ms
            self.copy = copy
            self.shift = shift
            self.at = at
        }
    }

    /// The source name of lyrics read out of the file itself.
    public static let ownLyrics = "FILE"
    /// A delay is a small thing to keep, but not without end: it travels with the profile.
    public static let maxEntries = 500
    /// What the − and + buttons move by: a word lit 100 ms off can still be seen to be off.
    public static let stepMs = 50

    public private(set) var entries: [String: Entry]

    public init(entries: [String: Entry] = [:]) {
        self.entries = entries
    }

    /// The delays in `json`; none when it is empty or isn't an object.
    public init(json: String) {
        let object = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]
        entries = (object ?? [:]).compactMapValues { value in
            guard let value = value as? [String: Any], let ms = Self.whole(value["ms"]), LyricsOffset.range.contains(ms) else { return nil }
            return Entry(ms: ms, copy: (value["copy"] as? String).flatMap(Copy.init), shift: Self.whole(value["shift"]), at: Self.whole(value["at"]) ?? 0)
        }
    }

    private static func whole(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, abs(number.doubleValue) < 1e12 else { return nil }
        return number.intValue
    }

    /// Empty for no delays, so an untouched profile stays as it was.
    public var json: String {
        guard !entries.isEmpty else { return "" }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(entries)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    public static func key(videoId: String, source: String) -> String { "\(videoId)|\(source)" }

    public func entry(videoId: String, source: String) -> Entry? {
        entries[Self.key(videoId: videoId, source: source)]
    }

    /// The song's own delay for these lyrics while `copy` plays, or 0. Moved by the distance between
    /// the two copies when it was set on the other one; as it was set when that isn't known.
    public func delayMs(videoId: String, source: String, playing copy: Copy?) -> Int {
        guard let entry = entry(videoId: videoId, source: source) else { return 0 }
        guard let copy, let set = entry.copy, copy != set, let shift = entry.shift else { return entry.ms }
        return entry.ms + (copy == .addon ? shift : -shift)
    }

    /// Sets the delay as heard on `copy`; 0 takes the song off the list. `shift` is the distance
    /// between the copies when it is known; the one already kept stays otherwise.
    public mutating func set(_ ms: Int, videoId: String, source: String, playing copy: Copy?, shift: Int? = nil, at: Int) {
        let key = Self.key(videoId: videoId, source: source)
        let ms = LyricsOffset.clamp(ms)
        let shift = shift ?? entries[key]?.shift
        guard ms != 0 else {
            entries[key] = nil
            return
        }
        entries[key] = Entry(ms: ms, copy: copy, shift: shift, at: at)
        while entries.count > Self.maxEntries, let oldest = entries.min(by: { ($0.value.at, $0.key) < ($1.value.at, $1.key) }) {
            entries[oldest.key] = nil
        }
    }

    /// Keeps the measured distance between the song's two copies with every delay it has. Another
    /// distance than the one kept means another file of the add-on's: a delay set on the add-on's
    /// copy was heard on the earlier one, and moves by the difference.
    public mutating func setShift(_ shift: Int, videoId: String) {
        for (key, entry) in entries where key.hasPrefix(videoId + "|") {
            var entry = entry
            if entry.copy == .addon, let old = entry.shift { entry.ms = LyricsOffset.clamp(entry.ms + shift - old) }
            entry.shift = shift
            entries[key] = entry
        }
    }
}

public extension LyricsOffset {
    /// One step from `offsetMs`, on the grid of `step` and clamped: a delay moved to the other copy
    /// (+132 ms) lands on a whole step first.
    static func stepped(_ offsetMs: Int, by step: Int, later: Bool) -> Int {
        let steps = Double(offsetMs) / Double(step)
        return clamp(Int(later ? steps.rounded(.down) + 1 : steps.rounded(.up) - 1) * step)
    }
}

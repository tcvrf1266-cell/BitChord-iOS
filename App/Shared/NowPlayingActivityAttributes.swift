#if canImport(ActivityKit) && os(iOS)
import ActivityKit
import Foundation

/// The "now playing" Live Activity: on the Lock Screen, in the Dynamic Island and, from iOS 26, on
/// the CarPlay Dashboard of any car (CarPlay shows any app's Live Activities, no CarPlay entitlement
/// needed).
///
/// It exists because a Feather-signed install has no App Group: the widget can't read what plays,
/// but a Live Activity's state is handed over by iOS itself. So everything it draws travels in
/// ``ContentState``; nothing is read from disk. No cover: an image would not fit the state's 4 KB.
struct NowPlayingActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var title: String
        var artist: String
        var isPlaying: Bool
        /// When the track would have started to be at its position now, so the clock runs on its own
        /// without updates. Nil while paused, at a speed other than 1× or with the length unknown.
        var startedAt: Date?
        /// Seconds; 0 when not known yet.
        var duration: Double
        /// Where it stands, for the paused bar.
        var position: Double

        /// The bar's end while playing: `startedAt` plus the length.
        var endsAt: Date? {
            guard let startedAt, duration > 0 else { return nil }
            return startedAt.addingTimeInterval(duration)
        }

        /// Whether `other` would draw something different enough to spend an update on: another
        /// song, play/pause, the length becoming known, or the clock off by more than 2 s (a seek).
        func differsVisibly(from other: ContentState?) -> Bool {
            guard let other else { return true }
            if title != other.title || artist != other.artist || isPlaying != other.isPlaying { return true }
            if (duration > 0) != (other.duration > 0) || abs(duration - other.duration) > 2 { return true }
            switch (startedAt, other.startedAt) {
            case let (mine?, theirs?): return abs(mine.timeIntervalSince(theirs)) > 2
            case (nil, nil): return abs(position - other.position) > 2
            default: return true
            }
        }
    }
}
#endif

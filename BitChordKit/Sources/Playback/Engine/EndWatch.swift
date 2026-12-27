import BitChordCore
import Foundation

/// Notices a song standing at its very end with the player still saying it plays, and no word that it
/// ended. AVPlayer gave that word 13 s late ('Billie Jean' into 'Smooth Criminal' in the car, log of
/// 2026-12-26), and everything that starts the next song waits for it.
struct EndWatch {
    /// How close to the end counts as at it: more than an estimated length is off by, less than
    /// anybody would miss.
    static let reach: TimeInterval = 0.35
    /// How long it may stand there. The word normally comes once the output has played what it
    /// holds, about a second on a car's wireless link, and the last note must not be cut.
    static let patience: TimeInterval = 2
    /// The most one reading adds: a suspended app's clock runs on without it.
    static let longestStep: TimeInterval = 0.5

    private var item: ObjectIdentifier?
    private var position: TimeInterval = 0
    private var stood: TimeInterval = 0
    private var lastReadAt: TimeInterval = 0

    /// `playing` is false whenever something else accounts for the standstill (a pause, a wait for bytes,
    /// a seek). True once, when the wait is over.
    mutating func feed(wall: TimeInterval, position: TimeInterval, end: TimeInterval?, item: ObjectIdentifier, playing: Bool) -> Bool {
        defer { lastReadAt = wall }
        guard playing, let end, end > Self.reach, position >= end - Self.reach,
              item == self.item, abs(position - self.position) < 0.001 else {
            self.item = item
            self.position = position
            stood = 0
            return false
        }
        let before = stood
        stood += min(max(wall - lastReadAt, 0), Self.longestStep)
        return before < Self.patience && stood >= Self.patience
    }
}

extension DiagnosticCounter {
    /// A song's end the player didn't report in time.
    static let lateEnd = "audio.lateEnd"
}

extension AudioPlayerEngine {
    /// Run on every tick of the crossfade's clock: a missed end is taken as one.
    func watchEnd() {
        guard let entry = active.current, entry.item.id == currentItem?.id else { return }
        let standing = playWhenReady && !isLoadingItem && crossfade.phase != .looping && swapTask == nil
            && active.isPlayingUnhindered
        guard endWatch.feed(wall: ProcessInfo.processInfo.systemUptime, position: active.position, end: entry.duration,
                            item: ObjectIdentifier(entry), playing: standing) else { return }
        PlaybackLog.warning("\(entry.item.id) has stood at its end, \(String(format: "%.2f", active.position))s of "
            + "\(String(format: "%.2f", entry.duration ?? 0))s, for \(Int(EndWatch.patience)) s with no word of it from the player; going on",
            about: entry.item.trackID)
        DiagnosticCounters.shared.bump(DiagnosticCounter.lateEnd)
        active.markEnded()
        itemEnded(entry) { [self] in currentEnded(entry) }
    }
}

import Foundation

/// Notices audio that was not heard: the playhead falling behind the wall clock while the player
/// says it is playing.
///
/// AVPlayer reports a stall when its buffer runs dry, but a decoder or render underrun that it
/// rides out on its own (the output starved for a moment, a deck starting late in a fade) leaves
/// no trace: the listener hears a stutter and the log says everything went fine. Each position
/// tick (a quarter second) compares how far the item moved with how far it should have moved at
/// its rate; time missing beyond a small tolerance, over one tick or several in a row, is one
/// hiccup, reported once the playhead runs normally again.
///
/// Pure bookkeeping on the main thread, fed the readings the deck already has. A tick that is not
/// steady (paused, waiting, seeking, a different item, a rate change) starts the comparison over,
/// so only time lost while nothing explained it counts. Nothing is compared until the playhead has
/// been seen moving: a started player's clock begins some 250–400 ms after it says it is playing
/// (the "clock started … after the player said it was playing" lines), which is not a hiccup.
struct PlayheadWatch {
    struct Reading: Equatable {
        /// Host time in seconds.
        var wall: TimeInterval
        /// The item's position in seconds.
        var media: TimeInterval
        var rate: Float
        /// Playing, with nothing that explains the playhead standing still (no seek pending, not
        /// waiting, not held).
        var steady: Bool
        /// Which item is playing: a change starts the comparison over.
        var item: ObjectIdentifier?
    }

    struct Hiccup: Equatable {
        /// Seconds of audio the playhead fell behind by.
        var lost: TimeInterval
        /// Where in the item it began.
        var at: TimeInterval
        /// Wall seconds it lasted, from the first tick that lost time to the first that didn't.
        var span: TimeInterval
    }

    /// Lost per tick below this is jitter in the readings, not audio missing.
    static let tickTolerance: TimeInterval = 0.06
    /// A hiccup shorter than this is not reported.
    static let reportOver: TimeInterval = 0.12
    /// A tick further apart than this (the app suspended, a frozen main thread) says nothing
    /// reliable about the audio: start over.
    static let maxGap: TimeInterval = 3
    /// The playhead jumping ahead by more than this beyond what the wall clock allows is a seek
    /// the deck did not see coming, not audio.
    static let jumpAhead: TimeInterval = 0.75

    private var last: Reading?
    /// The playhead has moved since the comparison last started over.
    private var moving = false
    private var pendingLost: TimeInterval = 0
    private var pendingAt: TimeInterval = 0
    private var pendingSince: TimeInterval = 0

    /// Feeds one tick; returns a hiccup that has just ended.
    mutating func feed(_ reading: Reading) -> Hiccup? {
        guard reading.steady, reading.rate > 0, let previous = last, previous.steady,
              previous.item == reading.item, previous.rate == reading.rate else {
            return restart(reading)
        }
        let wall = reading.wall - previous.wall
        let moved = reading.media - previous.media
        guard wall > 0, wall <= Self.maxGap, moved >= -0.05, moved <= wall * Double(reading.rate) + Self.jumpAhead else {
            return restart(reading)
        }
        last = reading
        guard moving else {
            moving = moved > 0.01
            return nil
        }
        let lost = wall * Double(reading.rate) - moved
        if lost > Self.tickTolerance {
            if pendingLost == 0 {
                pendingAt = previous.media
                pendingSince = previous.wall
            }
            pendingLost += lost
            return nil
        }
        return flush(until: previous.wall)
    }

    /// The hiccup in progress, if it is long enough to report; forgotten either way.
    private mutating func flush(until end: TimeInterval) -> Hiccup? {
        defer { pendingLost = 0 }
        guard pendingLost >= Self.reportOver else { return nil }
        return Hiccup(lost: pendingLost, at: pendingAt, span: end - pendingSince)
    }

    /// Starts the comparison over from `reading`. Time already lost while the player was steady
    /// was lost all the same (a stutter just before a pause or a seek), so it is still reported.
    private mutating func restart(_ reading: Reading) -> Hiccup? {
        let end = last?.wall ?? reading.wall
        last = reading
        moving = false
        return flush(until: end)
    }
}

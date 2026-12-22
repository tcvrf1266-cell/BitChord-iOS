import Foundation

/// Notices audio that was not heard: the playhead falling behind the wall clock while the player
/// says it is playing.
///
/// AVPlayer reports a stall when its buffer runs dry, but a decoder or render underrun that it
/// rides out on its own (the output starved for a moment, a deck starting late in a fade) leaves
/// no trace: the listener hears a stutter and the log says everything went fine. Each position
/// tick (a quarter second) compares how far the item moved with how far it should have moved at
/// its rate; time missing beyond a small tolerance, over one tick or several close together, is
/// one hiccup, reported once the playhead has run normally for ``quietTicksToEnd`` ticks.
///
/// Pure bookkeeping on the main thread, fed the readings the deck already has. A tick that is not
/// steady (paused, waiting, seeking, a different item, a jump in rate) starts the comparison over,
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

    /// The playhead going back while the player said it was playing, with nothing the deck knew of
    /// to explain it: heard as seconds played twice.
    struct BackJump: Equatable {
        var from: TimeInterval
        var to: TimeInterval
    }

    struct Hiccup: Equatable {
        /// Seconds of audio the playhead fell behind by.
        var lost: TimeInterval
        /// Where in the item it began.
        var at: TimeInterval
        /// Wall seconds it lasted, from the first tick that lost time to the first that didn't.
        var span: TimeInterval
        /// Lost a little at every tick, none of it enough on its own (see ``slowWindow``).
        var inPieces = false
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

    /// A step back smaller than this is jitter in the readings, not audio heard twice.
    static let backJumpOver: TimeInterval = 0.5

    /// Ticks that keep time before a hiccup counts as over: losses closer together than this are
    /// one stutter (on the phone they came in pairs, 190 ms then 350 ms, half a second apart).
    static let quietTicksToEnd = 3
    /// A rate change between two ticks larger than this starts the comparison over; a smaller one
    /// (an Automix tempo ramp moves in steps of a few thousandths) is compared at the mean rate.
    static let rateStep: Float = 0.05

    /// Losses under ``tickTolerance`` are added up over this long: jitter cancels out, a playhead
    /// that keeps losing a little does not. An Automix tempo ease cost 50 ms at every step, heard as
    /// a stutter for four seconds, and no tick of it was over the tolerance (log 2026-12-20).
    static let slowWindow: TimeInterval = 4
    /// Small losses adding up to less than this over ``slowWindow`` are not reported.
    static let slowReportOver: TimeInterval = 0.25

    private var last: Reading?
    /// The playhead has moved since the comparison last started over.
    private var moving = false
    private var pendingLost: TimeInterval = 0
    private var pendingAt: TimeInterval = 0
    private var pendingSince: TimeInterval = 0
    /// Where the last tick that lost time ended, in wall seconds.
    private var pendingUntil: TimeInterval = 0
    private var quietTicks = 0
    private var slowLost: TimeInterval = 0
    /// The reading the small losses are added up from.
    private var slowSince: Reading?
    private var backJump: BackJump?

    /// The last unexplained step back, once: see ``BackJump``.
    mutating func takeBackJump() -> BackJump? {
        defer { backJump = nil }
        return backJump
    }

    /// Feeds one tick; returns a hiccup that has just ended.
    mutating func feed(_ reading: Reading) -> Hiccup? {
        guard reading.steady, reading.rate > 0, let previous = last, previous.steady, previous.rate > 0,
              previous.item == reading.item, abs(previous.rate - reading.rate) <= Self.rateStep else {
            return restart(reading)
        }
        let rate = Double(previous.rate + reading.rate) / 2
        let wall = reading.wall - previous.wall
        let moved = reading.media - previous.media
        guard wall > 0, wall <= Self.maxGap, moved >= -0.05, moved <= wall * rate + Self.jumpAhead else {
            if wall > 0, wall <= Self.maxGap, moved < -Self.backJumpOver {
                backJump = BackJump(from: previous.media, to: reading.media)
            }
            return restart(reading)
        }
        last = reading
        guard moving else {
            moving = moved > 0.01
            return nil
        }
        let lost = wall * rate - moved
        if lost > Self.tickTolerance {
            if pendingLost == 0 {
                pendingAt = previous.media
                pendingSince = previous.wall
            }
            pendingLost += lost
            pendingUntil = reading.wall
            quietTicks = 0
            return nil
        }
        if slowSince == nil { slowSince = previous }
        slowLost += lost
        if pendingLost > 0 {
            quietTicks += 1
            if quietTicks >= Self.quietTicksToEnd, let hiccup = flush() { return hiccup }
        }
        guard let since = slowSince, reading.wall - since.wall >= Self.slowWindow else { return nil }
        return flushSlow(at: reading.wall)
    }

    /// The hiccup in progress, if it is long enough to report; forgotten either way.
    private mutating func flush() -> Hiccup? {
        defer {
            pendingLost = 0
            quietTicks = 0
        }
        guard pendingLost >= Self.reportOver else { return nil }
        return Hiccup(lost: pendingLost, at: pendingAt, span: pendingUntil - pendingSince)
    }

    /// The small losses of the window that ends now, if they add up to something heard; forgotten
    /// either way.
    private mutating func flushSlow(at wall: TimeInterval) -> Hiccup? {
        defer {
            slowLost = 0
            slowSince = nil
        }
        guard let since = slowSince, slowLost >= Self.slowReportOver else { return nil }
        return Hiccup(lost: slowLost, at: since.media, span: wall - since.wall, inPieces: true)
    }

    /// Starts the comparison over from `reading`. Time already lost while the player was steady
    /// was lost all the same (a stutter just before a pause or a seek), so it is still reported.
    private mutating func restart(_ reading: Reading) -> Hiccup? {
        let until = last?.wall ?? reading.wall
        last = reading
        moving = false
        let slow = flushSlow(at: until)
        return flush() ?? slow
    }
}

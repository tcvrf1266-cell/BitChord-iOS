import Foundation

/// What a planned transition does to the words of both songs, measured rather than assumed.
///
/// Lyric-safe Automix promises that no sung word is lost to a mix. This checks that promise on the
/// plan that will actually play: its timing, the equal-power gains and the filter ride it renders
/// (``TransitionAutomation``), against where each song sings (``VocalGuard/sungRanges(lyrics:windows:)``).
/// The log carries one line per transition, and `scripts/analyze-log.py` turns them into a
/// pass/fail scorecard, so the feature is judged on numbers and not on listening alone.
///
/// A sung moment counts as **lost** when it is skipped (before the incoming cue, or after the
/// outgoing deck has stopped) or when it plays but can't be followed: under ``audibleGain``, or
/// behind a low-pass below ``intelligibleLowPassHz`` or a high-pass above ``intelligibleHighPassHz``.
/// Two voices **overlap** when both decks sing at once, each above ``overlapGain``.
public struct TransitionAudit: Sendable, Equatable {
    /// −1 dB: a word this loud reads as untouched.
    public static let audibleGain = 0.89
    /// Below this low-pass corner consonants go and the words blur.
    public static let intelligibleLowPassHz = 3_000.0
    /// Above this high-pass corner the body of the voice is gone.
    public static let intelligibleHighPassHz = 300.0
    /// −10 dB: quieter than this, a second voice is no longer heard as singing over the first.
    public static let overlapGain = 0.316
    /// Sampling step, seconds.
    static let step = 0.01

    /// Outgoing song: sung time faded, filtered or cut off by the transition, in milliseconds.
    public var lostOutgoingMs: Int
    /// Of ``lostOutgoingMs``, what came after the outgoing deck had already stopped.
    public var droppedOutgoingMs: Int
    /// Incoming song: sung time skipped by its cue or faded/filtered on the way in.
    public var lostIncomingMs: Int
    /// Of ``lostIncomingMs``, what the cue skipped outright.
    public var skippedIncomingMs: Int
    /// Time both songs sing over each other, milliseconds.
    public var overlapMs: Int
    /// What said where each song sings: "lyrics", "model", "lyrics+model" or "none".
    public var outgoingEvidence: String
    public var incomingEvidence: String

    public var lostMs: Int { lostOutgoingMs + lostIncomingMs }

    /// No word lost and no two voices at once: what lyric-safe Automix promises.
    public var keepsTheWords: Bool { lostMs == 0 && overlapMs == 0 }

    /// One log line's worth: `lost 0 ms (out 0 · in 0) · overlap 0 ms · evidence lyrics/model`.
    public var summary: String {
        "lost \(lostMs) ms (out \(lostOutgoingMs), dropped \(droppedOutgoingMs) · in \(lostIncomingMs), skipped \(skippedIncomingMs))"
            + " · overlap \(overlapMs) ms · evidence \(outgoingEvidence)/\(incomingEvidence)"
    }

    /// Measures `plan` against the two songs' sung stretches (in each song's own timeline).
    ///
    /// Timed as Playback runs it (``TransitionPlan/fadeProgress(incomingPosition:incomingDuration:)``):
    /// progress is the incoming track's position past its cue over the fade, so the incoming song
    /// fades in over `cue...cue + fade` of its own timeline while the outgoing one, a factor of the
    /// stretch slower, fades out over `start...start + fade / rate` of its own.
    ///
    /// - Parameters:
    ///   - outgoingSung, incomingSung: where each song sings (overlapping stretches are merged);
    ///     empty means nothing is known, which can lose nothing (the evidence field says "none"
    ///     so the log tells it from a clean pass).
    ///   - outgoingLength: the outgoing song's length, past which nothing plays anyway.
    ///   - incomingLength: the incoming song's length when known; the engine caps the fade at a
    ///     third of what is left of it after the cue.
    public static func measure(
        _ plan: TransitionPlan,
        outgoingSung: [ClosedRange<Double>],
        incomingSung: [ClosedRange<Double>],
        outgoingEvidence: String,
        incomingEvidence: String,
        outgoingLength: Double,
        incomingLength: Double? = nil
    ) -> TransitionAudit {
        var audit = TransitionAudit(
            lostOutgoingMs: 0, droppedOutgoingMs: 0, lostIncomingMs: 0, skippedIncomingMs: 0, overlapMs: 0,
            outgoingEvidence: outgoingEvidence, incomingEvidence: incomingEvidence
        )
        guard !plan.blocked, plan.fadeSeconds > 0, plan.transitionStart.isFinite, plan.incomingCueTime.isFinite else { return audit }
        let automation = plan.automation
        audit.measure(
            start: plan.transitionStart, cue: plan.incomingCueTime, fadeSeconds: plan.fadeSeconds, rate: plan.incomingPlaybackRate,
            outgoingSung: outgoingSung, incomingSung: incomingSung, outgoingLength: outgoingLength, incomingLength: incomingLength,
            frameAt: { automation.frame(at: $0) }
        )
        return audit
    }

    /// The same measure of a mix of the newer planner (``MixPlanner``), over the gains and filters
    /// the engine gets for it (``MixAutomation``).
    public static func measure(
        _ plan: MixPlan,
        outgoingSung: [ClosedRange<Double>],
        incomingSung: [ClosedRange<Double>],
        outgoingEvidence: String,
        incomingEvidence: String,
        outgoingLength: Double,
        incomingLength: Double? = nil
    ) -> TransitionAudit {
        var audit = TransitionAudit(
            lostOutgoingMs: 0, droppedOutgoingMs: 0, lostIncomingMs: 0, skippedIncomingMs: 0, overlapMs: 0,
            outgoingEvidence: outgoingEvidence, incomingEvidence: incomingEvidence
        )
        guard plan.durationSec > 0, plan.mixOutSec.isFinite, plan.mixInSec.isFinite else { return audit }
        let automation = MixAutomation(plan.style)
        audit.measure(
            start: plan.mixOutSec, cue: plan.mixInSec, fadeSeconds: plan.overlapSec, rate: plan.rate,
            outgoingSung: outgoingSung, incomingSung: incomingSung, outgoingLength: outgoingLength, incomingLength: incomingLength,
            frameAt: { automation.frame(at: $0) }
        )
        return audit
    }

    private mutating func measure(
        start: Double, cue: Double, fadeSeconds: Double, rate: Double,
        outgoingSung: [ClosedRange<Double>], incomingSung: [ClosedRange<Double>],
        outgoingLength: Double, incomingLength: Double?,
        frameAt: (Double) -> TransitionAutomationFrame
    ) {
        // A stretch both the lyrics and the model call sung is one stretch, not two.
        let outSung = VocalGuard.merged(outgoingSung)
        let inSung = VocalGuard.merged(incomingSung)
        let rate = rate.isFinite && rate > 0 ? rate : 1
        let cue = max(0, cue)
        var fade = fadeSeconds
        if let incomingLength, incomingLength > 0 { fade = min(fade, max(0, incomingLength - cue) / 3) }
        fade = max(fade, 0.001)
        let end = start + fade / rate
        let length = outgoingLength > 0 ? outgoingLength : .infinity

        var lostOut = 0.0, droppedOut = 0.0, lostIn = 0.0, skippedIn = 0.0
        for range in outSung {
            // After the fade the outgoing deck is gone: whatever it still had to sing is lost.
            let from = max(range.lowerBound, end), to = min(range.upperBound, length)
            if to > from { droppedOut += to - from }
            // Inside the fade: lost wherever it is too quiet or filtered.
            lostOut += Self.sampled(max(range.lowerBound, start), min(range.upperBound, end)) { time in
                let frame = frameAt((time - start) * rate / fade)
                return !Self.intelligible(gain: frame.outgoingGain, filter: frame.outgoingFilter)
            }
        }
        for range in inSung {
            let from = max(range.lowerBound, 0), to = min(range.upperBound, cue)
            if to > from { skippedIn += to - from }
            lostIn += Self.sampled(max(range.lowerBound, cue), min(range.upperBound, cue + fade)) { time in
                let frame = frameAt((time - cue) / fade)
                return !Self.intelligible(gain: frame.incomingGain, filter: frame.incomingFilter)
            }
        }
        // Overlap, on the outgoing song's clock through the fade.
        let overlap = Self.sampled(0, fade / rate) { elapsed in
            let frame = frameAt(elapsed * rate / fade)
            return frame.outgoingGain >= Self.overlapGain && frame.incomingGain >= Self.overlapGain
                && Self.contains(outSung, start + elapsed) && Self.contains(inSung, cue + elapsed * rate)
        }

        droppedOutgoingMs = Self.milliseconds(droppedOut)
        lostOutgoingMs = Self.milliseconds(lostOut + droppedOut)
        skippedIncomingMs = Self.milliseconds(skippedIn)
        lostIncomingMs = Self.milliseconds(lostIn + skippedIn)
        overlapMs = Self.milliseconds(overlap)
    }

    /// A word sung at this gain behind this filter can be followed.
    static func intelligible(gain: Double, filter: DeckFilter) -> Bool {
        gain >= audibleGain && filter.lowPassHz >= intelligibleLowPassHz && filter.highPassHz <= intelligibleHighPassHz
    }

    /// Seconds of `from...to` where `isLost` holds, sampled every ``step``.
    private static func sampled(_ from: Double, _ to: Double, _ isLost: (Double) -> Bool) -> Double {
        guard to > from else { return 0 }
        var total = 0.0
        var time = from
        while time < to {
            let slice = min(step, to - time)
            if isLost(time + slice / 2) { total += slice }
            time += slice
        }
        return total
    }

    private static func contains(_ ranges: [ClosedRange<Double>], _ time: Double) -> Bool {
        ranges.contains { $0.contains(time) }
    }

    private static func milliseconds(_ seconds: Double) -> Int { Int((seconds * 1000).rounded()) }
}

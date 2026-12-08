import Foundation

/// Keeps an Automix transition off the singing.
///
/// The smart planner cues the incoming track where its arrangement arrives (a drop, the first
/// chorus) and fades the outgoing one where its music winds down. On songs that sing through
/// either, that skipped the incoming song's first lines (cues of 29 and 43 s were logged) or faded
/// the outgoing one out mid-line. The guard moves the incoming cue back to a downbeat before its
/// first sung moment and the outgoing fade to a downbeat after its last one: both moves land on
/// the grid, so the beat-matched join stays, and no words are lost.
///
/// Sung stretches come from synced lyrics when the track has them (``LoopMix/sungSpans(_:)``),
/// otherwise from the vocal model's windows, read stricter than LoopMix reads them so a lead synth
/// isn't taken for a voice. With neither, that side of the plan is left as it was.
public enum VocalGuard {
    /// The vocal model's output above which a frame counts as sung here. Stricter than LoopMix's,
    /// which wants a loop wholly clean: a false voice here costs the mix its shape.
    public static let maskThreshold: Float = 0.5
    /// Sung frames closer than this belong to one run; runs shorter than ``minRun`` are blips.
    public static let bridge = 0.6
    public static let minRun = 0.6
    /// The incoming track is cued at least this long before its first sung moment.
    public static let incomingClearance = 0.25
    /// Share of the fade the outgoing track may still be singing into: about 0.9 gain is left there
    /// on the equal-power fall, so a line ending there is heard whole.
    public static let outgoingSingingShare = 0.3
    /// The shortest fade left when the outgoing song sings almost to its very end.
    public static let minFade = 2.0
    /// How far past the latest sung moment the outgoing fade may be pushed to find a downbeat.
    public static let downbeatReach = 4.0

    public struct Outcome: Sendable {
        public var plan: TransitionPlan
        /// What moved and why, for the log; nil when the plan already kept clear of the singing.
        public var note: String?
    }

    public static func guarded(
        _ plan: TransitionPlan,
        outgoing: TrackAnalysis,
        incoming: TrackAnalysis,
        outgoingSung: [LoopMix.Span]?,
        incomingSung: [LoopMix.Span]?,
        outgoingLength: Double,
        playbackTime: Double
    ) -> Outcome {
        guard !plan.blocked, plan.fadeSeconds > 0, outgoingLength > 0 else { return Outcome(plan: plan, note: nil) }
        var result = plan
        var notes: [String] = []
        let rate = plan.incomingPlaybackRate.isFinite && plan.incomingPlaybackRate > 0 ? plan.incomingPlaybackRate : 1

        // Incoming: nothing sung may lie in the stretch the cue skips.
        if plan.incomingCueTime > incomingClearance,
           let first = firstSung(incoming, lyrics: incomingSung, before: plan.incomingCueTime) {
            let latest = first.time - incomingClearance
            let cue: Double
            if latest <= 0 {
                cue = 0
            } else {
                let start = max(0, min(incoming.audibleStartTime ?? 0, latest))
                cue = incoming.downbeats.filter { $0.isFinite && $0 >= start - 0.05 && $0 <= latest }.max() ?? start
            }
            if cue < plan.incomingCueTime - 0.05 {
                result.incomingCueTime = cue
                result.incomingHandoffTime = cue + result.fadeSeconds * rate
                notes.append("in: cue \(format(plan.incomingCueTime)) → \(format(cue)) s, sung from \(format(first.time)) s by \(first.source)")
            }
        }

        // Outgoing: past the fade's first stretch, nothing sung may be faded out or dropped.
        let start = result.transitionStart
        let fade = result.fadeSeconds
        if let last = lastSung(outgoing, lyrics: outgoingSung, after: start + fade * outgoingSingingShare, length: outgoingLength) {
            let content = outgoing.contentEndTime
            let soundEnd = content > 0 && content < outgoingLength ? min(outgoingLength, content + 0.5) : outgoingLength
            let target = last.time - fade * outgoingSingingShare
            var newStart = outgoing.downbeats.first { $0.isFinite && $0 >= target && $0 <= target + downbeatReach } ?? target
            var newFade = fade
            if newStart + newFade > soundEnd {
                newFade = max(min(minFade, fade), soundEnd - newStart)
                if newStart + newFade > soundEnd { newStart = soundEnd - newFade }
            }
            if newStart > start + 0.05 {
                result.transitionStart = newStart
                result.fadeSeconds = newFade
                result.handoffDuration = newFade
                result.transitionEnd = newStart + newFade
                result.incomingHandoffTime = result.incomingCueTime + newFade * rate
                notes.append("out: start \(format(start)) → \(format(newStart)) s, fade \(format(fade)) → \(format(newFade)) s, "
                    + "sung until \(format(last.time)) s by \(last.source)")
            }
        }

        guard !notes.isEmpty else { return Outcome(plan: plan, note: nil) }
        result.shouldStart = playbackTime >= result.transitionStart
        result.vocalOverlap = TransitionPolicy.simultaneousVocalFraction(
            outgoing: outgoing,
            incoming: incoming,
            outStart: result.transitionStart,
            outEnd: result.transitionStart + result.fadeSeconds,
            inStart: result.incomingCueTime,
            rate: rate
        ) ?? result.vocalOverlap
        result.reason += "+vocal-guard"
        return Outcome(plan: result, note: notes.joined(separator: " · "))
    }

    /// Where a sung moment was found, and by what.
    struct Sung {
        var time: Double
        var source: String
    }

    /// The first sung moment before `limit`, or nil when nothing sung lies before it (or nothing
    /// says either way).
    static func firstSung(_ analysis: TrackAnalysis, lyrics: [LoopMix.Span]?, before limit: Double) -> Sung? {
        if let lyrics {
            guard let first = lyrics.map(\.start).filter({ $0.isFinite }).min(), first < limit else { return nil }
            return Sung(time: max(0, first), source: "lyrics")
        }
        if let run = maskRuns(analysis.vocalWindows).first(where: { $0.lowerBound < limit }) {
            return Sung(time: run.lowerBound, source: "the vocal model")
        }
        return nil
    }

    /// The end of the last sung stretch that runs past `point`, or nil when none does (or nothing
    /// says either way).
    static func lastSung(_ analysis: TrackAnalysis, lyrics: [LoopMix.Span]?, after point: Double, length: Double) -> Sung? {
        if let lyrics {
            // A line with no stated end is guessed to run up to the next one (as long as ten
            // seconds): past its surely-sung opening, a few seconds more are allowed for, not all.
            guard let last = lyrics.map({ min($0.end, $0.certainUntil + 3) }).filter({ $0.isFinite }).max(), last > point else { return nil }
            return Sung(time: min(last, length), source: "lyrics")
        }
        if let run = maskRuns(analysis.vocalWindows).last(where: { $0.upperBound > point }) {
            return Sung(time: min(run.upperBound, length), source: "the vocal model")
        }
        return nil
    }

    /// Sung runs in the vocal model's windows, in time order: frames over ``maskThreshold`` joined
    /// across gaps up to ``bridge``, runs under ``minRun`` dropped.
    static func maskRuns(_ windows: [CurveWindow]) -> [ClosedRange<Double>] {
        var runs: [ClosedRange<Double>] = []
        for window in windows where window.frameRate > 0 {
            var runStart: Double?
            for (index, value) in window.values.enumerated() {
                let time = window.startTime + Double(index) / window.frameRate
                if value > maskThreshold {
                    if runStart == nil { runStart = time }
                } else if let begun = runStart {
                    runs.append(begun...time)
                    runStart = nil
                }
            }
            if let begun = runStart { runs.append(begun...max(begun, window.endTime)) }
        }
        runs.sort { $0.lowerBound < $1.lowerBound }
        var merged: [ClosedRange<Double>] = []
        for run in runs {
            if let previous = merged.last, run.lowerBound - previous.upperBound <= bridge {
                merged[merged.count - 1] = previous.lowerBound...max(previous.upperBound, run.upperBound)
            } else {
                merged.append(run)
            }
        }
        return merged.filter { $0.upperBound - $0.lowerBound >= minRun }
    }

    private static func format(_ seconds: Double) -> String { String(format: "%.1f", seconds) }
}

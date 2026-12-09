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

// MARK: - Lyric-safe Automix

extension VocalGuard {
    /// The tempo stretch a lyric-safe mix keeps: undoing it when the mix ends is a change too small
    /// to hear. More than that, undone two seconds after it began (the guard often leaves no
    /// longer), was heard as the incoming song stumbling.
    public static let steadyStretch = 0.02
    /// The shortest mix the lyric-safe mode makes, unless the guard left even less.
    public static let steadyMinFade = 1.5
    /// The longest mix of two beat grids that drift apart, in the outgoing song's beats: one bar,
    /// so they part by a fraction of a beat before the outgoing song is gone.
    public static let steadyDriftBeats = 4.0

    /// Automix that keeps its transitions off the singing, the listener's choice (plain Automix
    /// mixes on the music alone). Runs ``guarded(_:outgoing:incoming:outgoingSung:incomingSung:outgoingLength:playbackTime:)``
    /// and, when the guard had to move the plan, rebuilds it as one consistent mix around the moves
    /// instead of the planner's mix with its times shifted underneath it (its bass swap, filter ride
    /// and stretch had been sized for a different window).
    ///
    /// The rebuilt mix is a crossfade that follows the beat: it starts on the outgoing song's beat,
    /// the incoming song enters on one of its downbeats (where the guard cued it), the low end
    /// changes hands on the beat nearest the middle, and a stretch is kept only when undoing it
    /// can't be heard (``steadyStretch``). Grids that would drift apart get one bar at most, with
    /// the outgoing song pulled behind a closing filter; with no grid worth trusting it is an
    /// equal-power crossfade, the floor every mix falls back to.
    public static func lyricSafe(
        _ plan: TransitionPlan,
        outgoing: TrackAnalysis,
        incoming: TrackAnalysis,
        outgoingSung: [LoopMix.Span]?,
        incomingSung: [LoopMix.Span]?,
        outgoingLength: Double,
        playbackTime: Double
    ) -> Outcome {
        let moved = guarded(plan, outgoing: outgoing, incoming: incoming, outgoingSung: outgoingSung,
                            incomingSung: incomingSung, outgoingLength: outgoingLength, playbackTime: playbackTime)
        guard let note = moved.note else { return moved }
        var result = moved.plan
        let planned = result.incomingPlaybackRate.isFinite && result.incomingPlaybackRate > 0 ? result.incomingPlaybackRate : 1
        let rate = abs(planned - 1) <= steadyStretch ? planned : 1
        let outBPM = outgoing.bpm.isFinite ? outgoing.bpm : 0
        let inBPM = TransitionPolicy.alignTempoOctave(outgoingBPM: outBPM, incomingBPM: incoming.bpm.isFinite ? incoming.bpm : 0)
        let trusted = outBPM >= TransitionPolicy.minBPM && outBPM <= TransitionPolicy.maxBPM && inBPM > 0
            && min(outgoing.beatConfidence, incoming.beatConfidence) >= TransitionPolicy.minDJConfidence
        // Whether the two grids stay together through the mix, at the rate it now runs at.
        let together = trusted && abs(outBPM / (inBPM * rate) - 1) <= steadyStretch
        let beat = trusted ? 60 / outBPM : 0

        var start = result.transitionStart
        var fade = result.fadeSeconds
        if !together {
            let longest = max(steadyMinFade, beat > 0 ? steadyDriftBeats * beat : 3)
            if fade > longest + 0.05 {
                // The end stays where the guard put it, so whatever singing it let into the fade's
                // first stretch is still heard at nearly full level; the start moves up, onto the
                // beat nearest that if there is one close enough not to give that back.
                let end = start + fade
                var newStart = end - longest
                let earliest = newStart - 0.7 * (fade - longest)
                if beat > 0, let onBeat = nearestBeat(outgoing, to: newStart, within: beat / 2),
                   onBeat >= max(start, earliest), onBeat + longest <= end + 0.05 {
                    newStart = onBeat
                }
                start = newStart
                fade = longest
            }
        }

        result.transitionStart = start
        result.fadeSeconds = fade
        result.transitionEnd = start + fade
        result.handoffStartSeconds = 0
        result.handoffDuration = fade
        result.incomingPlaybackRate = rate
        result.incomingHandoffTime = result.incomingCueTime + fade * rate
        result.transitionBeats = beat > 0 ? Int((fade / beat).rounded()) : 0
        result.handoffFraction = TransitionPlan.defaultHandoffFraction
        result.bedPosition = TransitionPlan.defaultBedPosition
        // Zero unless beat-matched, as the plan documents them.
        result.outgoingBPM = together ? outBPM : 0
        result.incomingBPM = together ? inBPM : 0
        if trusted {
            result.transitionStyle = together ? .djBlend : .djFilter
            result.bassSwap = true
            let middle = beat > 0 ? (fade / 2 / beat).rounded() * beat : fade / 2
            result.bassSwapFraction = fade > 0 ? min(max(middle / fade, 0.3), 0.7) : 0.5
            result.filterSweep = together ? 0 : TransitionPlanner.filterSweep
        } else {
            result.transitionStyle = .equalPower
            result.bassSwap = false
            result.filterSweep = 0
        }
        result.shouldStart = playbackTime >= result.transitionStart
        result.vocalOverlap = TransitionPolicy.simultaneousVocalFraction(
            outgoing: outgoing,
            incoming: incoming,
            outStart: result.transitionStart,
            outEnd: result.transitionEnd,
            inStart: result.incomingCueTime,
            rate: rate
        ) ?? result.vocalOverlap
        result.reason += "+steady"
        let shape = trusted ? (together ? "on one grid" : "one bar, filtered") : "plain"
        return Outcome(plan: result, note: note + " · steady mix \(format(fade)) s, \(shape), rate \(String(format: "%.3f", rate))")
    }

    /// The outgoing song's beat nearest `time`, within `reach`: its downbeats, filled in a beat at
    /// a time.
    static func nearestBeat(_ analysis: TrackAnalysis, to time: Double, within reach: Double) -> Double? {
        let interval = analysis.beatInterval
        var best: Double?
        for downbeat in analysis.downbeats where downbeat.isFinite && abs(downbeat - time) <= reach + 4 * max(interval, 0) {
            for step in 0..<4 {
                let beat = downbeat + Double(step) * max(interval, 0)
                guard abs(beat - time) <= reach else { continue }
                if best.map({ abs(beat - time) < abs($0 - time) }) ?? true { best = beat }
                if interval <= 0 { break }
            }
        }
        return best
    }
}

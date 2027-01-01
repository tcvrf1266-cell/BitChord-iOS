import Foundation

/// Keeps an Automix transition off the singing.
///
/// The smart planner cues the incoming track where its arrangement arrives (a drop, the first
/// chorus) and fades the outgoing one where its music winds down. On songs that sing through
/// either, that skipped the incoming song's first lines (cues of 29 and 43 s were logged) or faded
/// the outgoing one out mid-line. The guard moves the outgoing fade to a downbeat after its last
/// sung moment and the incoming cue back to a downbeat early enough that its first sung moment
/// arrives at full level: both moves land on the grid, so the beat-matched join stays, and no
/// words are lost.
///
/// Where a song sings comes from its synced lyrics and from the vocal model's windows, both at
/// once (``sungRanges(lyrics:windows:)``): either one alone has missed words (a line with no stated
/// end, an ad-lib before the first line, lyrics timed for another cut). With neither, that side of
/// the plan is left as it was. ``TransitionAudit`` then measures the result.
public enum VocalGuard {
    /// The voice curve (``TrackAnalysis/voiceWindows``) above which a frame counts as sung here:
    /// its middle is where the sung and the unsung part best.
    public static let maskThreshold: Float = 0.5
    /// Sung frames closer than this belong to one run; runs shorter than ``minRun`` are blips.
    public static let bridge = 0.6
    public static let minRun = 0.6
    /// The incoming track's first sung moment comes at least this long after the point where it
    /// is at full level.
    public static let incomingClearance = 0.25
    /// Share of the fade the outgoing track may still be singing into: about 0.9 gain (−1 dB) is
    /// left there on the equal-power fall, so a line ending there is heard whole.
    public static let outgoingSingingShare = 0.3
    /// Share of the fade after which the incoming track is at −1 dB on the equal-power rise, and
    /// its filters open: its first sung moment may not come before this point.
    public static let incomingAudibleShare = 0.7
    /// The shortest join: what is left when a song sings to its very end or from its very start.
    /// Short enough to be heard as a cut on the beat, long enough not to click.
    public static let shortestJoin = 0.25
    /// How far past the latest sung moment the outgoing fade may be pushed to find a downbeat.
    public static let downbeatReach = 4.0
    /// The fade of a back-to-back join (``sequential(_:outgoing:incoming:outgoingSung:incomingSung:outgoingLength:playbackTime:)``).
    public static let sequentialFade = 1.0
    /// A synced line with no stated end is taken to be sung this long past its surely-sung opening.
    public static let openLineGuess = 3.0
    /// The least of the outgoing song a join (``joined(_:outgoing:incoming:outgoingSung:incomingSung:outgoingLength:playbackTime:)``)
    /// opens before: the outgoing deck must still be playing when the fade starts.
    public static let joinTail = 0.05

    public struct Outcome: Sendable {
        public var plan: TransitionPlan
        /// What moved and why, for the log; nil when the plan already kept clear of the singing.
        public var note: String?
    }

    // MARK: - Where a song sings

    /// Every stretch the song is known to sing, in its own timeline, sorted: the synced lyric lines
    /// (a line with no stated end counted ``openLineGuess`` past its surely-sung part) together
    /// with the vocal model's runs, overlaps merged. Empty when neither says anything.
    public static func sungRanges(lyrics: [LoopMix.Span]?, windows: [CurveWindow]) -> [ClosedRange<Double>] {
        var ranges: [ClosedRange<Double>] = []
        for span in lyrics ?? [] where span.start.isFinite && span.end.isFinite {
            let end = min(span.end, span.certainUntil + openLineGuess)
            if end > span.start { ranges.append(span.start...end) }
        }
        ranges += maskRuns(windows)
        return merged(ranges)
    }

    /// `ranges` sorted with every overlapping or touching pair joined into one, so a stretch that
    /// both the lyrics and the model call sung is counted once.
    static func merged(_ ranges: [ClosedRange<Double>]) -> [ClosedRange<Double>] {
        var result: [ClosedRange<Double>] = []
        for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = result.last, range.lowerBound <= last.upperBound {
                result[result.count - 1] = last.lowerBound...max(last.upperBound, range.upperBound)
            } else {
                result.append(range)
            }
        }
        return result
    }

    /// What ``sungRanges(lyrics:windows:)`` rests on, for the log.
    public static func evidence(lyrics: [LoopMix.Span]?, windows: [CurveWindow]) -> String {
        let hasLyrics = !(lyrics ?? []).isEmpty
        let hasModel = windows.contains { !$0.values.isEmpty }
        switch (hasLyrics, hasModel) {
        case (true, true): return "lyrics+model"
        case (true, false): return "lyrics"
        case (false, true): return "model"
        case (false, false): return "none"
        }
    }

    // MARK: - The guard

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
        let outRanges = sungRanges(lyrics: outgoingSung, windows: outgoing.singingWindows)
        let inRanges = sungRanges(lyrics: incomingSung, windows: incoming.singingWindows)
        let outSource = evidence(lyrics: outgoingSung, windows: outgoing.singingWindows)
        let inSource = evidence(lyrics: incomingSung, windows: incoming.singingWindows)

        // Outgoing first (it may shorten the fade, which only relaxes the incoming side): past the
        // fade's first stretch, nothing sung may be faded out or dropped.
        let start = result.transitionStart
        let fade = result.fadeSeconds
        if let last = lastSung(outRanges, after: start + fade * outgoingSingingShare, length: outgoingLength) {
            let soundEnd = soundEnd(outgoing, length: outgoingLength)
            let target = last - fade * outgoingSingingShare
            var newStart = outgoing.downbeats.first { $0.isFinite && $0 >= target && $0 <= target + downbeatReach } ?? target
            var newFade = fade
            if newStart + newFade > soundEnd {
                // Not enough song left for the whole fade after the singing: shorten the fade
                // rather than moving it back over the words. The latest start that still keeps the
                // last word inside the fade's first stretch, with the fade running to the end:
                let fitted = (last - outgoingSingingShare * soundEnd) / (1 - outgoingSingingShare)
                newStart = max(newStart, fitted)
                newFade = soundEnd - newStart
                if newFade < shortestJoin {
                    // Sung to the very end: the song finishes whole and the next one comes in on it.
                    newStart = min(max(last, soundEnd - shortestJoin), max(outgoingLength - shortestJoin, 0))
                    newFade = shortestJoin
                }
            }
            if newStart > start + 0.05 || newFade < fade - 0.05 {
                result.transitionStart = newStart
                result.fadeSeconds = newFade
                result.handoffDuration = newFade
                result.transitionEnd = newStart + newFade
                notes.append("out: start \(format(start)) → \(format(newStart)) s, fade \(format(fade)) → \(format(newFade)) s, "
                    + "sung until \(format(last)) s by \(outSource)")
            }
        }

        // Incoming: nothing sung may lie in the stretch the cue skips, nor before the fade has
        // brought the song up to full level.
        let cue = result.incomingCueTime
        // Progress runs on the incoming song's own clock (its position past the cue over the fade).
        var needed = incomingAudibleShare * result.fadeSeconds + incomingClearance
        if let first = firstSung(inRanges, before: cue + needed) {
            var latest = first - needed
            if latest < 0 {
                // It sings too soon after its start for this fade: shorten the fade, keeping its
                // end (moving the start later only ever helps the outgoing side).
                let fitting = max(shortestJoin, (first - incomingClearance) / incomingAudibleShare)
                if fitting < result.fadeSeconds - 0.05 {
                    let end = result.transitionStart + result.fadeSeconds
                    notes.append("fade \(format(result.fadeSeconds)) → \(format(fitting)) s so the next song's first words come in at full level")
                    result.fadeSeconds = fitting
                    result.handoffDuration = fitting
                    result.transitionStart = end - fitting
                    result.transitionEnd = end
                    needed = incomingAudibleShare * fitting + incomingClearance
                    latest = first - needed
                }
            }
            let newCue: Double
            if latest <= 0 {
                newCue = 0
            } else {
                let earliest = max(0, min(incoming.audibleStartTime ?? 0, latest))
                newCue = incoming.downbeats.filter { $0.isFinite && $0 >= earliest - 0.05 && $0 <= latest }.max() ?? earliest
            }
            if newCue < cue - 0.05 {
                result.incomingCueTime = newCue
                notes.append("in: cue \(format(cue)) → \(format(newCue)) s, sung from \(format(first)) s by \(inSource)")
            }
        }

        guard !notes.isEmpty else { return Outcome(plan: plan, note: nil) }
        result.incomingHandoffTime = result.incomingCueTime + result.fadeSeconds * rate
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

    /// The last resort when no mix keeps the words: the outgoing song sings to its last word, then
    /// hands over in a short plain fade on its next downbeat (or at once), and the incoming song is
    /// cued so its first words come in at full level. No tempo stretch, no filters: nothing that
    /// could blur a word. Used when ``TransitionAudit`` finds the guarded plan still loses some.
    public static func sequential(
        _ plan: TransitionPlan,
        outgoing: TrackAnalysis,
        incoming: TrackAnalysis,
        outgoingSung: [LoopMix.Span]?,
        incomingSung: [LoopMix.Span]?,
        outgoingLength: Double,
        playbackTime: Double
    ) -> Outcome {
        guard !plan.blocked, plan.fadeSeconds > 0, outgoingLength > 0 else { return Outcome(plan: plan, note: nil) }
        let outRanges = sungRanges(lyrics: outgoingSung, windows: outgoing.singingWindows)
        let inRanges = sungRanges(lyrics: incomingSung, windows: incoming.singingWindows)
        let soundEnd = soundEnd(outgoing, length: outgoingLength)
        var result = plan

        // Outgoing: from its last word (or the end of its sound), on a downbeat when one is near.
        let last = lastSung(outRanges, after: min(plan.transitionStart, soundEnd - sequentialFade), length: outgoingLength)
        var start = last ?? (soundEnd - sequentialFade)
        if let onBeat = outgoing.downbeats.first(where: { $0.isFinite && $0 >= start && $0 <= start + downbeatReach && $0 + shortestJoin <= soundEnd }) {
            start = onBeat
        }
        start = min(start, max(outgoingLength - shortestJoin, 0))
        var fade = max(shortestJoin, min(sequentialFade, soundEnd - start))

        // Incoming: its first words at full level.
        var cue = plan.incomingCueTime
        if let first = firstSung(inRanges, before: cue + incomingAudibleShare * fade + incomingClearance) {
            let latest = first - incomingAudibleShare * fade - incomingClearance
            if latest <= 0 {
                cue = 0
                fade = max(shortestJoin, min(fade, (first - incomingClearance) / incomingAudibleShare))
            } else {
                cue = incoming.downbeats.filter { $0.isFinite && $0 >= 0 && $0 <= latest }.max() ?? latest
            }
        }

        result.transitionStart = start
        result.fadeSeconds = fade
        result.transitionEnd = start + fade
        result.handoffStartSeconds = 0
        result.handoffDuration = fade
        result.incomingCueTime = cue
        result.incomingPlaybackRate = 1
        result.incomingHandoffTime = cue + fade
        result.transitionStyle = .equalPower
        result.transitionBeats = 0
        result.bassSwap = false
        result.filterSweep = 0
        result.vocalOverlap = 0
        result.outgoingBPM = 0
        result.incomingBPM = 0
        result.handoffFraction = TransitionPlan.defaultHandoffFraction
        result.bedPosition = TransitionPlan.defaultBedPosition
        result.shouldStart = playbackTime >= start
        result.reason += "+sequential"
        let note = "back to back: out from \(format(start)) s over \(format(fade)) s, in cued at \(format(cue)) s"
        return Outcome(plan: result, note: note)
    }

    /// The join of last resort, for a song that sings from its first instant (or into one that
    /// sings to its last): any fade-in would lose its first words, so the incoming song starts at
    /// full level, cued before its first word, the moment the outgoing one has sung its last word,
    /// and only the outgoing song fades, over what is left of its sound (at most
    /// ``sequentialFade``). No tempo stretch, no filters. The two voices never meet unless the
    /// outgoing song sings into its final ``joinTail``.
    public static func joined(
        _ plan: TransitionPlan,
        outgoing: TrackAnalysis,
        incoming: TrackAnalysis,
        outgoingSung: [LoopMix.Span]?,
        incomingSung: [LoopMix.Span]?,
        outgoingLength: Double,
        playbackTime: Double
    ) -> Outcome {
        guard !plan.blocked, plan.fadeSeconds > 0, outgoingLength > joinTail else { return Outcome(plan: plan, note: nil) }
        let outRanges = sungRanges(lyrics: outgoingSung, windows: outgoing.singingWindows)
        let inRanges = sungRanges(lyrics: incomingSung, windows: incoming.singingWindows)
        let soundEnd = soundEnd(outgoing, length: outgoingLength)
        var result = plan

        let last = lastSung(outRanges, after: min(plan.transitionStart, soundEnd - sequentialFade), length: outgoingLength)
        let start = min(last ?? max(soundEnd - sequentialFade, 0), outgoingLength - joinTail)
        let fade = max(joinTail, min(sequentialFade, soundEnd - start))

        // At full level from the cue, so a cue anywhere up to the first word keeps it whole: the
        // planned cue when that is early enough, else the last downbeat before the first word.
        var cue = max(0, plan.incomingCueTime)
        if let first = firstSung(inRanges, before: cue + 0.001) {
            cue = incoming.downbeats.filter { $0.isFinite && $0 >= 0 && $0 <= first }.max() ?? first
        }

        result.transitionStart = start
        result.fadeSeconds = fade
        result.transitionEnd = start + fade
        result.handoffStartSeconds = 0
        result.handoffDuration = fade
        result.incomingCueTime = cue
        result.incomingPlaybackRate = 1
        result.incomingHandoffTime = cue + fade
        result.transitionStyle = .equalPower
        result.transitionBeats = 0
        result.bassSwap = false
        result.filterSweep = 0
        result.vocalOverlap = 0
        result.outgoingBPM = 0
        result.incomingBPM = 0
        result.handoffFraction = TransitionPlan.defaultHandoffFraction
        result.bedPosition = TransitionPlan.defaultBedPosition
        result.incomingAtFullLevel = true
        result.shouldStart = playbackTime >= start
        result.reason += "+joined"
        let note = "joined: out from \(format(start)) s fading over \(format(fade)) s, in at full level from \(format(cue)) s"
        return Outcome(plan: result, note: note)
    }

    /// The same plan with its filter ride taken off (a plain equal-power fade over the same
    /// window): what a guarded mix falls back to when the ride, not the timing, blurs a word.
    public static func unfiltered(_ plan: TransitionPlan) -> TransitionPlan {
        var result = plan
        result.transitionStyle = .equalPower
        result.bassSwap = false
        result.filterSweep = 0
        result.vocalOverlap = 0
        result.reason += "+unfiltered"
        return result
    }

    /// Where the outgoing song stops making sound: its content end (plus a breath of tail) when
    /// that was measured, else its length.
    static func soundEnd(_ analysis: TrackAnalysis, length: Double) -> Double {
        let content = analysis.contentEndTime
        return content > 0 && content < length ? min(length, content + 0.5) : length
    }

    /// The first sung moment (never before 0) of a stretch that starts before `limit`, or nil.
    static func firstSung(_ ranges: [ClosedRange<Double>], before limit: Double) -> Double? {
        ranges.filter { $0.upperBound > 0 && $0.lowerBound < limit }.map { max(0, $0.lowerBound) }.min()
    }

    /// The end of the last sung stretch that runs past `point` (never past `length`), or nil.
    static func lastSung(_ ranges: [ClosedRange<Double>], after point: Double, length: Double) -> Double? {
        guard let last = ranges.filter({ $0.upperBound > point }).map(\.upperBound).max() else { return nil }
        return min(last, length)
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

    static func format(_ seconds: Double) -> String { String(format: "%.1f", seconds) }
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

// MARK: - Checked by measurement

extension VocalGuard {
    /// A lyric-safe plan together with its measurement.
    public struct Checked: Sendable {
        public var plan: TransitionPlan
        public var audit: TransitionAudit
        /// Which candidate won: "guarded", "unfiltered", "sequential" or "joined".
        public var choice: String
        /// What the guard moved, for the log; nil when it moved nothing.
        public var note: String?
    }

    /// `plan` measured against both songs' sung stretches, as ``TransitionAudit`` measures it.
    public static func audit(
        _ plan: TransitionPlan,
        outgoing: TrackAnalysis,
        incoming: TrackAnalysis,
        outgoingSung: [LoopMix.Span]?,
        incomingSung: [LoopMix.Span]?,
        outgoingLength: Double,
        incomingLength: Double? = nil
    ) -> TransitionAudit {
        TransitionAudit.measure(
            plan,
            outgoingSung: sungRanges(lyrics: outgoingSung, windows: outgoing.singingWindows),
            incomingSung: sungRanges(lyrics: incomingSung, windows: incoming.singingWindows),
            outgoingEvidence: evidence(lyrics: outgoingSung, windows: outgoing.singingWindows),
            incomingEvidence: evidence(lyrics: incomingSung, windows: incoming.singingWindows),
            outgoingLength: outgoingLength,
            incomingLength: incomingLength
        )
    }

    /// Lyric-safe Automix with its promise checked: the ``lyricSafe(_:outgoing:incoming:outgoingSung:incomingSung:outgoingLength:playbackTime:)``
    /// mix when ``TransitionAudit`` finds it keeps every word and keeps the two voices apart; else
    /// the same mix with its filter ride taken off; else the back-to-back join
    /// (``sequential(_:outgoing:incoming:outgoingSung:incomingSung:outgoingLength:playbackTime:)``);
    /// else, for a song that sings from its first instant, the join that brings it in at full level
    /// (``joined(_:outgoing:incoming:outgoingSung:incomingSung:outgoingLength:playbackTime:)``).
    /// When none of them manages it (a song that sings into its final moment), the one that loses
    /// least.
    public static func keepingTheWords(
        _ plan: TransitionPlan,
        outgoing: TrackAnalysis,
        incoming: TrackAnalysis,
        outgoingSung: [LoopMix.Span]?,
        incomingSung: [LoopMix.Span]?,
        outgoingLength: Double,
        incomingLength: Double? = nil,
        playbackTime: Double
    ) -> Checked {
        let safe = lyricSafe(plan, outgoing: outgoing, incoming: incoming, outgoingSung: outgoingSung,
                             incomingSung: incomingSung, outgoingLength: outgoingLength, playbackTime: playbackTime)
        let back = sequential(plan, outgoing: outgoing, incoming: incoming, outgoingSung: outgoingSung,
                              incomingSung: incomingSung, outgoingLength: outgoingLength, playbackTime: playbackTime)
        let join = joined(plan, outgoing: outgoing, incoming: incoming, outgoingSung: outgoingSung,
                          incomingSung: incomingSung, outgoingLength: outgoingLength, playbackTime: playbackTime)
        let candidates: [(String, TransitionPlan, String?)] = [
            ("guarded", safe.plan, safe.note),
            ("unfiltered", unfiltered(safe.plan), safe.note),
            ("sequential", back.plan, back.note),
            ("joined", join.plan, join.note),
        ]
        var best: Checked?
        for (choice, candidate, note) in candidates {
            let measured = audit(candidate, outgoing: outgoing, incoming: incoming, outgoingSung: outgoingSung,
                                 incomingSung: incomingSung, outgoingLength: outgoingLength, incomingLength: incomingLength)
            let checked = Checked(plan: candidate, audit: measured, choice: choice, note: note)
            if measured.keepsTheWords { return checked }
            if let current = best, (current.audit.lostMs, current.audit.overlapMs) <= (measured.lostMs, measured.overlapMs) { continue }
            best = checked
        }
        return best!
    }
}

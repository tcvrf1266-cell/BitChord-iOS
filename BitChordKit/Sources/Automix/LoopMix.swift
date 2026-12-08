/*
 * BitChord: the Automix loop mix, a DJ transition on two beat-tracked songs.
 * Ported from BitChord Android's LoopMix.kt (Kushagra Singh), itself from the web
 * player's loopMix.ts, which builds on AutoMix by David Finnegan (AGPL-3.0),
 * combined into BitChord (GPL-3.0-or-later) under section 13 of the AGPL.
 */

import Foundation

/// The loop mix: the outgoing song hands over to a deck at the start of an instrumental loop
/// near its end and loops it. The incoming song comes in on its own instrumental loop, bass cut,
/// at the outgoing tempo. One master tempo then ramps from the outgoing song's BPM to the
/// incoming one's, both decks following it beat by beat, so they stay locked however far apart
/// they started. The bass swaps, the outgoing loop drains away through a rising high-pass, the
/// incoming loop lets go into the rest of its song at its own tempo, and its player takes over
/// two bars later.
///
/// Everything is placed on one beat clock: beat k of the mix (in outgoing beats) is at
/// ``Clock/beatTimes``[k] seconds after t0, and each deck's position at beat k is worked out from
/// the loop it is in, so nothing drifts.
///
/// Pure: no audio, no players. ``plan(out:outDuration:incoming:inDuration:earliestOutSec:sungOut:sungIn:outVideo:inVideo:why:)``
/// picks the loops from stored analysis; ``Clock`` lays the plan out in time; the renderer and
/// the controller both read the clock.
public enum LoopMix {
    /// The longest loop, in each song's own bars; shorter ones are tried when no 4 clean bars exist.
    public static let loopBars = 4
    /// Loop lengths tried, longest first: a 1-bar instrumental loop beats a 4-bar one with a word in it.
    static let loopLengths = [4, 2, 1]
    /// Bars the incoming loop takes to come in at the outgoing tempo.
    public static let enterBars = 4
    /// Bars the outgoing loop takes to drain away once the tempo has arrived.
    public static let exitBars = 2
    /// Bars after the incoming loop lets go before its own player takes over.
    public static let settleBars = 2
    /// The fastest the master tempo moves: past this a ramp is heard as a lurch, not a mix.
    public static let maxBpmPerBar = 2.5
    public static let minRampBars = 2
    public static let maxRampBars = 24
    /// Share of sung mask frames a loop may still have (a breath), and the longest sung run it may hold.
    public static let maxSungShare = 0.03
    public static let maxSungRunSec = 0.2
    /// The vocal windows must cover this share of a loop (and the beat before it), or it is not vouched for.
    public static let minMaskCoverage = 0.8
    /// The vocal model's raw output above which a frame counts as sung.
    public static let vocalActiveThreshold: Float = 0.25
    /// Clear time before a loop from lyrics: a line still ending as the loop starts would be cut and repeated.
    public static let lyricGuardSec = 0.3
    /// A synced line is padded this much at its start (lead-in breath) and its end (the voice's tail and reverb).
    public static let lyricLeadSec = 0.15
    public static let lyricTailSec = 0.35
    /// A line with no stated end is taken as sung until the next line, at most this long.
    public static let lyricOpenLineSec = 10.0
    /// Of a line with no stated end, how much is surely sung: its opening words. Past this the
    /// line may already be over, so a loop there is cleared by the vocal mask instead.
    public static let openLineCertainSec = 2.0
    /// A loop quieter than this share of the stretch around it is a breakdown or a fade, not a groove.
    public static let minLoudness = 0.6
    /// An RMS this low is silence, whatever the stretch around it does.
    public static let silentRms = 0.01
    /// How far from the end the outgoing loop is looked for, and from the start the incoming one.
    public static let outSearchSec = 60.0
    public static let inSearchSec = 45.0
    /// Element <-> deck handovers: identical audio crossed this quickly is heard as one.
    public static let handoverSec = 0.025
    public static let bassCutDb = -18.0
    public static let highPassFromHz = 20.0
    public static let highPassToHz = 1500.0

    /// What said a loop is instrumental: the lyrics, the vocal mask, or the lyrics with the mask past an open line.
    public enum Check: String, Sendable { case lyrics, mask, lyricsAndMask }

    /// A sung stretch from the lyrics. `certainUntil` is how much of it the lyrics actually vouch
    /// for: all of it for a line with a stated end, only its first ``openLineCertainSec`` for one
    /// without, whose end is a guess (the next line). The guessed tail is left to the vocal mask.
    public struct Span: Sendable, Equatable {
        public var start: Double
        public var end: Double
        public var certainUntil: Double

        public init(start: Double, end: Double, certainUntil: Double? = nil) {
            self.start = start
            self.end = end
            self.certainUntil = certainUntil ?? end
        }
    }

    /// One synced lyric line, as ``sungSpans(_:)`` reads it.
    public struct Line: Sendable, Equatable {
        public var timeMs: Int
        public var endMs: Int?
        public var blank: Bool

        public init(timeMs: Int, endMs: Int?, blank: Bool) {
            self.timeMs = timeMs
            self.endMs = endMs
            self.blank = blank
        }
    }

    public struct Pick: Sendable, Equatable {
        /// Track seconds.
        public var loopStart: Double
        public var loopEnd: Double
        /// The loop's length in this song's own bars: 4, or 2 or 1 when no 4 clean bars were found.
        public var bars: Int
        /// Track seconds per beat on this loop: its length over its beats, bar line to bar line.
        public var beatSec: Double
        public var bpm: Double
        /// Share of the loop that is sung (0...1); 0 when the lyrics vouch for it.
        public var vocal: Double
        public var checkedBy: Check

        public var beats: Int { bars * 4 }
    }

    public struct Plan: Sendable, Equatable {
        public var out: Pick
        public var incoming: Pick
        /// Incoming beats per outgoing beat: 1, or 2 / 0.5 when double or half time is closer.
        public var fold: Double
        public var enterBars: Int
        public var rampBars: Int
        public var exitBars: Int
        /// Outgoing bars from the outgoing loop's start to the incoming loop's release.
        public var totalBars: Int

        /// The tempo the ramp arrives at, in outgoing beats per minute.
        public var targetBpm: Double { incoming.bpm / fold }
    }

    // MARK: - Choosing the loops

    /// The bars to loop on each side, or nil when there is no loop mix to make: either song has
    /// no usable grid there, or no instrumental bars at all. A sung word is never looped; the
    /// pair then gets a blend or a filter mix.
    ///
    /// `earliestOutSec` is the earliest the outgoing loop may start (the playhead plus setup
    /// time); `sungOut` / `sungIn` are each song's sung stretches from synced lyrics, when it has
    /// them (``sungSpans(_:)``). A music video is never looped: its audio rarely matches the
    /// album cut its lyrics are timed to. `why` hears why there is no plan, when there isn't one.
    public static func plan(
        out: TrackAnalysis,
        outDuration: Double,
        incoming: TrackAnalysis,
        inDuration: Double,
        earliestOutSec: Double,
        sungOut: [Span]? = nil,
        sungIn: [Span]? = nil,
        outVideo: Bool = false,
        inVideo: Bool = false,
        why: ((String) -> Void)? = nil
    ) -> Plan? {
        if outVideo || inVideo { why?("a music video"); return nil }
        guard let outGrid = constantGrid(out) else { why?("no grid on the outgoing song"); return nil }
        guard let inGrid = constantGrid(incoming) else { why?("no grid on the incoming song"); return nil }
        let outCount = Rejections()
        let inCount = Rejections()

        // outgoing: the latest instrumental loop that ends before the song does
        let outEnd = outDuration - 0.5
        let outFirst = max(earliestOutSec, outDuration - outSearchSec)
        guard let outPick = firstClean(
            candidates: { bars in Array(loopsBetween(out.tailBeats, outGrid, from: outFirst, to: outEnd, bars: bars).reversed()) },
            analysis: out, sung: sungOut, beatSec: outGrid.beatSec, count: outCount
        ) else { why?("outgoing: \(outCount)"); return nil }

        // incoming: the earliest instrumental loop in its opening
        let inEnd = min(inSearchSec + Double(loopBars) * inGrid.barSec, inDuration - 20)
        guard let inPick = firstClean(
            candidates: { bars in loopsBetween(incoming.headBeats, inGrid, from: 0, to: inEnd, bars: bars) },
            analysis: incoming, sung: sungIn, beatSec: inGrid.beatSec, count: inCount
        ) else { why?("incoming: \(inCount)"); return nil }

        let outBeat = (outPick.end - outPick.start) / Double(outPick.bars * 4)
        let inBeat = (inPick.end - inPick.start) / Double(inPick.bars * 4)
        let outBpm = 60 / outBeat
        let inBpm = 60 / inBeat
        guard outBpm.isFinite, inBpm.isFinite, outBpm > 0, inBpm > 0 else { why?("no tempo on a loop"); return nil }

        let fold = [1.0, 2.0, 0.5].min { abs(log(inBpm / $0 / outBpm)) < abs(log(inBpm / $1 / outBpm)) } ?? 1
        let target = inBpm / fold
        let rampBars = min(max(Int(ceil(abs(target - outBpm) / maxBpmPerBar)), minRampBars), maxRampBars)
        // the incoming loop lets go only at its own loop boundary: round the mix up to whole incoming loops
        let inLoopOutBars = Double(inPick.bars) / fold
        let totalBars = Int((ceil(Double(enterBars + rampBars + exitBars) / inLoopOutBars) * inLoopOutBars).rounded())

        func pick(_ clean: Clean, beatSec: Double, bpm: Double) -> Pick {
            Pick(loopStart: clean.start, loopEnd: clean.end, bars: clean.bars, beatSec: beatSec, bpm: bpm,
                 vocal: clean.vocal, checkedBy: clean.checkedBy)
        }
        return Plan(
            out: pick(outPick, beatSec: outBeat, bpm: outBpm),
            incoming: pick(inPick, beatSec: inBeat, bpm: inBpm),
            fold: fold,
            enterBars: enterBars,
            rampBars: rampBars,
            exitBars: totalBars - enterBars - rampBars,
            totalBars: totalBars
        )
    }

    /// The fallback constant grid: a beat length, and a bar line to count from.
    struct Grid {
        var beatSec: Double
        var anchor: Double
        var barSec: Double { beatSec * 4 }
    }

    static func constantGrid(_ analysis: TrackAnalysis) -> Grid? {
        let beat: Double
        if analysis.beatInterval.isFinite, analysis.beatInterval > 0 {
            beat = analysis.beatInterval
        } else if analysis.bpm.isFinite, analysis.bpm > 0 {
            beat = 60 / analysis.bpm
        } else {
            return nil
        }
        let anchor = analysis.downbeats.first { $0.isFinite } ?? analysis.firstBeat
        guard anchor.isFinite else { return nil }
        return Grid(beatSec: beat, anchor: anchor)
    }

    struct Loop {
        var start: Double
        var end: Double
    }

    struct Clean {
        var start: Double
        var end: Double
        var bars: Int
        var vocal: Double
        var checkedBy: Check
    }

    /// `bars`-bar loops lying in `from`...`to`. With the model's downbeats, each loop runs from a
    /// detected beat 1 to the detected beat 1 `bars` bars on, so its seam is the music's own bar
    /// line however the tempo wanders; one whose end lands more than a quarter beat from `bars`
    /// bars on (a missed or misplaced downbeat between) is skipped. Without them (or where the
    /// model found too few), the constant grid.
    static func loopsBetween(_ side: BeatSide?, _ grid: Grid, from: Double, to: Double, bars: Int) -> [Loop] {
        var loops: [Loop] = []
        if let side, side.bpm > 0, side.downbeats.count >= bars + 1 {
            let beat = 60 / side.bpm
            let downs = side.downbeats
            for start in downs where start >= from {
                let target = start + Double(bars * 4) * beat
                let end = nearest(downs, target)
                if abs(end - target) > beat / 4 || end > to { continue }
                loops.append(Loop(start: start, end: end))
            }
            if !loops.isEmpty { return loops }
        }
        guard to >= from, grid.barSec > 0 else { return loops }
        let bar = grid.barSec
        let length = Double(bars) * bar
        var t = grid.anchor + ceil((from - grid.anchor) / bar) * bar
        while t + length <= to {
            loops.append(Loop(start: t, end: t + length))
            t += bar
        }
        return loops
    }

    private static func nearest(_ sorted: [Double], _ target: Double) -> Double {
        var low = 0
        var high = sorted.count - 1
        while low < high {
            let mid = (low + high) / 2
            if sorted[mid] < target { low = mid + 1 } else { high = mid }
        }
        let after = sorted[low]
        guard low > 0 else { return after }
        let before = sorted[low - 1]
        return abs(before - target) <= abs(after - target) ? before : after
    }

    /// What turned a side's candidate loops down, for the log when none survives.
    final class Rejections: CustomStringConvertible {
        var loops = 0
        var quiet = 0
        var lyrics = 0
        var unmasked = 0
        var sung = 0

        var description: String {
            loops == 0
                ? "no bar lines in the search"
                : "\(loops) loops: \(quiet) quiet, \(lyrics) sung (lyrics), \(sung) sung (mask), \(unmasked) unmeasured"
        }
    }

    /// The first loop (in the order `candidates` gives) that is instrumental and grooves, trying
    /// 4 bars, then 2, then 1. Nil when there is none.
    ///
    /// Grooves: every bar at least ``minLoudness`` of the 60th-percentile loop in the search.
    /// Instrumental: with synced lyrics, no sung line overlaps the loop or the ``lyricGuardSec``
    /// before it; without them, the vocal model's windows cover the loop and the beat before it
    /// and find almost nothing sung there.
    static func firstClean(
        candidates: (Int) -> [Loop],
        analysis: TrackAnalysis,
        sung: [Span]?,
        beatSec: Double,
        count: Rejections
    ) -> Clean? {
        for bars in loopLengths {
            let loops = candidates(bars)
            if loops.isEmpty { continue }
            count.loops += loops.count
            let louds = loops.map { quietestBar(analysis.levelWindows, $0, bars: bars) }
            let known = louds.filter { !$0.isNaN }.sorted()
            let typical = known.isEmpty ? Double.nan : known[min(known.count - 1, Int(Double(known.count) * 0.6))]
            for (index, loop) in loops.enumerated() {
                let loud = louds[index]
                if !loud.isNaN, loud < typical * minLoudness || loud <= silentRms {
                    count.quiet += 1
                    continue
                }
                var checkedBy = Check.mask
                if let sung {
                    let from = loop.start - lyricGuardSec
                    let touching = sung.filter { $0.start < loop.end && $0.end > from }
                    if touching.contains(where: { $0.start < loop.end && $0.certainUntil > from }) {
                        count.lyrics += 1
                        continue
                    }
                    if touching.isEmpty { return Clean(start: loop.start, end: loop.end, bars: bars, vocal: 0, checkedBy: .lyrics) }
                    // Only the guessed tails of open lines reach it: the mask decides those.
                    checkedBy = .lyricsAndMask
                }
                guard let mask = maskStats(analysis.vocalWindows, from: loop.start - beatSec, to: loop.end) else {
                    count.unmasked += 1
                    continue
                }
                if mask.share > maxSungShare || mask.longestRunSec > maxSungRunSec {
                    count.sung += 1
                    continue
                }
                return Clean(start: loop.start, end: loop.end, bars: bars, vocal: mask.share, checkedBy: checkedBy)
            }
        }
        return nil
    }

    /// The RMS of the quietest of a loop's bars, from the level windows; NaN where they don't reach.
    static func quietestBar(_ windows: [CurveWindow], _ loop: Loop, bars: Int) -> Double {
        if windows.isEmpty { return .nan }
        var quietest = Double.infinity
        let bar = (loop.end - loop.start) / Double(bars)
        for b in 0..<bars {
            let rms = meanRms(windows, from: loop.start + Double(b) * bar, to: loop.start + Double(b + 1) * bar)
            if rms.isNaN { return .nan }
            quietest = min(quietest, rms)
        }
        return quietest
    }

    static func meanRms(_ windows: [CurveWindow], from: Double, to: Double) -> Double {
        var sumSquares = 0.0
        var count = 0
        for window in windows {
            let range = frames(of: window, from: from, to: to)
            for i in range {
                let rms = CurveWindow.rmsFromLevel(Double(window.values[i]))
                sumSquares += rms * rms
                count += 1
            }
        }
        return count == 0 ? .nan : (sumSquares / Double(count)).squareRoot()
    }

    /// A window's frames that lie inside `from`...`to`: from the first whole frame after `from`
    /// to the last before `to`. Empty when they don't meet.
    static func frames(of window: CurveWindow, from: Double, to: Double) -> Range<Int> {
        guard window.frameRate > 0, from.isFinite, to.isFinite else { return 0..<0 }
        let a = max(0, clampedInt(ceil((from - window.startTime) * window.frameRate)))
        let b = min(window.values.count, clampedInt(floor((to - window.startTime) * window.frameRate)))
        return a < b ? a..<b : 0..<0
    }

    private static func clampedInt(_ value: Double) -> Int {
        Int(min(max(value, -1e12), 1e12))
    }

    public struct MaskStats: Sendable, Equatable {
        public var share: Double
        public var longestRunSec: Double
    }

    /// How much of `from`...`to` the vocal model calls sung, and its longest sung run; nil when its
    /// windows cover under ``minMaskCoverage`` of it.
    public static func maskStats(_ windows: [CurveWindow], from: Double, to: Double) -> MaskStats? {
        var sung = 0
        var n = 0
        var covered = 0.0
        var run = 0
        var longest = 0
        var fps = 1.0
        for window in windows {
            let range = frames(of: window, from: from, to: to)
            for i in range {
                n += 1
                if window.values[i] > vocalActiveThreshold {
                    sung += 1
                    run += 1
                    longest = max(longest, run)
                } else {
                    run = 0
                }
            }
            if !range.isEmpty {
                covered += Double(range.count) / window.frameRate
                fps = window.frameRate
            }
        }
        guard n > 0, covered >= (to - from) * minMaskCoverage else { return nil }
        return MaskStats(share: Double(sung) / Double(n), longestRunSec: Double(longest) / fps)
    }

    /// A song's sung stretches from its synced lyric lines: each from just before its start to
    /// just after its end. A line with no stated end is taken as sung until the next line (at
    /// most ``lyricOpenLineSec``), which can only make a loop pickier, never let a word through.
    public static func sungSpans(_ lines: [Line]) -> [Span] {
        let sorted = lines.sorted { $0.timeMs < $1.timeMs }
        var spans: [Span] = []
        for (index, line) in sorted.enumerated() where !line.blank {
            let start = Double(line.timeMs) / 1000
            let next = sorted[(index + 1)...].first { $0.timeMs > line.timeMs }?.timeMs
            let statedEnd = line.endMs.flatMap { $0 > line.timeMs ? $0 : nil }
            let end: Double
            if let statedEnd {
                end = Double(statedEnd) / 1000
            } else {
                end = min(start + lyricOpenLineSec, Double(next ?? (line.timeMs + 10_000)) / 1000)
            }
            let certain = statedEnd != nil ? end : min(end, start + openLineCertainSec)
            spans.append(Span(start: start - lyricLeadSec, end: end + lyricTailSec, certainUntil: certain + lyricTailSec))
        }
        return spans
    }

    // MARK: - Putting it on the clock

    /// A plan laid out in time, t0 = 0 being the moment the outgoing song reaches its loop
    /// start. Every time here is seconds after t0.
    public struct Clock: Sendable {
        public let plan: Plan
        /// Beats of the mix proper, in outgoing beats; then the incoming song's settle.
        public let beats: Int
        public let settleBeats: Int
        public let rampFrom: Int
        public let rampTo: Int
        /// Beat k of the mix, for k in 0...beats + settleBeats.
        public let beatTimes: [Double]

        public init(plan: Plan) {
            let beats = plan.totalBars * 4
            let settleBeats = Int((Double(LoopMix.settleBars * 4) / plan.fold).rounded())
            let rampFrom = plan.enterBars * 4
            let rampTo = (plan.enterBars + plan.rampBars) * 4
            var times = [Double](repeating: 0, count: beats + settleBeats + 1)
            for k in 0..<(beats + settleBeats) {
                times[k + 1] = times[k] + 60 / Self.tempo(k, plan: plan, rampFrom: rampFrom, rampTo: rampTo)
            }
            self.plan = plan
            self.beats = beats
            self.settleBeats = settleBeats
            self.rampFrom = rampFrom
            self.rampTo = rampTo
            beatTimes = times
        }

        private static func tempo(_ k: Int, plan: Plan, rampFrom: Int, rampTo: Int) -> Double {
            if k < rampFrom { return plan.out.bpm }
            if k >= rampTo { return plan.targetBpm }
            return plan.out.bpm + (plan.targetBpm - plan.out.bpm) * (Double(k - rampFrom) + 0.5) / Double(rampTo - rampFrom)
        }

        /// Master tempo during outgoing beat `k`.
        public func tempo(_ k: Int) -> Double { Self.tempo(k, plan: plan, rampFrom: rampFrom, rampTo: rampTo) }

        public var enterEnd: Double { beatTimes[rampFrom] }
        public var rampEnd: Double { beatTimes[rampTo] }
        /// Middle of the ramp: the app moves to the incoming song.
        public var handoffAt: Double { beatTimes[(rampFrom + rampTo) / 2] }
        /// One bar at the tempo mid-ramp: how long the bass swap takes.
        public var swapBar: Double { 4 * 60 / tempo((rampFrom + rampTo) / 2) }
        /// The incoming loop lets go; the outgoing one is silent.
        public var releaseAt: Double { beatTimes[beats] }
        /// The incoming player takes over here, at ``elementTrackTime``.
        public var elementAt: Double { beatTimes[beats + settleBeats] }
        public var elementTrackTime: Double { plan.incoming.loopEnd + (elementAt - releaseAt) }

        /// The unwrapped track position each deck plays at beat `k` (for k up to ``beats``).
        public func outPositionAt(_ k: Int) -> Double { plan.out.loopStart + Double(k) * plan.out.beatSec }
        public func inPositionAt(_ k: Int) -> Double { plan.incoming.loopStart + Double(k) * plan.fold * plan.incoming.beatSec }
        /// Unwrapped position past which the incoming deck no longer loops (it runs on).
        public var inReleasePosition: Double { inPositionAt(beats) }

        /// The beat `t` falls in, and how far through it (0...1); k = -1 before t0.
        public func beatAt(_ t: Double) -> (k: Int, fraction: Double) {
            if t < 0 { return (-1, 0) }
            var low = 0
            var high = beatTimes.count - 1
            while low < high {
                let mid = (low + high + 1) / 2
                if beatTimes[mid] <= t { low = mid } else { high = mid - 1 }
            }
            if low + 1 >= beatTimes.count { return (low, 0) }
            return (low, min(1, (t - beatTimes[low]) / (beatTimes[low + 1] - beatTimes[low])))
        }
    }

    public enum Side: Sendable { case out, incoming }

    /// Where a song is in its own seconds `t` seconds after t0, from the same beat clock the decks
    /// run on (so it loops and follows the tempo ramp exactly). Nil where that side isn't sounding
    /// from a deck: either side before t0, and the outgoing one once its loop stops.
    public static func positionAt(_ clock: Clock, side: Side, t: Double) -> Double? {
        let plan = clock.plan
        if t < 0 { return nil }
        if t >= clock.releaseAt {
            return side == .incoming ? plan.incoming.loopEnd + (t - clock.releaseAt) : nil
        }
        let (k, fraction) = clock.beatAt(t)
        if k >= clock.beats { return nil }
        switch side {
        case .out:
            return plan.out.loopStart + (Double(k % plan.out.beats) + fraction) * plan.out.beatSec
        case .incoming:
            let wrapped = (Double(k) * plan.fold).truncatingRemainder(dividingBy: Double(plan.incoming.beats))
            return plan.incoming.loopStart + (wrapped + fraction * plan.fold) * plan.incoming.beatSec
        }
    }

    /// Where in its beat the mix is at `t`, 0 on the beat and rising to 1; nil outside the mix.
    public static func beatPhaseAt(_ clock: Clock, t: Double) -> Double? {
        guard t >= 0, let last = clock.beatTimes.last, t < last else { return nil }
        return clock.beatAt(t).fraction
    }
}

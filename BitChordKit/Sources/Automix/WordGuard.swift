import Foundation

// Moves a planned mix off the singing: a port of WordGuard.kt of BitChord for Android v1.12
// (GPL-3.0), which mirrors the PC's wordGuard.ts. Part of the newer planner, see MixPlanner.

/// A sung stretch, in a song's own seconds.
public struct SungSpan: Sendable, Equatable {
    public var from: Double
    public var to: Double

    public init(from: Double, to: Double) {
        self.from = from
        self.to = to
    }
}

/// Where the outgoing and the incoming song are sung, each in order.
public struct SungPair: Sendable, Equatable {
    public var out: [SungSpan]
    public var into: [SungSpan]

    public init(out: [SungSpan], into: [SungSpan]) {
        self.out = out
        self.into = into
    }
}

/// Seconds of singing a mix loses on each side, and the seconds both songs sing at once.
public struct WordsLost: Sendable, Equatable {
    public var out: Double
    public var into: Double
    public var overlap: Double
    public var total: Double { out + into + overlap }
}

public enum WordGuard {
    /// -1 dB: a word this loud reads as untouched.
    private static let audibleGain = 0.89
    /// Under this low-pass the consonants go, over this high-pass the body of the voice does.
    private static let clearLowPassHz = 3000.0
    private static let clearHighPassHz = 300.0
    /// -10 dB: under it a second voice is no longer heard as singing over the first.
    private static let heardGain = 0.316
    /// What a plan may lose and still count as losing nothing.
    static let slackSec = 0.05
    /// The most a plan is moved earlier than the music asked for, in bars.
    private static let earlierBars = 16.0
    private static let lengths = [1, 0.75, 0.5, 0.35, 0.25, 0.15]

    /// What leaving the planned style costs, on the scale of a candidate's cost.
    private static func penalty(_ style: MixStyleId) -> Double {
        switch style {
        case .quickSwap: return 0.3
        case .crossfade: return 0.6
        case .wordJoin: return 2
        default: return 0
        }
    }

    /// Where in a blend (0...1) each side of a style can be followed, and where it is heard at all.
    private struct Edges {
        var outClearUntil: Double
        var outHeardUntil: Double
        var inClearFrom: Double
        var inHeardFrom: Double
    }

    private static let edges: [MixStyleId: Edges] = MixStyles.all.mapValues { style in
        let steps = 400
        func at(_ step: Int) -> Double { Double(step) / Double(steps) }
        func clear(_ outgoing: Bool, _ x: Double) -> Bool {
            MixStyles.value(style, outgoing: outgoing, .gain, x) >= audibleGain
                && MixStyles.value(style, outgoing: outgoing, .lp, x) >= clearLowPassHz
                && MixStyles.value(style, outgoing: outgoing, .hp, x) <= clearHighPassHz
        }
        func heard(_ outgoing: Bool, _ x: Double) -> Bool { MixStyles.value(style, outgoing: outgoing, .gain, x) >= heardGain }
        return Edges(
            outClearUntil: (0...steps).first { !clear(true, at($0)) }.map { at(max(0, $0 - 1)) } ?? 1,
            outHeardUntil: (0...steps).last { heard(true, at($0)) }.map(at) ?? 0,
            inClearFrom: (0...steps).last { !clear(false, at($0)) }.map { at(min(steps, $0 + 1)) } ?? 0,
            inHeardFrom: max(style.inStartsAt, (0...steps).first { heard(false, at($0)) }.map(at) ?? 1)
        )
    }

    /// `spans` in order, those that touch joined.
    static func merged(_ spans: [SungSpan]) -> [SungSpan] {
        var joined: [SungSpan] = []
        for span in spans.stableSorted(by: { $0.from < $1.from }) {
            if let last = joined.last, span.from <= last.to {
                joined[joined.count - 1].to = max(last.to, span.to)
            } else if span.to > span.from {
                joined.append(span)
            }
        }
        return joined
    }

    private static func sungBetween(_ spans: [SungSpan], _ from: Double, _ to: Double) -> Double {
        spans.reduce(0) { $0 + max(0, min($1.to, to) - max($1.from, from)) }
    }

    /// What a mix in `style` does to the words: from `x` in the outgoing song and `y` in the
    /// incoming one, over `duration` seconds.
    static func wordsLost(
        _ style: MixStyle, _ x: Double, _ y: Double, _ duration: Double, _ rate: Double,
        outSung: [SungSpan], inSung: [SungSpan]
    ) -> WordsLost {
        let edge = edges[style.id]!
        let delay = style.inStartsAt * duration
        let from = x + edge.inHeardFrom * duration
        let to = x + edge.outHeardUntil * duration
        var overlap = 0.0
        if to > from {
            for span in inSung {
                let starts = x + delay + (max(span.from, y) - y) / rate
                let ends = x + delay + (span.to - y) / rate
                overlap += sungBetween(outSung, max(from, starts), min(to, ends))
            }
        }
        return WordsLost(
            out: sungBetween(outSung, x + edge.outClearUntil * duration, .greatestFiniteMagnitude),
            into: sungBetween(inSung, 0, y + max(0, edge.inClearFrom * duration - delay) * rate),
            overlap: overlap
        )
    }

    private struct Candidate {
        var style: MixStyle
        var x: Double
        var y: Double
        var duration: Double
        var rate: Double
        var bars: Int?
        var bad: Double
        var cost: Double
    }

    /// `plan`, or the nearest mix that spares the words it would lose. `earliest` is the first
    /// outgoing position a blend can start at, `audibleEnd` where that song's sound ends, `inStart`
    /// where the next one's starts.
    static func keepTheWords(
        _ plan: MixPlan, sung: SungPair, outGrid: MixGrid?, inGrid: MixGrid?,
        earliest: Double, audibleEnd: Double, inStart: Double
    ) -> MixPlan {
        if plan.style.id == .seam { return plan }
        // Lyrics can guess a last line past the end of the sound. Lines sung before any blend, or
        // long after the next song is in, don't count for one.
        let wholeOut = merged(sung.out.map { SungSpan(from: $0.from, to: min($0.to, audibleEnd)) })
        let outSung = wholeOut.filter { $0.to > min(earliest, plan.mixOutSec) }
        let reach = plan.mixInSec + max(1, plan.durationSec) * max(1, plan.rate) + 1
        let inSung = merged(sung.into).filter { $0.from < reach }
        if outSung.isEmpty && inSung.isEmpty { return plan }

        let planned = plan.style
        func badness(_ style: MixStyle, _ x: Double, _ y: Double, _ duration: Double, _ rate: Double) -> Double {
            let lost = wordsLost(style, x, y, duration, rate, outSung: outSung, inSung: inSung)
            let total = 2 * (lost.out + lost.into) + lost.overlap
            return total <= slackSec ? 0 : total
        }
        let asPlanned = badness(planned, plan.mixOutSec, plan.mixInSec, plan.durationSec, plan.rate)
        if asPlanned == 0 { return plan }

        var best: Candidate?
        func consider(_ style: MixStyle, _ duration: Double, _ bars: Int?, _ exits: [Double], _ entries: [Double]) {
            let rate = style.beatMatched ? plan.rate : 1
            for x in exits where x >= earliest - 1e-6 && x >= 0 && x + duration <= audibleEnd + 1e-6 {
                for y in entries where y >= 0 && y <= plan.mixInSec + 1e-6 {
                    let bad = badness(style, x, y, duration, rate)
                    var cost = style.id == planned.id ? 0 : penalty(style.id)
                    cost += 0.3 * (abs(x - plan.mixOutSec) + abs(y - plan.mixInSec)) / 15
                    cost += 0.5 * max(0, 1 - duration / plan.durationSec)
                    if let b = best, !(bad < b.bad - 1e-6 || (bad < b.bad + 1e-6 && cost < b.cost - 1e-9)) { continue }
                    best = Candidate(style: style, x: x, y: y, duration: duration, rate: rate, bars: bars, bad: bad, cost: cost)
                }
            }
        }

        var downbeats: [Double] = []
        if let outGrid, outGrid.barSec > 0 {
            var x = outGrid.downbeatAtOrAfter(max(max(earliest, plan.mixOutSec - earlierBars * outGrid.barSec), 0))
            while x < audibleEnd {
                downbeats.append(x)
                x += outGrid.barSec
            }
        }
        var onEntryBars: [Double] = []
        if let inGrid, inGrid.barSec > 0 {
            var y = plan.mixInSec
            while y >= inGrid.downbeatSec - 1e-6 && y >= 0 {
                onEntryBars.append(y)
                y -= inGrid.barSec
            }
        }

        /// The last downbeat of the incoming song at or before `t`, or `t` itself.
        func onItsBeat(_ t: Double) -> Double {
            guard let inGrid, t >= inGrid.downbeatSec else { return max(0, t) }
            return inGrid.downbeatSec + ((t - inGrid.downbeatSec + 1e-6) / inGrid.barSec).rounded(.down) * inGrid.barSec
        }

        // --- on the bars, while the plan is ---
        if planned.onGrid, let outGrid, let plannedBars = plan.bars {
            var styles = [planned]
            if planned.beatMatched && planned.id != .quickSwap { styles.append(MixStyles.style(.quickSwap)) }
            for style in styles {
                for bars in MixPlanner.barSteps where bars <= plannedBars && bars >= style.minBars && bars <= style.bars ?? bars {
                    let entries = style.beatMatched && !onEntryBars.isEmpty ? onEntryBars : [plan.mixInSec, inStart]
                    consider(style, Double(bars) * outGrid.barSec, bars, downbeats, entries)
                }
            }
        }

        // --- a crossfade in seconds, around the words themselves ---
        let firstWord = inSung.first { $0.to > 0 }?.from
        let crossfade = MixStyles.style(.crossfade)
        for style in planned.onGrid || planned.id == .crossfade ? [crossfade] : [planned, crossfade] {
            let edge = edges[style.id]!
            let longest = min(plan.durationSec, style.seconds ?? 8)
            for share in lengths {
                let duration = max(0.5, longest * share)
                var exits: [Double] = [audibleEnd - MixPlanner.endGuardSec - duration, plan.mixOutSec]
                exits += outSung.map { $0.to - edge.outClearUntil * duration }
                exits += downbeats
                var entries: [Double] = [plan.mixInSec, inStart]
                if let firstWord { entries.append(onItsBeat(firstWord - edge.inClearFrom * duration)) }
                entries.append(0)
                consider(style, duration, nil, exits, entries)
            }
        }

        // --- the last resort: this song sings its last word, and the next one is there ---
        let x = max(earliest, min(wholeOut.last?.to ?? (audibleEnd - 1), audibleEnd - 0.1))
        let joinSec = min(1, audibleEnd - x)
        if joinSec > 0 {
            let entries: [Double] = [plan.mixInSec] + (firstWord.map { [onItsBeat($0), max(0, $0)] } ?? [])
            consider(MixStyles.style(.wordJoin), joinSec, nil, [x], entries)
        }

        guard let found = best, found.bad < asPlanned else { return plan }
        let note = "for the words: " + (found.style.id == planned.id ? "moved" : "\(planned.id.rawValue) → \(found.style.id.rawValue)")
        var moved = plan
        moved.style = found.style
        moved.decision.style = found.style
        moved.decision.substitute = [plan.decision.substitute, note].compactMap { $0 }.joined(separator: "; ")
        moved.mixOutSec = found.x
        moved.mixInSec = found.y
        moved.inStartDelaySec = found.style.inStartsAt * found.duration
        moved.durationSec = found.duration
        moved.rate = found.rate
        moved.bars = found.bars
        moved.beatSec = found.style.onGrid ? plan.beatSec : nil
        moved.bassSwapAt = found.style.bassSwapAt
        return moved
    }
}

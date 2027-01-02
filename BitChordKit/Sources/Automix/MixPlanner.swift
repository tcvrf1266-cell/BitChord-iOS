import Foundation

// The newer Automix's planner, the one PC and TV mix with: a port of BitChord for Android v1.12's
// MixPlanner.kt (GPL-3.0), which mirrors the PC's planner.ts. It picks a style for the pair and
// places it on both songs' bars. Pure: no clocks, no state, no audio.
//
// It stands beside TransitionPlanner, which the app mixes with unless the listener picks this one
// (AutomixNewerMix in the app). MixPlannerTests holds it to the answers of the Kotlin original.

/// A constant beat grid, in one song's own seconds.
public struct MixGrid: Sendable, Equatable {
    public static let beatsPerBar = 4
    public static let beatsPerPhrase = 32 // 8 bars

    public var beatSec: Double
    public var downbeatSec: Double
    public var bpm: Double
    /// 0...1: Beat This!'s 0.35-0.95 scale mapped so 0.55 (beat-matchable) lands at 0.33.
    public var confidence: Double

    public var barSec: Double { beatSec * Double(Self.beatsPerBar) }
    public var phraseSec: Double { beatSec * Double(Self.beatsPerPhrase) }

    func phraseAtOrBefore(_ t: Double) -> Double { downbeatSec + ((t - downbeatSec) / phraseSec).rounded(.down) * phraseSec }
    func phraseAtOrAfter(_ t: Double) -> Double { downbeatSec + ((t - downbeatSec) / phraseSec).rounded(.up) * phraseSec }
    func downbeatAtOrAfter(_ t: Double) -> Double { downbeatSec + ((t - downbeatSec) / barSec).rounded(.up) * barSec }
}

public struct MixPlanInput: Sendable {
    /// The outgoing song's analysis; an unusable one plans as a song with no grid.
    public var out: TrackAnalysis
    /// The incoming song's analysis, or an unusable one.
    public var into: TrackAnalysis
    public var outId: String
    public var inId: String
    /// Both songs' lengths as their players know them, in seconds (0 when unknown).
    public var outDurationSec: Double
    public var inDurationSec: Double
    /// The earliest outgoing position a blend can start at.
    public var earliestOutSec: Double
    /// The listener's longest blend, in bars.
    public var maxBars: Int
    /// The longest blend in seconds, whatever its bars. PC and TV allow 20.
    public var maxFadeSec: Double
    /// Whether the player has an echo to send the outgoing song into. The iPhone's has none: the
    /// two echo styles then become the nearest plain one, as short as they were, and the plan says so.
    public var hasEcho: Bool
    /// Set to make this join gapless whatever the analysis says (the same album, a late seek).
    public var seamReason: String?
    /// Where each song is sung, when the mix is to respect the words. See ``WordGuard``.
    public var sung: SungPair?

    public init(
        out: TrackAnalysis, into: TrackAnalysis, outId: String, inId: String,
        outDurationSec: Double, inDurationSec: Double, earliestOutSec: Double,
        maxBars: Int = 16, maxFadeSec: Double = 20, hasEcho: Bool = false,
        seamReason: String? = nil, sung: SungPair? = nil
    ) {
        self.out = out
        self.into = into
        self.outId = outId
        self.inId = inId
        self.outDurationSec = outDurationSec
        self.inDurationSec = inDurationSec
        self.earliestOutSec = earliestOutSec
        self.maxBars = maxBars
        self.maxFadeSec = maxFadeSec
        self.hasEcho = hasEcho
        self.seamReason = seamReason
        self.sung = sung
    }
}

public struct MixPlan: Sendable, Equatable {
    public var style: MixStyle
    public var decision: MixDecision
    public var facts: PairFacts
    /// Outgoing position at the blend's start.
    public var mixOutSec: Double
    /// Incoming position when it starts playing.
    public var mixInSec: Double
    /// Seconds into the blend the incoming song starts.
    public var inStartDelaySec: Double
    /// Blend length, in outgoing seconds.
    public var durationSec: Double
    /// The incoming song's rate through the blend.
    public var rate: Double
    /// Outgoing bars the blend spans, for a grid style.
    public var bars: Int?
    /// The outgoing beat in seconds, for a grid style.
    public var beatSec: Double?
    public var bassSwapAt: Double?
    public var outBpm: Double
    public var inBpm: Double

    /// Blend length in seconds of the incoming song's content, as the engine counts it.
    public var overlapSec: Double { durationSec * rate }

    /// "bass swap by groove: one tempo, keys and vocals clear", for the log and the stats line.
    public var describe: String {
        "\(style.name) by \(decision.strategy): \(decision.why)" + (decision.substitute.map { " (\($0))" } ?? "")
    }
}

public enum MixPlanner {
    /// Below this a beat-lock is more likely confidently wrong than right: a clean crossfade beats
    /// a bad beatmatch.
    static let minGridConfidence = 0.2
    /// No blend runs longer than this share of the outgoing song.
    private static let fadeCapShare = 0.25
    /// Quieter than this under a song's loudest moment is silence, as on the desktop.
    private static let silenceDb = 45.0
    /// How near a track's start (or end) a level curve has to reach to say where its sound starts
    /// (or ends).
    private static let levelEdgeSec = 0.25
    /// No blend starts before this share of the outgoing song: a mix belongs in its last quarter.
    /// The analyzer's outro can fall mid-song, at any drop in energy, and anchored there the blend
    /// ran in the middle of the track.
    static let lastPartShare = 0.75
    /// A blend ends this far before the outgoing song's audible end.
    static let endGuardSec = 0.3
    /// Blend lengths, in bars, a grid blend is rounded down to.
    static let barSteps = [16, 8, 4, 2, 1]
    /// The key confidence from which a key is believed (the analyzer's own trust line).
    private static let keyConfident = 0.25
    /// A stretch the vocal mask calls sung this much of is sung.
    private static let sungEnough = 0.3
    /// A vocal-mask frame above this is sung.
    private static let vocalActive = 0.25
    /// Beat This!'s confidence (0.35-0.95, beat-matchable from 0.55) under which a song is too
    /// loose for a groove mix.
    private static let softBeatConfidence = 0.5
    /// An incoming song at this share of its peak energy where it comes in starts strong.
    private static let strongEntry = 0.8
    /// Distances are scored over this many seconds.
    private static let scoreSpanSec = 15.0
    /// The incoming song never starts this close to its own mix-out.
    private static let inTailGuardSec = 15.0
    /// The tempo gap a beatmatch may close: the next song slowed at most 10%, sped up at most 25%.
    private static let maxSlowDown = 0.1
    private static let maxSpeedUp = 0.25

    /// How far the incoming song may be stretched; `rate` is outgoing BPM over incoming BPM.
    static func stretchAllowed(_ rate: Double) -> Bool {
        rate >= 1 ? rate - 1 <= maxSpeedUp : 1 - rate <= maxSlowDown
    }

    /// Confidence-scaled blend length: long overlaps on a shaky grid are mush, so weaker grids get
    /// shorter blends.
    static func effectiveBlendBars(_ requested: Int, _ from: Double, _ to: Double) -> Int {
        let confidence = min(from, to)
        if confidence >= 0.6 { return requested }
        return min(requested, confidence >= 0.45 ? 8 : 4)
    }

    /// Folds half and double time so the stretch stays near 1 (64 vs 128 BPM still beat-locks).
    private static func foldRate(_ raw: Double) -> Double {
        [raw, raw / 2, raw * 2].min { abs($0 - 1) < abs($1 - 1) }!
    }

    private static func mapConfidence(_ raw: Double) -> Double { min(max((raw - 0.35) / 0.6, 0), 1) }

    private static func grid(of side: BeatSide?) -> MixGrid? {
        guard let side, side.bpm > 0, let downbeat = side.downbeats.first ?? side.beats.first else { return nil }
        return MixGrid(beatSec: 60 / side.bpm, downbeatSec: downbeat, bpm: side.bpm, confidence: mapConfidence(side.confidence))
    }

    /// The whole-track grid, for an analysis with no model side there.
    private static func wholeGrid(_ a: TrackAnalysis) -> MixGrid? {
        guard a.bpm > 0, a.beatInterval > 0 else { return nil }
        return MixGrid(
            beatSec: a.beatInterval, downbeatSec: a.downbeats.first ?? a.firstBeat, bpm: 60 / a.beatInterval,
            confidence: mapConfidence(a.beatConfidence)
        )
    }

    /// The grid a song is mixed out on (its end) or in on (its opening), when it can be trusted.
    private static func usableGrid(_ a: TrackAnalysis, outgoing: Bool) -> MixGrid? {
        guard a.isUsable, let grid = grid(of: outgoing ? a.tailBeats : a.headBeats) ?? wholeGrid(a),
              grid.confidence >= minGridConfidence else { return nil }
        return grid
    }

    /// The song's energy (0-1 of its peak) over 16-beat windows, as the desktop's curve. Made once
    /// per song: the exits and entries of one plan ask for it a dozen times.
    private struct Energy {
        private let curve: [EnergySample]
        private let window: Double
        private var means: [Double?] = []
        private var peak = 0.0

        init(_ a: TrackAnalysis, _ grid: MixGrid?) {
            curve = a.energyCurve
            window = grid.map { $0.beatSec * 16 } ?? 4
            guard let end = curve.last else { return }
            means = (0...max(0, Int(end.time / window))).map { index in
                let from = Double(index) * window
                let inside = curve.filter { $0.time >= from && $0.time < from + window }
                return inside.isEmpty ? nil : inside.reduce(0) { $0 + $1.energy } / Double(inside.count)
            }
            peak = means.compactMap { $0 }.max() ?? 0
        }

        func at(_ t: Double) -> Double {
            guard peak > 0 else { return 0.5 }
            let index = min(max(Int((t / window).rounded(.down)), 0), means.count - 1)
            let here = means[index] ?? curve.min { abs($0.time - t) < abs($1.time - t) }!.energy
            return min(max(here / peak, 0), 1)
        }
    }

    /// Where a song's sound really starts, as the desktop measures it: its first moment within
    /// 45 dB of its loudest, off the stored level curves. Only real silence is skipped: a soft intro
    /// is part of the song, and the analyzer's own audible start (where the music turns sustained
    /// and loud) cut those off. Nil when no level curve covers the opening.
    static func soundStart(_ a: TrackAnalysis) -> Double? {
        guard let floor = silenceFloor(a),
              let head = a.levelWindows.first(where: { $0.startTime <= levelEdgeSec }),
              let first = head.values.firstIndex(where: { $0 > 0 && Double($0) >= floor }) else { return nil }
        return head.startTime + Double(first) / head.frameRate
    }

    /// Where a song's sound really ends: its last moment within 45 dB of its loudest. Nil without a
    /// curve over the end.
    static func soundEnd(_ a: TrackAnalysis, _ durationSec: Double) -> Double? {
        guard let floor = silenceFloor(a),
              let tail = a.levelWindows.last(where: { $0.endTime >= durationSec - levelEdgeSec }),
              let last = tail.values.lastIndex(where: { $0 > 0 && Double($0) >= floor }) else { return nil }
        return min(durationSec, tail.startTime + Double(last + 1) / tail.frameRate)
    }

    /// The level (``CurveWindow/levelFromRms(_:)`` scale, 60 dB to 1) 45 dB under the song's loudest
    /// frame.
    private static func silenceFloor(_ a: TrackAnalysis) -> Double? {
        guard let peak = a.levelWindows.compactMap({ $0.values.max() }).max(), peak > 0 else { return nil }
        return Double(peak) - silenceDb / 60
    }

    /// Share of `from..<to` the vocal mask calls sung, or nil where its windows cover under 80% of it.
    static func sungShare(_ windows: [CurveWindow], _ from: Double, _ to: Double) -> Double? {
        guard to > from else { return nil }
        var sung = 0
        var count = 0
        var covered = 0.0
        for window in windows {
            let a = max(0, Int(((from - window.startTime) * window.frameRate).rounded(.up)))
            let b = min(window.values.count, Int(((to - window.startTime) * window.frameRate).rounded(.down)))
            guard b > a else { continue }
            count += b - a
            sung += window.values[a..<b].filter { Double($0) > vocalActive }.count
            covered += Double(b - a) / window.frameRate
        }
        return count > 0 && covered >= (to - from) * 0.8 ? Double(sung) / Double(count) : nil
    }

    private static let pitch: [String: Int] = [
        "C": 0, "C♯": 1, "C#": 1, "D♭": 1, "Db": 1, "D": 2, "D♯": 3, "D#": 3, "E♭": 3, "Eb": 3,
        "E": 4, "F": 5, "F♯": 6, "F#": 6, "G♭": 6, "Gb": 6, "G": 7, "G♯": 8, "G#": 8,
        "A♭": 8, "Ab": 8, "A": 9, "A♯": 10, "A#": 10, "B♭": 10, "Bb": 10, "B": 11,
    ]

    /// A key's place on the Camelot wheel.
    struct Camelot: Equatable {
        var number: Int
        var minor: Bool
    }

    /// "A minor" → 8A on the Camelot wheel; nil for anything else.
    static func camelot(_ key: String) -> Camelot? {
        let parts = key.trimmingCharacters(in: .whitespaces).components(separatedBy: " ")
        guard parts.count > 1, let pitch = pitch[parts[0]] else { return nil }
        let mode = parts[1].lowercased()
        guard mode == "minor" || mode == "major" else { return nil }
        let major = mode == "minor" ? (pitch + 3) % 12 : pitch
        return Camelot(number: (7 * major + 7) % 12 + 1, minor: mode == "minor")
    }

    /// The desktop's Camelot score: 3 same key, 2.5 a step or the relative, 1 two steps, 0 a clash.
    static func camelotScore(_ from: Camelot, _ to: Camelot) -> Double {
        let apart = min((from.number - to.number + 12) % 12, (to.number - from.number + 12) % 12)
        if from.minor != to.minor { return apart == 0 ? 2.5 : 0 }
        return apart < 3 ? [3, 2.5, 1][apart] : 0
    }

    /// Never start the incoming song at or past its own mix-out window (short songs, long quiet
    /// intros), which would chain straight into the next one.
    private static func clampMixIn(_ mixIn: Double, _ into: TrackAnalysis, _ blendSec: Double, _ durationSec: Double) -> Double {
        let safe = max(0, mixIn)
        if durationSec <= 0 { return safe }
        let outro = into.outroStartTime > 0 && into.outroStartTime <= durationSec ? into.outroStartTime : durationSec
        return min(safe, max(0, outro - blendSec - inTailGuardSec))
    }

    /// The mix for a pair: planned on the music, then kept off the singing when
    /// ``MixPlanInput/sung`` says where that is.
    public static func plan(_ input: MixPlanInput) -> MixPlan {
        let plan = planOnTheMusic(input)
        guard let sung = input.sung else { return plan }
        let end = audibleEnd(input)
        return WordGuard.keepTheWords(
            plan, sung: sung,
            outGrid: usableGrid(input.out, outgoing: true),
            inGrid: input.out.isUsable && input.into.isUsable ? usableGrid(input.into, outgoing: false) : nil,
            earliest: max(max(0, input.earliestOutSec), lastPart(input, end)),
            audibleEnd: end,
            inStart: inStart(input)
        )
    }

    private static func outDuration(_ input: MixPlanInput) -> Double {
        input.outDurationSec > 0 ? input.outDurationSec : input.out.duration
    }

    private static func audibleEnd(_ input: MixPlanInput) -> Double {
        let duration = outDuration(input)
        guard input.out.isUsable else { return duration }
        return min(duration, soundEnd(input.out, duration) ?? (input.out.contentEndTime > 1 ? input.out.contentEndTime : duration))
    }

    private static func inStart(_ input: MixPlanInput) -> Double {
        input.into.isUsable ? max(0, soundStart(input.into) ?? input.into.audibleStartTime ?? 0) : 0
    }

    /// The last quarter, but never past the sound itself on a song with a long silent tail.
    private static func lastPart(_ input: MixPlanInput, _ audibleEnd: Double) -> Double {
        min(lastPartShare * outDuration(input), max(0, audibleEnd - endGuardSec))
    }

    private static func planOnTheMusic(_ input: MixPlanInput) -> MixPlan {
        let out = input.out, into = input.into
        let haveAnalysis = out.isUsable && into.isUsable
        let inDur = input.inDurationSec > 0 ? input.inDurationSec : into.duration
        let audibleEnd = audibleEnd(input)
        let inStart = inStart(input)
        let lastPart = lastPart(input, audibleEnd)
        let earliest = max(max(0, input.earliestOutSec), lastPart)
        let fadeCap = min(input.maxFadeSec, fadeCapShare * outDuration(input))
        let runwaySec = max(0, audibleEnd - endGuardSec - earliest)

        let outGrid = usableGrid(out, outgoing: true)
        let inGrid = haveAnalysis ? usableGrid(into, outgoing: false) : nil
        var rate = 1.0
        var beatLocked = false
        if let outGrid, let inGrid {
            rate = foldRate(outGrid.bpm / inGrid.bpm)
            beatLocked = stretchAllowed(rate)
        }
        let barsAvailable = outGrid.map { Int((min(runwaySec, fadeCap) / $0.barSec).rounded(.down)) } ?? 0
        let outEnergy = Energy(out, outGrid), inEnergy = Energy(into, inGrid)

        // The natural stretches an 8-bar blend would cover, for the facts below.
        let probeOut = outGrid.map { naturalExit(out, $0, audibleEnd, 8 * $0.barSec, lastPart) } ?? max(0, audibleEnd - 10)
        let probeOutEnd = outGrid.map { probeOut + 8 * $0.barSec } ?? audibleEnd
        let probeIn = inGrid.map { naturalEntry(into, $0, 8 * $0.barSec) } ?? inStart
        let probeInEnd = probeIn + (inGrid.map { 8 * $0.barSec } ?? 10)

        let outSung = sungShare(out.vocalWindows, probeOut, probeOutEnd) ?? 0
        let inSung = haveAnalysis ? sungShare(into.vocalWindows, probeIn, probeInEnd) ?? 0 : 0
        func loose(_ side: BeatSide?) -> Bool { side.map { $0.confidence < softBeatConfidence } ?? false }
        var keysClash = false
        if haveAnalysis, let outKey = camelot(out.key), let inKey = camelot(into.key),
           out.keyConfidence >= keyConfident, into.keyConfidence >= keyConfident {
            keysClash = camelotScore(outKey, inKey) == 0
        }
        let facts = PairFacts(
            haveAnalysis: haveAnalysis,
            outGrid: outGrid != nil,
            beatLocked: beatLocked,
            keysClash: keysClash,
            vocalClash: outSung > sungEnough && inSung > sungEnough,
            soft: haveAnalysis && (loose(out.tailBeats) || loose(into.headBeats)),
            strongEntry: haveAnalysis && inEnergy.at(probeIn) >= strongEntry,
            runwaySec: runwaySec,
            barsAvailable: barsAvailable,
            outId: input.outId,
            inId: input.inId
        )

        var decision = input.seamReason.map {
            MixDecision(style: MixStyles.style(.seam), selected: .seam, strategy: "seam", why: $0)
        } ?? MixStrategy.select(facts)
        var longest = decision.style.bars ?? 8
        if decision.style.echoes && !input.hasEcho {
            let plain = MixStyles.withoutEcho(decision.style.id)
            decision.substitute = [decision.substitute, "no echo here: \(decision.style.id.rawValue) → \(plain.rawValue)"]
                .compactMap { $0 }.joined(separator: "; ")
            decision.style = MixStyles.style(plain)
            longest = min(longest, decision.style.bars ?? longest)
        }

        func made(_ style: MixStyle, out: Double, into: Double, duration: Double, rate: Double = 1, bars: Int? = nil) -> MixPlan {
            MixPlan(
                style: style, decision: decision, facts: facts, mixOutSec: out, mixInSec: into,
                inStartDelaySec: style.inStartsAt * duration, durationSec: duration, rate: rate, bars: bars,
                beatSec: bars == nil ? nil : outGrid?.beatSec, bassSwapAt: style.bassSwapAt,
                outBpm: outGrid?.bpm ?? 0, inBpm: inGrid?.bpm ?? 0
            )
        }

        // --- a gapless join: the next song starts as this one's sound ends ---
        if decision.style.id == .seam {
            let duration = decision.style.seconds!
            return made(
                decision.style, out: max(earliest, audibleEnd - duration),
                into: clampMixIn(inStart, into, duration, inDur), duration: duration
            )
        }

        // --- a grid style: on the outgoing song's bars ---
        if decision.style.onGrid, let outGrid {
            let style = decision.style
            var cap = min(longest, input.maxBars, barsAvailable)
            if style.beatMatched { cap = min(cap, effectiveBlendBars(cap, outGrid.confidence, inGrid?.confidence ?? 0)) }
            var bars = barSteps.first { $0 <= cap } ?? 0
            var blendIn = Double(bars) * outGrid.barSec

            // exits: the natural one first, then whole phrases around it that still fit
            let anchor = naturalExit(out, outGrid, audibleEnd, blendIn, lastPart)
            let latest = audibleEnd - endGuardSec - blendIn
            let phrases: [Double] = [0, -1, 1, -2, 2]
            var exits = phrases.map { anchor + $0 * outGrid.phraseSec }
            exits.removeAll { $0 < 0 || $0 < earliest - 1e-6 || $0 > latest + 1e-6 }
            if exits.isEmpty {
                // past the natural point: the next downbeat, the blend shortened to the bars still left
                let x = outGrid.downbeatAtOrAfter(earliest)
                let room = Int(((audibleEnd - endGuardSec - x) / outGrid.barSec).rounded(.down))
                bars = barSteps.first { $0 <= min(bars, room) } ?? 0
                blendIn = Double(bars) * outGrid.barSec
                exits = bars > 0 ? [x] : []
            }
            if bars > 0 && !exits.isEmpty {
                let inSpan = style.beatMatched ? blendIn * rate : blendIn * (1 - style.inStartsAt)
                // entries: beat-matched, the phrase before the incoming song's full energy (and
                // phrases around it); otherwise its first downbeat, at its own tempo
                var inAnchor = inGrid?.downbeatSec ?? inStart
                var entries = [inAnchor]
                if style.beatMatched, let inGrid {
                    inAnchor = naturalEntry(into, inGrid, inSpan)
                    entries = [inAnchor, inAnchor - inGrid.phraseSec, inAnchor + inGrid.phraseSec, inGrid.downbeatSec]
                    entries.removeAll { $0 < inGrid.downbeatSec - 1e-6 }
                }

                var best = (out: exits[0], into: entries[0], score: -Double.infinity)
                for x in exits {
                    let outVocal = sungShare(out.vocalWindows, x, x + blendIn) ?? 0
                    for y in entries {
                        let inVocal = haveAnalysis ? sungShare(into.vocalWindows, y, y + inSpan) ?? 0 : 0
                        var score = 0.6 * (1 - abs(outEnergy.at(x) - inEnergy.at(y)))
                        score -= 0.25 * min(1, abs(x - anchor) / scoreSpanSec)
                        score -= 0.15 * min(1, abs(y - inAnchor) / scoreSpanSec)
                        score -= 0.4 * outVocal * inVocal
                        if score > best.score + 1e-9 { best = (x, y, score) }
                    }
                }

                var mixIn = clampMixIn(best.into, into, inSpan, inDur)
                if mixIn < best.into, let inGrid {
                    // pulled earlier for a short song: back by whole phrases (or bars), so the beats
                    // keep their phase
                    let over = best.into - mixIn
                    let byPhrase = best.into - (over / inGrid.phraseSec).rounded(.up) * inGrid.phraseSec
                    let byBar = best.into - (over / inGrid.barSec).rounded(.up) * inGrid.barSec
                    mixIn = byPhrase >= 0 ? byPhrase : byBar >= 0 ? byBar : mixIn
                }
                return made(style, out: best.out, into: mixIn, duration: blendIn, rate: style.beatMatched ? rate : 1, bars: bars)
            }
            // no bar fits: a short crossfade instead
            decision.substitute = "no-room \(style.id.rawValue) → crossfade"
            decision.style = MixStyles.style(.crossfade)
        }

        // --- an off-grid style: a time-based blend into the audible end ---
        if decision.style.onGrid {
            decision.substitute = "no-grid \(decision.style.id.rawValue) → crossfade"
            decision.style = MixStyles.style(.crossfade)
        }
        let duration = max(0.5, min(decision.style.seconds ?? 8, fadeCap, runwaySec))
        return made(
            decision.style, out: max(earliest, audibleEnd - endGuardSec - duration),
            into: clampMixIn(inStart, into, duration, inDur), duration: duration
        )
    }

    /// The outgoing song's natural exit: the phrase that ends a blend of `blendIn` seconds at its
    /// outro, inside its sound. An outro found before `lastPart` is a mid-song dip, not the end: the
    /// blend then rides into the sound's end instead.
    private static func naturalExit(
        _ out: TrackAnalysis, _ grid: MixGrid, _ audibleEnd: Double, _ blendIn: Double, _ lastPart: Double
    ) -> Double {
        let outro = min(out.outroStartTime >= lastPart ? out.outroStartTime : audibleEnd, audibleEnd)
        return max(0, min(grid.phraseAtOrBefore(outro - blendIn), grid.phraseAtOrBefore(audibleEnd - blendIn - grid.barSec)))
    }

    /// The incoming song's natural entry: `inSpan` before the phrase where it reaches full energy,
    /// never before its first downbeat.
    private static func naturalEntry(_ into: TrackAnalysis, _ grid: MixGrid, _ inSpan: Double) -> Double {
        max(grid.downbeatSec, grid.phraseAtOrAfter(max(into.introEndTime, grid.downbeatSec)) - inSpan)
    }
}

// MARK: - What the engine plays

/// A plan as the iPhone's engine can play it: per deck, a gain line and a low-pass and a high-pass
/// line, over the blend's progress (0...1). The engine has no EQ bands, so a bass cut becomes the
/// high-pass it already swaps basses with, and a treble cut a gentle low-pass. A mid cut is left out.
public struct MixAutomation: Sendable, Equatable {
    public struct Point: Sendable, Equatable {
        public var progress: Double
        public var gain: Double
        public var filter: DeckFilter
    }

    public var outgoing: [Point]
    public var incoming: [Point]

    /// `steps` stretches, straight between their ends: 32 keeps an equal-power cross within 0.01 dB.
    public init(_ style: MixStyle, steps: Int = 32) {
        let count = max(1, steps)
        let places: [Double] = (0...count).map { Double($0) / Double(count) }
        outgoing = places.map { Self.point(style, outgoing: true, at: $0) }
        incoming = places.map { Self.point(style, outgoing: false, at: $0) }
    }

    /// Both decks at `progress`, as the engine renders the points: gains straight between them,
    /// filters in even steps of pitch.
    public func frame(at progress: Double) -> TransitionAutomationFrame {
        let p = progress.isFinite ? min(max(progress, 0), 1) : 0
        func at(_ points: [Point]) -> (gain: Double, filter: DeckFilter) {
            let place = p * Double(points.count - 1)
            let index = min(Int(place), points.count - 2)
            let a = points[index], b = points[index + 1], t = place - Double(index)
            return (a.gain + (b.gain - a.gain) * t, DeckFilter(
                lowPassHz: TransitionAutomation.glide(a.filter.lowPassHz, b.filter.lowPassHz, t),
                highPassHz: TransitionAutomation.glide(a.filter.highPassHz, b.filter.highPassHz, t)
            ))
        }
        let out = at(outgoing), into = at(incoming)
        return TransitionAutomationFrame(progress: p, outgoingGain: out.gain, incomingGain: into.gain,
                                         outgoingFilter: out.filter, incomingFilter: into.filter)
    }

    private static func point(_ style: MixStyle, outgoing: Bool, at progress: Double) -> Point {
        func value(_ lane: MixLane) -> Double { MixStyles.value(style, outgoing: outgoing, lane, progress) }
        // How much of the bass and of the treble the style takes away here, 0...1.
        let bassCut = value(.low) / MixStyles.kill
        let trebleCut = -value(.high) / 10
        let highPass = TransitionAutomation.glide(TransitionAutomation.offHz, TransitionAutomation.bassSwapHz, bassCut)
        let lowPass = TransitionAutomation.glide(TransitionAutomation.openHz, trebleFloorHz, trebleCut)
        // To the hundredth of a hertz: a sweep that ends open comes out of exp(log(20,000)) a hair
        // under it, and the filter would stay in the song that plays on.
        func settled(_ hz: Double) -> Double { (hz * 100).rounded() / 100 }
        return Point(
            progress: progress, gain: value(.gain),
            filter: DeckFilter(lowPassHz: settled(min(value(.lp), lowPass)), highPassHz: settled(max(value(.hp), highPass)))
        )
    }

    /// Where the low-pass stands for a treble band cut by 10 dB.
    private static let trebleFloorHz = 5_000.0
}

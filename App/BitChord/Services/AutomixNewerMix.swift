import Automix
import BitChordCore
import Foundation
import Playback

/// The newer Automix's planner (``MixPlanner``, the one PC and TV mix with) behind the engine's
/// ``TransitionSpec``: what ``AutomixTransitionPlanner`` answers with when the listener picks it.
///
/// The engine asks four times a second on the main thread, and looking for a place that spares the
/// words tries hundreds of them: a pair is planned once, and again only when something it was planned
/// from changes, the playhead jumps, or the mix's start goes by unplayed.
@MainActor
final class AutomixNewerMix {
    struct Request {
        var pair: String
        var outgoing: TransitionTrackInfo
        var incoming: TransitionTrackInfo
        var outAnalysis: TrackAnalysis
        var inAnalysis: TrackAnalysis
        var position: Double
        var duration: Double
        var incomingDuration: Double?
        /// The listener's longest blend, in bars.
        var maxBars: Int
        /// Whether the mix has to spare the words of both songs.
        var keepsWords: Bool
        /// Where the synced lyrics say each song sings, nil when they don't.
        var outLyrics: [LoopMix.Span]?
        var inLyrics: [LoopMix.Span]?
    }

    struct Answer {
        /// Nil: the songs change gaplessly.
        var spec: TransitionSpec?
        /// Why, in the words the log and the stats get.
        var reason: String
        /// The log's lines for a plan just made; empty while an earlier one stands.
        var notes: [String] = []
    }

    /// How far ahead of the playhead a mix may start: room to open the next song, and under the
    /// engine's own 4 s of arming (`CrossfadeController.armLead`), or a plan made late would never
    /// come close enough to begin.
    static let lead = 3.0
    /// Two questions further apart than this on the song's clock have a seek between them.
    static let jump = 2.0

    private var key = ""
    private var lastPosition = 0.0
    private var cached: Answer?
    /// How many times a pair was really planned (tests).
    private(set) var plansMade = 0

    func answer(_ request: Request) -> Answer {
        let key = Self.key(request)
        let jumped = abs(request.position - lastPosition) > Self.jump
        lastPosition = request.position
        if key == self.key, !jumped, let cached {
            // A mix still ahead, or just reached. One whose start went by without the engine taking
            // it (the next song would not open) is planned again from here.
            if cached.spec.map({ request.position <= $0.startTime + 1 }) ?? true {
                return Answer(spec: cached.spec, reason: cached.reason)
            }
        }
        plansMade += 1
        let answer = Self.plan(request)
        self.key = key
        cached = answer
        return answer
    }

    /// The same refusals as the planner beside it (speech, a performance, a very short song), then
    /// the mix.
    private static func plan(_ request: Request) -> Answer {
        guard request.duration > 0 else { return Answer(spec: nil, reason: "no-duration") }
        guard request.duration >= TransitionPlanner.minSmartDurationSeconds else {
            return Answer(spec: nil, reason: "short-duration-guard", notes: ["mix \(request.pair): none, the song is too short"])
        }
        guard !TransitionPlanner.isSpeechOrLive(request.outgoing, request.incoming) else {
            return Answer(spec: nil, reason: "blocked-speech-or-live", notes: ["mix \(request.pair): none, speech or a performance"])
        }
        let began = Date()
        let outSung = VocalGuard.sungRanges(lyrics: request.outLyrics, windows: request.outAnalysis.vocalWindows)
        let inSung = VocalGuard.sungRanges(lyrics: request.inLyrics, windows: request.inAnalysis.vocalWindows)
        func spans(_ ranges: [ClosedRange<Double>]) -> [SungSpan] { ranges.map { SungSpan(from: $0.lowerBound, to: $0.upperBound) } }
        let plan = MixPlanner.plan(MixPlanInput(
            out: request.outAnalysis, into: request.inAnalysis,
            outId: request.outgoing.id, inId: request.incoming.id,
            outDurationSec: request.duration, inDurationSec: request.incomingDuration ?? 0,
            earliestOutSec: request.position + lead, maxBars: request.maxBars,
            sung: request.keepsWords ? SungPair(out: spans(outSung), into: spans(inSung)) : nil
        ))
        let took = Int(Date().timeIntervalSince(began) * 1000)
        guard plan.style.id != .seam, plan.durationSec > 0, plan.mixOutSec.isFinite, plan.mixInSec.isFinite else {
            return Answer(spec: nil, reason: plan.describe, notes: ["mix \(request.pair): \(plan.describe)"])
        }
        let audit = TransitionAudit.measure(
            plan, outgoingSung: outSung, incomingSung: inSung,
            outgoingEvidence: VocalGuard.evidence(lyrics: request.outLyrics, windows: request.outAnalysis.vocalWindows),
            incomingEvidence: VocalGuard.evidence(lyrics: request.inLyrics, windows: request.inAnalysis.vocalWindows),
            outgoingLength: request.duration, incomingLength: request.incomingDuration
        )
        func text(_ value: Double, _ places: Int) -> String { String(format: "%.\(places)f", value) }
        return Answer(spec: spec(for: plan), reason: plan.describe, notes: [
            "mix \(request.pair): \(plan.describe) · \(plan.bars.map { "\($0) bars" } ?? "no bars") of \(request.maxBars)"
                + " · bpm \(text(plan.outBpm, 1))/\(text(plan.inBpm, 1)) · planned at \(text(request.position, 1)) s in \(took) ms",
            // The line `scripts/analyze-log.py` scores the words by, as for the planner beside it.
            "audit \(request.pair): \(request.keepsWords ? "newer-lyric-safe" : "newer") · \(audit.summary)"
                + " · start \(text(plan.mixOutSec, 1)) s fade \(text(plan.overlapSec, 1)) s cue \(text(plan.mixInSec, 1)) s"
                + " rate \(text(plan.rate, 3)) \(plan.style.id.rawValue)",
        ])
    }

    /// The plan in the engine's terms: its gains and filters as points, its length in seconds of
    /// the incoming song.
    static func spec(for plan: MixPlan) -> TransitionSpec {
        let automation = MixAutomation(plan.style)
        func gains(_ points: [MixAutomation.Point]) -> TransitionGainCurve {
            .keyframes(points.map { TransitionGainKeyframe(progress: $0.progress, gain: Float($0.gain)) })
        }
        func filters(_ points: [MixAutomation.Point]) -> [TransitionFilterKeyframe] {
            points.map {
                TransitionFilterKeyframe(progress: $0.progress, cutoffs: TransitionFilterCutoffs(
                    lowPassHz: Float($0.filter.lowPassHz), highPassHz: Float($0.filter.highPassHz)
                ))
            }
        }
        return TransitionSpec(
            startTime: plan.mixOutSec,
            overlap: plan.overlapSec,
            incomingCueTime: plan.mixInSec,
            incomingRate: plan.rate,
            outgoingGain: gains(automation.outgoing),
            incomingGain: gains(automation.incoming),
            filters: .keyframes(incoming: filters(automation.incoming), outgoing: filters(automation.outgoing))
        )
    }

    /// The nearest of the current planner's styles, for the pair's status.
    static func style(of spec: TransitionSpec?) -> TransitionStyle {
        guard let spec else { return .gapless }
        return spec.isRealMix ? .djBlend : .equalPower
    }

    private static func key(_ request: Request) -> String {
        func sung(_ spans: [LoopMix.Span]?) -> String {
            guard let spans else { return "-" }
            return "\(spans.count)/\(spans.first?.start ?? 0)/\(spans.last?.end ?? 0)"
        }
        // Lengths to the tenth of a second: a player can correct its figure by a hair as it reads on.
        func tenths(_ seconds: Double?) -> Int { Int(((seconds ?? 0) * 10).rounded()) }
        return [
            request.pair, AutomixTransitionPlanner.fingerprint(request.outAnalysis),
            AutomixTransitionPlanner.fingerprint(request.inAnalysis), "\(tenths(request.duration))/\(tenths(request.incomingDuration))",
            "\(request.maxBars)\(request.keepsWords)", sung(request.outLyrics), sung(request.inLyrics),
        ].joined(separator: "|")
    }
}

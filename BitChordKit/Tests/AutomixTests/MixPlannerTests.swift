import XCTest
@testable import Automix

/// The newer planner against the Kotlin one it was ported from, which TV runs and PC mirrors.
///
/// mix_planner_vectors.json holds made-up songs and, for 150 pairs of them, what Kotlin's
/// MixPlanner planned (BitChord for Android v1.12, run on its own). Every second pair also minds
/// the lyrics. A change to the planner that is meant must be made in all three languages.
final class MixPlannerTests: XCTestCase {
    private struct Vectors: Decodable {
        struct Window: Decodable {
            var start: Double
            var rate: Double
            var runs: [[Double]]

            var curve: CurveWindow {
                CurveWindow(startTime: start, frameRate: rate, values: runs.flatMap { [Float](repeating: Float($0[1]), count: Int($0[0])) })
            }
        }

        struct Track: Decodable {
            var usable: Bool
            var bpm, duration, confidence, first: Double
            var key: String
            var keyConfidence, intro, outro, contentEnd: Double
            var audibleStart: Double?
            var headBeats, tailBeats: [Double]?
            var downbeatInSides: Bool
            var vocal, level: [Window]
            var energy: [Double]
            var sung: [[Double]]

            var analysis: TrackAnalysis {
                func side(_ side: [Double]?) -> BeatSide? {
                    side.map { BeatSide(beats: [$0[0]], downbeats: downbeatInSides ? [$0[0]] : [], bpm: $0[1], confidence: $0[2]) }
                }
                return TrackAnalysis(
                    status: usable ? TrackAnalysis.statusReady : "", duration: duration, bpm: usable ? bpm : 0,
                    beatInterval: 60 / bpm, beatConfidence: confidence, downbeats: [first], firstBeat: first,
                    key: key, keyConfidence: keyConfidence, audibleStartTime: audibleStart, introEndTime: intro,
                    contentEndTime: contentEnd, outroStartTime: outro,
                    energyCurve: energy.enumerated().map {
                        EnergySample(time: (Double($0.offset) * duration / 48 * 1000 + 0.5).rounded(.down) / 1000, energy: $0.element)
                    },
                    headBeats: side(headBeats), tailBeats: side(tailBeats),
                    vocalWindows: vocal.map(\.curve), levelWindows: level.map(\.curve)
                )
            }

            var spans: [SungSpan] { sung.map { SungSpan(from: $0[0], to: $0[1]) } }
        }

        struct Case: Decodable {
            var out, into: Int
            var earliest: Double
            var maxBars: Int
            var seam, words: Bool
            var style, describe: String
            var mixOut, mixIn, delay, seconds, rate: Double
            var bars: Int?
            var beat: Double?
        }

        var tracks: [Track]
        var cases: [Case]
    }

    private func vectors() throws -> Vectors {
        let path = ProcessInfo.processInfo.environment["MIX_VECTORS"].map { URL(fileURLWithPath: $0) }
        let url = try XCTUnwrap(path ?? Bundle.module.url(forResource: "Fixtures/mix_planner_vectors", withExtension: "json"))
        return try JSONDecoder().decode(Vectors.self, from: Data(contentsOf: url))
    }

    private func input(_ c: Vectors.Case, _ tracks: [Vectors.Track], hasEcho: Bool) -> MixPlanInput {
        let out = tracks[c.out], into = tracks[c.into]
        return MixPlanInput(
            out: out.analysis, into: into.analysis, outId: "s\(c.out)", inId: "s\(c.into)",
            outDurationSec: out.duration, inDurationSec: into.duration, earliestOutSec: c.earliest,
            maxBars: c.maxBars, hasEcho: hasEcho, seamReason: c.seam ? "same album" : nil,
            sung: c.words ? SungPair(out: out.spans, into: into.spans) : nil
        )
    }

    func testEveryPairIsPlannedAsOnTVAndPC() throws {
        let vectors = try vectors()
        XCTAssertGreaterThanOrEqual(vectors.cases.count, 150)
        for (index, c) in vectors.cases.enumerated() {
            let plan = MixPlanner.plan(input(c, vectors.tracks, hasEcho: true))
            XCTAssertEqual(plan.describe, c.describe, "\(index)")
            XCTAssertEqual(plan.style.id.rawValue, c.style, "\(index)")
            XCTAssertEqual(plan.mixOutSec, c.mixOut, accuracy: 1e-6, "\(index)")
            XCTAssertEqual(plan.mixInSec, c.mixIn, accuracy: 1e-6, "\(index)")
            XCTAssertEqual(plan.inStartDelaySec, c.delay, accuracy: 1e-6, "\(index)")
            XCTAssertEqual(plan.durationSec, c.seconds, accuracy: 1e-6, "\(index)")
            XCTAssertEqual(plan.rate, c.rate, accuracy: 1e-9, "\(index)")
            XCTAssertEqual(plan.bars, c.bars, "\(index)")
            XCTAssertEqual(plan.beatSec ?? 0, c.beat ?? 0, accuracy: 1e-9, "\(index)")
        }
    }

    /// The iPhone's engine has no echo and can't hold the next song back inside a blend.
    func testWithoutAnEchoAPlanIsOneTheEngineCanPlay() throws {
        let vectors = try vectors()
        var replaced = 0
        for (index, c) in vectors.cases.enumerated() {
            let plan = MixPlanner.plan(input(c, vectors.tracks, hasEcho: false))
            XCTAssertFalse(plan.style.echoes, "\(index)")
            XCTAssertEqual(plan.inStartDelaySec, 0, "\(index)")
            XCTAssertGreaterThan(plan.durationSec, 0)
            XCTAssertLessThanOrEqual(plan.mixOutSec + plan.durationSec, vectors.tracks[c.out].duration + 1e-6, "\(index)")
            XCTAssertLessThanOrEqual(plan.durationSec, 20 + 1e-6)
            if plan.decision.substitute?.contains("no echo here") == true {
                replaced += 1
                XCTAssertLessThanOrEqual(plan.bars ?? 0, 4, "\(index): as short as the echo it stands in for")
            } else {
                XCTAssertEqual(plan.describe, c.describe, "\(index)")
            }
        }
        XCTAssertGreaterThan(replaced, 10)
    }

    func testABlendIsNeverLongerThanAsked() throws {
        let vectors = try vectors()
        for c in vectors.cases where !c.seam {
            var asked = input(c, vectors.tracks, hasEcho: false)
            asked.maxFadeSec = 12
            XCTAssertLessThanOrEqual(MixPlanner.plan(asked).durationSec, 12 + 1e-6)
            asked.maxBars = 2
            XCTAssertLessThanOrEqual(MixPlanner.plan(asked).bars ?? 0, 2)
        }
    }

    func testAPairMixesTheSameOnEveryDevice() {
        // djb2("a:b"), unsigned: the number PC and TV have too.
        XCTAssertEqual(MixStrategy.pairHash("a", "b"), 193_484_642)
    }

    func testTheEngineGetsTheStylesGainsAndFilters() {
        let swap = MixAutomation(MixStyles.style(.bassSwap))
        XCTAssertEqual(swap.outgoing.count, 33)
        for (out, into) in zip(swap.outgoing, swap.incoming) {
            XCTAssertEqual(out.gain * out.gain + into.gain * into.gain, 1, accuracy: 1e-9, "equal power")
        }
        // The bass is in one song at a time, and changes hands halfway.
        XCTAssertEqual(swap.outgoing[0].filter.highPassHz, 20, accuracy: 1e-6)
        XCTAssertEqual(swap.incoming[0].filter.highPassHz, 200, accuracy: 1e-6)
        XCTAssertEqual(swap.outgoing[32].filter.highPassHz, 200, accuracy: 1e-6)
        XCTAssertTrue(swap.incoming[32].filter.isOpen, "the song that stays ends unfiltered")

        for style in MixStyles.all.values where !style.echoes {
            let line = MixAutomation(style)
            XCTAssertTrue(line.incoming[32].filter.isOpen, style.name)
            XCTAssertEqual(line.incoming[32].gain, 1, accuracy: 1e-9, style.name)
            XCTAssertEqual(line.outgoing[32].gain, 0, accuracy: 1e-9, style.name)
            XCTAssertEqual(line.outgoing[0].gain, 1, accuracy: 1e-9, style.name)
        }
        XCTAssertTrue(MixAutomation(MixStyles.style(.crossfade)).outgoing.allSatisfy(\.filter.isOpen))
    }

    func testBetweenItsPointsAMixMovesAsTheEngineMovesIt() {
        let sweep = MixAutomation(MixStyles.style(.filterSweep))
        for index in 0...32 {
            let frame = sweep.frame(at: Double(index) / 32)
            XCTAssertEqual(frame.outgoingGain, sweep.outgoing[index].gain, accuracy: 1e-9)
            XCTAssertEqual(frame.incomingFilter.highPassHz, sweep.incoming[index].filter.highPassHz, accuracy: 1e-6)
        }
        XCTAssertEqual(sweep.frame(at: -1).incomingGain, sweep.incoming[0].gain, accuracy: 1e-9)
        XCTAssertEqual(sweep.frame(at: 2).incomingGain, 1, accuracy: 1e-9)
        XCTAssertEqual(sweep.frame(at: .nan).progress, 0)
    }

    /// The log's measure of the words (``TransitionAudit``) agrees with the guard that spared them.
    func testAMixThatRespectsTheWordsIsMeasuredToLoseFewer() throws {
        let vectors = try vectors()
        var spared = 0, plain = 0, clean = 0, guarded = 0
        for c in vectors.cases where !c.seam && c.words {
            var asked = input(c, vectors.tracks, hasEcho: false)
            let sung = try XCTUnwrap(asked.sung)
            func lost(_ plan: MixPlan) -> Int {
                let audit = TransitionAudit.measure(
                    plan, outgoingSung: sung.out.map { $0.from...$0.to }, incomingSung: sung.into.map { $0.from...$0.to },
                    outgoingEvidence: "lyrics", incomingEvidence: "lyrics",
                    outgoingLength: vectors.tracks[c.out].duration, incomingLength: vectors.tracks[c.into].duration
                )
                return audit.lostMs + audit.overlapMs
            }
            let kept = lost(MixPlanner.plan(asked))
            asked.sung = nil
            spared += kept
            plain += lost(MixPlanner.plan(asked))
            guarded += 1
            if kept <= 300 { clean += 1 }
        }
        XCTAssertGreaterThan(guarded, 20)
        XCTAssertLessThan(spared, plain / 2, "the words kept: \(spared) ms lost against \(plain), \(clean) of \(guarded) clean")
    }
}

import XCTest
@testable import Automix

/// Android's LoopMixTest (itself the web player's loopMix.test.ts), ported: seams, wraps, folds,
/// vocal rejection and the 1-bar fallback; then the renderer, on synthetic audio.
final class LoopMixTests: XCTestCase {

    /// Loud everywhere except where `quiet` says, at the analyzer's level rate.
    private func levels(_ duration: Double, quiet: [(Double, Double)] = []) -> [CurveWindow] {
        let rate = CurveWindow.levelFrameRate
        let frames = Int((duration * rate).rounded())
        let loud = Float(CurveWindow.levelFromRms(0.3))
        let values = (0..<frames).map { index -> Float in
            let t = Double(index) / rate
            return quiet.contains { t >= $0.0 && t < $0.1 } ? 0 : loud
        }
        return [CurveWindow(startTime: 0, frameRate: rate, values: values)]
    }

    private func analysis(
        bpm: Double, duration: Double, vocals: [CurveWindow] = [], quiet: [(Double, Double)] = []
    ) -> TrackAnalysis {
        TrackAnalysis(
            status: TrackAnalysis.statusReady,
            duration: duration,
            bpm: bpm,
            beatInterval: 60 / bpm,
            beatConfidence: 0.8,
            downbeats: [0.5],
            firstBeat: 0.5,
            vocalWindows: vocals,
            levelWindows: levels(duration, quiet: quiet)
        )
    }

    /// A vocal window that is `level` everywhere except the `clean` spans.
    private func vocals(from: Double, to: Double, level: Float, clean: [(Double, Double)] = []) -> CurveWindow {
        let fps = 10.0
        let values = (0..<Int(((to - from) * fps).rounded())).map { index -> Float in
            let t = from + Double(index) / fps
            return clean.contains { t >= $0.0 && t < $0.1 } ? 0.05 : level
        }
        return CurveWindow(startTime: from, frameRate: fps, values: values)
    }


    private func plan(_ out: TrackAnalysis, _ incoming: TrackAnalysis, sungOut: [LoopMix.Span]? = [], sungIn: [LoopMix.Span]? = []) -> LoopMix.Plan? {
        LoopMix.plan(out: out, outDuration: out.duration, incoming: incoming, inDuration: incoming.duration,
                     earliestOutSec: 0, sungOut: sungOut, sungIn: sungIn)
    }

    func testLoopsWholeBarsOutgoingNearItsEndIncomingAtItsStart() throws {
        let plan = try XCTUnwrap(plan(analysis(bpm: 124, duration: 200), analysis(bpm: 124, duration: 180)))
        let bar = 60.0 / 124 * 4
        for pick in [plan.out, plan.incoming] {
            let bars = (pick.loopStart - 0.5) / bar
            XCTAssertLessThan(abs(bars - bars.rounded()), 1e-9)
            XCTAssertEqual(Double(LoopMix.loopBars) * bar, pick.loopEnd - pick.loopStart, accuracy: 1e-9)
        }
        XCTAssertLessThanOrEqual(plan.out.loopEnd, 199.5)
        XCTAssertGreaterThan(plan.out.loopStart, 200 - 60)
        XCTAssertEqual(plan.incoming.loopStart, 0.5, accuracy: 1e-9)
    }

    func testPrefersBarsTheVocalMaskCallsInstrumental() throws {
        // sung throughout except 150-170 s on the way out and 20-35 s on the way in
        let out = analysis(bpm: 120, duration: 200, vocals: [vocals(from: 130, to: 200, level: 0.8, clean: [(150, 170)])])
        let incoming = analysis(bpm: 120, duration: 180, vocals: [vocals(from: 0, to: 45, level: 0.8, clean: [(20, 35)])])
        let plan = try XCTUnwrap(plan(out, incoming, sungOut: nil, sungIn: nil))
        XCTAssertGreaterThanOrEqual(plan.out.loopStart, 150)
        XCTAssertLessThanOrEqual(plan.out.loopEnd, 170 + 0.8)
        XCTAssertLessThanOrEqual(plan.out.vocal, LoopMix.maxSungShare)
        XCTAssertGreaterThanOrEqual(plan.incoming.loopStart, 20)
        XCTAssertLessThanOrEqual(plan.incoming.loopEnd, 35 + 0.8)
        XCTAssertEqual(plan.out.checkedBy, .mask)
    }

    func testSkipsAQuietFadeOutForALoopThatGrooves() throws {
        let out = analysis(bpm: 120, duration: 200, quiet: [(185, 200)])
        let plan = try XCTUnwrap(plan(out, analysis(bpm: 120, duration: 180)))
        XCTAssertLessThanOrEqual(plan.out.loopEnd, 185)
    }

    func testRampsAnyTempoGapFoldingToDoubleOrHalfTimeWhenCloser() throws {
        let near = try XCTUnwrap(plan(analysis(bpm: 120, duration: 200), analysis(bpm: 134, duration: 180)))
        XCTAssertEqual(near.fold, 1)
        XCTAssertEqual(near.rampBars, Int(ceil((134.0 - 120) / 2.5)))
        // 111 -> 169 is 58 BPM up, but only 26.5 down to 169's half time: that's the ramp taken
        let wide = try XCTUnwrap(plan(analysis(bpm: 111, duration: 200), analysis(bpm: 169, duration: 180)))
        XCTAssertEqual(wide.fold, 2)
        XCTAssertEqual(wide.rampBars, Int(ceil((111 - 169.0 / 2) / 2.5)))
        let slow = try XCTUnwrap(plan(analysis(bpm: 170, duration: 200), analysis(bpm: 80, duration: 180)))
        XCTAssertEqual(slow.fold, 0.5)
        // the incoming loop can only let go at its own boundary
        for p in [near, wide, slow] {
            let inLoopOutBars = Double(LoopMix.loopBars) / p.fold
            XCTAssertEqual(Double(p.totalBars).truncatingRemainder(dividingBy: inLoopOutBars), 0, accuracy: 1e-9)
        }
    }

    func testCutsEachLoopOnDetectedDownbeatsTempoDriftAndAll() throws {
        // a live-played song: the beat stretches over the minute, so a constant grid would miss
        var beats: [Double] = []
        var t = 140.0
        var beat = 60.0 / 120
        while t < 199.5 {
            beats.append(t)
            t += beat
            beat *= 1.0002
        }
        let downbeats = beats.enumerated().filter { $0.offset % 4 == 0 }.map(\.element)
        var out = analysis(bpm: 120, duration: 200)
        out.tailBeats = BeatSide(beats: beats, downbeats: downbeats, bpm: 120, confidence: 0.9)
        let plan = try XCTUnwrap(plan(out, analysis(bpm: 120, duration: 180)))
        let start = try XCTUnwrap(downbeats.firstIndex(of: plan.out.loopStart))
        let end = try XCTUnwrap(downbeats.firstIndex(of: plan.out.loopEnd))
        XCTAssertEqual(end - start, LoopMix.loopBars)
        // the loop's tempo is its own length over 16 beats
        XCTAssertEqual(plan.out.beatSec, (plan.out.loopEnd - plan.out.loopStart) / 16, accuracy: 1e-12)
    }

    func testNeverCutsOnADownbeatTheModelPutOnTheWrongBeat() throws {
        let beat = 0.5
        // every bar line at 140 + 2k s, except the one at 190 s, which the model put two beats late
        // Typed step by step: Xcode 26.3 gives up type-checking the one-liner.
        let evenDownbeats: [Double] = (0..<30).map { (index: Int) -> Double in 140 + Double(index) * 4 * beat }
        let downbeats: [Double] = evenDownbeats.map { (time: Double) -> Double in abs(time - 190) < 0.01 ? 191.0 : time }
        var out = analysis(bpm: 120, duration: 200)
        out.tailBeats = BeatSide(beats: downbeats, downbeats: downbeats, bpm: 120, confidence: 0.9)
        let plan = try XCTUnwrap(plan(out, analysis(bpm: 120, duration: 180)))
        XCTAssertTrue(plan.out.loopStart != 191 && plan.out.loopEnd != 191)
        XCTAssertEqual(plan.out.loopEnd - plan.out.loopStart, Double(LoopMix.loopBars) * 4 * beat, accuracy: 1e-9)
    }

    func testMakesNoLoopMixWhenNoBarIsInstrumental() {
        XCTAssertNil(plan(analysis(bpm: 120, duration: 200), analysis(bpm: 120, duration: 180), sungOut: [LoopMix.Span(start: 0, end: 200)]))
    }

    func testABarClearOnlyWhereTheDelayPutsTheWordsIsNotLooped() {
        let out = analysis(bpm: 120, duration: 200)
        let incoming = analysis(bpm: 120, duration: 180)
        // Sung to the very end; a delay of -30 s would leave the last half minute looking clear.
        let sung = [LoopMix.Span(start: 100, end: 200)]
        XCTAssertNotNil(plan(out, incoming, sungOut: LyricTiming.shifted(sung, by: -30)), "the delayed words alone would allow it")
        XCTAssertNil(plan(out, incoming, sungOut: LyricTiming.widened(sung, by: -30)))
        // The same on the way in: sung from the start, put a minute later by the delay.
        let opening = [LoopMix.Span(start: 0, end: 90)]
        XCTAssertNotNil(plan(out, incoming, sungIn: LyricTiming.shifted(opening, by: 60)))
        XCTAssertNil(plan(out, incoming, sungIn: LyricTiming.widened(opening, by: 60)))
    }

    func testMakesNoLoopMixWithoutAMaskOrLyrics() {
        XCTAssertNil(plan(analysis(bpm: 120, duration: 200), analysis(bpm: 120, duration: 180), sungOut: nil, sungIn: nil))
    }

    func testTheClockStartsOnTheLoopsAndTheIncomingSongRunsOnFromItsLoopEnd() throws {
        let plan = try XCTUnwrap(plan(analysis(bpm: 120, duration: 200), analysis(bpm: 128, duration: 180)))
        let clock = LoopMix.Clock(plan: plan)
        XCTAssertNil(LoopMix.positionAt(clock, side: .out, t: -0.1))
        XCTAssertEqual(try XCTUnwrap(LoopMix.positionAt(clock, side: .out, t: 0)), plan.out.loopStart, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(LoopMix.positionAt(clock, side: .incoming, t: 0)), plan.incoming.loopStart, accuracy: 1e-9)
        XCTAssertNil(LoopMix.positionAt(clock, side: .out, t: clock.releaseAt + 0.1))
        XCTAssertEqual(try XCTUnwrap(LoopMix.positionAt(clock, side: .incoming, t: clock.releaseAt)), plan.incoming.loopEnd, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(LoopMix.positionAt(clock, side: .incoming, t: clock.elementAt)), clock.elementTrackTime, accuracy: 1e-9)
        // every position stays inside its loop until the release
        var t = 0.0
        while t < clock.releaseAt - 0.01 {
            let out = try XCTUnwrap(LoopMix.positionAt(clock, side: .out, t: t))
            XCTAssertTrue(out >= plan.out.loopStart - 1e-9 && out <= plan.out.loopEnd + 1e-9)
            let incoming = try XCTUnwrap(LoopMix.positionAt(clock, side: .incoming, t: t))
            XCTAssertTrue(incoming >= plan.incoming.loopStart - 1e-9 && incoming <= plan.incoming.loopEnd + 1e-9)
            t += 0.37
        }
        XCTAssertLessThan(clock.enterEnd, clock.handoffAt)
        XCTAssertLessThan(clock.handoffAt, clock.rampEnd)
        XCTAssertLessThanOrEqual(clock.rampEnd, clock.releaseAt)
        XCTAssertLessThan(clock.releaseAt, clock.elementAt)
    }

    func testMaskStatsCountsFramesOverTheThresholdAndIsNilWhereTheMaskDoesNotReach() throws {
        let window = CurveWindow(startTime: 10, frameRate: 10, values: [0, 0, 0.9, 0.9, 0, 0, 0, 0, 0, 0])
        let stats = try XCTUnwrap(LoopMix.maskStats([window], from: 10, to: 11))
        XCTAssertEqual(stats.share, 0.2, accuracy: 1e-9)
        XCTAssertEqual(stats.longestRunSec, 0.2, accuracy: 1e-9)
        XCTAssertNil(LoopMix.maskStats([window], from: 10, to: 14))
    }

    func testTurnsSyncedLinesIntoPaddedSpansALineWithoutAnEndSungUntilTheNext() {
        let spans = LoopMix.sungSpans([
            LoopMix.Line(timeMs: 10_000, endMs: 12_000, blank: false),
            LoopMix.Line(timeMs: 20_000, endMs: nil, blank: false),
            LoopMix.Line(timeMs: 25_000, endMs: nil, blank: true),
        ])
        XCTAssertEqual(spans.count, 2)
        XCTAssertEqual(spans[0].start, 10 - LoopMix.lyricLeadSec, accuracy: 1e-9)
        XCTAssertEqual(spans[0].end, 12 + LoopMix.lyricTailSec, accuracy: 1e-9)
        XCTAssertEqual(spans[0].certainUntil, spans[0].end, accuracy: 1e-9)
        // open: sung until the next line, but only its opening words are certain
        XCTAssertEqual(spans[1].end, 25 + LoopMix.lyricTailSec, accuracy: 1e-9)
        XCTAssertEqual(spans[1].certainUntil, 20 + LoopMix.openLineCertainSec + LoopMix.lyricTailSec, accuracy: 1e-9)
    }

    // MARK: - Rendering

    /// A click on every beat at `bpm` (the grid starting at 0.5 s), from `from` to `to`, at `rate`:
    /// a decoded region, as `LoopMixRender` reads it.
    private func clicks(bpm: Double, from: Double, to: Double, rate: Double = 44_100) -> AutomixAudioDecoder.StereoPCM {
        let frames = Int((to - from) * rate)
        var samples = [Float](repeating: 0, count: frames)
        let period = 60 / bpm
        var beat = 0.5 + (max(0, from - 0.5) / period).rounded(.up) * period
        while beat < to {
            let at = Int((beat - from) * rate)
            if at >= 0 {
                for i in 0..<max(0, min(200, frames - at)) { samples[at + i] = 0.5 * Float(sin(Double(i) * 0.3)) }
            }
            beat += period
        }
        return AutomixAudioDecoder.StereoPCM(left: samples, right: samples, sampleRate: rate, startSeconds: from)
    }

    /// The regions `LoopMixRender.render(plan:outgoing:incoming:...)` decodes for `plan`.
    private func regions(_ plan: LoopMix.Plan, inRate: Double = 44_100) -> (AutomixAudioDecoder.StereoPCM, AutomixAudioDecoder.StereoPCM) {
        let clock = LoopMix.Clock(plan: plan)
        let out = clicks(bpm: plan.out.bpm, from: max(0, plan.out.loopStart - 1), to: plan.out.loopEnd + 0.5)
        let incoming = clicks(bpm: plan.incoming.bpm, from: max(0, plan.incoming.loopStart - 1),
                              to: clock.elementTrackTime + 3, rate: inRate)
        return (out, incoming)
    }

    func testRendersTheWholeMixAsFiniteAudio() throws {
        let plan = try XCTUnwrap(plan(analysis(bpm: 120, duration: 200), analysis(bpm: 126, duration: 180)))
        let clock = LoopMix.Clock(plan: plan)
        let (out, incoming) = regions(plan)
        let audio = try XCTUnwrap(LoopMixRender.render(plan: plan, clock: clock, out: out, incoming: incoming, incomingLevel: 1))
        XCTAssertEqual(audio.sampleRate, 44_100)
        // it starts before the loop start, where the song hands over to it
        XCTAssertLessThan(audio.firstFrame, 0)
        XCTAssertEqual(audio.left.count, audio.right.count)
        let end = audio.firstFrame + audio.left.count
        XCTAssertGreaterThanOrEqual(Double(end) / 44_100, clock.elementAt + LoopMix.handoverSec)
        XCTAssertTrue(audio.left.allSatisfy(\.isFinite))
        XCTAssertGreaterThan(audio.left.map(abs).max() ?? 0, 0.01)
    }

    func testRefusesRegionsAtDifferentRates() throws {
        let plan = try XCTUnwrap(plan(analysis(bpm: 120, duration: 200), analysis(bpm: 120, duration: 180)))
        let (out, incoming) = regions(plan, inRate: 48_000)
        XCTAssertNil(LoopMixRender.render(plan: plan, clock: LoopMix.Clock(plan: plan), out: out, incoming: incoming, incomingLevel: 1))
    }
}

import XCTest
@testable import Automix

/// Lyric-safe Automix measured: what a plan does to the words (``TransitionAudit``), how the guard
/// keeps them (``VocalGuard``), and how lyric times are checked against the voice (``LyricTiming``).
final class TransitionAuditTests: XCTestCase {

    private func plan(start: Double, fade: Double, cue: Double = 0, style: TransitionStyle = .equalPower, filterSweep: Double = 0) -> TransitionPlan {
        TransitionPlan(reason: "test", transitionStart: start, transitionEnd: start + fade, fadeSeconds: fade,
                       transitionStyle: style, incomingCueTime: cue, incomingPlaybackRate: 1, filterSweep: filterSweep)
    }

    func testWordsUnderTheFadeAndAfterTheOutgoingStopsAreLost() {
        let audit = TransitionAudit.measure(
            plan(start: 100, fade: 10),
            outgoingSung: [104...108, 112...115], incomingSung: [],
            outgoingEvidence: "lyrics", incomingEvidence: "none", outgoingLength: 200
        )
        // 104-108 sits at 0.4-0.8 of the fade, under −1 dB throughout; 112-115 comes after the fade.
        XCTAssertEqual(audit.lostOutgoingMs, 7_000, accuracy: 20)
        XCTAssertEqual(audit.droppedOutgoingMs, 3_000, accuracy: 20)
        XCTAssertEqual(audit.lostIncomingMs, 0)
        XCTAssertFalse(audit.keepsTheWords)
    }

    func testTheIncomingCueSkipsWordsAndTheRiseHidesTheEarlyOnes() {
        let audit = TransitionAudit.measure(
            plan(start: 100, fade: 10, cue: 30),
            outgoingSung: [], incomingSung: [20...25, 32...33, 38...40],
            outgoingEvidence: "none", incomingEvidence: "lyrics", outgoingLength: 200
        )
        XCTAssertEqual(audit.skippedIncomingMs, 5_000, accuracy: 20)
        // 32-33 is at 0.2-0.3 of the rise (well under −1 dB); 38-40 is at 0.8-1.0 (over it).
        XCTAssertEqual(audit.lostIncomingMs, 6_000, accuracy: 20)
    }

    func testTwoVoicesOverlapWhereBothAreAboveMinusTenDecibels() {
        let audit = TransitionAudit.measure(
            plan(start: 100, fade: 10),
            outgoingSung: [100...110], incomingSung: [0...10],
            outgoingEvidence: "lyrics", incomingEvidence: "lyrics", outgoingLength: 200
        )
        // cos ≥ 0.316 and sin ≥ 0.316 between 0.2046 and 0.7954 of the fade.
        XCTAssertEqual(audit.overlapMs, 5_908, accuracy: 30)
    }

    func testAFilterRideCanBlurAWordTheGainWouldKeep() {
        let filtered = TransitionAudit.measure(
            plan(start: 100, fade: 10, style: .djFilter, filterSweep: 1),
            outgoingSung: [101...102.3], incomingSung: [],
            outgoingEvidence: "lyrics", incomingEvidence: "none", outgoingLength: 200
        )
        let plain = TransitionAudit.measure(
            plan(start: 100, fade: 10),
            outgoingSung: [101...102.3], incomingSung: [],
            outgoingEvidence: "lyrics", incomingEvidence: "none", outgoingLength: 200
        )
        XCTAssertGreaterThan(filtered.lostOutgoingMs, 300)
        XCTAssertEqual(plain.lostOutgoingMs, 0)
    }

    func testAStretchTheLyricsAndTheModelBothListIsCountedOnce() {
        // The 1.11.100 log counted such stretches twice: 320 ms "lost" under a 0.25 s fade.
        let once = TransitionAudit.measure(
            plan(start: 100, fade: 0.25), outgoingSung: [], incomingSung: [0...5],
            outgoingEvidence: "none", incomingEvidence: "lyrics", outgoingLength: 200
        )
        let twice = TransitionAudit.measure(
            plan(start: 100, fade: 0.25), outgoingSung: [], incomingSung: [0...5, 0...4.5, 0.1...6],
            outgoingEvidence: "none", incomingEvidence: "lyrics+model", outgoingLength: 200
        )
        XCTAssertEqual(once.lostIncomingMs, twice.lostIncomingMs)
        XCTAssertLessThanOrEqual(twice.lostIncomingMs, 250)
        XCTAssertEqual(VocalGuard.merged([3...4, 0...1, 0.5...2, 2...2.5]), [0...2.5, 3...4])
    }

    func testAnIncomingSongAtFullLevelLosesNoWordToTheFade() {
        var join = plan(start: 100, fade: 1)
        join.incomingAtFullLevel = true
        let audit = TransitionAudit.measure(
            join, outgoingSung: [90...100], incomingSung: [0...5],
            outgoingEvidence: "lyrics", incomingEvidence: "lyrics", outgoingLength: 200
        )
        XCTAssertTrue(audit.keepsTheWords, audit.summary)
        XCTAssertEqual(join.automation.frame(at: 0).incomingGain, 1)
        XCTAssertEqual(join.automation.frame(at: 0.5).outgoingGain, cos(0.25 * .pi), accuracy: 1e-9)
    }

    func testNothingKnownLosesNothing() {
        let audit = TransitionAudit.measure(
            plan(start: 100, fade: 10, cue: 40),
            outgoingSung: [], incomingSung: [],
            outgoingEvidence: "none", incomingEvidence: "none", outgoingLength: 200
        )
        XCTAssertTrue(audit.keepsTheWords)
        XCTAssertTrue(audit.summary.contains("evidence none/none"))
    }
}

final class VocalGuardTests: XCTestCase {

    private let song = TrackAnalysis(status: TrackAnalysis.statusReady, trackId: "a", duration: 200)

    private func plan(start: Double, fade: Double, cue: Double = 0, style: TransitionStyle = .equalPower, filterSweep: Double = 0) -> TransitionPlan {
        TransitionPlan(reason: "test", transitionStart: start, transitionEnd: start + fade, fadeSeconds: fade,
                       transitionStyle: style, incomingCueTime: cue, incomingPlaybackRate: 1, filterSweep: filterSweep)
    }

    func testASongThatSingsToItsLastSecondFinishesWhole() {
        // Used to be squeezed into a two-second fade laid back over the last line.
        let checked = VocalGuard.keepingTheWords(
            plan(start: 190, fade: 8), outgoing: song, incoming: song,
            outgoingSung: [LoopMix.Span(start: 195, end: 199.8)], incomingSung: nil,
            outgoingLength: 200, playbackTime: 150
        )
        XCTAssertEqual(checked.audit.lostOutgoingMs, 0, checked.audit.summary)
        XCTAssertGreaterThan(checked.plan.transitionStart, 199)
        XCTAssertGreaterThanOrEqual(checked.plan.fadeSeconds, VocalGuard.shortestJoin)
    }

    func testTheIncomingSongsFirstWordsArriveAtFullLevel() {
        // The old guard only kept the cue a quarter second ahead of the first line: with the song
        // cued at 0 and an 8 s rise, a line at 3 s came in at a third of its level.
        let checked = VocalGuard.keepingTheWords(
            plan(start: 100, fade: 8), outgoing: song, incoming: song,
            outgoingSung: nil, incomingSung: [LoopMix.Span(start: 3, end: 5)],
            outgoingLength: 200, playbackTime: 50
        )
        XCTAssertEqual(checked.audit.lostIncomingMs, 0, checked.audit.summary)
        XCTAssertLessThan(checked.plan.fadeSeconds, 4)
        // The fade keeps its end: it is shortened from the front.
        XCTAssertEqual(checked.plan.transitionStart + checked.plan.fadeSeconds, 108, accuracy: 0.01)
    }

    func testAFilterRideThatBlursAWordIsTakenOff() {
        let checked = VocalGuard.keepingTheWords(
            plan(start: 100, fade: 10, style: .djFilter, filterSweep: 1), outgoing: song, incoming: song,
            outgoingSung: [LoopMix.Span(start: 101, end: 102.3)], incomingSung: nil,
            outgoingLength: 200, playbackTime: 50
        )
        XCTAssertEqual(checked.choice, "unfiltered")
        XCTAssertTrue(checked.audit.keepsTheWords, checked.audit.summary)
        XCTAssertEqual(checked.plan.transitionStyle, .equalPower)
    }

    func testAPlanClearOfTheSingingIsLeftAlone() {
        let original = plan(start: 100, fade: 8, cue: 10)
        let checked = VocalGuard.keepingTheWords(
            original, outgoing: song, incoming: song,
            outgoingSung: [LoopMix.Span(start: 80, end: 95)], incomingSung: [LoopMix.Span(start: 30, end: 40)],
            outgoingLength: 200, playbackTime: 50
        )
        XCTAssertEqual(checked.choice, "guarded")
        XCTAssertNil(checked.note)
        XCTAssertEqual(checked.plan, original)
        XCTAssertTrue(checked.audit.keepsTheWords)
    }

    func testBackToBackKeepsTheWordsOfTwoSongsThatSingThroughout() {
        // Sings until 199.5 of 200; the next one sings from 1.0 s. No overlap is possible, so the
        // join is a short fade after the last word into a song cued to come in at full level.
        let checked = VocalGuard.keepingTheWords(
            plan(start: 185, fade: 10, cue: 20), outgoing: song, incoming: song,
            outgoingSung: [LoopMix.Span(start: 150, end: 199.5)], incomingSung: [LoopMix.Span(start: 1, end: 60)],
            outgoingLength: 200, playbackTime: 100
        )
        XCTAssertEqual(checked.audit.lostMs, 0, checked.audit.summary)
        XCTAssertEqual(checked.audit.overlapMs, 0, checked.audit.summary)
    }

    func testASongThatSingsFromItsFirstInstantComesInAtFullLevel() {
        // 1.11.100, 'bad guy' into 'Bohemian Rhapsody': every fade-in, however short, lost the
        // first words. The join brings the song in at full level once 'bad guy' has sung its last.
        let checked = VocalGuard.keepingTheWords(
            plan(start: 183.9, fade: 7.1, cue: 6.9, style: .djFilter, filterSweep: 1), outgoing: song, incoming: song,
            outgoingSung: [LoopMix.Span(start: 170, end: 190.8)], incomingSung: [LoopMix.Span(start: 0, end: 20)],
            outgoingLength: 195, playbackTime: 100
        )
        XCTAssertEqual(checked.choice, "joined")
        XCTAssertTrue(checked.audit.keepsTheWords, checked.audit.summary)
        XCTAssertTrue(checked.plan.incomingAtFullLevel)
        XCTAssertEqual(checked.plan.incomingCueTime, 0)
        XCTAssertEqual(checked.plan.transitionStart, 190.8, accuracy: 0.01)
        XCTAssertEqual(checked.plan.fadeSeconds, VocalGuard.sequentialFade, accuracy: 0.01)
        XCTAssertEqual(checked.plan.incomingPlaybackRate, 1)
        XCTAssertEqual(checked.plan.transitionStyle, .equalPower)
    }

    func testTwoSongsSingingIntoEachOtherJoinAtTheLastWord() {
        // 1.11.100: one sang until 205.9 s of 206.4, the next from 0.0 s; the old plans lost 510 ms.
        let checked = VocalGuard.keepingTheWords(
            plan(start: 188.8, fade: 8.8, cue: 13.4), outgoing: song, incoming: song,
            outgoingSung: [LoopMix.Span(start: 150, end: 205.9)], incomingSung: [LoopMix.Span(start: 0, end: 30)],
            outgoingLength: 206.4, playbackTime: 100
        )
        XCTAssertEqual(checked.choice, "joined")
        XCTAssertTrue(checked.audit.keepsTheWords, checked.audit.summary)
        XCTAssertEqual(checked.plan.transitionStart, 205.9, accuracy: 0.01)
        XCTAssertEqual(checked.plan.fadeSeconds, 0.5, accuracy: 0.01)
    }

    func testAJoinStillCuesPastASilentIntro() {
        // Full level from the cue, so a cue up to the first word keeps it: the planned cue stays
        // when the song is silent until then.
        let join = VocalGuard.joined(
            plan(start: 150, fade: 6, cue: 4), outgoing: song, incoming: song,
            outgoingSung: [LoopMix.Span(start: 120, end: 160)], incomingSung: [LoopMix.Span(start: 8, end: 30)],
            outgoingLength: 200, playbackTime: 100
        )
        XCTAssertEqual(join.plan.incomingCueTime, 4)
        let late = VocalGuard.joined(
            plan(start: 150, fade: 6, cue: 12), outgoing: song, incoming: song,
            outgoingSung: [LoopMix.Span(start: 120, end: 160)], incomingSung: [LoopMix.Span(start: 8, end: 30)],
            outgoingLength: 200, playbackTime: 100
        )
        XCTAssertEqual(late.plan.incomingCueTime, 8)
        XCTAssertEqual(late.plan.transitionStart, 160, accuracy: 0.01)
    }

    func testTheModelAndTheLyricsAreReadTogether() {
        var withVoice = song
        // The model hears singing at 196-199 that the lyrics (ending at 190) don't list.
        withVoice.vocalWindows = [CurveWindow(startTime: 180, frameRate: 10, values: (0..<200).map { index in
            let time = 180 + Double(index) / 10
            return time >= 196 && time < 199 ? 0.9 : 0.1
        })]
        let ranges = VocalGuard.sungRanges(lyrics: [LoopMix.Span(start: 185, end: 190)], windows: withVoice.vocalWindows)
        XCTAssertEqual(ranges.count, 2)
        XCTAssertEqual(ranges.last?.upperBound ?? 0, 199, accuracy: 0.11)
        XCTAssertEqual(VocalGuard.evidence(lyrics: [LoopMix.Span(start: 185, end: 190)], windows: withVoice.vocalWindows), "lyrics+model")
    }

    /// A voice over a full band: the mask never reaches half, its loudness beside the song does.
    func testSingingIsReadFromTheVoicesLoudnessWhereThereIsOne() {
        func window(_ value: Float) -> [CurveWindow] {
            [CurveWindow(startTime: 180, frameRate: 10, values: [Float](repeating: value, count: 200))]
        }
        var analysis = song
        analysis.vocalWindows = window(0.35)
        XCTAssertTrue(VocalGuard.maskRuns(analysis.singingWindows).isEmpty)
        analysis.voiceWindows = window(0.6)
        XCTAssertEqual(VocalGuard.maskRuns(analysis.singingWindows), [180...200])
    }
}

final class LyricTimingTests: XCTestCase {

    /// The model hears the voice in these runs, inside one window from 10 s to 32 s.
    private let voice: [(Double, Double)] = [(12, 14), (16, 18), (20, 22), (24, 26), (28, 30)]

    private var windows: [CurveWindow] {
        [CurveWindow(startTime: 10, frameRate: 50, values: (0..<1_100).map { index in
            let time = 10 + Double(index) / 50
            return voice.contains { time >= $0.0 && time < $0.1 } ? 0.95 : 0.05
        })]
    }

    private func lines(early seconds: Double) -> [LoopMix.Span] {
        voice.map { run in
            LoopMix.Span(start: run.0 - seconds - LoopMix.lyricLeadSec, end: run.1 - seconds + LoopMix.lyricTailSec,
                         certainUntil: run.1 - seconds + LoopMix.lyricTailSec)
        }
    }

    func testLyricsASecondEarlyAreFoundASecondEarly() throws {
        let shift = try XCTUnwrap(LyricTiming.estimateShift(lines(early: 1), windows: windows))
        XCTAssertEqual(shift.seconds, 1, accuracy: 0.051)
        XCTAssertGreaterThan(shift.agreement, 0.9)
        XCTAssertEqual(shift.lines, 5)
    }

    func testLyricsOnTimeAreLeftAlone() {
        XCTAssertNil(LyricTiming.estimateShift(lines(early: 0), windows: windows))
    }

    func testTooFewLinesSayNothing() {
        XCTAssertNil(LyricTiming.estimateShift(Array(lines(early: 1).prefix(2)), windows: windows))
    }

    func testWideningKeepsTheOriginalLinesToo() {
        let widened = LyricTiming.widened(lines(early: 1), by: 1)
        XCTAssertEqual(widened.count, 10)
        XCTAssertEqual(widened[5].start, lines(early: 1)[0].start + 1, accuracy: 1e-9)
        XCTAssertEqual(LyricTiming.widened(lines(early: 1), by: 0).count, 5, "no delay, nothing to add")
    }
}

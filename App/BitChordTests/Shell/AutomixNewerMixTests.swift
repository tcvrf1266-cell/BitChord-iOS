import Automix
@testable import BitChord
import BitChordCore
import Playback
import XCTest

/// The newer planner behind the engine (``AutomixNewerMix``): off until picked, the plan carried
/// over into the engine's terms, and planned no more often than it has to be.
@MainActor
final class AutomixNewerMixTests: XCTestCase {
    private let first = Song(videoId: "shSong00001", title: "Song 1", artist: "SoundHelix")
    private let second = Song(videoId: "shSong00010", title: "Song 10", artist: "SoundHelix")

    private func makePlanner() throws -> (AutomixTransitionPlanner, out: TrackAnalysis, into: TrackAnalysis) {
        let analyzer = RecordedAnalyses()
        let outgoing = try RecordedAnalyses.recorded("soundhelix-song-1", as: "shSong00001", test: self)
        let incoming = try RecordedAnalyses.recorded("soundhelix-song-10", as: "shSong00010", test: self)
        analyzer.analyses = ["shSong00001": outgoing, "shSong00010": incoming]
        return (AutomixTransitionPlanner { analyzer }, outgoing, incoming)
    }

    private func context(_ outgoing: Song, _ incoming: Song, at position: TimeInterval, _ duration: TimeInterval,
                         _ incomingDuration: TimeInterval) -> TransitionContext {
        TransitionContext(
            outgoing: PlayableItem(song: outgoing, source: .file(URL(fileURLWithPath: "/dev/null"))),
            incoming: PlayableItem(song: incoming, source: .file(URL(fileURLWithPath: "/dev/null"))),
            position: position, duration: duration, incomingDuration: incomingDuration, fallbackOverlap: 6
        )
    }

    func testNothingChangesUntilItIsPicked() throws {
        let (planner, out, into) = try makePlanner()
        let spec = try XCTUnwrap(planner.transitionSpec(for: context(first, second, at: 30, out.duration, into.duration)))
        guard case .ride = spec.filters else { return XCTFail("today's planner") }
        XCTAssertEqual(planner.newerMix.plansMade, 0)
    }

    func testAPlanReachesTheEngineAsItWasMade() throws {
        let (planner, out, into) = try makePlanner()
        planner.mixesLikeComputers = { true }
        let asked = context(first, second, at: 30, out.duration, into.duration)
        let spec = try XCTUnwrap(planner.transitionSpec(for: asked))
        let plan = MixPlanner.plan(MixPlanInput(
            out: out, into: into, outId: first.videoId, inId: second.videoId,
            outDurationSec: out.duration, inDurationSec: into.duration, earliestOutSec: 33, maxBars: 8
        ))
        XCTAssertEqual(spec.startTime, plan.mixOutSec)
        XCTAssertEqual(spec.overlap, plan.durationSec * plan.rate, accuracy: 1e-9, "counted on the incoming song")
        XCTAssertEqual(spec.incomingCueTime, plan.mixInSec)
        XCTAssertEqual(spec.incomingRate, plan.rate)
        XCTAssertEqual(spec.outgoingGain.gain(at: 0), 1)
        XCTAssertEqual(spec.outgoingGain.gain(at: 1), 0, accuracy: 1e-6)
        XCTAssertEqual(spec.incomingGain.gain(at: 1), 1, accuracy: 1e-6)
        XCTAssertTrue(spec.filters.cutoffs(at: 1).incoming.isOpen, "the song that stays is left unfiltered")
        XCTAssertTrue(spec.markerVisible)
        XCTAssertEqual(planner.pairStatus?.reason, plan.describe)
        XCTAssertNil(planner.loopMix(for: asked), "no loop mix, as on PC and TV")
    }

    func testAShorterLengthGivesAShorterMix() throws {
        let (planner, out, into) = try makePlanner()
        planner.mixesLikeComputers = { true }
        var bars = 8
        planner.mixBars = { bars }
        let asked = context(first, second, at: 30, out.duration, into.duration)
        let long = try XCTUnwrap(planner.transitionSpec(for: asked))
        bars = 4
        let short = try XCTUnwrap(planner.transitionSpec(for: asked))
        XCTAssertLessThanOrEqual(short.overlap, long.overlap)
        XCTAssertLessThanOrEqual(short.overlap / short.incomingRate, 4 * 4 * 60 / out.bpm + 0.5)
        XCTAssertEqual(planner.newerMix.plansMade, 2)
    }

    func testAPairIsPlannedOnceWhileItPlaysOn() throws {
        let (planner, out, into) = try makePlanner()
        planner.mixesLikeComputers = { true }
        func ask(_ position: Double) -> TransitionSpec? {
            planner.transitionSpec(for: context(first, second, at: position, out.duration, into.duration))
        }
        let spec = try XCTUnwrap(ask(30))
        var position = 30.0
        while position < spec.startTime { XCTAssertEqual(ask(position), spec); position += 0.25 }
        XCTAssertEqual(planner.newerMix.plansMade, 1)

        // Its start went by unplayed: planned again, from here, or not at all.
        let later = ask(spec.startTime + 1.2)
        XCTAssertEqual(planner.newerMix.plansMade, 2)
        if let later { XCTAssertGreaterThanOrEqual(later.startTime, spec.startTime + 1.2 + AutomixNewerMix.lead - 0.001) }

        // A seek, back or ahead, is planned from where it lands.
        XCTAssertEqual(ask(60), spec)
        XCTAssertEqual(planner.newerMix.plansMade, 3)
    }

    func testSpeechAPerformanceAndAnAlbumAreLeftWhole() throws {
        let (planner, out, into) = try makePlanner()
        planner.mixesLikeComputers = { true }
        let spoken = Song(videoId: "shSong00010", title: "Episode 10", artist: "SoundHelix")
        XCTAssertNil(planner.transitionSpec(for: context(first, spoken, at: 30, out.duration, into.duration)))
        XCTAssertEqual(planner.pairStatus?.reason, "blocked-speech-or-live")
        XCTAssertNil(planner.transitionSpec(for: context(first, second, at: 5, 40, into.duration)), "too short to mix")

        planner.mixesAlbums = { false }
        func track(_ song: Song) -> Song {
            Song(videoId: song.videoId, title: song.title, artist: song.artist, albumId: "MPREb_one", albumName: "Album", queueTier: .context)
        }
        XCTAssertNil(planner.transitionSpec(for: context(track(first), track(second), at: 30, out.duration, into.duration)))
    }

    /// Nothing measured yet: still a mix, as on PC and TV, but not one the scrubber may show.
    func testAPairNotYetMeasuredGetsAPlainFade() throws {
        let analyzer = RecordedAnalyses()
        let planner = AutomixTransitionPlanner { analyzer }
        planner.mixesLikeComputers = { true }
        let spec = try XCTUnwrap(planner.transitionSpec(for: context(first, second, at: 30, 200, 180)))
        XCTAssertFalse(spec.markerVisible)
        XCTAssertEqual(spec.incomingRate, 1)
        XCTAssertGreaterThan(spec.startTime, 150)
        XCTAssertLessThanOrEqual(spec.startTime + spec.overlap, 200.001)
    }
}

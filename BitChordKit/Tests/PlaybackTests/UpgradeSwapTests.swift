import AVFoundation
import XCTest
@testable import Playback

/// A quality upgrade's swap moves the track onto another copy of the same recording while it plays
/// (``AudioPlayerEngine/replaceCurrent(with:ifNotReady:)``). Where the copy stands when the crossover begins is
/// the whole of whether the listener hears a moment twice (behind the playhead) or misses one (ahead).
@MainActor
final class UpgradeSwapTests: EngineTestCase {
    /// Plays a track, swaps another copy of it in, and answers how that copy stood against the
    /// playing one as the crossover began.
    private func swap(copyHasTap: Bool) async throws -> (skew: TimeInterval, inStep: Bool) {
        let current = try tone(20, frequency: 440, name: "swap-current-\(copyHasTap)")
        let better = PlayableItem.file(try ToneFile.tone(20, frequency: 660, in: directory, name: "swap-better-\(copyHasTap)"),
                                       id: "swap-better-\(copyHasTap)")
        let h = harness(queue: [current])
        h.engine.load(current, playWhenReady: true)
        await waitUntil("playing", timeout: 10) { h.engine.isPlaying && h.engine.position > 0.5 }
        // A lossless copy runs with no processing tap where the lossy one has one, so the two decks
        // take different times to sound once told to play.
        let standby: PlaybackDeckID = h.engine.activeDeckID == .a ? .b : .a
        h.processors[standby]?.alters = copyHasTap

        h.engine.replaceCurrent(with: better)
        await waitUntil("the copy is swapped in", timeout: 20) { h.engine.currentItem?.id == better.id }
        return try XCTUnwrap(h.engine.lastSwap, "the swap cut over instead of crossing over")
    }

    func testTheCopyIsStartedInStepWithThePlayingOneWhenItHasNoTap() async throws {
        let landed = try await swap(copyHasTap: false)
        XCTAssertTrue(landed.inStep, "the copy was started by the host clock")
        XCTAssertEqual(landed.skew, 0, accuracy: 0.04, "the copy began \(Int(landed.skew * 1_000)) ms off the playhead (negative: a repeat)")
    }

    func testTheCopyIsStartedInStepWithThePlayingOneWhenItHasATap() async throws {
        let landed = try await swap(copyHasTap: true)
        XCTAssertTrue(landed.inStep, "the copy was started by the host clock")
        XCTAssertEqual(landed.skew, 0, accuracy: 0.04, "the copy began \(Int(landed.skew * 1_000)) ms off the playhead (negative: a repeat)")
    }

    /// A copy whose server never answers must not hold the standby deck, and every crossfade with
    /// it, past the swap's deadline: the open counts against it and the playing copy carries on.
    /// (From maanya145/BitChord-iOS 1.3.)
    func testACopyThatNeverOpensIsDroppedAtTheDeadlineAndThePlayingCopyCarriesOn() async throws {
        let current = try tone(30, frequency: 440, name: "swap-stalled-current")
        let url = try XCTUnwrap(current.fileURL)
        // Deaf to cancellation, as an AVFoundation load can be.
        let stalled = PlayableItem(id: "swap-stalled-copy", title: "Stalled copy", artist: "Test Artist", duration: 30,
                                   source: .asset {
                                       await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                                           DispatchQueue.global().asyncAfter(deadline: .now() + 25) { done.resume() }
                                       }
                                       return AVURLAsset(url: url)
                                   })
        let h = harness(queue: [current])
        h.engine.load(current, playWhenReady: true)
        await waitUntil("playing", timeout: 10) { h.engine.isPlaying && h.engine.position > 0.5 }
        let before = h.engine.position

        h.engine.replaceCurrent(with: stalled, ifNotReady: .keepPlaying)
        XCTAssertTrue(h.engine.transitionsSuspended, "the swap holds the standby deck while the copy opens")
        await waitUntil("the swap gives up", timeout: 12) { !h.engine.transitionsSuspended }

        XCTAssertEqual(h.engine.currentItem?.id, current.id, "it cut over to a copy that never opened")
        XCTAssertTrue(h.engine.isPlaying)
        XCTAssertGreaterThan(h.engine.position, before + 5, "the playing copy carried on while the other opened")
    }

    /// Puts `item` on the standby deck and starts it, as the next swap or an armed crossfade would.
    private func reuse(_ deck: PlaybackDeck, for entry: DeckEntry) {
        deck.volume = 0.5
        deck.setCurrent(entry, at: 0)
        deck.play()
    }

    /// A swap dropped before its task ran at all used to run its first lines anyway, and emptied the
    /// deck it no longer owned.
    func testASwapDroppedBeforeItBeganLeavesTheStandbyDeckAlone() async throws {
        let current = try tone(20, frequency: 440, name: "drop-early-current")
        let better = try tone(20, frequency: 660, name: "drop-early-better")
        let next = try tone(20, frequency: 550, name: "drop-early-next")
        let h = harness(queue: [current])
        h.engine.load(current, playWhenReady: true)
        await waitUntil("playing", timeout: 10) { h.engine.isPlaying && h.engine.position > 0.5 }
        let deck = h.engine.standby
        let entry = try await h.engine.makeEntry(for: next, on: deck)

        h.engine.replaceCurrent(with: better)
        h.engine.cancelSwap()
        reuse(deck, for: entry)
        await pause(for: 0.3)

        XCTAssertTrue(deck.current === entry, "the dropped swap emptied the deck")
        XCTAssertEqual(deck.volume, 0.5, "the dropped swap turned the deck down")
        XCTAssertTrue(deck.wantsToPlay)
    }

    /// The same mid-crossover: the dropped swap resumes from its wait after the deck has been given
    /// something else to play, and used to pause it.
    func testASwapDroppedDuringTheCrossoverDoesNotPauseWhatTheDeckPlaysNext() async throws {
        let current = try tone(20, frequency: 440, name: "drop-late-current")
        let better = try tone(20, frequency: 660, name: "drop-late-better")
        let next = try tone(20, frequency: 550, name: "drop-late-next")
        let h = harness(queue: [current])
        h.engine.load(current, playWhenReady: true)
        await waitUntil("playing", timeout: 10) { h.engine.isPlaying && h.engine.position > 0.5 }
        let session = h.engine.active
        let deck = h.engine.standby
        let entry = try await h.engine.makeEntry(for: next, on: deck)

        h.engine.replaceCurrent(with: better)
        let deadline = Date().addingTimeInterval(15)
        while !(deck.volume > 0 && deck.volume < 1 && deck.isPlaying), Date() < deadline {
            try await Task.sleep(for: .milliseconds(2))
        }
        XCTAssertTrue(deck.volume > 0 && deck.volume < 1, "never caught the crossover under way")
        h.engine.cancelSwap()
        reuse(deck, for: entry)
        session.volume = 0.7
        await pause(for: 0.3)

        XCTAssertTrue(deck.wantsToPlay, "the dropped swap paused the deck's next item")
        XCTAssertTrue(deck.current === entry)
        XCTAssertEqual(session.volume, 0.7, "the dropped swap reset the playing deck's gain")
        XCTAssertTrue(deck.player.automaticallyWaitsToMinimizeStalling)
    }

    func testNeitherDeckHandsAPictureToAnAirPlayScreen() {
        let h = harness()
        XCTAssertFalse(h.engine.active.player.allowsExternalPlayback)
        XCTAssertFalse(h.engine.standby.player.allowsExternalPlayback)
    }
}

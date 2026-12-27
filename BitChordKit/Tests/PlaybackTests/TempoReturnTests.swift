import AVFoundation
import XCTest
@testable import Playback

/// Undoing an Automix blend's tempo match: the incoming song goes back to its own tempo without
/// the listener losing audio.
///
/// On the phone (1.11.137, 2026-12-20) each rate change of a playing deck cost about 50 ms, and the
/// ease back made seventeen in four seconds: the song stuttered and its seconds stood still after
/// every blend played off tempo, and only after those.
@MainActor
final class TempoReturnTests: EngineTestCase {
    /// Seconds of audio lost when `change` takes a deck playing at 1.1 back to 1, within a second.
    private func lost(on player: AVPlayer, _ change: (Float) -> Void) async -> TimeInterval {
        player.playImmediately(atRate: 1.1)
        await pause(for: 1)
        let media = player.currentTime().seconds
        let start = ProcessInfo.processInfo.systemUptime
        await pause(for: 1)
        let changed = ProcessInfo.processInfo.systemUptime
        change(1)
        await pause(for: 1)
        let end = ProcessInfo.processInfo.systemUptime
        return (changed - start) * 1.1 + (end - changed) - (player.currentTime().seconds - media)
    }

    func testOneRateChangeCostsAPlayingDeckAlmostNothing() async throws {
        let item = try tone(20, name: "tempo-cost")
        let h = harness(queue: [item])
        h.engine.load(item, playWhenReady: true)
        await waitUntil("playing") { h.engine.isPlaying && h.engine.position > 0.3 }
        let player = h.engine.deck(h.engine.activeDeckID).player
        let once = await lost(on: player) { player.playImmediately(atRate: $0) }
        XCTAssertLessThan(once, 0.1)
    }

    /// The song's own tempo comes back once: every change is a moment the song stops.
    func testAfterABlendTheTempoIsSetBackOnce() async throws {
        let first = try tone(5, name: "tempo-return-1")
        let second = try tone(14, frequency: 550, name: "tempo-return-2")
        let h = harness(queue: [first, second])
        let planner = FixedPlanner(spec: TransitionSpec(startTime: 2.5, overlap: 1.5, incomingCueTime: 1, incomingRate: 1.1))
        h.engine.transitionPlanner = planner
        h.engine.automixEnabled = true
        h.engine.load(first, playWhenReady: true)
        await waitUntil("fading", timeout: 8) { h.engine.crossfade.phase == .fading }
        let player = h.engine.deck(h.engine.activeDeckID).player
        var rates: [Float] = []
        let end = Date().addingTimeInterval(7)
        while Date() < end {
            let rate = player.rate
            if rate > 0, rate != rates.last { rates.append(rate) }
            await pause(for: 0.01)
        }
        XCTAssertFalse(h.engine.isTransitioning)
        XCTAssertEqual(player.rate, 1, accuracy: 0.001)
        XCTAssertEqual(rates, [1.1, 1], "one change, straight to the song's own tempo")
        let glitches = h.engine.deck(h.engine.activeDeckID).recentGlitches
        XCTAssertEqual(glitches, [], "nothing lost on the way back")
        withExtendedLifetime(planner) {}
    }
}

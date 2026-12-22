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
    /// Seconds of audio lost while `changes` run on a deck playing at 1.1, and in the second after.
    private func lost(on player: AVPlayer, steps: Int, over length: TimeInterval, _ change: (Float) -> Void) async -> TimeInterval {
        player.playImmediately(atRate: 1.1)
        await pause(for: 1)
        var rate = 1.1
        var expected: TimeInterval = 0
        let media = player.currentTime().seconds
        var last = ProcessInfo.processInfo.systemUptime
        func tally() {
            let now = ProcessInfo.processInfo.systemUptime
            expected += (now - last) * rate
            last = now
        }
        for step in 0..<steps {
            await pause(for: length / Double(steps))
            tally()
            rate = 1.1 - 0.1 * Double(step + 1) / Double(steps)
            change(Float(rate))
        }
        await pause(for: 1)
        tally()
        return expected - (player.currentTime().seconds - media)
    }

    func testWhatARateChangeCostsAPlayingDeck() async throws {
        executionTimeAllowance = 180
        let item = try tone(90, name: "tempo-cost")
        let h = harness(queue: [item])
        h.engine.load(item, playWhenReady: true)
        await waitUntil("playing") { h.engine.isPlaying && h.engine.position > 0.3 }
        let player = h.engine.deck(h.engine.activeDeckID).player

        var figures: [String] = []
        func measure(_ name: String, steps: Int, waits: Bool = true, _ change: (Float) -> Void) async -> TimeInterval {
            player.automaticallyWaitsToMinimizeStalling = waits
            let seconds = await lost(on: player, steps: steps, over: steps == 1 ? 1 : 4, change)
            figures.append("\(name) \(Int((seconds * 1_000).rounded())) ms")
            return seconds
        }
        _ = await measure("no change", steps: 1) { _ in player.defaultRate = 1 }
        _ = await measure("16 × playImmediately", steps: 16) { player.playImmediately(atRate: $0) }
        _ = await measure("16 × rate, waiting", steps: 16) { player.rate = $0 }
        _ = await measure("16 × rate, not waiting", steps: 16, waits: false) { player.rate = $0 }
        _ = await measure("16 × setRate, not waiting", steps: 16, waits: false) {
            player.setRate($0, time: .invalid, atHostTime: .invalid)
        }
        _ = await measure("1 × rate, not waiting", steps: 1, waits: false) { player.rate = $0 }
        let once = await measure("1 × playImmediately", steps: 1) { player.playImmediately(atRate: $0) }
        XCTAssertLessThan(once, 0.1, figures.joined(separator: ", "))
        // Said on every run, so the figures can be read without a failure.
        XCTContext.runActivity(named: "lost: " + figures.joined(separator: ", ")) { _ in }
        print("TEMPO-COST " + figures.joined(separator: ", "))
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
        let watching = player.observe(\.rate, options: [.new]) { _, change in
            guard let rate = change.newValue else { return }
            MainActor.assumeIsolated { rates.append(rate) }
        }
        await waitUntil("the fade over", timeout: 6) { !h.engine.isTransitioning }
        await pause(for: 5)
        watching.invalidate()
        XCTAssertEqual(player.rate, 1, accuracy: 0.001)
        XCTAssertEqual(rates.filter { abs($0 - 1.1) > 0.001 }, [1], "one change, straight to the song's own tempo")
        let glitches = h.engine.deck(h.engine.activeDeckID).recentGlitches
        XCTAssertEqual(glitches, [], "nothing lost on the way back")
        withExtendedLifetime(planner) {}
    }
}

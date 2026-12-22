import AudioDSP
import XCTest
@testable import BitChord

/// What the label above the karaoke slider says, and how the separation keeps ahead of the music.
@MainActor
final class KaraokeVoiceStateTests: XCTestCase {
    private func state(ready: Bool? = nil, _ fallback: KaraokeVoiceState.VocalFallback? = nil, offCentre: Bool = true,
                       hold: KaraokeVoiceState.Hold? = nil, waiting: Bool = false) -> KaraokeVoiceState {
        .current(ready: ready, fallback: fallback, offCentre: offCentre, hold: hold, waiting: waiting, highQuality: true)
    }

    func testTheLabelNamesTheEngineReallyPlaying() {
        XCTAssertEqual(state(), .preparing(highQuality: true))
        XCTAssertEqual(state(waiting: true), .waitingForSong)
        XCTAssertEqual(state(ready: true, .notYet), .preparing(highQuality: true), "separated, but not in step yet: the instant voice plays")
        XCTAssertEqual(state(ready: true, .playing), .separated(highQuality: true))
        XCTAssertEqual(state(ready: false, .playing), .separated(highQuality: false), "this part came from the built-in model")
        XCTAssertEqual(state(ready: true, .speed), .held(.speed))
        XCTAssertEqual(state(ready: true, nil, offCentre: false), .separated(highQuality: true), "at the centre it is ready to play")
        XCTAssertEqual(state(hold: .heat), .held(.heat))
        XCTAssertEqual(state(ready: true, .playing, hold: .heat), .separated(highQuality: true), "what is separated plays on")
        XCTAssertTrue(state().isWorking)
        XCTAssertFalse(state(ready: true, .playing).isWorking)
    }

    func testEveryStateHasItsWords() {
        let states: [KaraokeVoiceState] = [.instant, .preparing(highQuality: true), .preparing(highQuality: false), .waitingForSong,
                                           .separated(highQuality: true), .separated(highQuality: false),
                                           .held(.heat), .held(.memory), .held(.speed), .held(.failed)]
        for language in ["en", "it"] {
            LanguageBundle.override = language
            defer { LanguageBundle.override = nil }
            var seen = Set<String>()
            for state in states {
                let label = KaraokeVoiceLabel(voice: state)
                XCTAssertFalse(label.title.contains("karaoke_"), "\(language): \(label.title)")
                XCTAssertFalse(label.detail?.contains("karaoke_") ?? false, "\(language): \(label.detail ?? "")")
                XCTAssertTrue(seen.insert(label.title + (label.detail ?? "")).inserted, "\(state) reads like another state")
            }
        }
    }

    /// The first windows of the 1.11.142 log: 4 s of work for 6 s of song. Started at the playhead,
    /// the voice kept arriving after a third of it had gone by; started where the playhead will be,
    /// it is there from the first window on.
    func testTheVoiceStaysAheadFromTheFirstWindow() {
        let song = VocalStemBuffer(sampleRate: 100, frameCount: 20_000)
        var pace = KaraokePace(quality: .high)
        var now = 22.0
        var heard = 0.0
        for window in 0..<8 {
            guard let start = KaraokeStemJob.nextWindow(in: song, playhead: now, lead: pace.expected) else { return XCTFail("nothing left") }
            let wall = window < 2 ? 4.2 : 3.4
            // What plays while the window is made.
            for tenth in 0..<Int(wall * 10) where song.covers(Int((now + Double(tenth) / 10) * 100), count: 1) { heard += 0.1 }
            now += wall
            let silence = [Float](repeating: 0, count: 600)
            XCTAssertEqual(song.store(from: Int(start * 100), left: silence, right: silence), 6)
            let ready = Double(song.readyEnd(from: Int(now * 100))) / 100
            XCTAssertFalse(pace.tookTooLong(wall, window: 6, reserve: ready - now))
        }
        XCTAssertEqual(heard, now - 22 - 4.2, accuracy: 0.6, "without a gap after the first window")
    }

    func testPassedOverPartsAreFilledInLast() {
        let song = VocalStemBuffer(sampleRate: 100, frameCount: 1_000)
        let silence = [Float](repeating: 0, count: 600)
        _ = song.store(from: 400, left: silence, right: silence)
        XCTAssertEqual(KaraokeStemJob.nextWindow(in: song, playhead: 1, lead: 4), 1)
        XCTAssertEqual(KaraokeStemJob.nextWindow(in: song, playhead: 5, lead: 4), 0)
        _ = song.store(from: 0, left: silence, right: silence)
        XCTAssertNil(KaraokeStemJob.nextWindow(in: song, playhead: 1, lead: 4))
    }

    func testTheHighQualityModelGivesWayOnlyWhenOvertaken() {
        var pace = KaraokePace(quality: .high)
        XCTAssertFalse(pace.tookTooLong(4.22, window: 6, reserve: 2))
        XCTAssertFalse(pace.tookTooLong(4.11, window: 6, reserve: 4), "slower than usual, still faster than the music")
        XCTAssertFalse(pace.tookTooLong(75, window: 6, reserve: 2), "one window the app was suspended in")
        XCTAssertEqual(pace.expected, 6)
        XCTAssertFalse(pace.tookTooLong(3.3, window: 6, reserve: 2))
        XCTAssertFalse(pace.tookTooLong(7, window: 6, reserve: 60))
        XCTAssertFalse(pace.tookTooLong(7, window: 6, reserve: 59), "a minute in reserve")
        XCTAssertTrue(pace.tookTooLong(7, window: 6, reserve: 8))
    }
}

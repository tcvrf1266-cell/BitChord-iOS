import XCTest
@testable import AudioDSP

/// Karaoke: the on/off switch and the balance slider (centre = the song as it is).
final class VocalReducerTests: XCTestCase {

    private let sampleRate = 44_100.0
    private let frames = 44_100

    /// A centred 1 kHz tone (the voice band, same in both channels) plus an anti-phase 3 kHz tone
    /// (left = −right: pure side, the band spread across the image).
    private func song() -> [Float] {
        var samples = [Float](repeating: 0, count: frames * 2)
        for frame in 0..<frames {
            let t = Double(frame) / sampleRate
            let voice = Float(0.4 * sin(2 * .pi * 1_000 * t))
            let side = Float(0.3 * sin(2 * .pi * 3_000 * t))
            samples[frame * 2] = voice + side
            samples[frame * 2 + 1] = voice - side
        }
        return samples
    }

    /// Amplitudes of the centred voice and of the side tone, measured past the ramp.
    private func levels(_ samples: [Float]) -> (voice: Double, side: Double) {
        let settle = Int(sampleRate * 0.4)
        var mid = [Float](repeating: 0, count: frames)
        var side = [Float](repeating: 0, count: frames)
        for frame in 0..<frames {
            mid[frame] = (samples[frame * 2] + samples[frame * 2 + 1]) / 2
            side[frame] = (samples[frame * 2] - samples[frame * 2 + 1]) / 2
        }
        return (DSPTestSignals.amplitude(of: mid, channel: 0, channelCount: 1, hz: 1_000, sampleRate: sampleRate, settleFrames: settle),
                DSPTestSignals.amplitude(of: side, channel: 0, channelCount: 1, hz: 3_000, sampleRate: sampleRate, settleFrames: settle))
    }

    private func run(balance: Float = 0, switchOn: Bool = false) -> [Float] {
        let reducer = VocalReducer()
        reducer.isEnabled = switchOn
        reducer.configure(sampleRate: sampleRate, channelCount: 2)
        reducer.flush()
        // Moved after configure, so the ramp is part of what is measured (and settles).
        reducer.balance = balance
        return DSPTestSignals.run(reducer, song(), sampleRate: sampleRate, configure: false)
    }

    private func assertGains(_ balance: Float, _ voice: Float, _ band: Float, line: UInt = #line) {
        let gains = VocalReducer.gains(balance: balance)
        XCTAssertEqual(gains.voice, voice, accuracy: 1e-6, line: line)
        XCTAssertEqual(gains.band, band, accuracy: 1e-6, line: line)
    }

    func testTheSliderMapsToTwoGainsThatMeetAtTheCentre() {
        assertGains(0, 1, 1)
        assertGains(1, 1, 0)
        assertGains(-1, 0, 1)
        assertGains(0.25, 1, 0.75)
        assertGains(-0.5, 0.5, 1)
        assertGains(3, 1, 0)
        assertGains(.nan, 1, 1)
        let reducer = VocalReducer()
        reducer.balance = -7
        XCTAssertEqual(reducer.balance, -1)
    }

    func testAtTheCentreTheSongPassesUntouched() {
        let input = song()
        let reducer = VocalReducer()
        let output = DSPTestSignals.run(reducer, input, sampleRate: sampleRate)
        XCTAssertEqual(output, input)
        XCTAssertFalse(reducer.isActive)
    }

    func testAtTheTopOnlyTheVoiceIsLeft() {
        let before = levels(song())
        let after = levels(run(balance: 1))
        XCTAssertLessThan(after.side, before.side * 0.001, "the band panned wide goes to nothing")
        XCTAssertEqual(after.voice, before.voice, accuracy: before.voice * 0.05, "the centred voice stays")
    }

    func testAtTheBottomTheVoiceGoesAndTheBandStays() {
        let before = levels(song())
        let after = levels(run(balance: -1))
        XCTAssertLessThan(after.voice, before.voice * 0.1, "the centred voice band is taken out")
        XCTAssertEqual(after.side, before.side, accuracy: before.side * 0.001, "the sides are untouched")
    }

    func testHalfWayIsHalfLevel() {
        let before = levels(song())
        let up = levels(run(balance: 0.5))
        XCTAssertEqual(up.side, before.side * 0.5, accuracy: before.side * 0.01)
        let down = levels(run(balance: -0.5))
        XCTAssertEqual(down.voice, before.voice * 0.5, accuracy: before.voice * 0.06)
    }

    func testTheOldSwitchStillTurnsTheVoiceDownAndTheSliderWins() {
        let before = levels(song())
        let switched = levels(run(switchOn: true))
        XCTAssertEqual(switched.voice, before.voice * Double(1 - VocalReducer.reduction), accuracy: before.voice * 0.06)
        XCTAssertEqual(switched.side, before.side, accuracy: before.side * 0.001)
        let both = levels(run(balance: 1, switchOn: true))
        XCTAssertLessThan(both.side, before.side * 0.001)
        XCTAssertEqual(both.voice, before.voice, accuracy: before.voice * 0.05)
    }

    /// The voice band is taken out of the centre by subtraction, not passed through a band-pass:
    /// a band-pass shifts the voice's phase, and subtracting a shifted copy leaves much of the voice
    /// behind (at 3 kHz over half of it), heard as the voice twice.
    func testACentredVoiceAcrossTheBandIsTakenOutAtTheBottom() {
        for hz in [500.0, 1_000, 2_000, 3_000] {
            var input = [Float](repeating: 0, count: frames * 2)
            for frame in 0..<frames {
                let value = Float(0.4 * sin(2 * .pi * hz * Double(frame) / sampleRate))
                input[frame * 2] = value
                input[frame * 2 + 1] = value
            }
            let reducer = VocalReducer()
            reducer.configure(sampleRate: sampleRate, channelCount: 2)
            reducer.balance = -1
            let output = DSPTestSignals.run(reducer, input, sampleRate: sampleRate, configure: false)
            let settle = Int(sampleRate * 0.4)
            let before = DSPTestSignals.amplitude(of: input, channel: 0, channelCount: 2, hz: hz, sampleRate: sampleRate, settleFrames: settle)
            let after = DSPTestSignals.amplitude(of: output, channel: 0, channelCount: 2, hz: hz, sampleRate: sampleRate, settleFrames: settle)
            XCTAssertLessThan(after, before * 0.25, "a centred voice at \(Int(hz)) Hz is taken out")
        }
    }
}

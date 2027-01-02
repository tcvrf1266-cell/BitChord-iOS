import XCTest
@testable import Automix

/// open-unmix vocal presence: the fixed-width input, the band reduction, and the model itself.
final class VocalTrackerTests: XCTestCase {

    func testShorterSpectrogramsArePaddedPerBinNotAppended() {
        let bins = 3
        let frames = 2
        // Channel-major, bin-major values 1...12 for 2 channels × 3 bins × 2 frames.
        let values = (1...12).map(Float.init)
        var buffer = [Float](repeating: -1, count: 2 * bins * VocalTracker.fixedFrames)
        buffer.withUnsafeMutableBufferPointer { VocalTracker.fillFixedFrames($0, values: values, bins: bins, frames: frames) }
        for row in 0..<(2 * bins) {
            XCTAssertEqual(buffer[row * VocalTracker.fixedFrames], values[row * frames])
            XCTAssertEqual(buffer[row * VocalTracker.fixedFrames + 1], values[row * frames + 1])
            XCTAssertEqual(buffer[row * VocalTracker.fixedFrames + 2], 0, "padding, not the next bin")
            XCTAssertEqual(buffer[row * VocalTracker.fixedFrames + VocalTracker.fixedFrames - 1], 0)
        }
    }

    func testTheCurveIsTheBandAveragedMaskOverRealFramesOnly() {
        let bins = VocalSpectrogram.bins
        let size = 2 * bins * VocalTracker.fixedFrames
        var mix = [Float](repeating: 1, count: size)
        var target = [Float](repeating: 0.25, count: size)
        // Frame 1: the target exceeds the mix, which clamps to 1; frame 2: a silent mix is skipped.
        for channel in 0..<2 {
            for bin in 0..<bins {
                let row = (channel * bins + bin) * VocalTracker.fixedFrames
                target[row + 1] = 3
                mix[row + 2] = 0
            }
        }
        let curve = mix.withUnsafeBufferPointer { mixPointer in
            target.withUnsafeBufferPointer { targetPointer in
                VocalTracker.reduceToBandCurve(mix: mixPointer, target: targetPointer, bins: bins, usableFrames: 3)
            }
        }
        XCTAssertEqual(curve.count, 3, "only the frames that carry audio")
        XCTAssertEqual(curve[0], 0.25, accuracy: 1e-6)
        XCTAssertEqual(curve[1], 1, accuracy: 1e-6)
        XCTAssertEqual(curve[2], 0, "no measurable mix, no vocal")
    }

    func testTheVoiceCurveIsTheVoicesLoudnessBesideTheSongs() {
        let bins = VocalSpectrogram.bins
        let size = 2 * bins * VocalTracker.fixedFrames
        let mix = [Float](repeating: 1, count: size)
        var target = [Float](repeating: 0, count: size)
        // 8 dB under the song, level with it, 20 dB under, and a voice where the song is silent.
        let voices: [Float] = [0.3981072, 2, 0.1, 1]
        for row in 0..<(2 * bins) {
            for (frame, voice) in voices.enumerated() { target[row * VocalTracker.fixedFrames + frame] = voice }
        }
        let curve = mix.withUnsafeBufferPointer { mixPointer in
            target.withUnsafeBufferPointer { targetPointer in
                VocalTracker.voiceCurve(mix: mixPointer, target: targetPointer, bins: bins, levels: [52, 52, 52, 5])
            }
        }
        XCTAssertEqual(curve.count, 4)
        XCTAssertEqual(curve[0], 0.5, accuracy: 1e-4)
        XCTAssertEqual(curve[1], Float(0.5 + 8.0 / 24), accuracy: 1e-4, "no louder than the song")
        XCTAssertEqual(curve[2], 0, accuracy: 1e-4)
        XCTAssertEqual(curve[3], 0, "47 dB under the loud frames is silence")
    }

    func testEveryStretchReachesTheModelAtTheSameLevel() {
        let bins = VocalSpectrogram.bins
        let frames = 400
        // 20 dB up half way through; then the same with the first half 80 dB down.
        func level(_ quiet: Float) -> [Double] {
            var song = VocalSpectrogram.Spectrogram(
                values: (0..<(2 * bins * frames)).map { $0 % frames < 200 ? quiet : 1 }, frames: frames, bins: bins)
            VocalTracker.evenOut(&song, levels: VocalTracker.levels(song))
            return VocalTracker.levels(song)
        }
        let soft = level(0.1)
        XCTAssertEqual(soft[20], VocalTracker.modelLevel, accuracy: 0.1)
        XCTAssertEqual(soft[380], VocalTracker.modelLevel, accuracy: 0.1)
        let silent = level(0.0001)
        XCTAssertEqual(silent[20], 10 * log10(Double(2 * bins)) - 80 + VocalTracker.mostGain, accuracy: 0.1, "silence is not raised into a song")
        XCTAssertEqual(silent[380], VocalTracker.modelLevel, accuracy: 0.1)
    }

    func testASoftSongIsHeardLikeALoudOne() throws {
        let rate = 44_100.0
        let tracker = VocalTracker(threads: { 2 })
        let (_, mix) = voiceOverDrums(seconds: 20, rate: rate)
        let soft = mix.map { $0 * 0.05 }
        let loud = try XCTUnwrap(tracker.listen(left: mix, right: mix, sampleRate: rate))
        let quiet = try XCTUnwrap(tracker.listen(left: soft, right: soft, sampleRate: rate))
        tracker.release()
        XCTAssertEqual(loud.voice.count, loud.mask.count)
        XCTAssertTrue(loud.voice.allSatisfy { (0...1).contains($0) })
        let apart = zip(loud.voice, quiet.voice).map { abs($0 - $1) }.reduce(0, +) / Float(loud.voice.count)
        XCTAssertLessThan(apart, 0.05, "26 dB down")
    }

    func testTheLogLineGivesTheSungTimeByBothReadings() {
        let voice = CurveWindow(startTime: 180, frameRate: 10, values: [Float](repeating: 0.6, count: 200))
        let mask = CurveWindow(startTime: 180, frameRate: 10, values: [Float](repeating: 0.6, count: 50) + [Float](repeating: 0.3, count: 150))
        XCTAssertEqual(
            TrackAnalyzer.voiceLine("abc", voice: voice, mask: mask),
            "voice abc: 180-200 s, sung 20.0 s (5.0 s by the mask)")
    }

    /// A sung-sounding line (a harmonic stack with vibrato), two seconds on and one off, over a kit.
    private func voiceOverDrums(seconds: Double, rate: Double) -> (voice: [Float], mix: [Float]) {
        var voice = [Float](repeating: 0, count: Int(seconds * rate))
        let notes = [220.0, 247, 262, 294, 330, 294, 262]
        var time = 0.5
        var note = 0
        while time < seconds - 2 {
            SyntheticAudio.addTone(into: &voice, frequency: notes[note % notes.count], start: time, seconds: 2, sampleRate: rate, gain: 0.15, vibrato: 0.012, harmonics: 12)
            time += 3
            note += 1
        }
        let drums = SyntheticAudio.drumTrack(bpm: 120, seconds: seconds, sampleRate: rate)
        return (voice, zip(voice, drums).map { $0 + $1 * 0.6 })
    }

    func testTheShippedModelHearsWhenTheVoiceIsThere() throws {
        let rate = 44_100.0
        let tracker = VocalTracker(threads: { 2 })
        XCTAssertTrue(tracker.isAvailable)
        let (voice, mix) = voiceOverDrums(seconds: 20, rate: rate)

        let curve = try XCTUnwrap(tracker.track(left: mix, right: mix, sampleRate: rate))
        XCTAssertEqual(curve.count, VocalSpectrogram.compute(left: mix, right: mix)?.frames)
        XCTAssertTrue(curve.allSatisfy { (0...1).contains($0) })

        var singing: [Float] = []
        var gaps: [Float] = []
        for (index, value) in curve.enumerated() {
            let time = Double(index) / VocalSpectrogram.frameRate
            guard time > 0.5 && time < 18.5 else { continue }
            let phase = (time - 0.5).truncatingRemainder(dividingBy: 3)
            if phase > 0.2 && phase < 1.8 { singing.append(value) } else if phase > 2.2 && phase < 2.8 { gaps.append(value) }
        }
        let singingMean = singing.reduce(0, +) / Float(singing.count)
        let gapMean = gaps.reduce(0, +) / Float(gaps.count)
        XCTAssertGreaterThan(singingMean, gapMean + 0.1, "vocal presence follows the line")

        let alone = try XCTUnwrap(tracker.track(left: voice, right: voice, sampleRate: rate))
        XCTAssertGreaterThan(Double(alone.max() ?? 0), TransitionPolicy.vocalActiveThreshold, "an unaccompanied line reads as singing")
        tracker.release()
    }

    func testWindowsWiderThanTheModelAreRefusedAndMissingModelsAnswerNil() {
        let rate = 44_100.0
        let tooLong = [Float](repeating: 0.01, count: Int(25 * rate))
        XCTAssertNil(VocalTracker(threads: { 1 }).track(left: tooLong, right: tooLong, sampleRate: rate))
        let missing = VocalTracker(modelURL: nil, threads: { 1 })
        XCTAssertFalse(missing.isAvailable)
        let short = [Float](repeating: 0.01, count: Int(5 * rate))
        XCTAssertNil(missing.track(left: short, right: short, sampleRate: rate))
    }
}

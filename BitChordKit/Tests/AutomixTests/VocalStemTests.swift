import XCTest
@testable import Automix

/// The karaoke "Rapido" engine's voice stem: the masked STFT resynthesis and the window stitching.
final class VocalStemTests: XCTestCase {

    private let rate = VocalSpectrogram.sampleRate

    private func signal(seconds: Double, hz: Double, phase: Double = 0) -> [Float] {
        (0..<Int(seconds * rate)).map { Float(0.5 * sin(2 * .pi * hz * Double($0) / rate + phase)) }
    }

    private func frames(_ count: Int) -> Int { count / VocalSpectrogram.hop + 1 }

    private func uniformMask(_ value: Float, frames: Int) -> [Float] {
        [Float](repeating: value, count: 2 * VocalSpectrogram.bins * frames)
    }

    func testAMaskOfOnesGivesTheSongBack() throws {
        let left = signal(seconds: 1, hz: 440)
        let right = signal(seconds: 1, hz: 660, phase: 1)
        let n = frames(left.count)
        let voice = try XCTUnwrap(VocalStem.apply(left: left, right: right, mask: uniformMask(1, frames: n), stride: n))
        XCTAssertEqual(voice.left.count, left.count)
        for index in stride(from: 0, to: left.count, by: 97) {
            XCTAssertEqual(voice.left[index], left[index], accuracy: 1e-4)
            XCTAssertEqual(voice.right[index], right[index], accuracy: 1e-4)
        }
    }

    func testAMaskOfZerosIsSilence() throws {
        let left = signal(seconds: 0.5, hz: 440)
        let n = frames(left.count)
        let voice = try XCTUnwrap(VocalStem.apply(left: left, right: left, mask: uniformMask(0, frames: n), stride: n))
        XCTAssertEqual(voice.left.map(abs).max() ?? 1, 0, accuracy: 1e-6)
    }

    func testTheMaskKeepsOnlyTheBinsItLetsThrough() throws {
        // 300 Hz plus 3 kHz; a mask open only above 1 kHz keeps the 3 kHz tone alone.
        let low = signal(seconds: 1, hz: 300)
        let high = signal(seconds: 1, hz: 3_000)
        let mixed = zip(low, high).map { $0 + $1 }
        let n = frames(mixed.count)
        var mask = uniformMask(0, frames: n)
        let cut = Int(1_000 * Double(VocalSpectrogram.fftSize) / rate)
        for channel in 0..<2 {
            for bin in cut..<VocalSpectrogram.bins {
                for frame in 0..<n { mask[(channel * VocalSpectrogram.bins + bin) * n + frame] = 1 }
            }
        }
        let voice = try XCTUnwrap(VocalStem.apply(left: mixed, right: mixed, mask: mask, stride: n))
        let middle = (mixed.count / 4)..<(3 * mixed.count / 4)
        let error = middle.map { abs(voice.left[$0] - high[$0]) }.max() ?? 1
        XCTAssertLessThan(error, 0.01)
    }

    func testAMaskTooSmallForTheSongIsRefused() {
        let left = signal(seconds: 1, hz: 440)
        XCTAssertNil(VocalStem.apply(left: left, right: left, mask: uniformMask(1, frames: 10), stride: 10))
    }

    func testWindowsAreStitchedWithoutASeam() throws {
        // An identity "separation" per window: the stitched result must be the input, overlaps included.
        let left = (0..<10_000).map { Float(sin(Double($0) * 0.01)) }
        let right = left.map { -$0 }
        var calls = 0
        let stitched = try XCTUnwrap(VocalStem.separate(left: left, right: right, sampleRate: 1_000, window: 3, overlap: 0.5) { l, r in
            calls += 1
            return (l, r)
        })
        XCTAssertEqual(calls, 4)
        for index in 0..<left.count {
            XCTAssertEqual(stitched.left[index], left[index], accuracy: 1e-5)
            XCTAssertEqual(stitched.right[index], right[index], accuracy: 1e-5)
        }
        // A window that fails gives up on the stretch rather than leaving a hole.
        XCTAssertNil(VocalStem.separate(left: left, right: right, sampleRate: 1_000, window: 3, overlap: 0.5) { _, _ in nil })
    }

    /// The shipped model on a synthetic line over a drum kit, at 48 kHz so the resampling both ways
    /// is exercised: the stem is the song's length, follows the voice and leaves most of the kit.
    func testTheShippedModelSeparatesAVoiceFromADrumKit() throws {
        // The model in a debug build on a CI Mac: over a minute, and correctness is what is tested.
        executionTimeAllowance = 180
        let rate = 48_000.0
        let seconds = 30.0
        var voice = [Float](repeating: 0, count: Int(seconds * rate))
        let notes = [220.0, 247, 262, 294, 330, 294, 262]
        var time = 0.5
        var note = 0
        while time < seconds - 2 {
            SyntheticAudio.addTone(into: &voice, frequency: notes[note % notes.count], start: time, seconds: 2, sampleRate: rate,
                                   gain: 0.15, vibrato: 0.012, harmonics: 12)
            time += 3
            note += 1
        }
        let drums = SyntheticAudio.drumTrack(bpm: 120, seconds: seconds, sampleRate: rate).map { $0 * 0.6 }
        let mix = zip(voice, drums).map { $0 + $1 }

        let tracker = VocalTracker(threads: { 2 })
        let stem = try XCTUnwrap(VocalStem.separate(left: mix, right: mix, sampleRate: rate) { left, right in
            tracker.stem(left: left, right: right, sampleRate: rate)
        })
        tracker.release()
        XCTAssertEqual(stem.left.count, mix.count)

        func energy(_ a: [Float]) -> Double { a.reduce(0) { $0 + Double($1) * Double($1) } }
        let residualToVoice = energy(zip(stem.left, voice).map { $0 - $1 })
        let mixToVoice = energy(drums)
        // The stem is closer to the voice than the song is: separation, not a copy of the mix.
        XCTAssertLessThan(residualToVoice, mixToVoice * 0.5, "SDR gain over the mixture")
        XCTAssertTrue(stem.left.allSatisfy { $0.isFinite })
    }

    func testTheSoftMaskIsTheTargetOverTheMixClamped() {
        let mix: [Float] = [1, 2, 0, 4]
        let target: [Float] = [0.5, 3, 1, 1]
        let mask = mix.withUnsafeBufferPointer { m in target.withUnsafeBufferPointer { VocalStem.mask(mix: m, target: $0) } }
        XCTAssertEqual(mask, [0.5, 1, 0, 0.25])
    }

    func testTheKaraokeSeparatorTakesOneModelWidthAtATime() throws {
        let separator = KaraokeSeparator(threads: 2)
        defer { separator.release() }
        try XCTSkipUnless(separator.isConfigured, "no model runtime in this build")
        let rate = 48_000.0
        let long = [Float](repeating: 0, count: Int(rate * 23))
        XCTAssertNil(separator.voice(left: long, right: long, sampleRate: rate), "longer than the model's input")
        let tone = (0..<Int(rate * 3)).map { Float(0.2 * sin(2 * Double.pi * 440 * Double($0) / rate)) }
        let voice = try XCTUnwrap(separator.voice(left: tone, right: tone, sampleRate: rate))
        XCTAssertEqual(voice.left.count, tone.count)
        XCTAssertEqual(voice.right.count, tone.count)
        XCTAssertTrue(voice.left.allSatisfy { $0.isFinite })
    }
}

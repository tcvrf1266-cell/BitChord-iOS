import Automix
import XCTest
@testable import BitChord

/// Where a better copy's audio sits against the playing one's. An answer that is off is heard as a
/// sliver of the song skipped or repeated at the swap, so no answer is the right one when in doubt.
final class UpgradeCopyAlignerTests: XCTestCase {
    private static let rate = UpgradeCopyAligner.sampleRate

    /// A generator with the same numbers every run.
    private struct Seeded {
        var state: UInt64
        mutating func next() -> Double {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return Double(state >> 11) / Double(1 << 53)
        }
    }

    /// Notes of noise, each with its own loudness and length: like music, no two moments are the same.
    private func song(seconds: Double, seed: UInt64) -> [Float] {
        var random = Seeded(state: seed)
        var samples: [Float] = []
        var smoothed = 0.0
        let count = Int(seconds * Self.rate)
        while samples.count < count {
            let level = 0.05 + 0.4 * random.next()
            let length = Int(Self.rate * (0.12 + 0.3 * random.next()))
            for index in 0..<length {
                smoothed += 0.5 * (2 * random.next() - 1 - smoothed)
                samples.append(Float(level * exp(-3 * Double(index) / Double(length)) * smoothed))
            }
        }
        return Array(samples.prefix(count))
    }

    /// `song` as a decode from `start` to `end`, on a timeline that begins `lead` seconds before it.
    private func decode(_ song: [Float], lead: Double = 0, from start: Double, to end: Double) -> AutomixAudioDecoder.MonoPCM {
        let shift = Int((lead * Self.rate).rounded())
        let samples = (Int(start * Self.rate)..<Int(end * Self.rate)).map { index -> Float in
            song.indices.contains(index - shift) ? song[index - shift] : 0
        }
        return AutomixAudioDecoder.MonoPCM(samples: samples, sampleRate: Self.rate, startSeconds: Double(Int(start * Self.rate)) / Self.rate)
    }

    /// Lined up as the swap does it: eight seconds of the playing copy, three more either side of the other.
    private func align(_ playing: [Float], _ better: [Float], lead: Double = 0) -> UpgradeCopyAligner.Alignment? {
        UpgradeCopyAligner.align(source: decode(playing, from: 10, to: 18), target: decode(better, lead: lead, from: 7, to: 21))
    }

    func testAnotherLeadInIsMeasuredToUnderAMillisecond() throws {
        let song = song(seconds: 30, seed: 7)
        for lead in [0, 0.029, 0.2345, 1.7, -0.046, -0.9] {
            let found = try XCTUnwrap(align(song, song, lead: lead), "\(lead)s")
            XCTAssertEqual(found.offset, lead, accuracy: 0.0005)
            XCTAssertGreaterThan(found.confidence, 0.95)
            XCTAssertTrue(found.sampleAccurate)
        }
    }

    /// Another encoding of one master: quieter, a little duller, with some noise of its own.
    func testACopyOfTheSameMasterIsFoundThroughItsEncoding() throws {
        let song = song(seconds: 30, seed: 11)
        var random = Seeded(state: 3)
        var last: Float = 0
        let encoded = song.map { sample -> Float in
            last += 0.8 * (sample - last)
            return 0.6 * last + Float(0.004 * (random.next() - 0.5))
        }
        let found = try XCTUnwrap(align(song, encoded, lead: 0.12))
        XCTAssertEqual(found.offset, 0.12, accuracy: 0.001)
    }

    func testMusicThatRepeatsItselfGetsNoAnswer() {
        let bar = song(seconds: 2, seed: 5)
        let loop = (0..<15).flatMap { _ in bar }
        XCTAssertNil(align(loop, loop), "a bar along fits just as well")
    }

    func testAnotherRecordingGetsNoAnswer() {
        XCTAssertNil(align(song(seconds: 30, seed: 7), song(seconds: 30, seed: 8)))
    }

    func testASteadyToneAndSilenceGetNoAnswer() {
        let tone = (0..<Int(30 * Self.rate)).map { Float(0.1 * sin(2 * .pi * 440 * Double($0) / Self.rate)) }
        XCTAssertNil(align(tone, tone))
        let silence = [Float](repeating: 0, count: Int(30 * Self.rate))
        XCTAssertNil(align(silence, silence))
    }
}

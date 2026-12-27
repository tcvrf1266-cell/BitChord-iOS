import Accelerate
import AVFoundation
import XCTest
@testable import Playback

/// The "real Hi-Res" check reads where a track's spectrum stops. These feed it noise shaped like
/// the three cases it tells apart: full band, cut by a lossy encoder, and upsampled from CD.
final class SpectralCheckTests: XCTestCase {
    func testFullBandNoiseIsFullBand() {
        let verdict = analyse(Self.noise(seconds: 6, rate: 44_100), rate: 44_100)
        XCTAssertEqual(verdict.kind, .fullBand)
        XCTAssertGreaterThan(verdict.ceilingHz, 21_000)
    }

    func testACutAt16kHzReadsAsALossyOrigin() {
        let signal = Self.lowpass(Self.noise(seconds: 6, rate: 44_100), cutoff: 16_000, rate: 44_100)
        let verdict = analyse(signal, rate: 44_100)
        XCTAssertEqual(verdict.kind, .lossyOrigin)
        XCTAssertEqual(verdict.ceilingHz, 16_000, accuracy: 600)
    }

    func testACutAt19_5kHzReadsAsALossyOrigin() {
        let signal = Self.lowpass(Self.noise(seconds: 6, rate: 48_000), cutoff: 19_500, rate: 48_000)
        let verdict = analyse(signal, rate: 48_000)
        XCTAssertEqual(verdict.kind, .lossyOrigin)
        XCTAssertEqual(verdict.ceilingHz, 19_500, accuracy: 600)
    }

    func testAHiResFileWithNothingAboveTheCDBandIsUpsampled() {
        let signal = Self.lowpass(Self.noise(seconds: 4, rate: 96_000), cutoff: 21_500, rate: 96_000)
        let verdict = analyse(signal, rate: 96_000)
        XCTAssertEqual(verdict.kind, .upsampledFromCD)
    }

    func testAFullBandHiResFileIsFullBand() {
        let verdict = analyse(Self.noise(seconds: 4, rate: 96_000), rate: 96_000)
        XCTAssertEqual(verdict.kind, .fullBand)
        XCTAssertGreaterThan(verdict.ceilingHz, 40_000)
    }

    func testSilenceIsInconclusive() {
        let verdict = analyse([Float](repeating: 0, count: 44_100 * 3), rate: 44_100)
        XCTAssertEqual(verdict.kind, .inconclusive)
    }

    func testTooLittleAudioIsInconclusive() {
        let verdict = analyse(Self.noise(seconds: 0.1, rate: 44_100), rate: 44_100)
        XCTAssertEqual(verdict.kind, .inconclusive)
    }

    func testStereoIsMixedToMono() {
        XCTAssertEqual(SpectralCheck.mono([1, 3, 0.5, 0.5], channels: 2), [2, 0.5])
        XCTAssertEqual(SpectralCheck.mono([1, 2], channels: 1), [1, 2])
    }

    /// The whole path: a file on disk, decoded by AVAssetReader at its own rate.
    func testAFileCutAt16kHzIsCaughtFromDisk() async throws {
        let rate = 44_100.0
        let signal = Self.lowpass(Self.noise(seconds: 10, rate: rate), cutoff: 16_000, rate: rate)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("spectral-\(UUID().uuidString).caf")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(signal.count)))
        buffer.frameLength = AVAudioFrameCount(signal.count)
        for channel in 0..<2 {
            signal.withUnsafeBufferPointer { source in
                buffer.floatChannelData![channel].update(from: source.baseAddress!, count: signal.count)
            }
        }
        do {
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            try file.write(from: buffer)
        }
        let verdict = try await SpectralCheck.run(asset: AVURLAsset(url: url))
        XCTAssertEqual(verdict.kind, .lossyOrigin)
        XCTAssertEqual(verdict.sampleRate, rate)
        XCTAssertEqual(verdict.ceilingHz, 16_000, accuracy: 600)
    }

    // MARK: Signals

    private func analyse(_ signal: [Float], rate: Double) -> SpectralVerdict {
        let analyzer = SpectralAnalyzer(sampleRate: rate)
        analyzer.feed(signal)
        return analyzer.verdict()
    }

    /// Uniform white noise from a fixed seed, at about -6 dBFS peak.
    static func noise(seconds: Double, rate: Double) -> [Float] {
        var state: UInt32 = 0x1234_5678
        return (0..<Int(seconds * rate)).map { _ in
            state = state &* 1_664_525 &+ 1_013_904_223
            return (Float(state) / Float(UInt32.max) - 0.5)
        }
    }

    /// A 1023-tap windowed-sinc lowpass (Blackman): about 75 dB down past a few hundred hertz, the
    /// steepness of an encoder's or a resampler's filter.
    static func lowpass(_ signal: [Float], cutoff: Double, rate: Double) -> [Float] {
        let taps = 1_023
        let fc = cutoff / rate
        let middle = Double(taps - 1) / 2
        var kernel = (0..<taps).map { i -> Float in
            let x = Double(i) - middle
            let sinc = x == 0 ? 2 * fc : sin(2 * .pi * fc * x) / (.pi * x)
            let blackman = 0.42 - 0.5 * cos(2 * .pi * Double(i) / Double(taps - 1)) + 0.08 * cos(4 * .pi * Double(i) / Double(taps - 1))
            return Float(sinc * blackman)
        }
        let sum = kernel.reduce(0, +)
        kernel = kernel.map { $0 / sum }
        let padded = [Float](repeating: 0, count: taps - 1) + signal
        return vDSP.convolve(padded, withKernel: kernel)
    }
}

import Foundation

/// The voice of one stretch of song from the downloaded high-quality model (SCNet, MIT; see
/// ``KaraokeVoiceModel``). Slower and far larger in memory than the bundled model, and about
/// 3.5 dB cleaner on MUSDB18's test songs (vocals SDR 9.9 against 6.4, measured with the shipped
/// files).
final class HighQualityVoice: @unchecked Sendable {
    static let sampleRate = 44_100.0
    /// The model's fixed input, seconds, less a hair for the resampler's rounding.
    static let maximumSeconds = Double(VoiceModelSpectrum.segment - 8) / sampleRate
    /// The model answers with drums, bass, other and vocals, in that order.
    private static let vocals = 3

    private let model: AutomixModelSession
    private let spectrum: VoiceModelSpectrum?

    init(modelURL: URL?, threads: @escaping @Sendable () -> Int) {
        model = AutomixModelSession(modelURL: modelURL, shrinksAfterRun: true, threads: threads)
        spectrum = VoiceModelSpectrum()
    }

    var isConfigured: Bool { model.isConfigured && spectrum != nil }

    func release() { model.release() }

    /// The voice of `left`/`right`, the same span at `outputRate`; nil when the stretch is too long
    /// or the model can't run.
    func stem(left: [Float], right: [Float], sampleRate: Double, outputRate: Double) -> (left: [Float], right: [Float])? {
        guard isConfigured, let spectrum, !left.isEmpty, left.count == right.count,
              Double(left.count) / sampleRate <= Self.maximumSeconds,
              let inLeft = AutomixResampler.resample(left, from: sampleRate, to: Self.sampleRate),
              let inRight = AutomixResampler.resample(right, from: sampleRate, to: Self.sampleRate) else { return nil }
        let count = min(inLeft.count, inRight.count, VoiceModelSpectrum.segment)
        let outCount = Int((Double(left.count) * outputRate / sampleRate).rounded())
        let level = Self.level(inLeft, inRight, count: count)
        // Silence: no voice, and nothing to scale by.
        guard level.deviation > 1e-5 else {
            let silence = [Float](repeating: 0, count: outCount)
            return (silence, silence)
        }
        func normalised(_ samples: [Float]) -> [Float] { samples[0..<count].map { ($0 - level.mean) / level.deviation } }
        let plane = VoiceModelSpectrum.planeSize
        let voice: (left: [Float], right: [Float])? = model.run(
            shape: [1, 4, VoiceModelSpectrum.bins, VoiceModelSpectrum.frames],
            fill: { input in
                let base = input.baseAddress!
                spectrum.forward(normalised(inLeft), real: base, imaginary: base + plane)
                spectrum.forward(normalised(inRight), real: base + 2 * plane, imaginary: base + 3 * plane)
            },
            read: { outputs, _ in
                guard let output = outputs.first, output.count == 16 * plane else { return nil }
                let base = output.baseAddress! + Self.vocals * 4 * plane
                return (spectrum.inverse(real: base, imaginary: base + plane, count: count),
                        spectrum.inverse(real: base + 2 * plane, imaginary: base + 3 * plane, count: count))
            }
        )
        guard let voice,
              let outLeft = AutomixResampler.resample(voice.left.map { $0 * level.deviation }, from: Self.sampleRate, to: outputRate),
              let outRight = AutomixResampler.resample(voice.right.map { $0 * level.deviation }, from: Self.sampleRate, to: outputRate)
        else { return nil }
        return (VocalTracker.fitted(outLeft, to: outCount), VocalTracker.fitted(outRight, to: outCount))
    }

    /// Mean and standard deviation of the stretch's centre, which the model's input is scaled by.
    static func level(_ left: [Float], _ right: [Float], count: Int) -> (mean: Float, deviation: Float) {
        guard count > 0 else { return (0, 0) }
        var sum = 0.0
        var squares = 0.0
        for index in 0..<count {
            let centre = Double(left[index] + right[index]) * 0.5
            sum += centre
            squares += centre * centre
        }
        let mean = sum / Double(count)
        return (Float(mean), Float(max(squares / Double(count) - mean * mean, 0).squareRoot()))
    }
}

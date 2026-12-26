import Accelerate
import Foundation

/// The spectrogram the high-quality karaoke model (SCNet) was trained on, both ways: 4,096-point
/// frames 1,024 samples apart, centred with reflected edges, no window function, scaled by 1/√4096.
///
/// The model takes real and imaginary planes and answers with the voice's own, so the voice is
/// rebuilt with its own phase rather than the song's: most of why it sounds cleaner than a mask.
///
/// Not thread-safe: one per separator, called from its job.
final class VoiceModelSpectrum {
    static let fftSize = 4_096
    static let hop = 1_024
    static let bins = 2_049
    static let frames = 338
    /// Samples per channel the model takes at a time (7.8 s at 44.1 kHz).
    static let segment = 343_980
    /// What the frames span: the segment plus zeros up to a whole number of hops.
    private static let padded = (frames - 1) * hop
    private static let half = fftSize / 2
    /// Real, imaginary for each of two channels.
    static let planeSize = bins * frames

    private let setup: FFTSetup
    private var real = [Float](repeating: 0, count: VoiceModelSpectrum.half)
    private var imaginary = [Float](repeating: 0, count: VoiceModelSpectrum.half)

    init?() {
        guard let setup = vDSP_create_fftsetup(12, FFTRadix(kFFTRadix2)) else { return nil }
        self.setup = setup
    }

    deinit { vDSP_destroy_fftsetup(setup) }

    /// Writes one channel (at most ``segment`` samples, zeros after) into its real and imaginary
    /// planes, `[bin][frame]`.
    func forward(_ samples: [Float], real outReal: UnsafeMutablePointer<Float>, imaginary outImaginary: UnsafeMutablePointer<Float>) {
        let signal = Self.reflected(samples)
        // vDSP's real transform comes out doubled.
        let scale = Float(0.5 / 64)
        signal.withUnsafeBufferPointer { signal in
            real.withUnsafeMutableBufferPointer { re in
                imaginary.withUnsafeMutableBufferPointer { im in
                    var split = DSPSplitComplex(realp: re.baseAddress!, imagp: im.baseAddress!)
                    for frame in 0..<Self.frames {
                        UnsafeRawPointer(signal.baseAddress! + frame * Self.hop)
                            .withMemoryRebound(to: DSPComplex.self, capacity: Self.half) {
                                vDSP_ctoz($0, 2, &split, 1, vDSP_Length(Self.half))
                            }
                        vDSP_fft_zrip(setup, &split, 1, 12, FFTDirection(FFT_FORWARD))
                        // The constant and the highest bin are real; they share the first slot.
                        outReal[frame] = re[0] * scale
                        outImaginary[frame] = 0
                        outReal[Self.half * Self.frames + frame] = im[0] * scale
                        outImaginary[Self.half * Self.frames + frame] = 0
                        for bin in 1..<Self.half {
                            outReal[bin * Self.frames + frame] = re[bin] * scale
                            outImaginary[bin * Self.frames + frame] = im[bin] * scale
                        }
                    }
                }
            }
        }
    }

    /// The first `count` samples a channel's planes stand for.
    func inverse(real inReal: UnsafePointer<Float>, imaginary inImaginary: UnsafePointer<Float>, count: Int) -> [Float] {
        var sum = [Float](repeating: 0, count: Self.padded + Self.fftSize)
        var block = [Float](repeating: 0, count: Self.fftSize)
        // vDSP's inverse of a true spectrum is 4,096 times the signal; the planes hold 1/64 of it.
        let scale = Float(64.0 / 4_096)
        real.withUnsafeMutableBufferPointer { re in
            imaginary.withUnsafeMutableBufferPointer { im in
                var split = DSPSplitComplex(realp: re.baseAddress!, imagp: im.baseAddress!)
                for frame in 0..<Self.frames {
                    re[0] = inReal[frame]
                    im[0] = inReal[Self.half * Self.frames + frame]
                    for bin in 1..<Self.half {
                        re[bin] = inReal[bin * Self.frames + frame]
                        im[bin] = inImaginary[bin * Self.frames + frame]
                    }
                    vDSP_fft_zrip(setup, &split, 1, 12, FFTDirection(FFT_INVERSE))
                    block.withUnsafeMutableBytes { bytes in
                        vDSP_ztoc(&split, 1, bytes.bindMemory(to: DSPComplex.self).baseAddress!, 2, vDSP_Length(Self.half))
                    }
                    let start = frame * Self.hop
                    for index in 0..<Self.fftSize { sum[start + index] += block[index] }
                }
            }
        }
        // Each sample was added once per frame over it: four, fewer near the ends.
        return (0..<min(count, Self.segment)).map { index in
            let at = index + Self.half
            let first = max(0, (at - Self.fftSize + Self.hop) / Self.hop)
            let last = min(Self.frames - 1, at / Self.hop)
            return sum[at] * scale / Float(last - first + 1)
        }
    }

    /// The segment with zeros to its full span and half a frame mirrored at each end.
    static func reflected(_ samples: [Float]) -> [Float] {
        var signal = [Float](repeating: 0, count: padded + fftSize)
        let count = min(samples.count, segment)
        for index in 0..<count { signal[half + index] = samples[index] }
        for index in 1...half {
            signal[half - index] = signal[half + index]
            signal[half + padded - 1 + index] = signal[half + padded - 1 - index]
        }
        return signal
    }
}

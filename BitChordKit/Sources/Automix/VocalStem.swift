import AutomixAnalyzer
import Foundation
import os

/// The karaoke slider's "Rapido" engine: the song's voice as audio, from open-unmix's vocals target
/// (MIT weights, already bundled for Automix: ``VocalTracker``).
///
/// The model estimates the voice's magnitude over ~22 s at a time. Its ratio to the mixture's own
/// magnitude is a soft mask in 0…1; the mixture's complex STFT scaled by it and resynthesised is
/// the voice (`analyzer/vocal_stem.cpp`). The playback side then moves anywhere between voice and
/// music as `band·song + (voice − band)·stem`, so only this one stem is ever stored.
public enum VocalStem {

    /// Planar stereo at ``VocalSpectrogram/sampleRate`` scaled by `mask` (`[channel][bin][frame]`,
    /// `stride` frames per row): nil when the input is too short, the rate is wrong or the mask
    /// too small.
    static func apply(left: [Float], right: [Float], mask: [Float], stride: Int) -> (left: [Float], right: [Float])? {
        guard !left.isEmpty, left.count == right.count, stride > 0 else { return nil }
        let count = left.count
        let pointer = left.withUnsafeBufferPointer { leftBuffer in
            right.withUnsafeBufferPointer { rightBuffer in
                mask.withUnsafeBufferPointer { maskBuffer in
                    bc_automix_vocal_stem(leftBuffer.baseAddress, rightBuffer.baseAddress, count,
                                          VocalSpectrogram.sampleRate, maskBuffer.baseAddress, maskBuffer.count, stride)
                }
            }
        }
        guard let pointer else { return nil }
        defer { bc_automix_free(pointer) }
        let joined = UnsafeBufferPointer(start: pointer, count: 2 * count)
        return (Array(joined[0..<count]), Array(joined[count..<(2 * count)]))
    }

    /// `mask = clamp(target / mix, 0, 1)` over the model's whole `[1, 2, bins, fixedFrames]` output.
    static func mask(mix: UnsafeBufferPointer<Float>, target: UnsafeBufferPointer<Float>) -> [Float] {
        var mask = [Float](repeating: 0, count: mix.count)
        for index in 0..<min(mix.count, target.count) {
            let total = mix[index]
            mask[index] = total > 1e-6 ? min(max(target[index] / total, 0), 1) : 0
        }
        return mask
    }

    /// The voice of a whole stretch of song, separated window by window and stitched back.
    ///
    /// Windows of `window` seconds overlap by `overlap` seconds and are joined with a linear
    /// crossfade there, so a boundary never clicks; each is passed to `separateWindow` at
    /// `sampleRate` and must come back the same length (nil gives up on the whole stretch).
    static func separate(
        left: [Float],
        right: [Float],
        sampleRate: Double,
        window: Double = 20,
        overlap: Double = 1,
        separateWindow: (_ left: [Float], _ right: [Float]) -> (left: [Float], right: [Float])?
    ) -> (left: [Float], right: [Float])? {
        let count = left.count
        guard count > 0, right.count == count, sampleRate > 0, window > overlap, overlap >= 0 else { return nil }
        let windowFrames = max(1, Int(window * sampleRate))
        let overlapFrames = Int(overlap * sampleRate)
        let stepFrames = windowFrames - overlapFrames
        var outLeft = [Float](repeating: 0, count: count)
        var outRight = [Float](repeating: 0, count: count)
        var start = 0
        var previousEnd = 0
        while start < count {
            let end = min(start + windowFrames, count)
            guard let part = separateWindow(Array(left[start..<end]), Array(right[start..<end])),
                  part.left.count == end - start, part.right.count == end - start else { return nil }
            for offset in 0..<(end - start) {
                let frame = start + offset
                // Inside the overlap with the previous window, fade from it into this one.
                let shared = previousEnd - frame
                if shared > 0, overlapFrames > 0 {
                    let weight = Float(offset + 1) / Float(previousEnd - start + 1)
                    outLeft[frame] = outLeft[frame] * (1 - weight) + part.left[offset] * weight
                    outRight[frame] = outRight[frame] * (1 - weight) + part.right[offset] * weight
                } else {
                    outLeft[frame] = part.left[offset]
                    outRight[frame] = part.right[offset]
                }
            }
            if end == count { break }
            previousEnd = end
            start += stepFrames
        }
        return (outLeft, outRight)
    }
}

extension VocalTracker {
    /// The voice of one window (at most ~22 s, the model's fixed width) at `sampleRate`, the same
    /// length as the input (at `outputRate` when given: the same span, resampled); nil without the
    /// model or when the window is too long.
    func stem(left: [Float], right: [Float], sampleRate: Double,
              outputRate: Double? = nil) -> (left: [Float], right: [Float])? {
        let outputRate = outputRate ?? sampleRate
        guard isConfigured, !left.isEmpty, left.count == right.count else { return nil }
        let modelRate = VocalSpectrogram.sampleRate
        guard let inLeft = AutomixResampler.resample(left, from: sampleRate, to: modelRate),
              let inRight = AutomixResampler.resample(right, from: sampleRate, to: modelRate),
              let spectrogram = VocalSpectrogram.compute(left: inLeft, right: inRight),
              spectrogram.frames <= Self.fixedFrames
        else { return nil }
        let bins = spectrogram.bins
        let mask: [Float]? = runModel(
            shape: [1, VocalSpectrogram.channels, bins, Self.fixedFrames],
            fill: { input in Self.fillFixedFrames(input, values: spectrogram.values, bins: bins, frames: spectrogram.frames) },
            read: { outputs, mix in
                guard let target = outputs.first, target.count == mix.count else { return nil }
                return VocalStem.mask(mix: mix, target: target)
            }
        )
        guard let mask, let voice = VocalStem.apply(left: inLeft, right: inRight, mask: mask, stride: Self.fixedFrames),
              let outLeft = AutomixResampler.resample(voice.left, from: modelRate, to: outputRate),
              let outRight = AutomixResampler.resample(voice.right, from: modelRate, to: outputRate)
        else { return nil }
        let count = Int((Double(left.count) * outputRate / sampleRate).rounded())
        return (Self.fitted(outLeft, to: count), Self.fitted(outRight, to: count))
    }

    /// `samples` cut or zero-padded to `count` (resampling there and back can be a sample off).
    static func fitted(_ samples: [Float], to count: Int) -> [Float] {
        if samples.count == count { return samples }
        if samples.count > count { return Array(samples[0..<count]) }
        return samples + [Float](repeating: 0, count: count - samples.count)
    }
}

/// The voice of a stretch of song for the karaoke slider's background job, from one of two models:
/// the bundled open-unmix one ("Rapido") or the downloaded one ("Alta qualità",
/// ``HighQualityVoice``). A session of its own (not Automix's), loaded on the first window and let
/// go with ``release()``, so a listener who never moves the slider never pays for it. CPU only;
/// call from one background thread at a time.
public final class KaraokeSeparator: @unchecked Sendable {
    public enum Quality: Sendable { case fast, high }

    /// How the job cuts the song for a model: the stretch each window adds (whole seconds) and the
    /// context read before and after it, which together fill the model's input.
    public struct Plan: Sendable, Equatable {
        public let window: Double
        public let leadIn: Double
        public let leadOut: Double
    }

    public let quality: Quality
    private let fast: VocalTracker?
    private let high: HighQualityVoice?
    private let threadCount: OSAllocatedUnfairLock<Int>

    /// How many threads the model runs on. A change opens its session anew on the next call.
    public var threads: Int {
        get { threadCount.withLock { $0 } }
        set { threadCount.withLock { $0 = max(1, newValue) } }
    }

    /// The bundled model.
    public init(threads: Int = 2) {
        let count = OSAllocatedUnfairLock(initialState: max(1, threads))
        threadCount = count
        quality = .fast
        fast = VocalTracker(threads: { count.withLock { $0 } })
        high = nil
    }

    /// The downloaded model at `modelURL`.
    public init(highQualityModel modelURL: URL, threads: Int = 2) {
        let count = OSAllocatedUnfairLock(initialState: max(1, threads))
        threadCount = count
        quality = .high
        fast = nil
        high = HighQualityVoice(modelURL: modelURL, threads: { count.withLock { $0 } })
    }

    /// Whether the model and its runtime are there.
    public var isConfigured: Bool { fast?.isConfigured ?? high?.isConfigured ?? false }

    /// The longest stretch one call takes, seconds: the model's fixed width, less a margin for
    /// resampling (~22.3 s at 44.1 kHz for the bundled one, 7.8 s for the other).
    public var maximumSeconds: Double { quality == .fast ? 22.0 : HighQualityVoice.maximumSeconds }

    public var plan: Plan {
        quality == .fast ? Plan(window: 20, leadIn: 1, leadOut: 0.5) : Plan(window: 6, leadIn: 0.9, leadOut: 0.85)
    }

    /// The voice of `left`/`right` at `sampleRate` (at most ``maximumSeconds``), the same span at
    /// `outputRate` (default: `sampleRate`, the same length); nil when the model can't run or the
    /// stretch is too long.
    public func voice(left: [Float], right: [Float], sampleRate: Double,
                      outputRate: Double? = nil) -> (left: [Float], right: [Float])? {
        guard sampleRate > 0, Double(left.count) / sampleRate <= maximumSeconds else { return nil }
        if let high { return high.stem(left: left, right: right, sampleRate: sampleRate, outputRate: outputRate ?? sampleRate) }
        return fast?.stem(left: left, right: right, sampleRate: sampleRate, outputRate: outputRate)
    }

    /// Frees the model's session (it loads again on the next call).
    public func release() {
        fast?.release()
        high?.release()
    }
}

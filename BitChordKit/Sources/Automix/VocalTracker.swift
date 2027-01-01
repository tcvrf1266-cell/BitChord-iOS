/*
 * Ported from Orchard (https://github.com/SFG5453/Orchard).
 *
 * Copyright (C) 2026 SFG545 (original Orchard implementation)
 * Copyright (C) 2026 Kushagra Singh (BitChord adaptation)
 *
 * Orchard's original source is licensed under the GNU Affero General Public
 * License, version 3 or later. Per AGPLv3 section 13, this file is combined
 * here into BitChord -- a work licensed under the GNU General Public
 * License, version 3 or later -- and remains itself governed by the AGPLv3
 * as part of that combination.
 *
 * This program is distributed in the hope that it will be useful, but
 * WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU Affero
 * General Public License for more details.
 *
 * You should have received a copy of the GNU Affero General Public License
 * along with this program. If not, see <https://www.gnu.org/licenses/>.
 */

import Foundation
import os

/// Vocal-presence tracking with open-unmix's "vocals" target (Stöter & Liutkus, Inria/SigSep).
///
/// The transition policy uses this to avoid mixing two vocals over each other: a blend where both
/// tracks are singing is the one case that reliably sounds wrong however well the beats line up.
///
/// Chosen because its **weights** are MIT. Meta's htdemucs separates better but releases its
/// pretrained weights under CC-BY-NC-4.0, which a distributed application cannot ship. Only the
/// vocals target is used: BitChord needs to know how much vocal content is present at an instant,
/// not to reconstruct four stems.
final class VocalTracker: @unchecked Sendable {
    private static let logger = Logger(subsystem: "com.music.bitchord", category: "Automix")

    /// The model's fixed input width, ~22.3 s, chosen upstream to cover a transition overlap.
    static let fixedFrames = 960

    /// The band a vocal actually occupies; below and above it the mask says little.
    private static let lowHz = 200.0
    private static let highHz = 4000.0

    private let model: AutomixModelSession

    init(modelURL: URL? = AutomixModel.vocals.bundledURL, threads: @escaping @Sendable () -> Int) {
        model = AutomixModelSession(modelURL: modelURL, threads: threads)
    }

    /// What the model hears in one window, one value per STFT frame in 0...1 each.
    struct Hearing {
        /// The model's mask averaged over ``lowHz``...``highHz``: how much of the sound there is
        /// voice. A voice over a full band rarely fills half of it, so this is no test of singing
        /// by itself; the thresholds that read it were set against its scale.
        var mask: [Float]
        /// How loud the separated voice is next to the song at that moment: 0.5 at
        /// ``voiceBelowSong``, a step of 1 every ``voiceSpan``. What says where a song sings.
        var voice: [Float]
    }

    /// Decibels under the song at which a voice still counts as singing. Measured on 50 sung
    /// excerpts, the same songs without the voice, and both ends of 50 instrumentals: 91% of the
    /// sung time found and 11% of the unsung called sung, against 50% and 4% for the mask at 0.5.
    static let voiceBelowSong = -8.0
    static let voiceSpan = 24.0
    /// A moment this far under the window's loud ones is silence, whatever the model makes of it.
    static let silenceBelowLoud = 45.0
    /// No stretch is raised by more than this, so the hiss of a silent window stays hiss, and a
    /// frame that would still be 20 dB short of ``modelLevel`` is silence too.
    static let mostGain = 40.0
    /// The loudness every stretch is brought to before the model reads it (the summed power of a
    /// spectrogram frame, dB: where mastered songs sit), and how long a stretch is. The model is
    /// 8-bit, and on quiet input its answer falls apart: songs 25 dB down, as in a soft opening,
    /// gave a voice of 1.0 dB SDR as they were and 5.6 dB levelled.
    static let modelLevel = 52.0
    static let levelSeconds = 1.5

    /// The mask alone: see ``listen(left:right:sampleRate:)``.
    func track(left: [Float], right: [Float], sampleRate: Double) -> [Float]? {
        listen(left: left, right: right, sampleRate: sampleRate)?.mask
    }

    /// Where and how much this window sings, or nil when unavailable.
    ///
    /// The model's input width is fixed at ``fixedFrames``. Shorter input is zero-padded; longer is
    /// refused rather than chunked, because a transition never needs more than one window.
    func listen(left: [Float], right: [Float], sampleRate: Double) -> Hearing? {
        // Before the resampling and the STFT, which are most of the cost when there is no model
        // to hand them to.
        guard model.isConfigured else { return nil }
        guard let resampledLeft = AutomixResampler.resample(left, from: sampleRate, to: VocalSpectrogram.sampleRate),
              let resampledRight = AutomixResampler.resample(right, from: sampleRate, to: VocalSpectrogram.sampleRate)
        else { return nil }

        let started = Date()
        guard var spectrogram = VocalSpectrogram.compute(left: resampledLeft, right: resampledRight) else { return nil }
        if spectrogram.frames > Self.fixedFrames {
            Self.logger.debug("Window of \(spectrogram.frames) frames exceeds the model's \(Self.fixedFrames)")
            return nil
        }
        let bins = spectrogram.bins
        let levels = Self.levels(spectrogram)
        Self.evenOut(&spectrogram, levels: levels)
        let hearing: Hearing? = model.run(
            shape: [1, VocalSpectrogram.channels, bins, Self.fixedFrames],
            fill: { input in Self.fillFixedFrames(input, values: spectrogram.values, bins: bins, frames: spectrogram.frames) },
            read: { outputs, mix in
                guard let target = outputs.first, target.count == mix.count else { return nil }
                return Hearing(
                    mask: Self.reduceToBandCurve(mix: mix, target: target, bins: bins, usableFrames: spectrogram.frames),
                    voice: Self.voiceCurve(mix: mix, target: target, bins: bins, levels: levels)
                )
            }
        )
        if hearing != nil {
            Self.logger.debug("vocal mask \(spectrogram.frames) frames in \(Int(Date().timeIntervalSince(started) * 1000))ms")
        }
        return hearing
    }

    func release() { model.release() }

    /// The model run directly, for ``stem(left:right:sampleRate:)``'s full per-bin mask.
    func runModel<T>(
        shape: [Int],
        fill: (UnsafeMutableBufferPointer<Float>) -> Void,
        read: (_ outputs: [UnsafeBufferPointer<Float>], _ input: UnsafeBufferPointer<Float>) -> T?
    ) -> T? {
        model.run(shape: shape, fill: fill, read: read)
    }

    /// Whether the model can run in this build and on this device.
    var isAvailable: Bool { model.isAvailable }

    /// Whether there is a model to run at all, without parsing it.
    var isConfigured: Bool { model.isConfigured }

    /// Writes the spectrogram into the model's fixed width, zero-padding each bin's tail.
    ///
    /// The stride changes as well as the length: the source is stored at `frames` per bin and the
    /// model wants ``fixedFrames``, so this is a re-stride rather than an append.
    static func fillFixedFrames(_ into: UnsafeMutableBufferPointer<Float>, values: [Float], bins: Int, frames: Int) {
        if frames == fixedFrames {
            _ = into.update(fromContentsOf: values)
            return
        }
        into.update(repeating: 0)
        values.withUnsafeBufferPointer { source in
            for channel in 0..<VocalSpectrogram.channels {
                for bin in 0..<bins {
                    let row = channel * bins + bin
                    let from = row * frames
                    let to = row * fixedFrames
                    for frame in 0..<frames { into[to + frame] = source[from + frame] }
                }
            }
        }
    }

    private static var band: ClosedRange<Int> {
        let perHz = Double(VocalSpectrogram.fftSize) / VocalSpectrogram.sampleRate
        return max(0, Int((lowHz * perHz).rounded(.down)))...min(VocalSpectrogram.bins - 1, Int((highHz * perHz).rounded(.up)))
    }

    /// Each frame's loudness: its power summed over bins and channels, dB.
    static func levels(_ spectrogram: VocalSpectrogram.Spectrogram) -> [Double] {
        let frames = spectrogram.frames
        var power = [Double](repeating: 0, count: frames)
        for row in 0..<(VocalSpectrogram.channels * spectrogram.bins) {
            for frame in 0..<frames {
                let value = Double(spectrogram.values[row * frames + frame])
                power[frame] += value * value
            }
        }
        return power.map { 10 * log10($0 + 1e-9) }
    }

    /// Where silence starts in a window: ``silenceBelowLoud`` under its 95th percentile.
    static func silenceLevel(_ levels: [Double]) -> Double {
        let sorted = levels.sorted()
        guard !sorted.isEmpty else { return 0 }
        return sorted[Int((Double(sorted.count - 1) * 0.95).rounded())] - silenceBelowLoud
    }

    /// Brings every stretch of ``levelSeconds`` to ``modelLevel``. A mask is a ratio, so what the
    /// model answers still belongs to the song as it was. Silence is not lifted out of the floor.
    static func evenOut(_ spectrogram: inout VocalSpectrogram.Spectrogram, levels: [Double]) {
        let frames = spectrogram.frames
        guard frames > 0, levels.count == frames else { return }
        let width = max(1, Int(levelSeconds * VocalSpectrogram.frameRate))
        // A running mean of the power, the first and last frames standing in past the ends.
        func power(_ index: Int) -> Double { pow(10, levels[min(max(index, 0), frames - 1)] / 10) }
        var sum = 0.0
        for index in (-width / 2)..<(width - width / 2) { sum += power(index) }
        var smooth = [Double](repeating: 0, count: frames)
        for frame in 0..<frames {
            smooth[frame] = 10 * log10(max(sum / Double(width), 1e-9))
            sum += power(frame + width - width / 2) - power(frame - width / 2)
        }
        let floor = max(silenceLevel(smooth), modelLevel - mostGain)
        let gains = smooth.map { Float(pow(10, (modelLevel - max($0, floor)) / 20)) }
        for row in 0..<(VocalSpectrogram.channels * spectrogram.bins) {
            for frame in 0..<frames { spectrogram.values[row * frames + frame] *= gains[frame] }
        }
    }

    /// ``Hearing/voice``: the power of `mask · mix` over the mix's own, in the band a voice occupies.
    /// `levels` are the song's own, before ``evenOut(_:levels:)``, one per frame carrying audio.
    static func voiceCurve(
        mix: UnsafeBufferPointer<Float>,
        target: UnsafeBufferPointer<Float>,
        bins: Int,
        levels: [Double]
    ) -> [Float] {
        let band = self.band
        let silence = max(silenceLevel(levels), modelLevel - mostGain - 20)
        return levels.indices.map { frame in
            guard levels[frame] > silence else { return 0 }
            var song = 0.0
            var voice = 0.0
            for channel in 0..<VocalSpectrogram.channels {
                for bin in band {
                    let index = (channel * bins + bin) * fixedFrames + frame
                    let mixValue = Double(mix[index])
                    if mixValue <= 1e-6 { continue }
                    let voiceValue = min(max(Double(target[index]), 0), mixValue)
                    song += mixValue * mixValue
                    voice += voiceValue * voiceValue
                }
            }
            guard song > 0, voice > 0 else { return 0 }
            return Float(min(max(0.5 + (10 * log10(voice / song) - voiceBelowSong) / voiceSpan, 0), 1))
        }
    }

    /// Averages `mask = target / (mix + eps)` across a frequency band, then across channels.
    ///
    /// Band-averaging rather than a full per-bin mask: the only consumer is a single number per
    /// instant (how vocal this moment is). Only the frames carrying real audio are reduced; the
    /// padded tail's mask is meaningless and folding it in would drag every short window toward
    /// silence.
    static func reduceToBandCurve(
        mix: UnsafeBufferPointer<Float>,
        target: UnsafeBufferPointer<Float>,
        bins: Int,
        usableFrames: Int
    ) -> [Float] {
        let lowBin = band.lowerBound
        let highBin = min(bins - 1, band.upperBound)
        if highBin <= lowBin || usableFrames <= 0 { return [] }

        var curve = [Float](repeating: 0, count: usableFrames)
        for frame in 0..<usableFrames {
            var sum = 0.0
            var count = 0
            for channel in 0..<VocalSpectrogram.channels {
                for bin in lowBin...highBin {
                    // Both buffers carry the model's [1, 2, bins, fixedFrames] layout, so one index
                    // reads the same cell of each.
                    let index = (channel * bins + bin) * fixedFrames + frame
                    let mixValue = mix[index]
                    if mixValue <= 1e-6 { continue }
                    let ratio = target[index] / mixValue
                    sum += Double(min(max(ratio, 0), 1))
                    count += 1
                }
            }
            curve[frame] = count > 0 ? Float(sum / Double(count)) : 0
        }
        return curve
    }
}

import Accelerate
import Automix
import Foundation

/// Where a quality upgrade's new copy sits against the copy playing now, measured from their audio
/// just past the playhead, where the swap lands: `new-copy time = playing-copy time + offset`.
///
/// The two are the same recording from different places (YouTube's upload, an add-on's FLAC), and
/// they rarely start on the same sample: a few hundred milliseconds more lead-in on one is common,
/// and an AAC's encoder delay moves it a few tens more. The engine's swap crosses over on the same
/// moment of both timelines (``AudioPlayerEngine/replaceCurrent(with:ifNotReady:contentOffset:)``),
/// so without the offset the difference is heard as a hiccup: a sliver skipped or heard twice.
///
/// Two passes. Onset envelopes (10 ms frames, ±3 s) find the candidate regions, robust to the
/// copies' different mastering; the waveforms (11.025 kHz, ±20 ms around each) then pin the right
/// one to a fraction of a millisecond. Only an answer the waveforms confirm, and that no other
/// candidate comes close to, is given: music built from repeated bars matches itself a bar (or a
/// beat) along almost as well as at the true offset, and crossing over there skipped or repeated
/// that bar ('OCCHIALE + SWAG': copies of equal length, aligned 766 ms off at a correlation of 0.57).
/// Anything less certain is no answer, and the copy waits for the next play, which needs none.
enum UpgradeCopyAligner {
    struct Alignment: Equatable, Sendable {
        /// Seconds: new-copy time = playing-copy time + offset.
        var offset: TimeInterval
        /// The deciding pass's normalized correlation, 0…1.
        var confidence: Double
        /// The waveforms agreed (to well under a millisecond); false: only the envelopes (a few ms).
        var sampleAccurate: Bool
    }

    static let sampleRate: Double = 11_025
    /// Envelope frame: 10 ms at ``sampleRate``.
    static let hop = 110
    /// The widest difference looked for between the copies' timelines.
    static let maxShift: TimeInterval = 3
    /// How far the fine pass looks either side of the envelope's answer.
    static let fineReach: TimeInterval = 0.02
    static let minEnvelopeConfidence = 0.45
    /// The waveforms of two encodings of one master agree almost perfectly (1.00 was logged for
    /// AAC against FLAC); a different master, or the wrong bar, comes well below this.
    static let minWaveConfidence = 0.8
    /// How far below the best a candidate at another offset must score for the best to stand.
    static let ambiguityMargin = 0.08
    /// Envelope peaks whose waveforms are compared.
    static let candidatePeaks = 6
    /// Lags closer than this (in samples at ``sampleRate``, about 15 ms) are the same answer.
    static let sameAnswer = 165

    /// Measures around `position` (the playing copy's playhead). Nil when either copy doesn't decode
    /// there (bytes not on disk yet, an unreadable container) or the two don't agree anywhere.
    static func measure(playing: URL, candidate: URL, around position: TimeInterval,
                        abort: @escaping @Sendable () -> Bool = { false }) async -> Alignment? {
        // The swap is cued a couple of seconds past the playhead: measure there, on bytes the
        // player has already buffered, against the new copy's swap window (warmed past the playhead).
        if let near = await measure(playing: playing, candidate: candidate, from: max(0, position + 2), seconds: 8, abort: abort) {
            return near
        }
        // Eight seconds of a track built from one repeated bar match themselves a beat along nearly
        // as well as at the true offset, and the copy was shelved even at equal lengths (logs of
        // 2026-12-09 to 12: "couldn't be lined up with certainty (lengths 0.01 s apart)", six times,
        // all electronic). The offset is the same all through the track, so the stretch already
        // played is measured as well: up to half a minute, long enough to take in a change of
        // section, which only the true offset lines up. The same certainty is asked of it.
        let longStart = max(0, position - 20)
        guard position + 10 - longStart >= 16 else { return nil }
        return await measure(playing: playing, candidate: candidate, from: longStart, seconds: position + 10 - longStart, abort: abort)
    }

    private static func measure(playing: URL, candidate: URL, from sourceStart: TimeInterval, seconds: TimeInterval,
                                abort: @escaping @Sendable () -> Bool) async -> Alignment? {
        guard let source = await AutomixAudioDecoder.decodeMono(playing, from: sourceStart, to: sourceStart + seconds,
                                                                 sampleRate: sampleRate, abort: abort),
              source.durationSeconds >= 4 else { return nil }
        let targetStart = max(0, source.startSeconds - maxShift)
        let targetEnd = source.startSeconds + source.durationSeconds + maxShift
        guard let target = await AutomixAudioDecoder.decodeMono(candidate, from: targetStart, to: targetEnd,
                                                                 sampleRate: sampleRate, abort: abort),
              target.durationSeconds >= source.durationSeconds * 0.8 else { return nil }
        return align(source: source, target: target)
    }

    /// The offset between two decodes of the same music at the same rate.
    static func align(source: AutomixAudioDecoder.MonoPCM, target: AutomixAudioDecoder.MonoPCM) -> Alignment? {
        let s = source.samples
        let t = target.samples
        let rate = source.sampleRate
        guard rate > 0, abs(rate - target.sampleRate) < 1, s.count >= hop * 200, t.count >= hop * 200 else { return nil }
        // A lag of L samples sets s[i] against t[i + L]: offset = base + L / rate.
        let base = target.startSeconds - source.startSeconds

        // Pass 1: onset envelopes.
        let es = onsets(s)
        let et = onsets(t)
        let frameSeconds = Double(hop) / rate
        let lowFrame = Int(((-maxShift - base) / frameSeconds).rounded(.down))
        let highFrame = Int(((maxShift - base) / frameSeconds).rounded(.up))
        guard lowFrame <= highFrame else { return nil }
        let minFrames = Int(Double(es.count) * 0.7)
        var envelopeScores = [Double](repeating: -2, count: highFrame - lowFrame + 1)
        for lag in lowFrame...highFrame {
            guard let r = pearson(es, et, lag: lag, minOverlap: minFrames) else { continue }
            envelopeScores[lag - lowFrame] = r
        }
        // Every local peak good enough to be the answer, best first: the true offset and, in music
        // made of repeated bars, the same bar one along.
        var peaks: [(frame: Int, score: Double)] = []
        for index in envelopeScores.indices {
            let r = envelopeScores[index]
            guard r >= minEnvelopeConfidence,
                  index == 0 || envelopeScores[index - 1] <= r,
                  index == envelopeScores.count - 1 || envelopeScores[index + 1] < r else { continue }
            peaks.append((lowFrame + index, r))
        }
        guard !peaks.isEmpty else { return nil }
        peaks.sort { $0.score > $1.score }

        // Pass 2: each peak's waveforms, within `fineReach` of its lag.
        var squares = [Double](repeating: 0, count: t.count + 1)
        for j in 0..<t.count { squares[j + 1] = squares[j] + Double(t[j]) * Double(t[j]) }
        var sourceSquares = [Double](repeating: 0, count: s.count + 1)
        for i in 0..<s.count { sourceSquares[i + 1] = sourceSquares[i] + Double(s[i]) * Double(s[i]) }
        var answers: [(samples: Double, score: Double)] = []
        for peak in peaks.prefix(candidatePeaks) {
            var coarseFrames = Double(peak.frame)
            let index = peak.frame - lowFrame
            if index > 0, index < envelopeScores.count - 1 {
                coarseFrames += parabolicPeak(envelopeScores[index - 1], peak.score, envelopeScores[index + 1])
            }
            let center = Int((coarseFrames * Double(hop)).rounded())
            guard let fine = waveformPeak(s, t, around: center, sourceSquares: sourceSquares, squares: squares, rate: rate) else { continue }
            answers.append(fine)
        }
        guard let best = answers.max(by: { $0.score < $1.score }), best.score >= minWaveConfidence else { return nil }
        // Another offset nearly as good: the music repeats itself here, and no answer is safe.
        let rival = answers.filter { abs($0.samples - best.samples) > Double(sameAnswer) }.map(\.score).max() ?? -2
        guard rival < best.score - ambiguityMargin else { return nil }
        return Alignment(offset: base + best.samples / rate, confidence: best.score, sampleAccurate: true)
    }

    /// The best waveform lag within ``fineReach`` of `center` (samples: s[i] against t[i + lag]),
    /// refined between samples, and its normalized correlation; nil when no lag overlaps enough.
    static func waveformPeak(_ s: [Float], _ t: [Float], around center: Int, sourceSquares: [Double], squares: [Double],
                             rate: Double) -> (samples: Double, score: Double)? {
        let reach = Int(fineReach * rate)
        let minSamples = Int(Double(s.count) * 0.7)
        var waveScores = [Double](repeating: -2, count: 2 * reach + 1)
        var bestLag = center
        var bestWave = -2.0
        s.withUnsafeBufferPointer { sp in
            t.withUnsafeBufferPointer { tp in
                guard let sBase = sp.baseAddress, let tBase = tp.baseAddress else { return }
                for lag in (center - reach)...(center + reach) {
                    let i0 = max(0, -lag)
                    let i1 = min(s.count, t.count - lag)
                    let n = i1 - i0
                    guard n >= minSamples else { continue }
                    var dot: Float = 0
                    vDSP_dotpr(sBase + i0, 1, tBase + i0 + lag, 1, &dot, vDSP_Length(n))
                    let energy = (sourceSquares[i1] - sourceSquares[i0]) * (squares[i1 + lag] - squares[i0 + lag])
                    guard energy > 1e-9 else { continue }
                    let r = Double(dot) / energy.squareRoot()
                    waveScores[lag - (center - reach)] = r
                    if r > bestWave { bestWave = r; bestLag = lag }
                }
            }
        }
        guard bestWave > -2 else { return nil }
        var fineSamples = Double(bestLag)
        let waveIndex = bestLag - (center - reach)
        if waveIndex > 0, waveIndex < waveScores.count - 1 {
            fineSamples += parabolicPeak(waveScores[waveIndex - 1], bestWave, waveScores[waveIndex + 1])
        }
        return (fineSamples, bestWave)
    }

    /// Half-wave-rectified rise of log frame energy: where notes and beats begin, the part of the
    /// signal two masterings of one recording share most.
    static func onsets(_ samples: [Float]) -> [Double] {
        let frames = samples.count / hop
        guard frames > 1 else { return [] }
        var energies = [Double](repeating: 0, count: frames)
        samples.withUnsafeBufferPointer { buffer in
            guard let start = buffer.baseAddress else { return }
            for frame in 0..<frames {
                var sum: Float = 0
                vDSP_svesq(start + frame * hop, 1, &sum, vDSP_Length(hop))
                energies[frame] = log(1e-7 + Double(sum) / Double(hop))
            }
        }
        var rises = [Double](repeating: 0, count: frames)
        for frame in 1..<frames { rises[frame] = max(0, energies[frame] - energies[frame - 1]) }
        return rises
    }

    /// Pearson correlation of `a[k]` against `b[k + lag]` over their overlap; nil when the overlap
    /// is shorter than `minOverlap` or either side is flat there.
    static func pearson(_ a: [Double], _ b: [Double], lag: Int, minOverlap: Int) -> Double? {
        let k0 = max(0, -lag)
        let k1 = min(a.count, b.count - lag)
        let n = k1 - k0
        guard n >= max(minOverlap, 8) else { return nil }
        var sumA = 0.0, sumB = 0.0
        for k in k0..<k1 { sumA += a[k]; sumB += b[k + lag] }
        let meanA = sumA / Double(n)
        let meanB = sumB / Double(n)
        var cross = 0.0, varA = 0.0, varB = 0.0
        for k in k0..<k1 {
            let x = a[k] - meanA
            let y = b[k + lag] - meanB
            cross += x * y
            varA += x * x
            varB += y * y
        }
        guard varA > 1e-12, varB > 1e-12 else { return nil }
        return cross / (varA * varB).squareRoot()
    }

    /// Where a parabola through three scores around a peak tops out, relative to the middle one.
    static func parabolicPeak(_ left: Double, _ middle: Double, _ right: Double) -> Double {
        guard left > -2, right > -2 else { return 0 }
        let curvature = left - 2 * middle + right
        guard curvature < 0 else { return 0 }
        return min(max(0.5 * (left - right) / curvature, -0.5), 0.5)
    }
}

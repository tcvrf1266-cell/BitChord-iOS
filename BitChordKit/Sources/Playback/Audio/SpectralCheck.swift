import Accelerate
import AVFoundation

// Ports Mornye's "fake Hi-Res" check (github.com/mornyeapp/Mornye) to BitChord: a lossless file
// whose spectrum stops dead at 16–20 kHz was made from an MP3/AAC, and a 96 kHz file with nothing
// above the CD band was made from a CD-quality copy. Neither shows in the format, the bit depth or
// the bitrate — only in what the samples hold.

/// What the spectrum of a lossless track says about where it came from.
public struct SpectralVerdict: Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        /// Content reaches the top of the band the format can carry.
        case fullBand
        /// A brick-wall cut below 20 kHz: the shape MP3 and AAC encoders leave.
        case lossyOrigin
        /// A hi-res file (88.2 kHz and up) with nothing above the CD band.
        case upsampledFromCD
        /// Too quiet, too short or too unusual to tell.
        case inconclusive
    }

    public var kind: Kind
    /// Where the content stops: the cut, or the highest frequency still carrying sound.
    public var ceilingHz: Double
    public var sampleRate: Double

    public init(kind: Kind, ceilingHz: Double, sampleRate: Double) {
        self.kind = kind
        self.ceilingHz = ceilingHz
        self.sampleRate = sampleRate
    }
}

/// Averages the power spectrum of mono audio and reads the verdict off it. Pure, so the tests can
/// feed it synthetic signals.
final class SpectralAnalyzer {
    static let fftLength = 8_192
    /// Width of the bands the spectrum is read in. Narrow enough to place a cut within ±100 Hz.
    static let bandWidth: Double = 100
    /// A cut is at least this much quieter just above it than just below it...
    static let cliffDrop: Double = 24
    /// ...within this distance on either side: a lowpass filter, not a natural roll-off.
    static let cliffSpan: Double = 600
    /// Below this the cut is an encoder's: LAME at 320 kbps stops at 20 kHz, lower bitrates lower.
    static let lossyCeiling: Double = 20_200
    /// Above this a hi-res file holds something a CD couldn't.
    static let cdBand: Double = 22_500
    /// Below this the loudest part of the spectrum is near silence: nothing to read into it.
    static let quietReference: Double = -100

    let sampleRate: Double
    private var pending: [Float] = []
    private var power: [Double]
    private(set) var frames = 0
    private let window: [Float]
    private let setup: vDSP_DFT_Setup

    init(sampleRate: Double) {
        self.sampleRate = sampleRate
        power = [Double](repeating: 0, count: Self.fftLength / 2)
        window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: Self.fftLength, isHalfWindow: false)
        setup = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(Self.fftLength), .FORWARD)!
    }

    deinit {
        vDSP_DFT_DestroySetup(setup)
    }

    /// Adds mono samples. Frames overlap by half, so a short excerpt still averages many.
    func feed(_ samples: [Float]) {
        pending.append(contentsOf: samples)
        let n = Self.fftLength
        while pending.count >= n {
            analyse(Array(pending[0..<n]))
            pending.removeFirst(n / 2)
        }
    }

    /// Starts a new excerpt: the tail of the last one isn't joined onto the next.
    func breakExcerpt() {
        pending.removeAll(keepingCapacity: true)
    }

    private func analyse(_ frame: [Float]) {
        let n = Self.fftLength
        let windowed = vDSP.multiply(frame, window)
        var realIn = windowed
        var imagIn = [Float](repeating: 0, count: n)
        var realOut = [Float](repeating: 0, count: n)
        var imagOut = [Float](repeating: 0, count: n)
        vDSP_DFT_Execute(setup, &realIn, &imagIn, &realOut, &imagOut)
        let scale = 1 / Double(n * n)
        for bin in 0..<(n / 2) {
            let re = Double(realOut[bin]), im = Double(imagOut[bin])
            power[bin] += (re * re + im * im) * scale
        }
        frames += 1
    }

    /// Mean level (dB) of each `bandWidth` band from 0 Hz up.
    func bandLevels() -> [Double] {
        guard frames > 0 else { return [] }
        let binHz = sampleRate / Double(Self.fftLength)
        let nyquist = sampleRate / 2
        let bandCount = Int(nyquist / Self.bandWidth)
        var levels = [Double](repeating: -200, count: bandCount)
        for band in 0..<bandCount {
            let low = Int((Double(band) * Self.bandWidth / binHz).rounded(.up))
            let high = min(Int((Double(band + 1) * Self.bandWidth / binHz).rounded(.down)), power.count - 1)
            guard high >= low else { continue }
            var sum = 0.0
            for bin in low...high { sum += power[bin] }
            let mean = sum / Double(high - low + 1) / Double(frames)
            levels[band] = 10 * log10(max(mean, 1e-20))
        }
        return levels
    }

    func verdict() -> SpectralVerdict {
        let levels = bandLevels()
        let nyquist = sampleRate / 2
        let inconclusive = SpectralVerdict(kind: .inconclusive, ceilingHz: 0, sampleRate: sampleRate)
        guard frames >= 8, levels.count > 40 else { return inconclusive }
        func band(_ hz: Double) -> Int { min(max(Int(hz / Self.bandWidth), 0), levels.count - 1) }
        func mean(_ from: Double, _ to: Double) -> Double {
            let slice = levels[band(from)...band(to)]
            return slice.reduce(0, +) / Double(slice.count)
        }

        // The music's own level: the loudest band of the midrange.
        let reference = levels[band(200)...band(5_000)].max() ?? -200
        guard reference > Self.quietReference else { return inconclusive }

        // The steepest cut above 11 kHz, if one is steep enough and nothing comes back above it.
        let span = Self.cliffSpan
        let edge = nyquist - 300
        var cut: (hz: Double, drop: Double)?
        var hz = 11_000.0
        while hz + span + Self.bandWidth <= edge {
            let below = mean(hz - span, hz - Self.bandWidth)
            let above = mean(hz + Self.bandWidth, hz + span)
            let drop = below - above
            if drop >= Self.cliffDrop, drop > (cut?.drop ?? 0) {
                let rest = levels[band(hz + Self.bandWidth)...band(edge)].max() ?? -200
                if rest < below - Self.cliffDrop / 2 { cut = (hz, drop) }
            }
            hz += Self.bandWidth
        }

        if let cut, cut.hz <= Self.lossyCeiling {
            return SpectralVerdict(kind: .lossyOrigin, ceilingHz: cut.hz, sampleRate: sampleRate)
        }
        // Where sound stops: the highest band within 90 dB of the music, for the readout.
        let floor = reference - 90
        let top = levels.lastIndex(where: { $0 > floor }).map { Double($0 + 1) * Self.bandWidth } ?? 0
        let ceiling = cut?.hz ?? min(top, nyquist)
        if nyquist > Self.cdBand + 1_000 {
            // Hi-res: a resampler's filter leaves a cut at the CD band, or nothing at all above it
            // (real recordings carry at least their converter's noise up there).
            let aboveCD = mean(Self.cdBand + 500, min(nyquist - 500, 40_000))
            let justBelowCD = mean(18_000, 20_000)
            let cdCut = cut.map { $0.hz <= Self.cdBand } ?? false
            let emptyAbove = aboveCD < justBelowCD - 60 && aboveCD < reference - 110
            if cdCut || emptyAbove {
                return SpectralVerdict(kind: .upsampledFromCD, ceilingHz: cut?.hz ?? min(ceiling, Self.cdBand), sampleRate: sampleRate)
            }
        }
        return SpectralVerdict(kind: .fullBand, ceilingHz: ceiling, sampleRate: sampleRate)
    }
}

/// Runs ``SpectralAnalyzer`` on a track: three short excerpts (a fifth, half and four fifths of the
/// way in) decoded at the file's own rate, so the answer takes a second or two, not the song.
public enum SpectralCheck {
    /// Seconds decoded at each of the three points.
    static let excerptLength: Double = 8

    public static func run(asset: AVAsset) async throws -> SpectralVerdict {
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
            throw PlaybackSourceError.noAudioTrack
        }
        let duration = try await asset.load(.duration).seconds
        var analyzer: SpectralAnalyzer? = nil
        let starts: [Double]
        if duration.isFinite, duration > excerptLength * 4 {
            starts = [0.2, 0.5, 0.8].map { duration * $0 - excerptLength / 2 }
        } else {
            starts = [0]
        }
        for start in starts {
            try Task.checkCancellation()
            let reader = try AVAssetReader(asset: asset)
            reader.timeRange = CMTimeRange(
                start: CMTime(seconds: max(start, 0), preferredTimescale: 600),
                duration: CMTime(seconds: excerptLength, preferredTimescale: 600)
            )
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVLinearPCMIsFloatKey: true,
                AVLinearPCMBitDepthKey: 32,
                AVLinearPCMIsNonInterleaved: false,
                AVLinearPCMIsBigEndianKey: false,
            ])
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else { throw PlaybackSourceError.noAudioTrack }
            reader.add(output)
            guard reader.startReading() else { throw reader.error ?? PlaybackSourceError.noAudioTrack }
            defer { if reader.status == .reading { reader.cancelReading() } }
            analyzer?.breakExcerpt()
            while let sample = output.copyNextSampleBuffer() {
                try Task.checkCancellation()
                guard let description = CMSampleBufferGetFormatDescription(sample),
                      let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee,
                      let block = CMSampleBufferGetDataBuffer(sample) else { continue }
                let channels = max(Int(asbd.mChannelsPerFrame), 1)
                let count = CMBlockBufferGetDataLength(block) / MemoryLayout<Float>.size
                var interleaved = [Float](repeating: 0, count: count)
                let copied = interleaved.withUnsafeMutableBytes { raw in
                    CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: count * MemoryLayout<Float>.size, destination: raw.baseAddress!)
                }
                guard copied == kCMBlockBufferNoErr else { continue }
                if analyzer == nil { analyzer = SpectralAnalyzer(sampleRate: asbd.mSampleRate) }
                analyzer?.feed(Self.mono(interleaved, channels: channels))
            }
            if reader.status == .failed { throw reader.error ?? PlaybackSourceError.noAudioTrack }
        }
        guard let analyzer else { throw PlaybackSourceError.noAudioTrack }
        return analyzer.verdict()
    }

    static func mono(_ interleaved: [Float], channels: Int) -> [Float] {
        guard channels > 1 else { return interleaved }
        let frames = interleaved.count / channels
        var out = [Float](repeating: 0, count: frames)
        for frame in 0..<frames {
            var sum: Float = 0
            for channel in 0..<channels { sum += interleaved[frame * channels + channel] }
            out[frame] = sum / Float(channels)
        }
        return out
    }
}

import Accelerate
import AVFoundation
import Foundation

/// A stretch of a song as audio, with the frame it really starts at.
struct DecodedAudio: Sendable {
    var left: [Float]
    var right: [Float]
    var sampleRate: Double
    /// The source frame of `left[0]`.
    var firstFrame: Int

    /// The centre of the mix.
    var centre: [Float] { vDSP.multiply(0.5, vDSP.add(left, right)) }
}

/// Reads stretches of a song for the karaoke separation, each at the frame it says.
///
/// A file with an index (an M4A) is read anywhere, exactly. A raw FLAC has none: on an iPhone a
/// read into the middle of one starts at the nearest FLAC frame and is stamped with the time asked
/// for (log of 1.11.166: at 96 kHz the offset between the job's audio and the player's moved by up
/// to 48 ms from one check to the next, always by amounts that repeat every 4,608 frames, the
/// length of a FLAC frame there; an AAC stream's stayed put). A voice separated from such a read
/// lies beside the song's own, and comes and goes with every check. So a file without an index is
/// tried first against a read from its top, which is exact (``Method``).
struct KaraokeSongReader: Sendable {
    enum Method: Equatable, Sendable {
        /// Reads start anywhere.
        case anywhere
        /// Reads start at a FLAC frame (this many source frames each) and drop what comes before.
        case atFrames(of: Int)
        /// Every read decodes from the file's beginning and drops what comes before: exact in any
        /// file, and slower the further in it is.
        case fromTheTop

        var logName: String {
            switch self {
            case .anywhere: return "anywhere"
            case .atFrames(let length): return "at FLAC frames of \(length)"
            case .fromTheTop: return "from the top"
            }
        }
    }

    /// Decodes source frames `start ..< end`, keeping only those from `keepFrom` on, as the system
    /// stamps them.
    typealias RawRead = @Sendable (_ start: Int, _ end: Int, _ keepFrom: Int) -> DecodedAudio?

    let sampleRate: Double
    let method: Method
    private let raw: RawRead

    init(sampleRate: Double, method: Method, raw: @escaping RawRead) {
        self.sampleRate = sampleRate
        self.method = method
        self.raw = raw
    }

    /// The audio from `from` to `to` seconds.
    func decode(from: Double, to: Double) -> DecodedAudio? {
        let first = max(0, Int((from * sampleRate).rounded()))
        return Self.read(first, Int((to * sampleRate).rounded()), method, raw)
    }

    private static func read(_ first: Int, _ end: Int, _ method: Method, _ raw: RawRead) -> DecodedAudio? {
        guard end > first else { return nil }
        switch method {
        case .anywhere: return raw(first, end, first)
        case .atFrames(let length): return raw(first / length * length, end, first)
        case .fromTheTop: return raw(0, end, first)
        }
    }

    /// Opens `track` of the song at `url`: its rate, and the cheapest way to read it exactly. Nil
    /// when its beginning can't be decoded.
    static func open(url: URL, asset: AVAsset, track: AVAssetTrack, playable: Double, indexed: Bool, onlyFromTheTop: Bool) -> (reader: KaraokeSongReader, note: String)? {
        guard let (sampleRate, raw) = rawRead(asset: asset, track: track) else { return nil }
        let trial = onlyFromTheTop ? Trial(method: .fromTheTop, note: "the other way moved")
            : indexed ? Trial(method: .anywhere, note: "the file has an index")
            : chooseMethod(sampleRate: sampleRate, frameLength: flacFrameLength(of: url), playable: playable, raw: raw)
        return (KaraokeSongReader(sampleRate: sampleRate, method: trial.method, raw: raw), trial.note)
    }

    // MARK: Choosing the method

    /// Where the method is tried: far enough in that a read can't come from the file's beginning,
    /// near enough that decoding up to it takes a fraction of a second. The second place is for a
    /// song that is silent at the first.
    static let trialSeconds = [20.0, 45.0]
    /// How much is compared, seconds, and how far around a read is looked for when it is off.
    private static let trialLength = 0.2
    private static let trialSearch = 12_000

    struct Trial: Sendable {
        var method: Method
        /// For the log: what each way of reading got.
        var note: String
    }

    /// The cheapest method that gives the same audio as a read from the top, at two places that
    /// lie differently in the file's FLAC frames. `frameLength`: the file's, when it is a FLAC with
    /// frames of one length. `playable`: how many seconds of the file are there.
    static func chooseMethod(sampleRate: Double, frameLength: Int?, playable: Double, raw: RawRead) -> Trial {
        let count = Int(trialLength * sampleRate)
        // Not at round places: those can happen to be the start of a frame.
        let unit = frameLength ?? 4_096
        var found: (first: Int, second: Int, truth: DecodedAudio)?
        for place in Set(trialSeconds.map { min($0, playable / 2) }).sorted() where place > 1 {
            let first = Int(place * sampleRate) / unit * unit + unit / 3
            let second = first + unit * 3 + unit / 2
            let from = max(0, first - trialSearch)
            guard let truth = raw(0, second + count + trialSearch, from), truth.firstFrame == from,
                  truth.left.count >= second - from + count else { continue }
            guard vDSP.rootMeanSquare(truth.centre) > 1e-4 else { continue }
            found = (first, second, truth)
            break
        }
        guard let (first, second, truth) = found else { return Trial(method: .fromTheTop, note: "nothing to compare with") }
        let song = truth.centre
        var notes: [String] = []
        let candidates = (frameLength.map { [Method.atFrames(of: $0)] } ?? []) + [.anywhere]
        var chosen: Method?
        for candidate in candidates {
            let off = [first, second].map { start -> Int? in
                guard let piece = read(start, start + count, candidate, raw), piece.left.count >= count / 2 else { return nil }
                return lag(of: Array(piece.centre.prefix(count)), saidToStartAt: piece.firstFrame, in: song, from: truth.firstFrame)
            }
            notes.append("\(candidate.logName) \(off.map { $0.map { String(format: "%+d", $0) } ?? "unclear" }.joined(separator: " and ")) frames off")
            if chosen == nil, off.allSatisfy({ $0 == 0 }) { chosen = candidate }
        }
        return Trial(method: chosen ?? .fromTheTop, note: notes.joined(separator: ", "))
    }

    /// How many frames later in the song `piece` really is than it says; 0 when it is where it
    /// says, nil when it isn't found nearby.
    private static func lag(of piece: [Float], saidToStartAt start: Int, in song: [Float], from songStart: Int) -> Int? {
        let at = start - songStart
        if at >= 0, at < song.count {
            let count = min(piece.count, song.count - at)
            // The same file decoded twice: the same samples.
            if count > 1_000, vDSP.maximumMagnitude(vDSP.subtract(piece[0..<count], song[at..<(at + count)])) < 1e-5 { return 0 }
        }
        let found = KaraokeStemJob.bestLag(player: Array(piece.prefix(4_096)), playerStart: start, mine: song, mineStart: songStart,
                                           step: 1, search: trialSearch)
        return found.flatMap { $0.match > 0.999 ? $0.offset : nil }
    }

    /// The length of a FLAC's frames from its header, when they all have the same (nil otherwise
    /// and for any other file).
    static func flacFrameLength(of url: URL) -> Int? {
        guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        return (try? file.read(upToCount: 12)).flatMap { flacFrameLength(header: [UInt8]($0)) }
    }

    /// "fLaC", the STREAMINFO block's header (4 bytes), then the shortest and the longest block.
    static func flacFrameLength(header: [UInt8]) -> Int? {
        guard header.count >= 12, Array(header[0..<4]) == Array("fLaC".utf8), header[4] & 0x7F == 0 else { return nil }
        let shortest = Int(header[8]) << 8 | Int(header[9])
        let longest = Int(header[10]) << 8 | Int(header[11])
        return shortest == longest && longest >= 16 ? longest : nil
    }

    // MARK: The system's reader

    /// The source rate and a raw read of `track`; nil when its beginning can't be decoded.
    static func rawRead(asset: AVAsset, track: AVAssetTrack) -> (sampleRate: Double, read: RawRead)? {
        guard let rate = decode(asset: asset, track: track, from: .zero, to: CMTime(value: 1, timescale: 2), keepFrom: 0)?.sampleRate else { return nil }
        let shared = Unchecked(value: (asset, track))
        return (rate, { start, end, keepFrom in
            let scale = CMTimeScale(rate.rounded())
            return decode(asset: shared.value.0, track: shared.value.1, from: CMTime(value: CMTimeValue(start), timescale: scale),
                          to: CMTime(value: CMTimeValue(end), timescale: scale), keepFrom: keepFrom)
        })
    }

    /// AVFoundation's objects are only read from here, one read at a time each with its own reader.
    private struct Unchecked<Value>: @unchecked Sendable { let value: Value }

    private static func decode(asset: AVAsset, track: AVAssetTrack, from: CMTime, to: CMTime, keepFrom: Int) -> DecodedAudio? {
        guard to > from, let reader = try? AVAssetReader(asset: asset) else { return nil }
        reader.timeRange = CMTimeRange(start: from, end: to)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsNonInterleaved: false,
            AVLinearPCMIsBigEndianKey: false,
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        guard reader.startReading() else { return nil }
        var left: [Float] = []
        var right: [Float] = []
        var sampleRate = 0.0
        var firstFrame = 0
        /// The frame the next buffer starts at: the first one's time, then counted.
        var next: Int?
        while let sample = output.copyNextSampleBuffer() {
            guard let format = CMSampleBufferGetFormatDescription(sample),
                  let description = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee,
                  let block = CMSampleBufferGetDataBuffer(sample) else { continue }
            let channels = Int(description.mChannelsPerFrame)
            let frames = CMSampleBufferGetNumSamples(sample)
            guard channels > 0, frames > 0, description.mSampleRate > 0 else { continue }
            if next == nil {
                sampleRate = description.mSampleRate
                next = Int((CMSampleBufferGetPresentationTimeStamp(sample).seconds * sampleRate).rounded())
            }
            let start = next ?? 0
            next = start + frames
            let dropped = max(0, keepFrom - start)
            guard dropped < frames else { continue }
            if left.isEmpty {
                firstFrame = start + dropped
                let wanted = max(0, Int(to.seconds * sampleRate) - firstFrame) + frames
                left.reserveCapacity(wanted)
                right.reserveCapacity(wanted)
            }
            var data = [Float](repeating: 0, count: (frames - dropped) * channels)
            let status = data.withUnsafeMutableBytes { bytes in
                CMBlockBufferCopyDataBytes(block, atOffset: dropped * channels * MemoryLayout<Float>.size, dataLength: bytes.count,
                                           destination: bytes.baseAddress!)
            }
            guard status == kCMBlockBufferNoErr else {
                reader.cancelReading()
                return nil
            }
            for frame in 0..<(frames - dropped) {
                let base = frame * channels
                left.append(data[base])
                right.append(data[base + min(1, channels - 1)])
            }
        }
        guard reader.status == .completed, !left.isEmpty else { return nil }
        return DecodedAudio(left: left, right: right, sampleRate: sampleRate, firstFrame: firstFrame)
    }
}

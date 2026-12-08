import AVFoundation
import Foundation

// Ports BitChord Android 1.10.1's DSD support: playback/dsd/DsdFormat.kt (the containers and the
// decimation filter), DsdDecoders.kt and cpp/dsd/dsd_decimator.cpp (the decimator), and the tag
// reading in DsdExtractor.kt.
//
// iOS difference: Android decodes while it plays, inside its Media3 extractor, so the rest of its
// pipeline sees 176.4 kHz PCM. AVPlayer has no such hook, so a picked .dsf or .dff is decoded once,
// at import, through the same filter to the same 176.4 kHz, and kept as 24-bit ALAC: lossless at
// that resolution, smaller than the DSD it came from, and from then on an ordinary library file
// (playback, Automix, CarPlay, offline backup). DST-compressed DFF (SACD rips) isn't decoded.

/// The two DSD containers.
public enum DsdContainer: String, Sendable {
    case dsf, dff
}

/// One DSD stream as its container describes it, and the PCM it decodes to.
public struct DsdFormat: Sendable, Equatable {
    /// What every DSD rate is decimated to: high enough that the low-pass sits well above the
    /// audible band, a whole fraction of every DSD rate.
    public static let pcmRate = 176_400
    /// DSD64 through DSD1024.
    public static let supportedBitRates = [2_822_400, 5_644_800, 11_289_600, 22_579_200, 45_158_400]
    /// DSF stores each channel in blocks of this many bytes, the channels' blocks interleaved.
    public static let dsfBlockBytes = 4_096

    public var container: DsdContainer
    /// 1-bit samples per second, per channel.
    public var bitRate: Int
    public var channels: Int
    /// 1-bit samples per channel.
    public var sampleCount: Int64
    public var dataOffset: Int64
    public var dataBytes: Int64
    /// DSF's "1 bit per sample" order: the earliest sample in each byte's lowest bit.
    public var leastSignificantBitFirst: Bool

    public init(
        container: DsdContainer, bitRate: Int, channels: Int, sampleCount: Int64,
        dataOffset: Int64, dataBytes: Int64, leastSignificantBitFirst: Bool = false
    ) {
        self.container = container
        self.bitRate = bitRate
        self.channels = channels
        self.sampleCount = sampleCount
        self.dataOffset = dataOffset
        self.dataBytes = dataBytes
        self.leastSignificantBitFirst = leastSignificantBitFirst
    }

    public var decimation: Int { bitRate / Self.pcmRate }
    public var pcmFrames: Int64 { (sampleCount + Int64(decimation) - 1) / Int64(decimation) }
    public var bytesPerChannel: Int64 { (sampleCount + 7) / 8 }
    /// 512 taps at DSD64, scaling with the rate (Android's `tapsFor`).
    public var filterTaps: Int { 32 * decimation }
    public var durationSeconds: Double { Double(sampleCount) / Double(bitRate) }
    /// "DSD64", "DSD128", …
    public var rateName: String { "DSD\(bitRate / 44_100)" }

    /// The data bytes the container needs for ``sampleCount``: DSF pads each channel to whole blocks.
    var requiredDataBytes: Int64 {
        switch container {
        case .dsf:
            let block = Int64(Self.dsfBlockBytes)
            return (bytesPerChannel + block - 1) / block * block * Int64(channels)
        case .dff:
            return bytesPerChannel * Int64(channels)
        }
    }

    func validate() throws {
        guard Self.supportedBitRates.contains(bitRate) else { throw DsdError.unsupported("Use DSD64 through DSD1024.") }
        guard (1...2).contains(channels) else { throw DsdError.unsupported("Use mono or stereo DSD.") }
        guard sampleCount >= 1, sampleCount <= Int64(bitRate) * 86_400 else { throw DsdError.malformed("Invalid DSD duration.") }
        guard dataOffset >= 0, dataBytes >= requiredDataBytes else { throw DsdError.malformed("DSD sample count does not match its data.") }
    }
}

/// The title, artist, album and cover a DSD file carries (DSF's ID3 tag, DFF's `DIIN` and `ID3 `).
public struct DsdTags: Sendable, Equatable {
    public var title: String?
    public var artist: String?
    public var album: String?
    public var artwork: Data?

    public init(title: String? = nil, artist: String? = nil, album: String? = nil, artwork: Data? = nil) {
        self.title = title
        self.artist = artist
        self.album = album
        self.artwork = artwork
    }

    /// Fills what this lacks from `other`.
    mutating func merge(_ other: DsdTags) {
        title = title ?? other.title
        artist = artist ?? other.artist
        album = album ?? other.album
        artwork = artwork ?? other.artwork
    }
}

public struct DsdFile: Sendable, Equatable {
    public var format: DsdFormat
    public var tags: DsdTags
}

public enum DsdError: Error, Equatable, Sendable {
    case malformed(String)
    case unsupported(String)
    case truncated
}

/// Reads DSD files and decodes them to ALAC.
public enum DsdTranscoder {
    public static let fileExtensions: Set<String> = ["dsf", "dff"]
    /// Tags bigger than this are skipped (a cover is rarely past 1 MB).
    static let maxMetadataBytes = 4 * 1_024 * 1_024

    public static func isDsd(_ url: URL) -> Bool {
        fileExtensions.contains(url.pathExtension.lowercased())
    }

    // MARK: - Reading the container

    /// The stream's format and tags. Blocking file reads: call it off the main thread.
    public static func read(_ url: URL) throws -> DsdFile {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let length = Int64(try handle.seekToEnd())
        let magic = try bytes(handle, at: 0, count: 4)
        switch ascii(magic, 0) {
        case "DSD ": return try readDsf(handle, length: length)
        case "FRM8": return try readDff(handle, length: length)
        default: throw DsdError.unsupported("Not a DSF or DFF file.")
        }
    }

    private static func readDsf(_ handle: FileHandle, length: Int64) throws -> DsdFile {
        // "DSD " chunk (28 bytes), then the "fmt " chunk's header.
        let head = try bytes(handle, at: 0, count: 40)
        guard u64le(head, 4) == 28, ascii(head, 28) == "fmt " else { throw DsdError.malformed("Invalid DSF header.") }
        let metadataOffset = Int64(clamping: u64le(head, 20))
        let fmtSize = Int64(clamping: u64le(head, 32))
        guard (52...4_096).contains(fmtSize) else { throw DsdError.malformed("Invalid DSF format size.") }
        let body = try bytes(handle, at: 40, count: Int(fmtSize) - 12)
        guard u32le(body, 0) == 1, u32le(body, 4) == 0 else { throw DsdError.unsupported("Unsupported DSF format.") }
        let layout = Int(u32le(body, 8))
        let channels = Int(u32le(body, 12))
        guard layout == channels, (1...2).contains(channels) else { throw DsdError.unsupported("Use mono or stereo DSF.") }
        let rate = Int(u32le(body, 16))
        let bits = u32le(body, 20)
        guard bits == 1 || bits == 8 else { throw DsdError.malformed("Invalid DSF bit order.") }
        let samples = Int64(clamping: u64le(body, 24))
        guard u32le(body, 32) == UInt32(DsdFormat.dsfBlockBytes) else { throw DsdError.unsupported("Unsupported DSF block size.") }

        let dataAt = 28 + fmtSize
        let dataHead = try bytes(handle, at: dataAt, count: 12)
        guard ascii(dataHead, 0) == "data" else { throw DsdError.malformed("Missing DSF data.") }
        let dataSize = Int64(clamping: u64le(dataHead, 4))
        guard dataSize >= 12 else { throw DsdError.malformed("Invalid DSF data size.") }
        let format = DsdFormat(
            container: .dsf, bitRate: rate, channels: channels, sampleCount: samples,
            dataOffset: dataAt + 12, dataBytes: dataSize - 12, leastSignificantBitFirst: bits == 1
        )
        try format.validate()
        guard format.dataOffset + format.requiredDataBytes <= length else { throw DsdError.truncated }

        var tags = DsdTags()
        if metadataOffset > 0, metadataOffset + 10 <= length,
           let header = try? bytes(handle, at: metadataOffset, count: 10), ascii(header, 0).hasPrefix("ID3") {
            let size = 10 + ID3Tag.syncsafe(header, 6)
            if size <= maxMetadataBytes, metadataOffset + Int64(size) <= length,
               let tag = try? bytes(handle, at: metadataOffset, count: size) {
                tags = ID3Tag.parse(tag)
            }
        }
        return DsdFile(format: format, tags: tags)
    }

    private static func readDff(_ handle: FileHandle, length: Int64) throws -> DsdFile {
        let head = try bytes(handle, at: 0, count: 16)
        guard ascii(head, 12) == "DSD " else { throw DsdError.unsupported("Unsupported DFF form.") }
        let formSize = Int64(clamping: u64be(head, 4))
        let end = min(length, formSize > Int64.max - 12 ? Int64.max : formSize + 12)
        var position: Int64 = 16
        var rate = 0
        var channels = 0
        var compression: String?
        var dataOffset: Int64 = -1
        var dataBytes: Int64 = 0
        var tags = DsdTags()
        var chunks = 0
        while position + 12 <= end, chunks < 4_096 {
            chunks += 1
            let header = try bytes(handle, at: position, count: 12)
            let id = ascii(header, 0)
            let size = Int64(clamping: u64be(header, 4))
            let body = position + 12
            guard size >= 0, size <= end - body else {
                // A sound chunk running past the end is a truncated file; anything else ends the scan.
                if id == "DSD " || id == "DST " { throw DsdError.truncated }
                break
            }
            switch id {
            case "PROP":
                guard size <= 65_536 else { throw DsdError.malformed("Invalid DFF properties.") }
                let properties = try bytes(handle, at: body, count: Int(size))
                guard properties.count >= 4, ascii(properties, 0) == "SND " else { throw DsdError.malformed("Invalid DFF properties.") }
                var p = 4
                while p + 12 <= properties.count {
                    let subID = ascii(properties, p)
                    let subSize = Int(clamping: u64be(properties, p + 4))
                    let start = p + 12
                    guard subSize >= 0, subSize <= properties.count - start else { break }
                    switch subID {
                    case "FS  " where subSize >= 4: rate = Int(u32be(properties, start))
                    case "CHNL" where subSize >= 2: channels = Int(u16be(properties, start))
                    case "CMPR" where subSize >= 4: compression = ascii(properties, start)
                    default: break
                    }
                    p = start + subSize + (subSize & 1)
                }
            case "DSD ":
                dataOffset = body
                dataBytes = size
            case "DST ":
                throw DsdError.unsupported("DST-compressed DSD isn't supported.")
            case "DIIN" where size <= Int64(maxMetadataBytes):
                tags.merge(diinTags(try bytes(handle, at: body, count: Int(size))))
            case "ID3 " where size <= Int64(maxMetadataBytes):
                // An ID3 tag outranks DIIN's plain title and artist: it has the album and cover too.
                var id3 = ID3Tag.parse(try bytes(handle, at: body, count: Int(size)))
                id3.merge(tags)
                tags = id3
            default:
                break
            }
            position = body + size + (size & 1)
        }
        if compression == "DST " { throw DsdError.unsupported("DST-compressed DSD isn't supported.") }
        guard compression == nil || compression == "DSD " else { throw DsdError.unsupported("Unsupported DFF compression.") }
        guard dataOffset >= 0, channels > 0 else { throw DsdError.malformed("Missing DFF sound data.") }
        guard dataBytes % Int64(channels) == 0 else { throw DsdError.malformed("Misaligned DFF data.") }
        let format = DsdFormat(
            container: .dff, bitRate: rate, channels: channels, sampleCount: dataBytes / Int64(channels) * 8,
            dataOffset: dataOffset, dataBytes: dataBytes
        )
        try format.validate()
        return DsdFile(format: format, tags: tags)
    }

    /// DFF's `DIIN` chunk: `DIAR` (artist) and `DITI` (title), each a count-prefixed string.
    private static func diinTags(_ payload: [UInt8]) -> DsdTags {
        var tags = DsdTags()
        var p = 0
        var count = 0
        while p + 12 <= payload.count, count < 1_024 {
            count += 1
            let id = ascii(payload, p)
            let size = Int(clamping: u64be(payload, p + 4))
            let start = p + 12
            guard size >= 0, size <= payload.count - start else { break }
            if id == "DIAR" || id == "DITI", size >= 4 {
                let length = Int(u32be(payload, start))
                if length > 0, length <= size - 4 {
                    let raw = payload[(start + 4)..<(start + 4 + length)]
                    let text = (String(bytes: raw, encoding: .utf8) ?? String(bytes: raw, encoding: .isoLatin1))?
                        .trimmingCharacters(in: CharacterSet(charactersIn: "\0").union(.whitespacesAndNewlines))
                    if let text, !text.isEmpty {
                        if id == "DIAR" { tags.artist = tags.artist ?? text } else { tags.title = tags.title ?? text }
                    }
                }
            }
            p = start + size + (size & 1)
        }
        return tags
    }

    // MARK: - Decoding

    /// Output frames decoded per pass: a fraction of a second, so memory stays flat whatever the length.
    static let framesPerPass = 16_384

    /// Decodes `file` (read from `source`) to 24-bit ALAC at 176.4 kHz, written to `destination`, an
    /// `.m4a` path. Blocking: call it off the main thread. Throws `CancellationError` when
    /// `isCancelled` says stop; the caller removes the partial file.
    public static func transcode(
        _ file: DsdFile, from source: URL, to destination: URL, isCancelled: () -> Bool = { false }
    ) throws {
        let format = file.format
        try format.validate()
        let handle = try FileHandle(forReadingFrom: source)
        defer { try? handle.close() }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatAppleLossless,
            AVSampleRateKey: Double(DsdFormat.pcmRate),
            AVNumberOfChannelsKey: format.channels,
            AVEncoderBitDepthHintKey: 24,
        ]
        let output = try AVAudioFile(forWriting: destination, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: output.processingFormat, frameCapacity: AVAudioFrameCount(framesPerPass)),
              let channelData = buffer.floatChannelData, Int(output.processingFormat.channelCount) == format.channels else {
            throw DsdError.unsupported("This device can't write the decoded audio.")
        }
        let decimator = DsdDecimator(format: format)
        let total = format.bytesPerChannel
        let frames = format.pcmFrames
        var frame: Int64 = 0
        while frame < frames {
            if isCancelled() { throw CancellationError() }
            let end = min(frames, frame + Int64(framesPerPass))
            let (low, high) = decimator.byteRange(frames: frame..<end, total: total)
            let streams = try channelStreams(handle, format: format, from: low, to: high)
            let outputs = UncheckedPointer(channelData)
            let first = frame
            DispatchQueue.concurrentPerform(iterations: format.channels) { channel in
                streams[channel].withUnsafeBufferPointer { stream in
                    decimator.render(stream, origin: low, total: total, frames: first..<end, into: outputs.value[channel])
                }
            }
            buffer.frameLength = AVAudioFrameCount(end - frame)
            try output.write(from: buffer)
            frame = end
        }
    }

    /// Each channel's bytes `low..<high` of its stream, most significant bit first.
    static func channelStreams(_ handle: FileHandle, format: DsdFormat, from low: Int64, to high: Int64) throws -> [[UInt8]] {
        let count = Int(max(0, high - low))
        var streams = [[UInt8]](repeating: [UInt8](repeating: 0, count: count), count: format.channels)
        guard count > 0 else { return streams }
        let channels = format.channels
        switch format.container {
        case .dsf:
            // Whole block groups, read in one go, then each channel's part of each block.
            let block = Int64(DsdFormat.dsfBlockBytes)
            let firstBlock = low / block
            let lastBlock = (high - 1) / block
            let raw = try bytes(handle, at: format.dataOffset + firstBlock * block * Int64(channels),
                                count: Int((lastBlock - firstBlock + 1) * block) * channels)
            let reverse = format.leastSignificantBitFirst
            let reversal = bitReversed
            raw.withUnsafeBufferPointer { raw in
                for channel in 0..<channels {
                    streams[channel].withUnsafeMutableBufferPointer { out in
                        var index = low
                        var o = 0
                        while index < high {
                            let blockIndex = index / block
                            let within = index % block
                            let run = Int(min(block - within, high - index))
                            let base = Int((blockIndex - firstBlock) * block) * channels + channel * Int(block) + Int(within)
                            for i in 0..<run {
                                let byte = raw[base + i]
                                out[o + i] = reverse ? reversal[Int(byte)] : byte
                            }
                            o += run
                            index += Int64(run)
                        }
                    }
                }
            }
        case .dff:
            let raw = try bytes(handle, at: format.dataOffset + low * Int64(channels), count: count * channels)
            raw.withUnsafeBufferPointer { raw in
                for channel in 0..<channels {
                    streams[channel].withUnsafeMutableBufferPointer { out in
                        for i in 0..<count { out[i] = raw[i * channels + channel] }
                    }
                }
            }
        }
        return streams
    }

    static let bitReversed: [UInt8] = (0..<256).map { value in
        var reversed: UInt8 = 0
        for bit in 0..<8 where value & (1 << bit) != 0 { reversed |= UInt8(1 << (7 - bit)) }
        return reversed
    }

    // MARK: - Bytes

    static func bytes(_ handle: FileHandle, at offset: Int64, count: Int) throws -> [UInt8] {
        guard offset >= 0, count >= 0 else { throw DsdError.malformed("Invalid DSD offset.") }
        try handle.seek(toOffset: UInt64(offset))
        let data = try handle.read(upToCount: count) ?? Data()
        guard data.count == count else { throw DsdError.truncated }
        return [UInt8](data)
    }

    static func ascii(_ bytes: [UInt8], _ offset: Int) -> String {
        guard offset >= 0, offset + 4 <= bytes.count else { return "" }
        return String(decoding: bytes[offset..<(offset + 4)], as: Unicode.ASCII.self)
    }

    static func u16be(_ b: [UInt8], _ o: Int) -> UInt16 {
        guard o >= 0, o + 2 <= b.count else { return 0 }
        return UInt16(b[o]) << 8 | UInt16(b[o + 1])
    }

    static func u32le(_ b: [UInt8], _ o: Int) -> UInt32 {
        guard o >= 0, o + 4 <= b.count else { return 0 }
        return (0..<4).reduce(UInt32(0)) { $0 | UInt32(b[o + $1]) << (8 * UInt32($1)) }
    }

    static func u32be(_ b: [UInt8], _ o: Int) -> UInt32 {
        guard o >= 0, o + 4 <= b.count else { return 0 }
        return (0..<4).reduce(UInt32(0)) { $0 << 8 | UInt32(b[o + $1]) }
    }

    static func u64le(_ b: [UInt8], _ o: Int) -> UInt64 {
        guard o >= 0, o + 8 <= b.count else { return 0 }
        return (0..<8).reduce(UInt64(0)) { $0 | UInt64(b[o + $1]) << (8 * UInt64($1)) }
    }

    static func u64be(_ b: [UInt8], _ o: Int) -> UInt64 {
        guard o >= 0, o + 8 <= b.count else { return 0 }
        return (0..<8).reduce(UInt64(0)) { $0 << 8 | UInt64(b[o + $1]) }
    }
}

/// Hands the channel pointers to the decoding threads; each writes only its own channel.
private struct UncheckedPointer: @unchecked Sendable {
    let value: UnsafePointer<UnsafeMutablePointer<Float>>
    init(_ value: UnsafePointer<UnsafeMutablePointer<Float>>) { self.value = value }
}

/// DSD -> 176.4 kHz float PCM: one long FIR low-pass (``DsdFilter``) evaluated once per
/// `decimation` input bits. The input comes in whole bytes, so each group of eight taps is
/// precomputed for all 256 byte values: one lookup per byte of the window instead of eight
/// multiply-adds. Output frame f is centred on input bit f × decimation (Android's alignment).
final class DsdDecimator: @unchecked Sendable {
    /// Taps / 8: the window's length in bytes.
    let groups: Int
    /// Input bytes per output frame.
    let step: Int
    private let tables: [Float]

    init(format: DsdFormat) {
        let coefficients = DsdFilter.coefficients(bitRate: format.bitRate, taps: format.filterTaps)
        groups = format.filterTaps / 8
        step = format.decimation / 8
        var tables = [Float](repeating: 0, count: groups * 256)
        for group in 0..<groups {
            for value in 0..<256 {
                var sum = 0.0
                // Bit b of a byte is its (7 - b)th sample in time; the newest byte's lowest bit meets tap 0.
                for bit in 0..<8 { sum += coefficients[group * 8 + bit] * (value & (1 << bit) != 0 ? 1 : -1) }
                tables[group * 256 + value] = Float(sum)
            }
        }
        self.tables = tables
    }

    /// One past the last byte output frame `f` reads: its window is the `groups` bytes before this.
    @inline(__always)
    func windowEnd(_ f: Int64) -> Int64 { f * Int64(step) + Int64(groups / 2) }

    /// The stream bytes `frames` read, clamped to the stream's `total` bytes.
    func byteRange(frames: Range<Int64>, total: Int64) -> (Int64, Int64) {
        guard let last = frames.last else { return (0, 0) }
        let high = min(total, windowEnd(last))
        let low = min(high, max(0, windowEnd(frames.lowerBound) - Int64(groups)))
        return (low, high)
    }

    /// Decodes one channel's `frames` into `output`. `stream` holds the channel's bytes from
    /// absolute byte `origin`, at least ``byteRange(frames:total:)``; bytes outside 0..<`total`
    /// are the edges of the track and add nothing.
    func render(_ stream: UnsafeBufferPointer<UInt8>, origin: Int64, total: Int64, frames: Range<Int64>, into output: UnsafeMutablePointer<Float>) {
        let groups = groups
        tables.withUnsafeBufferPointer { tables in
            guard let table = tables.baseAddress else { return }
            var o = 0
            for f in frames {
                let end = windowEnd(f)
                var sum = 0.0
                if end - Int64(groups) >= 0, end <= total, let base = stream.baseAddress {
                    let newest = base + Int(end - 1 - origin)
                    var g = 0
                    while g < groups {
                        sum += Double(table[g &* 256 &+ Int(newest[-g])])
                        g &+= 1
                    }
                } else {
                    for g in 0..<groups {
                        let index = end - 1 - Int64(g)
                        guard index >= 0, index < total else { continue }
                        let local = Int(index - origin)
                        guard local >= 0, local < stream.count else { continue }
                        sum += Double(table[g * 256 + Int(stream[local])])
                    }
                }
                output[o] = Float(min(1, max(-1, sum)))
                o += 1
            }
        }
    }
}

/// The decimation low-pass: a Blackman-windowed sinc with its corner at 48 kHz, normalised to unity
/// gain. Everything above it is DSD's noise-shaped hiss, which climbs steeply past the audible band
/// and would otherwise alias down into it.
enum DsdFilter {
    static let cutoffHz = 48_000.0

    static func coefficients(bitRate: Int, taps: Int) -> [Double] {
        let cutoff = cutoffHz / Double(bitRate)
        let span = Double(taps - 1)
        var values = (0..<taps).map { i -> Double in
            let x = Double(i) - span / 2
            let window = 0.42 - 0.5 * cos(2 * .pi * Double(i) / span) + 0.08 * cos(4 * .pi * Double(i) / span)
            return sin(2 * .pi * cutoff * x) / (.pi * x) * window
        }
        let sum = values.reduce(0, +)
        for i in values.indices { values[i] /= sum }
        return values
    }
}

/// Just enough ID3v2 (2.2, 2.3, 2.4) for a DSD file's title, artist, album and front cover.
enum ID3Tag {
    static func syncsafe(_ b: [UInt8], _ o: Int) -> Int {
        guard o >= 0, o + 4 <= b.count else { return 0 }
        return (0..<4).reduce(0) { $0 << 7 | Int(b[o + $1] & 0x7f) }
    }

    /// Undoes ID3 unsynchronisation: every 0xFF 0x00 back to 0xFF.
    static func resynchronised(_ bytes: ArraySlice<UInt8>) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        var previous: UInt8 = 0
        for byte in bytes {
            if !(previous == 0xff && byte == 0) { out.append(byte) }
            previous = byte
        }
        return out
    }

    static func parse(_ bytes: [UInt8]) -> DsdTags {
        var tags = DsdTags()
        guard bytes.count >= 10, bytes[0] == 0x49, bytes[1] == 0x44, bytes[2] == 0x33 else { return tags }
        let major = Int(bytes[3])
        guard (2...4).contains(major) else { return tags }
        let flags = bytes[5]
        let size = syncsafe(bytes, 6)
        var tag = Array(bytes[10..<min(bytes.count, 10 + size)])
        if flags & 0x80 != 0, major < 4 { tag = resynchronised(tag[...]) }
        var p = 0
        if flags & 0x40 != 0, major >= 3 {
            p = major == 3 ? 4 + Int(DsdTranscoder.u32be(tag, 0)) : syncsafe(tag, 0)
        }
        let idLength = major == 2 ? 3 : 4
        let headerLength = major == 2 ? 6 : 10
        var cover: Data?
        var anyPicture: Data?
        while p >= 0, p + headerLength <= tag.count {
            guard tag[p] != 0 else { break }
            let id = String(decoding: tag[p..<(p + idLength)], as: Unicode.ASCII.self)
            let frameSize: Int
            switch major {
            case 2: frameSize = Int(tag[p + 3]) << 16 | Int(tag[p + 4]) << 8 | Int(tag[p + 5])
            case 3: frameSize = Int(DsdTranscoder.u32be(tag, p + 4))
            default: frameSize = syncsafe(tag, p + 4)
            }
            let start = p + headerLength
            guard frameSize > 0, frameSize <= tag.count - start else { break }
            var payload = Array(tag[start..<(start + frameSize)])
            p = start + frameSize
            if major >= 3 {
                let format = tag[start - 1]
                let compressedOrEncrypted = major == 3 ? format & 0xc0 != 0 : format & 0x0c != 0
                if compressedOrEncrypted { continue }
                if major == 4 {
                    if format & 0x02 != 0 { payload = resynchronised(payload[...]) }
                    if format & 0x01 != 0 { payload = payload.count > 4 ? Array(payload[4...]) : [] }
                }
            }
            switch id {
            case "TIT2", "TT2": tags.title = tags.title ?? text(payload)
            case "TPE1", "TP1": tags.artist = tags.artist ?? text(payload)
            case "TALB", "TAL": tags.album = tags.album ?? text(payload)
            case "APIC", "PIC":
                if let found = picture(payload, legacy: id == "PIC") {
                    if found.type == 3, cover == nil { cover = found.image }
                    if anyPicture == nil { anyPicture = found.image }
                }
            default: break
            }
        }
        tags.artwork = cover ?? anyPicture
        return tags
    }

    /// A text frame's first value.
    static func text(_ payload: [UInt8]) -> String? {
        guard let encoding = payload.first else { return nil }
        let body = payload.dropFirst()
        let decoded: String?
        switch encoding {
        case 0: decoded = String(bytes: body, encoding: .isoLatin1)
        case 1: decoded = String(bytes: body, encoding: .utf16)
        case 2: decoded = String(bytes: body, encoding: .utf16BigEndian)
        default: decoded = String(bytes: body, encoding: .utf8)
        }
        let first = decoded?.split(separator: "\0", omittingEmptySubsequences: true).first.map(String.init)
        let trimmed = first?.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed?.isEmpty == false ? trimmed : nil
    }

    /// An attached picture's type and image bytes.
    static func picture(_ payload: [UInt8], legacy: Bool) -> (type: UInt8, image: Data)? {
        guard payload.count > 4 else { return nil }
        let encoding = payload[0]
        var p = 1
        if legacy {
            p += 3
        } else {
            guard let end = payload[p...].firstIndex(of: 0) else { return nil }
            p = end + 1
        }
        guard p < payload.count else { return nil }
        let type = payload[p]
        p += 1
        // The description, terminated by one zero byte, or two (aligned) in UTF-16.
        if encoding == 1 || encoding == 2 {
            while p + 1 < payload.count, !(payload[p] == 0 && payload[p + 1] == 0) { p += 2 }
            p += 2
        } else {
            while p < payload.count, payload[p] != 0 { p += 1 }
            p += 1
        }
        guard p < payload.count else { return nil }
        let image = Data(payload[p...])
        return ImageKind.sniff(image) != nil ? (type: type, image: image) : nil
    }
}

import Foundation

/// Where every frame of a FLAC file is, and the header that shows the file to AVFoundation as FLAC
/// in MP4. No Android counterpart: ExoPlayer seeks in a raw FLAC by itself.
///
/// A raw FLAC doesn't say where a given second of it is. AVFoundation asked for precise timing finds
/// out by walking the file from its first frame, and on iOS 27 it does so at the first seek, while
/// the listener waits: 2.7 s of silence in a 192 kHz song already whole on disk (log of 2026-12-24).
/// Opening a second copy ahead of time doesn't help, as opening it no longer walks anything.
///
/// So the walk is done here, once the file is all on disk, and its result put where AVFoundation
/// looks first: an MP4's sample tables. The frames themselves are served as they are in the file, so
/// the sound is the same to the bit, and every seek lands on its frame at once.
///
/// Built only from a file understood completely, every frame numbered after the last and their
/// samples adding up to what the file says it holds; anything else is nil, and is served as it is.
struct FLACFrameList: Sendable, Equatable {
    struct StreamInfo: Sendable, Equatable {
        /// The `STREAMINFO` block's body, 34 bytes, which the MP4 repeats.
        let bytes: Data
        let sampleRate: UInt32
        let channels: UInt16
        let bitsPerSample: UInt16
        /// 0 when the encoder didn't know.
        let totalSamples: UInt64
        let minFrameBytes: Int

        init?(_ bytes: Data) {
            let b = [UInt8](bytes)
            guard b.count == 34 else { return nil }
            self.bytes = Data(b)
            minFrameBytes = Int(b[4]) << 16 | Int(b[5]) << 8 | Int(b[6])
            sampleRate = UInt32(b[10]) << 12 | UInt32(b[11]) << 4 | UInt32(b[12]) >> 4
            channels = UInt16(b[12] >> 1 & 7) + 1
            bitsPerSample = (UInt16(b[12] & 1) << 4 | UInt16(b[13] >> 4)) + 1
            totalSamples = UInt64(b[13] & 15) << 32 | b[14..<18].reduce(0) { $0 << 8 | UInt64($1) }
            guard sampleRate > 0 else { return nil }
        }
    }

    let info: StreamInfo
    /// Where the first frame starts; the rest follow one another to the end of the file.
    let start: Int64
    private(set) var sizes: [UInt32] = []
    /// Runs of frames of one length, in samples.
    private(set) var durations: [(count: UInt32, samples: UInt32)] = []
    private(set) var samples: UInt64 = 0

    static func == (a: Self, b: Self) -> Bool {
        a.info == b.info && a.start == b.start && a.sizes == b.sizes && a.durations.elementsEqual(b.durations, by: ==)
    }

    // MARK: Reading the file

    /// Reads the file through `read` (an offset and how much to bring at most; empty at the end).
    static func read(length: Int64, piece: Int = 1 << 20, read: (Int64, Int) async throws -> Data) async throws -> FLACFrameList? {
        func exactly(_ offset: Int64, _ count: Int) async throws -> [UInt8]? {
            var all = [UInt8]()
            while all.count < count {
                let next = try await read(offset + Int64(all.count), count - all.count)
                guard !next.isEmpty else { return nil }
                all += next
            }
            return all
        }
        guard length > 42, let magic = try await exactly(0, 4), magic.elementsEqual("fLaC".utf8) else { return nil }
        var at: Int64 = 4
        var info: StreamInfo?
        while true {
            guard at + 4 < length, let head = try await exactly(at, 4) else { return nil }
            let size = Int(head[1]) << 16 | Int(head[2]) << 8 | Int(head[3])
            if head[0] & 0x7F == 0 {
                guard info == nil, size == 34, at + 38 < length, let body = try await exactly(at + 4, 34) else { return nil }
                info = StreamInfo(Data(body))
            }
            at += 4 + Int64(size)
            if head[0] & 0x80 != 0 { break }
        }
        guard let info, at < length else { return nil }

        var list = FLACFrameList(info: info, start: at)
        // The bytes in hand, from the frame being measured on; `base` is where they are in the file.
        var held = [UInt8](), base = at
        var current: Header?
        var search = 0
        while true {
            try Task.checkCancellation()
            let end = base + Int64(held.count)
            let next = end < length ? try await read(end, piece) : Data()
            guard end == length || !next.isEmpty else { return nil }
            held.append(contentsOf: next)
            let isLast = base + Int64(held.count) >= length

            // Frames that start with a whole header in hand.
            held.withUnsafeBufferPointer { bytes in
                while let found = list.nextFrame(in: bytes, from: search, after: current, isLast: isLast) {
                    if let current { list.add(current, bytes: found.at - current.at) }
                    current = found
                    search = found.at + max(Header.shortest, info.minFrameBytes)
                }
            }
            if current == nil, !isLast, held.count < Header.longest { continue }
            guard var frame = current else { return nil }
            if isLast {
                let bytes = held.count - frame.at
                guard held.withUnsafeBufferPointer({ Self.isWhole(UnsafeBufferPointer(rebasing: $0[frame.at...])) }) else { return nil }
                list.add(frame, bytes: bytes)
                break
            }
            // The next look goes on where this one ran out, less a header's worth.
            let from = max(search, held.count - Header.longest)
            held.removeFirst(frame.at)
            base += Int64(frame.at)
            search = from - frame.at
            frame.at = 0
            current = frame
        }
        guard info.totalSamples == 0 || list.samples == info.totalSamples else { return nil }
        return list
    }

    private init(info: StreamInfo, start: Int64) {
        self.info = info
        self.start = start
    }

    private mutating func add(_ frame: Header, bytes: Int) {
        sizes.append(UInt32(bytes))
        samples += UInt64(frame.samples)
        if let last = durations.last, last.samples == frame.samples {
            durations[durations.count - 1].count += 1
        } else {
            durations.append((1, frame.samples))
        }
    }

    // MARK: Frames

    private struct Header {
        /// The fewest and most bytes a header can take, its checksum included.
        static let shortest = 6, longest = 16
        var at: Int
        /// The frame's number, or its first sample's in a file whose frames vary in length.
        var number: UInt64
        var isVariable: Bool
        var samples: UInt32
    }

    /// The next frame's header at or past `from`. Its two sync bytes turn up inside frames too, so it
    /// has to pass its own checksum and carry the number that comes next.
    private func nextFrame(in bytes: UnsafeBufferPointer<UInt8>, from: Int, after current: Header?, isLast: Bool) -> Header? {
        guard let start = bytes.baseAddress else { return nil }
        let limit = isLast ? bytes.count - Header.shortest : bytes.count - Header.longest
        var at = from
        while at <= limit {
            guard let hit = memchr(start + at, 0xFF, limit - at + 1) else { return nil }
            at = UnsafeRawPointer(start).distance(to: UnsafeRawPointer(hit))
            if bytes[at + 1] & 0xFE == 0xF8, let header = Self.header(UnsafeBufferPointer(rebasing: bytes[at..<min(bytes.count, at + Header.longest)]), at: at) {
                if let current {
                    let expected = current.isVariable ? current.number + UInt64(current.samples) : current.number + 1
                    if header.isVariable == current.isVariable, header.number == expected { return header }
                } else if at == 0, header.number == 0 {
                    return header
                }
            }
            // The first frame starts where the metadata ends or the file isn't understood.
            if current == nil { return nil }
            at += 1
        }
        return nil
    }

    private static func header(_ b: UnsafeBufferPointer<UInt8>, at: Int) -> Header? {
        guard b.count >= Header.shortest, b[3] & 1 == 0, b[3] >> 4 < 11 else { return nil }
        // The number, coded as UTF-8 codes a character, up to 36 bits.
        var next = 4
        let lead = b[next]
        next += 1
        var number: UInt64
        if lead < 0x80 {
            number = UInt64(lead)
        } else {
            let more = (~lead).leadingZeroBitCount - 1
            guard (1...6).contains(more), next + more < b.count else { return nil }
            number = UInt64(lead & UInt8(truncatingIfNeeded: 0x7F >> (more + 1)))
            for _ in 0..<more {
                guard b[next] & 0xC0 == 0x80 else { return nil }
                number = number << 6 | UInt64(b[next] & 0x3F)
                next += 1
            }
        }
        let samples: UInt32
        switch b[2] >> 4 {
        case 0: return nil
        case 1: samples = 192
        case let code where code < 6: samples = 576 << UInt32(code - 2)
        case 6:
            guard next < b.count else { return nil }
            samples = UInt32(b[next]) + 1
            next += 1
        case 7:
            guard next + 1 < b.count else { return nil }
            samples = (UInt32(b[next]) << 8 | UInt32(b[next + 1])) + 1
            next += 2
        case let code: samples = 256 << UInt32(code - 8)
        }
        switch b[2] & 15 {
        case 12: next += 1
        case 13, 14: next += 2
        case 15: return nil
        default: break
        }
        guard next < b.count else { return nil }
        var check: UInt8 = 0
        for i in 0..<next {
            check ^= b[i]
            for _ in 0..<8 { check = check & 0x80 != 0 ? check << 1 ^ 0x07 : check << 1 }
        }
        guard check == b[next] else { return nil }
        return Header(at: at, number: number, isVariable: b[1] & 1 == 1, samples: samples)
    }

    /// Whether a frame's bytes end where it does, by its checksum: the last one has no next frame to
    /// say so, and a file can have a tag after it.
    private static func isWhole(_ frame: UnsafeBufferPointer<UInt8>) -> Bool {
        guard frame.count > Header.shortest + 2 else { return false }
        var check: UInt16 = 0
        for byte in frame {
            check ^= UInt16(byte) << 8
            for _ in 0..<8 { check = check & 0x8000 != 0 ? check << 1 ^ 0x8005 : check << 1 }
        }
        return check == 0
    }

    // MARK: The header

    /// How many frames go in a chunk: about a second at CD rate.
    private static let framesPerChunk = 10

    /// The file as an MP4: `ftyp`, `moov` and an `mdat` whose contents are the file from its first
    /// frame on. Nil for one too large for the offsets.
    func view(fileLength: Int64) -> ProgressiveMP4View? {
        typealias MP4 = ProgressiveMP4View
        guard !sizes.isEmpty, samples <= UInt64(UInt32.max), fileLength <= Int64(UInt32.max) / 2 else { return nil }
        let length = UInt32(samples)
        let unity: [UInt32] = [0x1_0000, 0, 0, 0, 0x1_0000, 0, 0, 0, 0x4000_0000]

        // The entry's rate is 16 bits wide and can't hold a high-resolution one; `dfLa` has the real one.
        let rate = info.sampleRate <= UInt32(UInt16.max) ? info.sampleRate << 16 : 0
        let entry = MP4.box("fLaC", [
            Data([0, 0, 0, 0, 0, 0, 0, 1]), Data(count: 8),
            MP4.be(UInt32(info.channels) << 16 | UInt32(info.bitsPerSample)), Data(count: 4), MP4.be(rate),
            MP4.box("dfLa", [Data(count: 4), Data([0x80, 0, 0, 34]), info.bytes]),
        ])
        var chunks: [(offset: Int64, count: Int)] = []
        var at = start, index = 0
        while index < sizes.count {
            let count = min(Self.framesPerChunk, sizes.count - index)
            chunks.append((at, count))
            for i in index..<(index + count) { at += Int64(sizes[i]) }
            index += count
        }
        guard at == fileLength else { return nil }

        func build(shift: Int64) -> Data {
            var tables = MP4.box("stsd", [Data(count: 4), MP4.be(1), entry])
            tables.append(MP4.table("stts", count: durations.count) { data in
                for run in durations { data.append(uint32: run.count); data.append(uint32: run.samples) }
            })
            var runs: [(first: Int, count: Int)] = []
            for (index, chunk) in chunks.enumerated() where runs.last?.count != chunk.count { runs.append((index + 1, chunk.count)) }
            tables.append(MP4.table("stsc", count: runs.count) { data in
                for run in runs { data.append(uint32: UInt32(run.first)); data.append(uint32: UInt32(run.count)); data.append(uint32: 1) }
            })
            tables.append(MP4.box("stsz", [Data(count: 8), MP4.be(UInt32(sizes.count)), sizes.reduce(into: Data(capacity: sizes.count * 4)) { $0.append(uint32: $1) }]))
            tables.append(MP4.table("stco", count: chunks.count) { data in
                for chunk in chunks { data.append(uint32: UInt32(max(0, chunk.offset + shift))) }
            })
            let minf = MP4.box("minf", [
                MP4.box("smhd", [Data(count: 8)]),
                MP4.box("dinf", [MP4.box("dref", [Data(count: 4), MP4.be(1), MP4.box("url ", [Data([0, 0, 0, 1])])])]),
                MP4.box("stbl", [tables]),
            ])
            let mdia = MP4.box("mdia", [
                MP4.box("mdhd", [Data(count: 12), MP4.be(info.sampleRate), MP4.be(length), Data([0x55, 0xC4, 0, 0])]),
                MP4.box("hdlr", [Data(count: 8), Data("soun".utf8), Data(count: 12), Data([0])]),
                minf,
            ])
            let matrix = unity.reduce(into: Data()) { $0.append(uint32: $1) }
            let tkhd = MP4.box("tkhd", [
                Data([0, 0, 0, 7]), Data(count: 8), MP4.be(1), Data(count: 4), MP4.be(length),
                Data(count: 12), Data([1, 0, 0, 0]), matrix, Data(count: 8),
            ])
            let mvhd = MP4.box("mvhd", [
                Data(count: 12), MP4.be(info.sampleRate), MP4.be(length), MP4.be(0x1_0000), Data([1, 0]), Data(count: 10),
                matrix, Data(count: 24), MP4.be(2),
            ])
            var data = MP4.box("ftyp", [Data("M4A ".utf8), Data(count: 4), Data("M4A mp42isom".utf8)])
            data.append(MP4.box("moov", [mvhd, MP4.box("trak", [tkhd, mdia])]))
            data.append(uint32: UInt32(8 + fileLength - start))
            data.append(contentsOf: Array("mdat".utf8))
            return data
        }
        let size = build(shift: 0).count
        return ProgressiveMP4View(header: build(shift: Int64(size) - start), bodyStart: start, fileLength: fileLength)
    }
}

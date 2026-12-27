import Foundation

/// A fragmented MP4 shown to AVFoundation as an ordinary one: its header rewritten with every
/// sample's place in it, its audio untouched. No Android counterpart: ExoPlayer reads the `sidx`.
///
/// AVFoundation won't say what tracks a fragmented file has until it has seen the `moof` of every
/// fragment, one per ten seconds of a YouTube song, and on the way it reads most of what lies
/// between them. On a slow cellular link a 3½-minute song took 20.8 s to start, with 3.4 of its
/// 3.5 MB already here, and a 4-minute one 10.8 s (log of 2026-12-23). The `moof`s themselves are
/// about 2 KB each. With them in hand the same samples can be listed in one `moov`, and the file
/// opens on its first read.
///
/// What AVFoundation is served:
///
///     ftyp  moov (with sample tables)  mdat[ the file from its first moof to its end ]
///
/// so an offset past the header is an offset in the file plus ``shift``. Nothing on disk changes:
/// the cached copy stays YouTube's, for everyone else who reads it.
///
/// Built only from a file it understands completely (one audio track, samples in order, no gaps);
/// anything else is nil and is served as it is.
struct ProgressiveMP4View: Sendable, Equatable {
    /// `ftyp`, the rewritten `moov` and the `mdat`'s own header.
    let header: Data
    /// Where in the file the bytes after the header come from: its first fragment.
    let bodyStart: Int64
    let fileLength: Int64

    var length: Int64 { Int64(header.count) + fileLength - bodyStart }
    /// What to take off an offset past the header for the file's own.
    var shift: Int64 { Int64(header.count) - bodyStart }

    /// A header made some other way (``FLACFrameList/view(fileLength:)``).
    init(header: Data, bodyStart: Int64, fileLength: Int64) {
        self.header = header
        self.bodyStart = bodyStart
        self.fileLength = fileLength
    }

    /// - Parameters:
    ///   - opening: the file from its start to at least its first fragment.
    ///   - starts: where each fragment starts (``FragmentedMP4Durations/fragmentStarts(in:)``).
    ///   - moofs: the `moof` box of each, whole.
    init?(opening: Data, starts: [Int64], moofs: [Data], fileLength: Int64) {
        guard let first = starts.first, !starts.isEmpty, starts.count == moofs.count, first <= Int64(opening.count),
              fileLength <= Int64(UInt32.max) / 2 else { return nil }
        let head = Boxes(opening.prefix(Int(first)))
        let top = head.children(0..<head.count)
        guard let ftyp = top.first, ftyp.type == "ftyp", let moov = top.first(where: { $0.type == "moov" }) else { return nil }
        let inMoov = head.children(moov.body)
        let traks = inMoov.filter { $0.type == "trak" }
        guard traks.count == 1, let mvhd = inMoov.first(where: { $0.type == "mvhd" }),
              let mvex = inMoov.first(where: { $0.type == "mvex" }), !inMoov.contains(where: { $0.type == "cmov" }) else { return nil }
        let trex = head.children(mvex.body).filter { $0.type == "trex" }
        guard trex.count == 1, trex[0].body.count >= 24 else { return nil }
        let defaults = (duration: head.uint32(trex[0].body.lowerBound + 12), size: head.uint32(trex[0].body.lowerBound + 16))

        var samples = Samples()
        for (index, start) in starts.enumerated() {
            let end = index + 1 < starts.count ? starts[index + 1] : fileLength
            guard start < end, samples.add(moofs[index], at: start, before: end, defaults: defaults) else { return nil }
        }
        guard !samples.sizes.isEmpty else { return nil }

        // The header's size is needed for the offsets in it, and doesn't depend on them.
        func build(shift: Int64) -> Data? {
            guard let rewritten = Self.moov(head, mvhd: mvhd, trak: traks[0], others: inMoov, samples: samples, shift: shift) else { return nil }
            var data = head.slice(ftyp.whole) + rewritten
            data.append(uint32: UInt32(8 + fileLength - first))
            data.append(contentsOf: Array("mdat".utf8))
            return data
        }
        guard let sized = build(shift: 0), let header = build(shift: Int64(sized.count) - first), header.count == sized.count else { return nil }
        self.header = header
        bodyStart = first
        self.fileLength = fileLength
    }

    // MARK: The samples

    /// Every fragment's samples, in the form the sample tables want them.
    private struct Samples {
        var sizes: [UInt32] = []
        /// Runs of one duration (`stts`).
        var durations: [(count: UInt32, duration: UInt32)] = []
        /// Each `trun` is a chunk: where its bytes start in the file, and how many samples it has.
        var chunks: [(offset: Int64, count: UInt32)] = []
        var time: UInt64 = 0

        /// Adds a fragment's samples; false for one that doesn't simply go on from the last.
        mutating func add(_ moof: Data, at start: Int64, before end: Int64, defaults: (duration: UInt32, size: UInt32)) -> Bool {
            let boxes = Boxes(moof)
            guard let whole = boxes.children(0..<boxes.count).first, whole.type == "moof" else { return false }
            let trafs = boxes.children(whole.body).filter { $0.type == "traf" }
            guard trafs.count == 1 else { return false }
            let parts = boxes.children(trafs[0].body)
            guard let tfhd = parts.first(where: { $0.type == "tfhd" }), tfhd.body.count >= 8 else { return false }
            var at = tfhd.body.lowerBound
            let flags = boxes.uint32(at) & 0xFF_FFFF
            let needed = 8 + (flags & 0x1 != 0 ? 8 : 0) + [0x2, 0x8, 0x10, 0x20].filter { flags & $0 != 0 }.count * 4
            guard tfhd.body.count >= needed else { return false }
            at += 8
            var base = start
            if flags & 0x1 != 0 {
                guard let given = Int64(exactly: boxes.uint64(at)) else { return false }
                base = given
                at += 8
            }
            if flags & 0x2 != 0 {
                guard boxes.uint32(at) == 1 else { return false }
                at += 4
            }
            var duration = defaults.duration, size = defaults.size
            if flags & 0x8 != 0 { duration = boxes.uint32(at); at += 4 }
            if flags & 0x10 != 0 { size = boxes.uint32(at); at += 4 }
            if let tfdt = parts.first(where: { $0.type == "tfdt" }) {
                let wide = !tfdt.body.isEmpty && boxes.byte(tfdt.body.lowerBound) == 1
                guard tfdt.body.count >= (wide ? 12 : 8) else { return false }
                let from = wide ? boxes.uint64(tfdt.body.lowerBound + 4) : UInt64(boxes.uint32(tfdt.body.lowerBound + 4))
                guard from == time else { return false }
            }
            let truns = parts.filter { $0.type == "trun" }
            guard !truns.isEmpty else { return false }
            for trun in truns {
                guard addRun(boxes, trun.body, base: base, after: start, before: end, duration: duration, size: size) else { return false }
            }
            return true
        }

        private mutating func addRun(_ boxes: Boxes, _ body: Range<Int>, base: Int64, after start: Int64, before end: Int64,
                                     duration: UInt32, size: UInt32) -> Bool {
            guard body.count >= 12 else { return false }
            let flags = boxes.uint32(body.lowerBound) & 0xFF_FFFF
            let count = Int(boxes.uint32(body.lowerBound + 4))
            // Its place must be given, and an audio sample has no composition offset.
            guard flags & 0x1 != 0, flags & 0x800 == 0, count > 0 else { return false }
            let offset = base + Int64(Int32(bitPattern: boxes.uint32(body.lowerBound + 8)))
            var at = body.lowerBound + 12 + (flags & 0x4 != 0 ? 4 : 0)
            let stride = [0x100, 0x200, 0x400].filter { flags & $0 != 0 }.count * 4
            guard count <= 1_000_000, at + count * stride <= body.upperBound else { return false }
            var bytes: Int64 = 0
            for _ in 0..<count {
                var next = at
                var length = duration, weight = size
                if flags & 0x100 != 0 { length = boxes.uint32(next); next += 4 }
                if flags & 0x200 != 0 { weight = boxes.uint32(next) }
                guard length > 0, weight > 0 else { return false }
                if let last = durations.last, last.duration == length {
                    durations[durations.count - 1].count += 1
                } else {
                    durations.append((1, length))
                }
                sizes.append(weight)
                bytes += Int64(weight)
                time += UInt64(length)
                at += stride
            }
            guard offset > start, offset + bytes <= end else { return false }
            chunks.append((offset, UInt32(count)))
            return true
        }
    }

    // MARK: The header

    /// `moov` with its `mvex` gone, the samples in its tables and the real length in its headers;
    /// every other box as it was.
    private static func moov(_ head: Boxes, mvhd: Boxes.Box, trak: Boxes.Box, others: [Boxes.Box], samples: Samples, shift: Int64) -> Data? {
        let inTrak = head.children(trak.body)
        guard let mdia = inTrak.first(where: { $0.type == "mdia" }), inTrak.contains(where: { $0.type == "tkhd" }) else { return nil }
        let inMdia = head.children(mdia.body)
        guard let mdhd = inMdia.first(where: { $0.type == "mdhd" }), let minf = inMdia.first(where: { $0.type == "minf" }) else { return nil }
        let inMinf = head.children(minf.body)
        guard let stbl = inMinf.first(where: { $0.type == "stbl" }),
              let stsd = head.children(stbl.body).first(where: { $0.type == "stsd" }),
              let movieScale = timescale(head, mvhd), let mediaScale = timescale(head, mdhd), movieScale > 0, mediaScale > 0 else { return nil }
        let inMovie = { (ticks: UInt64) in (ticks * UInt64(movieScale) + UInt64(mediaScale) / 2) / UInt64(mediaScale) }

        // An edit list says where in the media the track starts (an encoder's priming). One entry
        // without a length means "to the end" in a fragmented file, and has to say so here.
        var shown = samples.time
        var edits: Data?
        if let edts = inTrak.first(where: { $0.type == "edts" }) {
            guard let elst = head.children(edts.body).first(where: { $0.type == "elst" }), elst.body.count >= 8 else { return nil }
            let at = elst.body.lowerBound
            let wide = head.byte(at) == 1
            guard head.uint32(at + 4) == 1, elst.body.count >= (wide ? 28 : 20) else { return nil }
            let from = wide ? head.uint64(at + 16) : UInt64(head.uint32(at + 12))
            guard from < samples.time else { return nil }
            shown = samples.time - from
            var copy = head.slice(edts.whole)
            guard set(&copy, at: at + 8 - edts.whole.lowerBound, to: inMovie(shown), wide: wide) else { return nil }
            edits = copy
        }
        guard let movieHeader = withDuration(head, mvhd, inMovie(shown)), let mediaHeader = withDuration(head, mdhd, samples.time) else { return nil }

        var tables = head.slice(stsd.whole)
        tables.append(table("stts", count: samples.durations.count) { data in
            for run in samples.durations { data.append(uint32: run.count); data.append(uint32: run.duration) }
        })
        var perChunk: [(first: Int, count: UInt32)] = []
        for (index, chunk) in samples.chunks.enumerated() where perChunk.last?.count != chunk.count { perChunk.append((index + 1, chunk.count)) }
        tables.append(table("stsc", count: perChunk.count) { data in
            for run in perChunk { data.append(uint32: UInt32(run.first)); data.append(uint32: run.count); data.append(uint32: 1) }
        })
        // stsz leads its count with the size every sample has, or 0 when they differ.
        tables.append(box("stsz", [Data(count: 8), be(UInt32(samples.sizes.count)), samples.sizes.reduce(into: Data(capacity: samples.sizes.count * 4)) { $0.append(uint32: $1) }]))
        var fits = true
        tables.append(table("stco", count: samples.chunks.count) { data in
            for chunk in samples.chunks {
                guard let offset = UInt32(exactly: max(0, chunk.offset + shift)) else { fits = false; return }
                data.append(uint32: offset)
            }
        })
        guard fits else { return nil }

        let newMinf = box("minf", inMinf.map { $0.type == "stbl" ? box("stbl", [tables]) : head.slice($0.whole) })
        let newMdia = box("mdia", inMdia.map { child in
            switch child.type {
            case "mdhd": mediaHeader
            case "minf": newMinf
            default: head.slice(child.whole)
            }
        })
        var trackParts: [Data] = []
        for child in inTrak {
            switch child.type {
            case "tkhd":
                guard let header = withDuration(head, child, inMovie(shown)) else { return nil }
                trackParts.append(header)
            case "edts": trackParts.append(edits ?? head.slice(child.whole))
            case "mdia": trackParts.append(newMdia)
            default: trackParts.append(head.slice(child.whole))
            }
        }
        return box("moov", others.compactMap { child in
            switch child.type {
            case "mvhd": movieHeader
            case "trak": box("trak", trackParts)
            case "mvex": nil
            default: head.slice(child.whole)
            }
        })
    }

    /// The timescale of an `mvhd` or `mdhd`: after the version, flags and two dates.
    private static func timescale(_ head: Boxes, _ box: Boxes.Box) -> UInt32? {
        guard box.body.count >= 24 else { return nil }
        return head.uint32(box.body.lowerBound + (head.byte(box.body.lowerBound) == 1 ? 20 : 12))
    }

    /// `mvhd`, `mdhd` or `tkhd` with its duration set.
    private static func withDuration(_ head: Boxes, _ box: Boxes.Box, _ duration: UInt64) -> Data? {
        let wide = !box.body.isEmpty && head.byte(box.body.lowerBound) == 1
        // tkhd has the track's number and four reserved bytes where the others have the timescale.
        let extra = box.type == "tkhd" ? 4 : 0
        let at = box.body.lowerBound - box.whole.lowerBound + (wide ? 24 : 16) + extra
        guard box.whole.count >= at + (wide ? 8 : 4) else { return nil }
        var copy = head.slice(box.whole)
        return set(&copy, at: at, to: duration, wide: wide) ? copy : nil
    }

    private static func set(_ data: inout Data, at offset: Int, to value: UInt64, wide: Bool) -> Bool {
        if wide {
            withUnsafeBytes(of: value.bigEndian) { data.replaceSubrange(offset..<(offset + 8), with: $0) }
        } else {
            guard let short = UInt32(exactly: value) else { return false }
            data.replaceSubrange(offset..<(offset + 4), with: be(short))
        }
        return true
    }

    static func be(_ value: UInt32) -> Data {
        var data = Data(capacity: 4)
        data.append(uint32: value)
        return data
    }

    static func box(_ type: String, _ parts: [Data]) -> Data {
        let size = 8 + parts.reduce(0) { $0 + $1.count }
        var data = Data(capacity: size)
        data.append(uint32: UInt32(size))
        data.append(contentsOf: Array(type.utf8))
        for part in parts { data.append(part) }
        return data
    }

    /// A box of a version, flags and a counted list.
    static func table(_ type: String, count: Int, _ rows: (inout Data) -> Void) -> Data {
        var data = Data(count: 4)
        data.append(uint32: UInt32(count))
        rows(&data)
        return box(type, [data])
    }

    // MARK: Boxes

    /// Boxes in a piece of a file, offsets counted from the piece's start.
    private struct Boxes {
        struct Box {
            let type: String
            let whole: Range<Int>
            let body: Range<Int>
        }

        let bytes: [UInt8]
        init(_ data: Data) { bytes = [UInt8](data) }
        var count: Int { bytes.count }
        func byte(_ at: Int) -> UInt8 { bytes[at] }
        func uint32(_ at: Int) -> UInt32 { (0..<4).reduce(0) { $0 << 8 | UInt32(bytes[at + $1]) } }
        func uint64(_ at: Int) -> UInt64 { (0..<8).reduce(0) { $0 << 8 | UInt64(bytes[at + $1]) } }
        func slice(_ range: Range<Int>) -> Data { Data(bytes[range]) }

        /// The boxes in `range`, up to the first that doesn't fit in it.
        func children(_ range: Range<Int>) -> [Box] {
            var all: [Box] = []
            var at = range.lowerBound
            while at + 8 <= range.upperBound {
                let size = Int(uint32(at))
                guard size >= 8, at + size <= range.upperBound else { break }
                all.append(Box(type: String(decoding: bytes[(at + 4)..<(at + 8)], as: UTF8.self), whole: at..<(at + size), body: (at + 8)..<(at + size)))
                at += size
            }
            return all
        }
    }
}

extension Data {
    mutating func append(uint32 value: UInt32) {
        Swift.withUnsafeBytes(of: value.bigEndian) { append(contentsOf: $0) }
    }
}

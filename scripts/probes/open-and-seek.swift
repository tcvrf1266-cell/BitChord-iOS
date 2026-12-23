// What AVFoundation asks for when it opens a fragmented AAC (YouTube's shape) and when it seeks in
// a FLAC, measured outside the app: `gh workflow run tests.yml -f probe=open-and-seek`.
// with: BitChordKit/Sources/StreamResolution/YouTubeMP4InitSegment.swift
// with: BitChordKit/Sources/AudioCache/FragmentedMP4Durations.swift
// with: BitChordKit/Sources/AudioCache/ProgressiveMP4View.swift
import AVFoundation
import Foundation

func ms(_ from: ContinuousClock.Instant) -> Int {
    let d = from.duration(to: .now)
    return Int(d.components.seconds * 1_000 + d.components.attoseconds / 1_000_000_000_000_000)
}

func say(_ line: String) {
    print(line)
    fflush(stdout)
}

func within<T: Sendable>(_ seconds: Double, _ work: @escaping @Sendable () async throws -> T) async throws -> T? {
    try await withThrowingTaskGroup(of: T?.self) { group in
        group.addTask { try await work() }
        group.addTask { try await Task.sleep(for: .seconds(seconds)); return nil }
        let first = try await group.next() ?? nil
        group.cancelAll()
        return first
    }
}

// MARK: Loader

/// Hands out `data`: at once inside `ready`, at `bytesPerSecond` shared by every open request
/// elsewhere, or not at all there when that is 0. Notes every request.
final class Loader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    struct Ask { var at: Int; var offset: Int; var end: Int; var toEnd: Bool; var sent = 0; var over = -1; var how = "open" }
    let data: Data, type: String, ready: [Range<Int>], rate: Double, piece: Int
    let queue = DispatchQueue(label: "loader")
    let started = ContinuousClock.now
    private var open: [(request: AVAssetResourceLoadingRequest, index: Int, position: Int)] = []
    private(set) var asks: [Ask] = []
    private var timer: DispatchSourceTimer?

    init(_ data: Data, type: String, ready: [Range<Int>], rate: Double, piece: Int = 64 * 1_024) {
        self.data = data; self.type = type; self.ready = ready; self.rate = rate; self.piece = piece
        super.init()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(10))
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
        self.timer = timer
    }
    deinit { timer?.cancel() }

    func resourceLoader(_ l: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource r: AVAssetResourceLoadingRequest) -> Bool {
        if let info = r.contentInformationRequest {
            info.contentType = type
            info.contentLength = Int64(data.count)
            info.isByteRangeAccessSupported = true
        }
        guard let d = r.dataRequest else { r.finishLoading(); return true }
        let offset = Int(d.requestedOffset)
        let end = d.requestsAllDataToEndOfResource ? data.count : min(data.count, offset + d.requestedLength)
        asks.append(Ask(at: ms(started), offset: offset, end: end, toEnd: d.requestsAllDataToEndOfResource))
        open.append((r, asks.count - 1, offset))
        advance(open.count - 1, budget: 0)
        return true
    }

    func resourceLoader(_ l: AVAssetResourceLoader, didCancel r: AVAssetResourceLoadingRequest) {
        guard let i = open.firstIndex(where: { $0.request === r }) else { return }
        close(i, "cancelled")
    }

    private func close(_ i: Int, _ how: String) {
        asks[open[i].index].over = ms(started)
        asks[open[i].index].how = how
        open.remove(at: i)
    }

    private func give(_ i: Int, upTo end: Int) {
        let from = open[i].position
        guard end > from else { return }
        open[i].position = end
        asks[open[i].index].sent += end - from
        open[i].request.dataRequest?.respond(with: data.subdata(in: from..<end))
    }

    /// Everything at hand for request `i`, then `budget` bytes off the link.
    private func advance(_ i: Int, budget: Int) {
        var left = budget
        let end = asks[open[i].index].end
        while open[i].position < end {
            let at = open[i].position
            if let run = ready.first(where: { $0.contains(at) }) {
                give(i, upTo: min(end, run.upperBound, at + piece))
            } else if left > 0 {
                let next = ready.map(\.lowerBound).filter { $0 > at }.min() ?? end
                let to = min(end, next, at + left)
                left -= to - at
                give(i, upTo: to)
            } else {
                return
            }
        }
        open[i].request.finishLoading()
        close(i, "finished")
    }

    private func tick() {
        guard rate > 0, !open.isEmpty else { return }
        let share = max(1, Int(rate / 100) / open.count)
        for i in open.indices.reversed() { advance(i, budget: share) }
    }

    func report(_ most: Int = 24) -> String {
        queue.sync {
            let sent = asks.reduce(0) { $0 + $1.sent }
            return "    \(asks.count) requests, \(sent / 1_024) KB sent of \(data.count / 1_024)\n" + asks.prefix(most).map {
                "    \($0.at) ms: \($0.offset)..\($0.toEnd ? "end" : String($0.end)) (mod 16K \($0.offset % 16_384), mod 64K \($0.offset % 65_536)) sent \($0.sent), \($0.how) at \($0.over)"
            }.joined(separator: "\n")
        }
    }

    func asset(precise: Bool) -> AVURLAsset {
        let asset = AVURLAsset(url: URL(string: "probe://audio/\(UUID().uuidString)")!,
                               options: precise ? [AVURLAssetPreferPreciseDurationAndTimingKey: true] : nil)
        asset.resourceLoader.setDelegate(self, queue: queue)
        return asset
    }
}

// MARK: Files

func writeNoise(_ url: URL, seconds: Double, rate: Double, settings: [String: Any]) throws {
    let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
    let frames = AVAudioFrameCount(rate)
    let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames)!
    buffer.frameLength = frames
    var state: UInt32 = 1
    for second in 0..<Int(seconds) {
        // Louder and quieter by turns, so a FLAC's bit rate varies along the file.
        let level: Float = second % 40 < 20 ? 0.02 : 0.3
        for channel in 0..<Int(file.processingFormat.channelCount) {
            for i in 0..<Int(frames) {
                state = state &* 1_664_525 &+ 1_013_904_223
                buffer.floatChannelData![channel][i] = level * (Float(state >> 8) / Float(1 << 23) - 1)
                    + 0.3 * sinf(Float(i) * 0.03)
            }
        }
        try file.write(from: buffer)
    }
}

final class Segments: NSObject, AVAssetWriterDelegate, @unchecked Sendable {
    var data = Data()
    func assetWriter(_ writer: AVAssetWriter, didOutputSegmentData d: Data, segmentType: AVAssetSegmentType) { data.append(d) }
}

func u32(_ d: Data, _ o: Int) -> Int { (0..<4).reduce(0) { $0 << 8 | Int(d[o + $1]) } }
func put(_ d: inout Data, _ o: Int, _ v: Int) { for i in 0..<4 { d[o + i] = UInt8(truncatingIfNeeded: v >> (24 - 8 * i)) } }
func name(_ d: Data, _ o: Int) -> String { String(decoding: d[(o + 4)..<(o + 8)], as: UTF8.self) }
func boxes(_ d: Data) -> [(type: String, start: Int, size: Int)] {
    var all: [(String, Int, Int)] = [], at = 0
    while at + 8 <= d.count, u32(d, at) >= 8 { all.append((name(d, at), at, u32(d, at))); at += u32(d, at) }
    return all
}

/// ftyp, moov (durations zeroed, as the app patches it), sidx, then a moof and mdat every 10 s.
func fragmentedAAC(seconds: Double) async throws -> Data {
    let m4a = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).m4a")
    try writeNoise(m4a, seconds: seconds, rate: 44_100, settings: [
        AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 128_000,
    ])
    let asset = AVURLAsset(url: m4a)
    let track = try await asset.loadTracks(withMediaType: .audio)[0]
    let format = try await track.load(.formatDescriptions)[0]
    let writer = AVAssetWriter(contentType: .mpeg4Movie), collected = Segments()
    writer.outputFileTypeProfile = .mpeg4AppleHLS
    writer.preferredOutputSegmentInterval = CMTime(seconds: 10, preferredTimescale: 1)
    writer.initialSegmentStartTime = .zero
    writer.delegate = collected
    let input = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: format)
    writer.add(input)
    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
    reader.add(output)
    _ = writer.startWriting(); _ = reader.startReading()
    writer.startSession(atSourceTime: .zero)
    while let sample = output.copyNextSampleBuffer() {
        while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(1)) }
        input.append(sample)
    }
    input.markAsFinished()
    await writer.finishWriting()
    let file = collected.data, all = boxes(file)
    let first = all.first { $0.type == "moof" }!.start
    var references: [(size: Int, samples: Int)] = []
    for box in all where box.start >= first {
        if box.type == "moof" {
            var samples = 0
            for at in box.start..<(box.start + box.size - 8) where name(file, at) == "trun" { samples += u32(file, at + 12) }
            references.append((box.size, samples * 1_024))
        } else { references[references.count - 1].size += box.size }
    }
    var sidx = Data(count: 32 + 12 * references.count)
    put(&sidx, 0, sidx.count); sidx.replaceSubrange(4..<8, with: Array("sidx".utf8))
    put(&sidx, 12, 1); put(&sidx, 16, 44_100); put(&sidx, 28, references.count)
    // reference_ID at 12, timescale at 16, earliest time at 20, first offset at 24, count at 28.
    for (i, r) in references.enumerated() {
        put(&sidx, 32 + 12 * i, r.size); put(&sidx, 36 + 12 * i, r.samples); put(&sidx, 40 + 12 * i, 0x9000_0000)
    }
    return file.prefix(first) + sidx + file.dropFirst(first)
}

// MARK: Probes

func open(_ title: String, _ loader: Loader, precise: Bool, wait: Double = 25) async {
    let asset = loader.asset(precise: precise), started = ContinuousClock.now
    do {
        let tracks = try await within(wait) { try await asset.loadTracks(withMediaType: .audio).count }
        let at = ms(started)
        let length = tracks == nil ? nil : try await within(5) { try await asset.load(.duration).seconds }
        say("\(title), precise \(precise): tracks \(tracks.map(String.init) ?? "NEVER") after \(at) ms, duration \(length ?? -1) after \(ms(started)) ms")
    } catch { say("\(title): \(error)") }
    say(loader.report())
    asset.cancelLoading()
}

@MainActor func play(_ title: String, _ asset: AVURLAsset, at seconds: Double, wait: Double = 30) async {
    let started = ContinuousClock.now
    let item = AVPlayerItem(asset: asset, automaticallyLoadedAssetKeys: [.tracks, .duration])
    let player = AVPlayer()
    player.automaticallyWaitsToMinimizeStalling = false
    player.replaceCurrentItem(with: item)
    while item.status == .unknown, Double(ms(started)) < wait * 1_000 { try? await Task.sleep(for: .milliseconds(5)) }
    let ready = ms(started)
    if seconds > 0 {
        _ = await player.seek(to: CMTime(seconds: seconds, preferredTimescale: 48_000), toleranceBefore: .zero, toleranceAfter: .zero)
    }
    let sought = ms(started)
    player.play()
    while player.currentTime().seconds <= seconds + 0.02, Double(ms(started)) < wait * 1_000 { try? await Task.sleep(for: .milliseconds(5)) }
    say("\(title): status \(item.status.rawValue) at \(ready) ms, sought at \(sought) ms, moving at \(ms(started)) ms (clock \(player.currentTime().seconds)) \(item.error.map { "\($0)" } ?? "")")
    player.pause()
    player.replaceCurrentItem(with: nil)
}

/// The first 15 s of sound from `seconds`, and when it says it starts.
func sound(_ url: URL, from seconds: Double) async throws -> (start: Double, pcm: Data) {
    let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
    let track = try await asset.loadTracks(withMediaType: .audio)[0]
    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
        AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
        AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
    ])
    reader.add(output)
    reader.timeRange = CMTimeRange(start: CMTime(seconds: seconds, preferredTimescale: 44_100), duration: CMTime(seconds: 15, preferredTimescale: 1))
    _ = reader.startReading()
    var start: Double?, pcm = Data()
    while let buffer = output.copyNextSampleBuffer() {
        start = start ?? buffer.presentationTimeStamp.seconds
        if let block = buffer.dataBuffer { pcm.append(try block.dataBytes()) }
    }
    return (start ?? -1, pcm)
}

/// The app's rewritten header for that AAC: whether it opens on little, and sounds the same.
func rewritten(_ aac: Data) async throws {
    let starts = FragmentedMP4Durations.fragmentStarts(in: aac)
    let moofs = starts.map { aac.subdata(in: Int($0)..<(Int($0) + u32(aac, Int($0)))) }
    guard let view = ProgressiveMP4View(opening: aac, starts: starts, moofs: moofs, fileLength: Int64(aac.count)) else { say("V: NO VIEW"); return }
    let shown = view.header + aac.dropFirst(Int(starts[0]))
    say("V: header \(view.header.count) bytes, \(shown.count) in all")
    let type = AVFileType.m4a.rawValue, atHand = [0..<(view.header.count + 200_000)]
    for precise in [false, true] {
        await open("V1 header and 200 KB at hand, nothing else ever", Loader(shown, type: type, ready: atHand, rate: 0), precise: precise)
    }
    let slow = Loader(shown, type: type, ready: [0..<view.header.count], rate: 200_000)
    await play("V2 AVPlayer, header at hand, 200 KB/s", slow.asset(precise: false), at: 0, wait: 40)
    say(slow.report())
    let sought = Loader(shown, type: type, ready: [0..<view.header.count], rate: 200_000)
    await play("V3 the same, at 200", sought.asset(precise: false), at: 200, wait: 40)
    say(sought.report())
    var patched = aac
    FragmentedMP4Durations.patchYouTubeInitSegment(&patched)
    let folder = FileManager.default.temporaryDirectory
    let plain = folder.appending(path: "\(UUID().uuidString).m4a"), viewed = folder.appending(path: "\(UUID().uuidString).m4a")
    try patched.write(to: plain)
    try shown.write(to: viewed)
    for from in [0.0, 21.3, 200] {
        let a = try await sound(plain, from: from), b = try await sound(viewed, from: from)
        say("V4 from \(from): starts \(a.start) and \(b.start), \(a.pcm.count) and \(b.pcm.count) bytes, \(a.pcm == b.pcm ? "SAME SOUND" : "DIFFERENT SOUND")")
    }
    let before = try await AVURLAsset(url: plain).load(.duration).seconds, after = try await AVURLAsset(url: viewed).load(.duration).seconds
    say("V5 durations \(before) and \(after)")
}

@main struct Probe {
    static func main() async throws {
        say("OS \(ProcessInfo.processInfo.operatingSystemVersionString)")
        let aac = try await fragmentedAAC(seconds: 360)
        let moofs = boxes(aac).filter { $0.type == "moof" }
        say("fragmented AAC: \(aac.count) bytes, \(moofs.count) moofs of \(moofs.map(\.size).max()!) bytes at most, first at \(moofs[0].start), \(moofs[1].start), \(moofs[2].start)")
        try await rewritten(aac)
        let page = 16_384, mega = 1_048_576
        let heads = [0..<mega] + moofs.filter { $0.start >= mega }.map { ($0.start / page * page)..<min(aac.count, ($0.start + 4_096 + page - 1) / page * page) }
        let everything = [0..<aac.count]
        let aacType = AVFileType.m4a.rawValue
        for precise in [false, true] {
            await open("A1 all at hand", Loader(aac, type: aacType, ready: everything, rate: 0), precise: precise)
            await open("A2 headers at hand, nothing else ever", Loader(aac, type: aacType, ready: heads, rate: 0), precise: precise)
            await open("A3 headers at hand, 200 KB/s", Loader(aac, type: aacType, ready: heads, rate: 200_000), precise: precise, wait: 40)
            await open("A4 only 1 MB at hand, 200 KB/s", Loader(aac, type: aacType, ready: [0..<mega], rate: 200_000), precise: precise, wait: 40)
        }
        let slow = Loader(aac, type: aacType, ready: heads, rate: 200_000)
        await play("A5 AVPlayer, headers at hand, 200 KB/s", slow.asset(precise: false), at: 0, wait: 40)
        say(slow.report())

        for (rate, bits) in [(44_100.0, 16), (96_000.0, 24)] {
            let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).flac")
            try writeNoise(url, seconds: 360, rate: rate, settings: [
                AVFormatIDKey: kAudioFormatFLAC, AVSampleRateKey: rate, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: bits,
            ])
            let flac = try Data(contentsOf: url)
            say("FLAC \(rate)/\(bits): \(flac.count / 1_024) KB")
            let type = "org.xiph.flac"
            for precise in [false, true] {
                let options = precise ? [AVURLAssetPreferPreciseDurationAndTimingKey: true] : nil
                await play("F1 file, precise \(precise), at 0", AVURLAsset(url: url, options: options), at: 0)
                await play("F2 file, precise \(precise), at 59.5", AVURLAsset(url: url, options: options), at: 59.5)
                await play("F3 file, precise \(precise), at 300", AVURLAsset(url: url, options: options), at: 300)
                for piece in [64 * 1_024, 1_024 * 1_024] {
                    let loader = Loader(flac, type: type, ready: [0..<flac.count], rate: 0, piece: piece)
                    await play("F4 loader in \(piece / 1_024) KB pieces, precise \(precise), at 59.5", loader.asset(precise: precise), at: 59.5)
                    say(loader.report(10))
                }
            }
        }
        exit(0)
    }
}

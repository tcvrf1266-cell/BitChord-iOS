// What AVFoundation asks for when it opens a fragmented AAC (YouTube's shape) and when it seeks in
// a FLAC, measured outside the app: `gh workflow run tests.yml -f probe=open-and-seek`.
// with: BitChordKit/Sources/StreamResolution/YouTubeMP4InitSegment.swift
// with: BitChordKit/Sources/AudioCache/FragmentedMP4Durations.swift
// with: BitChordKit/Sources/AudioCache/ProgressiveMP4View.swift
// with: scripts/probes/support/ProbeSupport.swift
import AVFoundation
import Foundation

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
                AVFormatIDKey: kAudioFormatFLAC, AVSampleRateKey: rate, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: bits, AVEncoderBitDepthHintKey: bits,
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

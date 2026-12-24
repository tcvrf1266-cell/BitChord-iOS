// Seeking in a FLAC that is all on disk, as it is and shown as FLAC in MP4 (FLACFrameList), measured
// outside the app: `gh workflow run tests.yml -f probe=flac-seek`.
// with: BitChordKit/Sources/AudioCache/ProgressiveMP4View.swift
// with: BitChordKit/Sources/AudioCache/FLACFrameList.swift
// with: scripts/probes/support/ProbeSupport.swift
import AVFoundation
import Foundation

func describe(_ url: URL) async throws -> String {
    let asset = AVURLAsset(url: url)
    let track = try await asset.loadTracks(withMediaType: .audio)[0]
    let format = try await track.load(.formatDescriptions)[0].audioStreamBasicDescription!
    let (length, precise, scale, range) = (try await asset.load(.duration), try await asset.load(.providesPreciseDurationAndTiming),
                                           try await track.load(.naturalTimeScale), try await track.load(.timeRange))
    return "rate \(format.mSampleRate), flags \(format.mFormatFlags), frames \(format.mFramesPerPacket), channels \(format.mChannelsPerFrame), "
        + "is FLAC \(format.mFormatID == kAudioFormatFLAC), duration \(length.seconds), precise \(precise), timescale \(scale), starts \(range.start.seconds)"
}

@main struct Probe {
    static func main() async throws {
        say("OS \(ProcessInfo.processInfo.operatingSystemVersionString)")
        for (rate, bits) in [(44_100.0, 16), (96_000.0, 24), (192_000.0, 24)] {
            let folder = FileManager.default.temporaryDirectory
            let url = folder.appending(path: "\(UUID().uuidString).flac"), wrapped = folder.appending(path: "\(UUID().uuidString).m4a")
            try writeNoise(url, seconds: 240, rate: rate, settings: [
                AVFormatIDKey: kAudioFormatFLAC, AVSampleRateKey: rate, AVNumberOfChannelsKey: 2,
                AVLinearPCMBitDepthKey: bits, AVEncoderBitDepthHintKey: bits,
            ])
            let flac = try Data(contentsOf: url), started = ContinuousClock.now
            guard let list = try await FLACFrameList.read(length: Int64(flac.count), read: { offset, most in
                flac.subdata(in: Int(offset)..<min(flac.count, Int(offset) + most))
            }), let view = list.view(fileLength: Int64(flac.count)) else { say("\(rate): NOT UNDERSTOOD"); continue }
            say("FLAC \(rate)/\(bits): \(flac.count / 1_024) KB, \(list.sizes.count) frames listed in \(ms(started)) ms, header \(view.header.count) bytes")
            let shown = view.header + flac.dropFirst(Int(view.bodyStart))
            try shown.write(to: wrapped)
            say("  as it is: \(try await describe(url))")
            say("  in MP4:   \(try await describe(wrapped))")
            for from in [0.0, 21.3, 158.7, 230] {
                let a = try await sound(url, from: from), b = try await sound(wrapped, from: from)
                say("  sound from \(from): starts \(a.start) and \(b.start), \(a.pcm.count) and \(b.pcm.count) bytes, \(a.pcm == b.pcm ? "SAME SOUND" : "DIFFERENT SOUND")")
            }
            for turn in 1...3 {
                let plain = Loader(flac, type: "org.xiph.flac", ready: [0..<flac.count], rate: 0)
                await play("  \(turn) as it is, precise, at 158.7", plain.asset(precise: true), at: 158.7)
                let listed = Loader(shown, type: AVFileType.m4a.rawValue, ready: [0..<shown.count], rate: 0)
                await play("  \(turn) in MP4, at 158.7", listed.asset(precise: false), at: 158.7)
                if turn == 1 { say(listed.report(8)) }
            }
        }
        exit(0)
    }
}

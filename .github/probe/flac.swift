import AVFoundation

// Right channel = the frame's own number, left = noise whose level changes, so the bit rate varies.
let args = CommandLine.arguments
func writeWav(_ path: String, rate: Int, seconds: Int) {
    let n = rate * seconds
    var d = Data(capacity: 44 + n * 6)
    func u32(_ v: Int) { withUnsafeBytes(of: UInt32(v).littleEndian) { d.append(contentsOf: $0) } }
    func u16(_ v: Int) { withUnsafeBytes(of: UInt16(v).littleEndian) { d.append(contentsOf: $0) } }
    d.append(contentsOf: Array("RIFF".utf8)); u32(36 + n * 6); d.append(contentsOf: Array("WAVEfmt ".utf8)); u32(16); u16(1); u16(2)
    u32(rate); u32(rate * 6); u16(6); u16(24); d.append(contentsOf: Array("data".utf8)); u32(n * 6)
    var s: UInt32 = 0x2545_F491
    var bytes = [UInt8](repeating: 0, count: n * 6)
    for i in 0..<n {
        s ^= s << 13; s ^= s >> 17; s ^= s << 5
        let shift = (i / 300_000) % 3 == 0 ? 9 : (i / 300_000) % 3 == 1 ? 14 : 20
        let l = Int32(bitPattern: s) >> Int32(shift)
        let r = Int32(i % 8_388_608)
        for b in 0..<3 { bytes[i * 6 + b] = UInt8(truncatingIfNeeded: l >> Int32(8 * b)); bytes[i * 6 + 3 + b] = UInt8(truncatingIfNeeded: r >> Int32(8 * b)) }
    }
    d.append(contentsOf: bytes)
    try! d.write(to: URL(fileURLWithPath: path))
}

func read(_ asset: AVAsset, _ track: AVAssetTrack, _ from: Double, _ length: Double) -> (claimed: Int, truth: Int, breaks: Int, frames: Int, rate: Double)? {
    let reader = try! AVAssetReader(asset: asset)
    reader.timeRange = CMTimeRange(start: CMTime(seconds: from, preferredTimescale: 192_000), end: CMTime(seconds: from + length, preferredTimescale: 192_000))
    let out = AVAssetReaderTrackOutput(track: track, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMIsFloatKey: true, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false])
    reader.add(out)
    guard reader.startReading() else { print("cannot read", reader.error as Any); return nil }
    var claimed: Int?, truth = 0, breaks = 0, frames = 0, last = 0, rate = 0.0
    while let s = out.copyNextSampleBuffer() {
        guard let b = CMSampleBufferGetDataBuffer(s), let f = CMSampleBufferGetFormatDescription(s), let a = CMAudioFormatDescriptionGetStreamBasicDescription(f)?.pointee else { continue }
        let n = CMSampleBufferGetNumSamples(s)
        var data = [Float](repeating: 0, count: n * 2)
        _ = data.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(b, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!) }
        if claimed == nil { rate = a.mSampleRate; claimed = Int((CMSampleBufferGetPresentationTimeStamp(s).seconds * rate).rounded()); truth = Int(data[1] * 8_388_608); last = truth - 1 }
        for i in 0..<n { let v = Int(data[2 * i + 1] * 8_388_608); if v != last + 1 { breaks += 1 }; last = v }
        frames += n
    }
    return claimed.map { ($0, truth, breaks, frames, rate) }
}

if args[1] == "wav" { writeWav(args[2], rate: Int(args[3])!, seconds: Int(args[4])!); exit(0) }

let sem = DispatchSemaphore(value: 0)
Task {
    let url = URL(fileURLWithPath: args[2]), rate = Double(args[3])!, block = Int(args[4])!
    print("== \(url.lastPathComponent) on \(ProcessInfo.processInfo.operatingSystemVersionString)")
    let t0 = Date()
    let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
    let duration = try! await asset.load(.duration).seconds
    let track = try! await asset.loadTracks(withMediaType: .audio).first!
    print(String(format: "open %.2f s, duration %.4f", Date().timeIntervalSince(t0), duration))
    // Any place, as the check beside the player reads.
    for from in [0.0, 1.0, 4.37, 12.9, 30.001, 61.234, 61.2345, 61.24, 61.25, 61.26, 61.27, 61.28, 61.29, 61.3, 86.0, 86.5, 87.0] {
        let t = Date()
        guard let r = read(asset, track, from, 0.5) else { continue }
        print(String(format: "any   from %8.4f: claimed %9d true %9d error %+6d  claimed mod block %5d  true mod block %5d  breaks %d frames %d  %.3f s", from, r.claimed, r.truth, r.claimed - r.truth, r.claimed % block, r.truth % block, r.breaks, r.frames, Date().timeIntervalSince(t)))
    }
    // At the start of a FLAC frame.
    for wanted in [4.37, 12.9, 30.001, 61.234, 61.3, 86.0, 86.5, 87.0] {
        let from = Double(Int(wanted * rate) / block * block) / rate
        guard let r = read(asset, track, from, 0.5) else { continue }
        print(String(format: "block from %8.4f: claimed %9d true %9d error %+6d  breaks %d frames %d", from, r.claimed, r.truth, r.claimed - r.truth, r.breaks, r.frames))
    }
    let t = Date()
    if let r = read(asset, track, 0, duration + 1) { print(String(format: "whole: claimed %d true %d breaks %d frames %d of %.0f, %.2f s", r.claimed, r.truth, r.breaks, r.frames, duration * rate, Date().timeIntervalSince(t))) }
    let file = try! AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
    for from in [4.37, 61.234, 86.5] {
        let at = Int(from * rate); let t = Date()
        file.framePosition = AVAudioFramePosition(at)
        let b = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4_800)!
        try! file.read(into: b, frameCount: 4_800)
        print(String(format: "AVAudioFile from %8.4f: error %+d  %.3f s", from, at - Int(b.floatChannelData![1][0] * 8_388_608), Date().timeIntervalSince(t)))
    }
    sem.signal()
}
sem.wait()

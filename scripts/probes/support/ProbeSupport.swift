// What the probes share: a clock, a resource loader that notes every request, test files, a timed
// play and a decoded stretch of sound.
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

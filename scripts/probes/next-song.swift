// How long the sound stops when a queue player moves on to the next song by itself, both served
// whole by a resource loader as the app's cached songs are: `gh workflow run tests.yml -f probe=next-song`.
// In the car (log of 2.0.232, 28 December 2026) every such change cost 1.4 s, and the player was
// waiting 50 ms after it, where the app starts it by hand.
// with: scripts/probes/support/ProbeSupport.swift
import AVFoundation
import Foundation

enum Way: String, CaseIterable {
    case left = "left to AVPlayer"
    case byHand = "playImmediately while it waits (the app)"
    case noWaiting = "told not to wait, once it plays"
}

/// The host time at which `item` was (or would have been) at 0, read off its own clock.
@MainActor func zero(of item: AVPlayerItem) -> Double? {
    guard let timebase = item.timebase, CMTimebaseGetRate(timebase) > 0 else { return nil }
    let host = CMClockGetTime(CMClockGetHostTimeClock()).seconds
    return host - CMTimebaseGetTime(timebase).seconds
}

@MainActor func change(_ title: String, _ first: AVURLAsset, _ second: AVURLAsset, from start: Double, way: Way) async {
    let a = AVPlayerItem(asset: first, automaticallyLoadedAssetKeys: [.tracks, .duration])
    let b = AVPlayerItem(asset: second, automaticallyLoadedAssetKeys: [.tracks, .duration])
    let player = AVQueuePlayer(items: [a])
    defer { player.pause(); player.removeAllItems() }
    let began = ContinuousClock.now
    while a.status == .unknown, ms(began) < 20_000 { try? await Task.sleep(for: .milliseconds(5)) }
    _ = await player.seek(to: CMTime(seconds: start, preferredTimescale: 48_000), toleranceBefore: .zero, toleranceAfter: .zero)
    player.playImmediately(atRate: 1)
    try? await Task.sleep(for: .milliseconds(500))
    player.insert(b, after: a)
    if way == .noWaiting { player.automaticallyWaitsToMinimizeStalling = false }

    let length = a.duration.seconds
    var endsAt: Double?, waited: [Int] = [], changed: ContinuousClock.Instant?, hands = 0
    while ms(began) < 40_000 {
        if player.currentItem === a { endsAt = zero(of: a).map { $0 + length } ?? endsAt }
        else if player.currentItem === b {
            if changed == nil { changed = .now }
            if player.timeControlStatus == .waitingToPlayAtSpecifiedRate {
                waited.append(ms(changed!))
                if way == .byHand, hands == 0, ms(changed!) >= 30 { hands += 1; player.playImmediately(atRate: 1) }
            }
            if ms(changed!) > 2_500 { break }
        } else { break }
        try? await Task.sleep(for: .milliseconds(2))
    }
    let gap = endsAt.flatMap { end in zero(of: b).map { Int((($0 - end) * 1_000).rounded()) } }
    say("\(title), \(way.rawValue): gap \(gap.map { "\($0) ms" } ?? "?"), waiting \(waited.first.map { "from \($0) to \(waited.last!) ms" } ?? "never") after the change, by hand \(hands) times, status \(b.status.rawValue) \(b.error.map { "\($0)" } ?? "")")
}

@main struct Probe {
    @MainActor static func main() async throws {
        try? AVAudioSession.sharedInstance().setCategory(.playback)
        try? AVAudioSession.sharedInstance().setActive(true)
        say("output latency \(AVAudioSession.sharedInstance().outputLatency) s")
        let folder = FileManager.default.temporaryDirectory
        let aac = folder.appending(path: "a.m4a"), flac = folder.appending(path: "b.flac")
        try writeNoise(aac, seconds: 60, rate: 44_100, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 128_000,
        ])
        try writeNoise(flac, seconds: 60, rate: 44_100, settings: [
            AVFormatIDKey: kAudioFormatFLAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 2, AVEncoderBitDepthHintKey: 16,
        ])
        for (name, url, type) in [("AAC", aac, "com.apple.m4a-audio"), ("FLAC", flac, "org.xiph.flac")] {
            let data = try Data(contentsOf: url)
            for way in Way.allCases {
                for _ in 0..<2 {
                    let one = Loader(data, type: type, ready: [0..<data.count], rate: 0)
                    let two = Loader(data, type: type, ready: [0..<data.count], rate: 0)
                    await change("\(name) through a loader", one.asset(precise: true), two.asset(precise: true), from: 54, way: way)
                }
            }
            await change("\(name) as a file", AVURLAsset(url: url), AVURLAsset(url: url), from: 54, way: .left)
        }
        say("done")
    }
}

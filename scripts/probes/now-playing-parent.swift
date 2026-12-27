// Whether MediaRemote keeps the app named by MRMediaRemoteSetParentApplication, the one a tap on
// Now Playing opens, and how long each step holds the main thread:
// `gh workflow run tests.yml -f probe=now-playing-parent`.
// with: scripts/probes/support/ProbeSupport.swift
import AVFoundation
import Foundation
import MediaPlayer

typealias Origin = @convention(c) () -> OpaquePointer?
typealias SetParent = @convention(c) (OpaquePointer, CFString?) -> Void
typealias GetClient = @convention(c) (DispatchQueue, @escaping @convention(block) (AnyObject?) -> Void) -> Void

@main struct Probe {
    @MainActor static func timed<T>(_ step: String, _ work: () -> T) -> T {
        let start = ContinuousClock.now
        let result = work()
        say("\(step): \(ms(start)) ms")
        return result
    }

    @MainActor static func main() async throws {
        // The public half first, as an app that never names itself does it.
        let center = timed("MPNowPlayingInfoCenter.default") { MPNowPlayingInfoCenter.default() }
        timed("first info, app not named") { center.nowPlayingInfo = [MPMediaItemPropertyTitle: "Before"] }
        timed("second info, app not named") { center.nowPlayingInfo = [MPMediaItemPropertyTitle: "Before 2"] }

        let framework = timed("dlopen") { dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_LAZY) }
        guard let framework else { return say("MediaRemote: not there") }
        func symbol(_ name: String) -> UnsafeMutableRawPointer? {
            let found = dlsym(framework, name)
            say("\(name): \(found == nil ? "missing" : "found")")
            return found
        }
        guard let o = symbol("MRMediaRemoteGetLocalOrigin"), let s = symbol("MRMediaRemoteSetParentApplication") else { return }
        let localOrigin = unsafeBitCast(o, to: Origin.self), setParent = unsafeBitCast(s, to: SetParent.self)
        let getClient = symbol("MRMediaRemoteGetNowPlayingClient")
        try? AVAudioSession.sharedInstance().setCategory(.playback)
        try? AVAudioSession.sharedInstance().setActive(true)
        for name in ["com.example.one", "com.example.two"] {
            guard let origin = timed("local origin", { localOrigin() }) else { return say("no local origin") }
            timed("named \(name)") { setParent(origin, name as CFString) }
            timed("info after it") {
                center.nowPlayingInfo = [MPMediaItemPropertyTitle: "Tap", MPNowPlayingInfoPropertyPlaybackRate: 1.0]
            }
            try await Task.sleep(for: .seconds(1))
            if let getClient {
                unsafeBitCast(getClient, to: GetClient.self)(.global()) { say("  client: \($0.map { "\($0)" } ?? "none")") }
                try await Task.sleep(for: .seconds(1))
            }
        }
        timed("info cleared") { center.nowPlayingInfo = nil }
        say("done")
    }
}

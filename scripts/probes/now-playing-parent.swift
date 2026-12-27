// Whether MediaRemote keeps the app named by MRMediaRemoteSetParentApplication, the one a tap on
// Now Playing opens: `gh workflow run tests.yml -f probe=now-playing-parent`.
// with: scripts/probes/support/ProbeSupport.swift
import AVFoundation
import Foundation
import MediaPlayer

typealias Origin = @convention(c) () -> OpaquePointer?
typealias SetParent = @convention(c) (OpaquePointer, CFString?) -> Void
typealias GetClient = @convention(c) (DispatchQueue, @escaping @convention(block) (AnyObject?) -> Void) -> Void

@main struct Probe {
    static func main() async throws {
        guard let framework = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_LAZY) else {
            return say("MediaRemote: not there")
        }
        func symbol(_ name: String) -> UnsafeMutableRawPointer? {
            let found = dlsym(framework, name)
            say("\(name): \(found == nil ? "missing" : "found")")
            return found
        }
        guard let o = symbol("MRMediaRemoteGetLocalOrigin"), let s = symbol("MRMediaRemoteSetParentApplication"),
              let origin = unsafeBitCast(o, to: Origin.self)() else { return say("no local origin") }
        say("local origin: \(Unmanaged<AnyObject>.fromOpaque(UnsafeRawPointer(origin)).takeUnretainedValue())")
        try? AVAudioSession.sharedInstance().setCategory(.playback)
        try? AVAudioSession.sharedInstance().setActive(true)
        let getClient = symbol("MRMediaRemoteGetNowPlayingClient")
        for name in ["com.example.one", "com.example.two"] {
            let asked = ContinuousClock.now
            unsafeBitCast(s, to: SetParent.self)(origin, name as CFString)
            say("the call came back in \(asked.duration(to: .now))")
            MPNowPlayingInfoCenter.default().nowPlayingInfo = [MPMediaItemPropertyTitle: "Tap", MPNowPlayingInfoPropertyPlaybackRate: 1.0]
            try await Task.sleep(for: .seconds(1))
            say("named \(name), still running")
            if let getClient {
                unsafeBitCast(getClient, to: GetClient.self)(.global()) { say("  client: \($0.map { "\($0)" } ?? "none")") }
                try await Task.sleep(for: .seconds(1))
            }
        }
        say("done")
    }
}

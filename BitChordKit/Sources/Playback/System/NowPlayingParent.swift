import Foundation

/// Names the app a tap on Now Playing (lock screen, Dynamic Island, Control Center) opens.
///
/// The system takes it from the signature, and an app signed again under another name (Feather, a
/// signing service) can leave one there that opens nothing: the controls work, the tap doesn't.
/// Only such an install is touched: where the signature names the app itself, the system is right.
/// Told once when a song appears and again each time playback starts, not at every progress update.
@MainActor
struct NowPlayingParent {
    private let bind: () -> Bool
    private var bound = false
    private var playing = false

    /// `bind` tells the system; false when it couldn't yet, and the next update tries again.
    init(bind: @escaping () -> Bool) {
        self.bind = bind
    }

    mutating func update(hasItem: Bool) {
        if !hasItem {
            bound = false
        } else if !bound {
            bound = bind()
        }
    }

    mutating func update(isPlaying: Bool) {
        if isPlaying, !playing { bound = false }
        playing = isPlaying
    }

    /// The system's media services restarted: whatever they had been told is gone.
    mutating func forget() {
        bound = false
    }
}

#if os(iOS) && !targetEnvironment(macCatalyst)
extension NowPlayingParent {
    private typealias LocalOrigin = @convention(c) () -> OpaquePointer?
    private typealias SetParent = @convention(c) (OpaquePointer, CFString) -> Void

    /// Through MediaRemote, which has no public header; WebKit makes the same two calls to send
    /// Safari's taps to the right app (`MediaSessionManagerCocoa.mm`). They are looked up at run
    /// time, so an iOS without them only leaves things as they were. Never closed: the functions
    /// live as long as the app. From maanya145/BitChord-iOS a2f9312.
    static let system = make(installed: Bundle.main.bundleIdentifier, signed: signedBundleID())

    /// Nil, and nothing is ever called, unless the signature names an app other than `installed`.
    static func make(installed: String?, signed: String?) -> NowPlayingParent? {
        guard let installed, !installed.isEmpty, let signed, signed != installed else {
            // In a log: whether this install is one of those whose taps could go astray.
            PlaybackLog.info("Now Playing: the signature names " + (signed == nil ? "no app" : "this app") + ", left as it is")
            return nil
        }
        guard let framework = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_LAZY),
              let originSymbol = dlsym(framework, "MRMediaRemoteGetLocalOrigin"),
              let parentSymbol = dlsym(framework, "MRMediaRemoteSetParentApplication") else {
            PlaybackLog.info("Now Playing: the signature names another app, and this iOS has no way to correct it")
            return nil
        }
        PlaybackLog.info("Now Playing: the signature names another app, a tap is sent to this one")
        let localOrigin = unsafeBitCast(originSymbol, to: LocalOrigin.self)
        let setParent = unsafeBitCast(parentSymbol, to: SetParent.self)
        return NowPlayingParent {
            guard let origin = localOrigin() else { return false }
            setParent(origin, installed as CFString)
            return true
        }
    }

    /// The bundle id in the running signature (`TEAM.id`, without the team), or nil when it can't
    /// be read: the Security calls exist on iOS but aren't in its public headers.
    private static func signedBundleID() -> String? {
        typealias Create = @convention(c) (CFAllocator?) -> Unmanaged<CFTypeRef>?
        typealias Copy = @convention(c) (CFTypeRef, CFString, UnsafeMutablePointer<Unmanaged<CFError>?>?) -> Unmanaged<CFTypeRef>?
        guard let handle = dlopen(nil, RTLD_LAZY) else { return nil }
        defer { dlclose(handle) }
        guard let createSymbol = dlsym(handle, "SecTaskCreateFromSelf"),
              let copySymbol = dlsym(handle, "SecTaskCopyValueForEntitlement"),
              let task = unsafeBitCast(createSymbol, to: Create.self)(nil)?.takeRetainedValue(),
              let value = unsafeBitCast(copySymbol, to: Copy.self)(task, "application-identifier" as CFString, nil)?
                  .takeRetainedValue() as? String,
              let dot = value.firstIndex(of: ".") else { return nil }
        return String(value[value.index(after: dot)...])
    }
}
#endif

import Darwin
import Foundation

/// The App Group this process was actually granted.
///
/// A sideload signer may file the app under a different group from the one it was built with
/// (`group.<its own bundle id>`, or one prefixed for its team), and the widget and Share Extension,
/// reading the declared group, then see nothing the app wrote: a widget stuck on "Nothing played
/// yet" (04pril/BitChord-iOS 429456a9, from a Feather install). The running signature's own
/// entitlements say which groups are real. When the declared group is among them, or they can't be
/// read, nothing changes.
enum SharedAppGroup {
    static let declaredIdentifier = "group.com.music.bitchord"

    /// The group the app and its extensions share: the declared one when the signature kept it;
    /// else the one named after the app's bundle id, one that names BitChord, or the only one.
    static let identifier: String = resolve(granted: signedGroups(), hostBundleId: hostBundle.bundleIdentifier)

    /// No shared container at all: the signature carries no App Group (a Feather install with a
    /// certificate whose profile has none). The widget then can't see what plays.
    static let containerMissing: Bool =
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier) == nil

    static func resolve(granted: [String]?, hostBundleId: String?) -> String {
        guard let granted, !granted.isEmpty, !granted.contains(declaredIdentifier) else { return declaredIdentifier }
        if let hostBundleId, granted.contains("group." + hostBundleId) { return "group." + hostBundleId }
        if let named = granted.sorted().first(where: { $0.lowercased().contains("bitchord") }) { return named }
        return granted.count == 1 ? granted[0] : declaredIdentifier
    }

    /// The containing app's bundle, from the app or from an extension inside it.
    private static var hostBundle: Bundle {
        let main = Bundle.main
        guard main.bundleURL.pathExtension == "appex" else { return main }
        return Bundle(url: main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()) ?? main
    }

    /// `com.apple.security.application-groups` of this process, as signed. The Security task calls
    /// are looked up at run time: they exist on iOS but aren't in its public headers.
    private static func signedGroups() -> [String]? {
        typealias Create = @convention(c) (CFAllocator?) -> Unmanaged<CFTypeRef>?
        typealias Copy = @convention(c) (CFTypeRef, CFString, UnsafeMutablePointer<Unmanaged<CFError>?>?) -> Unmanaged<CFTypeRef>?
        guard let handle = dlopen(nil, RTLD_LAZY) else { return nil }
        defer { dlclose(handle) }
        guard let createSymbol = dlsym(handle, "SecTaskCreateFromSelf"),
              let copySymbol = dlsym(handle, "SecTaskCopyValueForEntitlement"),
              let task = unsafeBitCast(createSymbol, to: Create.self)(nil)?.takeRetainedValue() else { return nil }
        let entitlement = "com.apple.security.application-groups" as CFString
        guard let value = unsafeBitCast(copySymbol, to: Copy.self)(task, entitlement, nil)?.takeRetainedValue() else { return [] }
        return (value as? [String])?.filter { !$0.isEmpty }
    }
}

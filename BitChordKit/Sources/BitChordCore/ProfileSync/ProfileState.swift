import Foundation

// What travels between the devices signed in to one account, setting by setting, and the rules
// that bring two copies of it together. Pure: no files, no network, no clock of its own.

/// One value of the profile and when it was last changed. A nil value is a removal, which has to
/// travel like any other change (disconnecting Discord on the phone disconnects it on the iPad).
public struct ProfileEntry: Codable, Hashable, Sendable {
    /// Seconds since 1970.
    public var t: Double
    public var v: String?

    public init(t: Double, v: String?) {
        self.t = t
        self.v = v
    }
}

/// The shared copy: every value by key, each with its own time, so two devices that changed two
/// different things both keep their change.
public struct ProfileState: Codable, Hashable, Sendable {
    /// Bump when an older build could no longer read the shape below.
    public static let schemaVersion = 1

    public var version: Int
    public var entries: [String: ProfileEntry]

    public init(version: Int = ProfileState.schemaVersion, entries: [String: ProfileEntry] = [:]) {
        self.version = version
        self.entries = entries
    }

    /// Both copies, the later change of each key winning. The same result whichever side it is
    /// asked from, so devices that merge in a different order still end up equal.
    public func merged(with other: ProfileState) -> ProfileState {
        ProfileState(version: max(version, other.version),
                     entries: entries.merging(other.entries) { mine, theirs in Self.later(mine, theirs) })
    }

    private static func later(_ a: ProfileEntry, _ b: ProfileEntry) -> ProfileEntry {
        if a.t != b.t { return a.t > b.t ? a : b }
        // The same instant: a value beats a removal, then the greater text, so every device picks
        // the same one.
        guard let av = a.v else { return b }
        guard let bv = b.v else { return a }
        return av >= bv ? a : b
    }
}

/// What this device last agreed on with the shared copy: per key, the time and a fingerprint of
/// the value (never the value, which may be a password). A value that no longer matches its
/// fingerprint was changed here since.
public struct ProfileShadow: Codable, Hashable, Sendable {
    public struct Mark: Codable, Hashable, Sendable {
        public var t: Double
        /// Nil for a removal.
        public var h: String?

        public init(t: Double, h: String?) {
            self.t = t
            self.h = h
        }
    }

    /// Whether this device has met the shared copy at least once.
    public var joined: Bool
    public var marks: [String: Mark]

    public init(joined: Bool = false, marks: [String: Mark] = [:]) {
        self.joined = joined
        self.marks = marks
    }
}

/// One read of everything on this device that belongs to the profile.
public struct ProfileSnapshot: Hashable, Sendable {
    public var values: [String: String]
    /// Key prefixes that couldn't be read this time (a locked or replaced Keychain). Their keys
    /// say nothing: a value missing from an unreadable store was not removed by anybody.
    public var unreadable: Set<String>

    public init(values: [String: String] = [:], unreadable: Set<String> = []) {
        self.values = values
        self.unreadable = unreadable
    }

    func isUnreadable(_ key: String) -> Bool {
        unreadable.contains { key.hasPrefix($0) }
    }
}

public enum ProfileMerge {
    /// What a sync has to do, from one read of this device and one of the shared copy.
    public struct Plan: Hashable, Sendable {
        /// The shared copy as it should be from now on.
        public var state: ProfileState
        /// What to change on this device; nil removes the value.
        public var apply: [String: String?]
        /// Whether `state` has anything the shared copy lacks.
        public var needsUpload: Bool
    }

    /// The smallest step between two changes of one key, for a clock that runs behind.
    static let tick = 0.001

    /// Records what changed on this device since it last agreed with the shared copy. Run on its
    /// own whenever the app has a moment (no network needed), so a change carries roughly the time
    /// it was made rather than the time the network came back.
    public static func noteChanges(_ snapshot: ProfileSnapshot, shadow: ProfileShadow, now: Double,
                                   fingerprint: (String) -> String) -> ProfileShadow {
        guard shadow.joined else { return shadow }
        var next = shadow
        for (key, value) in snapshot.values where !snapshot.isUnreadable(key) {
            let mark = shadow.marks[key]
            let print = fingerprint(value)
            if mark?.h == print { continue }
            next.marks[key] = .init(t: changeTime(now: now, after: mark?.t), h: print)
        }
        for (key, mark) in shadow.marks where mark.h != nil && snapshot.values[key] == nil && !snapshot.isUnreadable(key) {
            next.marks[key] = .init(t: changeTime(now: now, after: mark.t), h: nil)
        }
        return next
    }

    /// Brings this device and the shared copy together.
    ///
    /// The first time a device meets a shared copy, whatever it holds is older than anything
    /// shared: a new phone takes the profile, and only adds what the profile never had.
    public static func plan(_ snapshot: ProfileSnapshot, shadow: ProfileShadow, remote: ProfileState?, now: Double,
                            fingerprint: (String) -> String) -> Plan {
        let noted = noteChanges(snapshot, shadow: shadow, now: now, fingerprint: fingerprint)
        var local = ProfileState()
        for (key, value) in snapshot.values where !snapshot.isUnreadable(key) {
            local.entries[key] = ProfileEntry(t: noted.marks[key]?.t ?? 0, v: value)
        }
        for (key, mark) in noted.marks where mark.h == nil && snapshot.values[key] == nil {
            local.entries[key] = ProfileEntry(t: mark.t, v: nil)
        }

        let shared = remote ?? ProfileState()
        var state = shared.merged(with: local)
        for (key, entry) in state.entries where entry.t == 0 { state.entries[key] = ProfileEntry(t: now, v: entry.v) }

        var apply: [String: String?] = [:]
        for (key, entry) in state.entries where !snapshot.isUnreadable(key) && entry.v != snapshot.values[key] {
            apply.updateValue(entry.v, forKey: key)
        }
        return Plan(state: state, apply: apply, needsUpload: state != shared)
    }

    /// What this device has now agreed on, from a read taken after a plan was applied.
    ///
    /// A key this device holds no value for although the shared copy has one (a setting of a newer
    /// build, a store that couldn't be read) is left out: marking it would make its absence look
    /// like a removal, and take it from every other device.
    public static func agreed(on state: ProfileState, after snapshot: ProfileSnapshot,
                              fingerprint: (String) -> String) -> ProfileShadow {
        var shadow = ProfileShadow(joined: true)
        for (key, entry) in state.entries where !snapshot.isUnreadable(key) {
            if let value = snapshot.values[key] {
                shadow.marks[key] = .init(t: entry.t, h: fingerprint(value))
            } else if entry.v == nil {
                shadow.marks[key] = .init(t: entry.t, h: nil)
            }
        }
        return shadow
    }

    /// A change made here after seeing one made at `last` is later than it, whatever the clocks say.
    private static func changeTime(now: Double, after last: Double?) -> Double {
        guard let last else { return now }
        return max(now, last + tick)
    }
}

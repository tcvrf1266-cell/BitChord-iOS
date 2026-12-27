import BitChordCore
import CryptoKit
import Foundation
import Integrations
import Observation
import Replay
import UIKit

/// The whole profile, the same on every device: settings, keys, connected accounts, sources, pins,
/// and Replay. Kept in the hidden folder Google Drive gives each app, on the listener's own Google
/// account, so nobody else (the app's makers included) can read it.
///
/// One sign-in per device, then nothing to press: a change made here goes up within moments, and
/// one made elsewhere is brought in when the app comes to the front and while it stays there.
///
/// How two devices agree: every value carries the time it was changed and the later change wins,
/// value by value (`ProfileMerge`); Replay is one file per device and month, added up on reading
/// (`ProfileMonths`), so it can neither be overwritten nor counted twice.
@MainActor @Observable
final class ProfileSync {
    /// The OAuth client of the listener's Google Cloud project, for this bundle identifier. Not a
    /// secret (an installed app can't keep one). Empty hides the feature.
    nonisolated static let clientID = "882801569073-6sm73biu7p4oqt3sm92ds9dgqaa94peh.apps.googleusercontent.com"

    enum Status: Equatable {
        /// This build has no Google client.
        case unavailable
        /// Not connected for the account signed in now.
        case off
        case connected
        /// Google no longer accepts the sign-in: one more "Continue with Google".
        case needsReconnect
    }

    enum Problem: Error, Equatable {
        case offline
        case storageFull
        /// The shared copy was written by a later version of the app.
        case newerVersion
        case failed(String)
    }

    /// Which YouTube Music account goes with which Drive. In the Keychain beside the sign-in, so
    /// the two are lost or kept together.
    struct Connection: Codable, Hashable {
        var account: String
        var owner: GoogleDriveOwner
    }

    /// The name this device goes by in the shared copy.
    struct Identity: Codable, Hashable {
        var device: String
        /// Tells the same app on this phone from its copy restored onto another one.
        var vendor: String?
        /// Whose profile the data here belongs to.
        var owner: String?
    }

    private(set) var connection: Connection?
    private(set) var signInExpired = false
    private(set) var syncing = false
    private(set) var lastSync: Date?
    private(set) var problem: Problem?
    /// The account whose profile has been read since launch: the listening quiz waits for it.
    private(set) var settledFor: String?

    @ObservationIgnored let remote: any ProfileRemote
    @ObservationIgnored private let available: Bool
    @ObservationIgnored private let values: ProfileValues
    @ObservationIgnored private let months: ProfileMonths
    /// In device backups: a restored app has to know whose months it carries.
    @ObservationIgnored private let identityStore: JSONFileStore
    /// Not in device backups: a restored app starts as a new device and takes the shared copy,
    /// rather than reading what the backup lacks as removed.
    @ObservationIgnored private let stateStore: JSONFileStore
    @ObservationIgnored private let account: @MainActor () -> String?
    @ObservationIgnored private let vendor: @MainActor () -> String?
    @ObservationIgnored private let now: () -> Date

    @ObservationIgnored private var shadow: ProfileShadow?
    @ObservationIgnored private var identity: Identity?
    /// The shared copy as last read, with its fingerprint: an unchanged one isn't fetched again.
    /// Holds passwords, so it stays in memory.
    @ObservationIgnored private var seen: (hash: String, state: ProfileState)?
    @ObservationIgnored private var lastAttempt: Date?
    @ObservationIgnored private var again = false
    @ObservationIgnored private var loop: Task<Void, Never>?

    private static let connectionKey = "profile_sync_connection"
    private static let identityFile = "device.json"
    private static let shadowFile = "agreed.json"
    private static let stateKind = "state"
    private static let offeredKey = "profile_sync_offered"
    /// Replay's months older than this stay on the device that played them.
    private static let monthsKept = 36

    /// How often the open app looks for changes made here, and asks for those made elsewhere.
    private static let localInterval: TimeInterval = 30
    private static let remoteInterval: TimeInterval = 120
    /// Playing in the background, nobody is waiting for anything.
    private static let backgroundInterval: TimeInterval = 600

    init(
        clientID: String = ProfileSync.clientID,
        remote: (any ProfileRemote)? = nil,
        values: ProfileValues,
        stats: ReplayListeningStats,
        identityStore: JSONFileStore = .applicationSupport("ProfileSync"),
        stateStore: JSONFileStore = .applicationSupport("ProfileSyncState", excludedFromBackup: true),
        account: @escaping @MainActor () -> String?,
        vendor: @escaping @MainActor () -> String? = { UIDevice.current.identifierForVendor?.uuidString },
        now: @escaping () -> Date = { Date() }
    ) {
        available = !clientID.isEmpty
        self.remote = remote ?? GoogleDriveAppFolder(clientID: clientID)
        self.values = values
        months = ProfileMonths(stats: stats, records: stateStore)
        self.identityStore = identityStore
        self.stateStore = stateStore
        self.account = account
        self.vendor = vendor
        self.now = now
        if available { loadConnection() }
    }

    var status: Status {
        guard available else { return .unavailable }
        guard let connection, connection.account == account() else { return .off }
        return signInExpired ? .needsReconnect : .connected
    }

    /// Whether the listening here is also in a shared copy, where adding it again would double it.
    var sharesListening: Bool { connection != nil }

    // MARK: - Connecting

    /// Whether to put the offer in front of the listener: once per account.
    var shouldOffer: Bool {
        guard status == .off, let account = account() else { return false }
        return !(values.defaults.stringArray(forKey: Self.offeredKey) ?? []).contains(account)
    }

    func markOffered() {
        guard let account = account() else { return }
        let offered = values.defaults.stringArray(forKey: Self.offeredKey) ?? []
        if !offered.contains(account) { values.defaults.set(offered + [account], forKey: Self.offeredKey) }
    }

    /// Finishes the sign-in Google's page came back from, and syncs for the first time.
    func connect(_ attempt: GoogleOAuth.Attempt, callback: URL) async throws {
        guard available, let account = account() else { return }
        while syncing { try await Task.sleep(for: .milliseconds(100)) }
        try await remote.signIn(attempt, callback: callback)
        let owner = try await remote.owner()
        var identity = try currentIdentity()
        let fresh = connection == nil
        if let previous = identity.owner, previous != owner.id {
            // Somebody else's profile: what came from the last one must not end up in it.
            try leaveProfile(identity)
            identity = Identity(device: Self.newDevice(), vendor: vendor(), owner: nil)
        }
        if fresh || identity.owner != owner.id { try keep(ProfileShadow()) }
        identity.owner = owner.id
        try keep(identity)
        seen = nil
        let connection = Connection(account: account, owner: owner)
        try values.credentials.setData(JSONEncoder().encode(connection), forKey: Self.connectionKey)
        self.connection = connection
        signInExpired = false
        TrackLog.i("ProfileSync", "connected as device \(identity.device.prefix(6))", about: nil)
        await sync()
    }

    /// Stops the sync on this device. Everything stays as it is, here and in the shared copy.
    func disconnect() async {
        try? await remote.signOut()
        try? values.credentials.setData(nil, forKey: Self.connectionKey)
        connection = nil
        signInExpired = false
        seen = nil
        problem = nil
        lastSync = nil
        // Coming back, this device takes the profile as it is then.
        shadow = nil
        try? stateStore.remove(Self.shadowFile)
        TrackLog.i("ProfileSync", "disconnected", about: nil)
    }

    private func leaveProfile(_ identity: Identity) throws {
        try months.leave(device: identity.device)
        let snapshot = values.snapshot()
        let theirs = snapshot.values.keys.filter { $0.hasPrefix(ProfileValues.credentialPrefix) || $0.hasPrefix(ProfileValues.sourcePrefix) }
        values.apply(Dictionary(uniqueKeysWithValues: theirs.map { ($0, nil) }))
    }

    // MARK: - When

    /// Keeps the profile in step for as long as the app runs.
    func start(isInForeground: @escaping () -> Bool) {
        guard available, loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Self.localInterval))
                guard let self else { return }
                await self.tick(foreground: isInForeground())
            }
        }
    }

    func tick(foreground: Bool) async {
        guard status == .connected, !syncing else { return }
        let waited = lastAttempt.map { now().timeIntervalSince($0) } ?? .infinity
        guard foreground else {
            if waited >= Self.backgroundInterval { await sync() }
            return
        }
        let changed = noteChanges()
        if waited >= Self.remoteInterval || (changed && problem == nil) { await sync() }
    }

    /// Coming to the front, or a different account. `force` skips the short spacing that keeps
    /// flicking between apps from asking every time.
    func syncIfDue(force: Bool) async {
        if available, connection == nil { loadConnection() }
        guard status == .connected else { return }
        if !force, let lastAttempt, now().timeIntervalSince(lastAttempt) < 15 { return }
        await sync()
    }

    /// Going to the background: send what changed, held open while the app is suspended.
    func syncInBackground() {
        guard status == .connected else { return }
        let token = UIApplication.shared.beginBackgroundTask(withName: "profile-sync")
        Task {
            await sync()
            UIApplication.shared.endBackgroundTask(token)
        }
    }

    // MARK: - Syncing

    func sync() async {
        guard status == .connected, let connection else { return }
        // Whatever changed while a sync was running is picked up right after it.
        guard !syncing else { again = true; return }
        syncing = true
        defer { syncing = false }
        repeat {
            again = false
            lastAttempt = now()
            do {
                try await run(connection)
                problem = nil
                lastSync = now()
                settledFor = connection.account
            } catch is CancellationError {
                return
            } catch GoogleDriveError.signedOut {
                signInExpired = true
                DebugLog.w("ProfileSync", "Google no longer accepts the sign-in")
                return
            } catch {
                let found = Self.problem(for: error)
                if found != problem { DebugLog.w("ProfileSync", "sync failed", error: error) }
                problem = found
                return
            }
        } while again
    }

    private func run(_ connection: Connection) async throws {
        let began = now()
        var identity = try currentIdentity()
        if let vendor = vendor(), let home = identity.vendor, home != vendor {
            // This app was moved here from another phone: the months it carries are that phone's.
            try months.stats.handOwnMonths(to: identity.device)
            months.forget()
            identity = Identity(device: Self.newDevice(), vendor: vendor, owner: identity.owner)
            try keep(identity)
            try keep(ProfileShadow())
            TrackLog.i("ProfileSync", "moved to another phone: now device \(identity.device.prefix(6))", about: nil)
        }

        let files = try await remote.list()
        try stillConnected(connection)

        // Everything but the listening.
        let states = files.filter { $0.properties["kind"] == Self.stateKind }
        var shared: ProfileState?
        if let only = states.first, states.count == 1, let seen, only.properties["hash"] == seen.hash {
            shared = seen.state
        } else {
            for file in states {
                let state = try ProfileCoding.unpack(ProfileState.self, from: try await remote.download(file.id))
                guard state.version <= ProfileState.schemaVersion else { throw Problem.newerVersion }
                shared = shared.map { $0.merged(with: state) } ?? state
            }
            try stillConnected(connection)
        }
        // No waiting between here and the end of the block: nothing can change underneath it.
        let print = fingerprint(device: identity.device)
        let before = values.snapshot()
        let plan = ProfileMerge.plan(before, shadow: try currentShadow(), remote: shared, now: now().timeIntervalSince1970, fingerprint: print)
        values.apply(plan.apply)
        try keep(ProfileMerge.agreed(on: plan.state, after: plan.apply.isEmpty ? before : values.snapshot(), fingerprint: print))

        if plan.needsUpload || states.count > 1 {
            let packed = try ProfileCoding.pack(plan.state)
            try await remote.upload(packed.data, name: "profile", properties: ["kind": Self.stateKind, "hash": packed.hash],
                                    replacing: states.first?.id)
            try stillConnected(connection)
            for extra in states.dropFirst() { try await remote.delete(extra.id) }
            seen = (packed.hash, plan.state)
        } else if let hash = states.first?.properties["hash"] {
            seen = (hash, plan.state)
        }

        // The listening.
        let device = identity.device
        let oldest = Self.oldestMonth(at: now())
        let months = self.months, remote = self.remote
        let moved = try await Task.detached(priority: .utility) {
            try await months.sync(remote, files: files, device: device, oldest: oldest)
        }.value

        if !plan.apply.isEmpty || plan.needsUpload || moved.sent + moved.fetched > 0 {
            let groups = Dictionary(grouping: plan.apply.keys) { $0.prefix(while: { $0 != "." }) }
            let brought = groups.map { "\($0.key) \($0.value.count)" }.sorted().joined(separator: ", ")
            TrackLog.i("ProfileSync", "brought [\(brought)], sent \(plan.needsUpload ? "changes" : "nothing"), "
                + "months \(moved.sent) up \(moved.fetched) down, \(Int(now().timeIntervalSince(began) * 1_000)) ms", about: nil)
        }
    }

    /// Stamps what changed here with the time it is now. True when something did.
    private func noteChanges() -> Bool {
        guard let identity = try? currentIdentity(), let shadow = try? currentShadow() else { return false }
        let next = ProfileMerge.noteChanges(values.snapshot(), shadow: shadow, now: now().timeIntervalSince1970,
                                            fingerprint: fingerprint(device: identity.device))
        guard next != shadow else { return false }
        try? keep(next)
        return true
    }

    private func stillConnected(_ connection: Connection) throws {
        guard self.connection == connection, account() == connection.account else { throw CancellationError() }
    }

    /// Mixed with the device's name, so a short password can't be looked up from its fingerprint.
    private func fingerprint(device: String) -> (String) -> String {
        let key = SymmetricKey(data: Data(device.utf8))
        return { value in
            HMAC<SHA256>.authenticationCode(for: Data(value.utf8), using: key).prefix(12).map { String(format: "%02x", $0) }.joined()
        }
    }

    private static func problem(for error: Error) -> Problem {
        switch error {
        case let problem as Problem: return problem
        case GoogleDriveError.storageFull: return .storageFull
        case is URLError: return .offline
        case GoogleDriveError.http(let status, let reason): return .failed(reason.isEmpty ? "HTTP \(status)" : "HTTP \(status), \(reason)")
        default: return .failed(String(describing: type(of: error)))
        }
    }

    static func oldestMonth(at date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let parts = calendar.dateComponents([.year, .month], from: calendar.date(byAdding: .month, value: 1 - monthsKept, to: date) ?? date)
        return String(format: "%04d-%02d", parts.year ?? 2000, parts.month ?? 1)
    }

    // MARK: - Kept

    private func loadConnection() {
        // A Keychain that can't be read yet is asked again when the app next comes to the front.
        guard let data = try? values.credentials.data(forKey: Self.connectionKey),
              let saved = try? JSONDecoder().decode(Connection.self, from: data) else { return }
        connection = saved
        signInExpired = (try? remote.isSignedIn()) == false
    }

    private static func newDevice() -> String {
        UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "")
    }

    private func currentIdentity() throws -> Identity {
        if let identity { return identity }
        if let saved = try identityStore.load(Identity.self, from: Self.identityFile) {
            identity = saved
            return saved
        }
        let made = Identity(device: Self.newDevice(), vendor: vendor(), owner: nil)
        try keep(made)
        return made
    }

    private func keep(_ next: Identity) throws {
        try identityStore.save(next, to: Self.identityFile)
        identity = next
    }

    private func currentShadow() throws -> ProfileShadow {
        if let shadow { return shadow }
        let saved = try stateStore.load(ProfileShadow.self, from: Self.shadowFile) ?? ProfileShadow()
        shadow = saved
        return saved
    }

    private func keep(_ next: ProfileShadow) throws {
        guard next != shadow else { return }
        try stateStore.save(next, to: Self.shadowFile)
        shadow = next
    }
}

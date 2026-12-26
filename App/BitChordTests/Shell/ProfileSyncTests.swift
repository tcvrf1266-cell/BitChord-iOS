import BitChordCore
import Foundation
import Integrations
import Replay
import Sources
import XCTest
@testable import BitChord

/// The profile sync between devices that share one pretend Drive.
@MainActor
final class ProfileSyncTests: XCTestCase {
    private let drive = FakeDrive()

    /// One phone: its own settings, Keychain, sources, listening and files.
    @MainActor
    private final class Phone {
        let defaults: UserDefaults
        let credentials = InMemoryCredentialStore()
        let settings: AppSettings
        let sources: SourceRegistry
        let stats: ReplayListeningStats
        let folder: URL
        var sync: ProfileSync!
        var account: String? = "youtube-1"
        var vendor = UUID().uuidString
        var clock = Date(timeIntervalSince1970: 1_798_000_000)
        private let drive: FakeDrive

        init(_ drive: FakeDrive, folder: URL) {
            self.drive = drive
            self.folder = folder
            let suite = "bitchord.profile.tests.\(UUID().uuidString)"
            defaults = UserDefaults(suiteName: suite)!
            settings = AppSettings(defaults: defaults, credentials: credentials)
            sources = SourceRegistry(store: nil, environment: SourceEnvironment(dolbyAtmosEnabled: { false }))
            stats = ReplayListeningStats(store: JSONFileStore(directory: folder.appending(path: "own")),
                                         others: JSONFileStore(directory: folder.appending(path: "others")))
            launch()
        }

        /// A fresh start of the app over the same files.
        func launch() {
            sync = ProfileSync(
                clientID: "1-a.apps.googleusercontent.com", remote: drive,
                values: ProfileValues(settings: settings, sources: sources, defaults: defaults, credentials: credentials),
                stats: stats,
                identityStore: JSONFileStore(directory: folder.appending(path: "identity")),
                stateStore: JSONFileStore(directory: folder.appending(path: "state")),
                account: { [unowned self] in account }, vendor: { [unowned self] in vendor }, now: { [unowned self] in clock }
            )
        }

        func connect() async throws {
            let attempt = GoogleOAuth.Attempt(clientID: "1-a.apps.googleusercontent.com")
            try await sync.connect(attempt, callback: URL(string: "x:/y")!)
        }

        func later(_ seconds: TimeInterval) { clock += seconds }

        func play(_ ms: Int64, song: String) throws {
            let day = 5
            var bucket = stats.ownBucket("2026-12") ?? ReplayStoredBucket(month: "2026-12")
            bucket.tracks.append(ReplayTrackEntry(id: song, title: song, artist: "Artist", ms: ms, plays: 1))
            bucket.days[day, default: 0] += ms
            stats.raiseOwn(to: bucket)
        }

        var heard: Int64 { stats.exportAll().reduce(0) { $0 + $1.totalMs } }
    }

    private func phone() -> Phone { Phone(drive, folder: makeTemporaryDirectory(self)) }

    func testANewPhoneFindsTheWholeProfile() async throws {
        let old = phone()
        old.settings.crossfadeSeconds = 7
        old.settings.spotifySpdcToken = "spotify"
        old.settings.discordToken = "discord"
        try old.credentials.setString("gemini", forKey: AIProvider.gemini.keychainKey)
        old.defaults.set(Data("pins".utf8), forKey: "home_pins_v2")
        old.sources.add(SourceConfig(kind: .addon, label: "One", baseUrl: "https://addon.example/key1"))
        old.sources.add(SourceConfig(kind: .addon, label: "Two", baseUrl: "https://addon.example/key2"))
        try old.play(60_000, song: "a")
        try await old.connect()
        XCTAssertEqual(old.sync.status, .connected)
        XCTAssertNil(old.sync.problem)

        let new = phone()
        new.later(3_600)
        new.settings.crossfadeSeconds = 2
        try await new.connect()
        XCTAssertEqual(new.settings.crossfadeSeconds, 7, "the profile wins over a new phone's own settings")
        XCTAssertEqual(new.settings.spotifySpdcToken, "spotify")
        XCTAssertEqual(new.settings.discordToken, "discord")
        XCTAssertEqual(try new.credentials.string(forKey: AIProvider.gemini.keychainKey), "gemini")
        XCTAssertEqual(new.defaults.data(forKey: "home_pins_v2"), Data("pins".utf8))
        XCTAssertEqual(new.sources.configs.filter { $0.kind == .addon }.map(\.label), ["One", "Two"], "both accounts, in order")
        XCTAssertEqual(new.heard, 60_000)
        XCTAssertEqual(new.sync.settledFor, "youtube-1")
    }

    func testChangesTravelBothWaysAndSoDoRemovals() async throws {
        let a = phone(), b = phone()
        a.settings.discordToken = "discord"
        try await a.connect()
        try await b.connect()
        a.later(10); b.later(20)
        a.settings.crossfadeSeconds = 4
        b.settings.translationLanguage = "it"
        await a.sync.sync()
        await b.sync.sync()
        await a.sync.sync()
        XCTAssertEqual(b.settings.crossfadeSeconds, 4)
        XCTAssertEqual(a.settings.translationLanguage, "it")
        b.later(30)
        b.settings.discordToken = ""
        await b.sync.sync()
        await a.sync.sync()
        XCTAssertEqual(a.settings.discordToken, "", "disconnecting on one device disconnects the other")
    }

    func testListeningAddsUpWithoutCountingTwice() async throws {
        let a = phone(), b = phone()
        try a.play(1_000, song: "a")
        try b.play(500, song: "b")
        try await a.connect()
        try await b.connect()
        for _ in 0..<3 { await a.sync.sync(); await b.sync.sync() }
        XCTAssertEqual(a.heard, 1_500)
        XCTAssertEqual(b.heard, 1_500)
        try a.play(250, song: "c")
        await a.sync.sync(); await b.sync.sync()
        XCTAssertEqual(b.heard, 1_750)
    }

    func testNothingChangedSendsNothing() async throws {
        let a = phone()
        try a.play(1_000, song: "a")
        try await a.connect()
        let uploads = await drive.uploads
        a.later(300)
        await a.sync.sync()
        a.launch()
        await a.sync.sync()
        let after = await drive.uploads
        XCTAssertEqual(after, uploads)
    }

    func testAKeychainLostOnOnePhoneDoesNotEmptyTheOther() async throws {
        let a = phone(), b = phone()
        a.settings.spotifySpdcToken = "spotify"
        try await a.connect()
        try await b.connect()
        for key in b.credentials.keys { try b.credentials.setData(nil, forKey: key) }
        b.settings.reload()
        b.launch()
        XCTAssertEqual(b.sync.status, .off, "the connection goes with the Keychain")
        b.later(60)
        try await b.connect()
        await a.sync.sync()
        XCTAssertEqual(b.settings.spotifySpdcToken, "spotify")
        XCTAssertEqual(a.settings.spotifySpdcToken, "spotify")
    }

    func testAPhoneRestoredFromAnothersBackupIsANewDevice() async throws {
        let a = phone()
        try a.play(1_000, song: "a")
        try await a.connect()
        // The same files on another phone: the state store isn't in backups.
        a.vendor = UUID().uuidString
        try FileManager.default.removeItem(at: a.folder.appending(path: "state"))
        a.launch()
        await a.sync.sync()
        XCTAssertEqual(a.heard, 1_000)
        try a.play(300, song: "b")
        await a.sync.sync()
        XCTAssertEqual(a.heard, 1_300)
        let fresh = phone()
        try await fresh.connect()
        XCTAssertEqual(fresh.heard, 1_300)
    }

    func testAnotherPersonsProfileDoesNotMixWithTheLast() async throws {
        let a = phone()
        a.settings.spotifySpdcToken = "mine"
        a.sources.add(SourceConfig(kind: .addon, baseUrl: "https://addon.example/mine"))
        try a.play(1_000, song: "a")
        try await a.connect()
        await drive.switchOwner("friend")
        a.account = "youtube-2"
        XCTAssertEqual(a.sync.status, .off)
        try await a.connect()
        XCTAssertEqual(a.settings.spotifySpdcToken, "")
        XCTAssertTrue(a.sources.configs.allSatisfy { $0.kind != .addon })
        XCTAssertEqual(a.heard, 0)
        await drive.switchOwner("me")
        a.account = "youtube-1"
        try await a.connect()
        XCTAssertEqual(a.settings.spotifySpdcToken, "mine")
        XCTAssertEqual(a.heard, 1_000)
    }

    func testAnExpiredSignInAsksAgainAndLosesNothing() async throws {
        let a = phone()
        try await a.connect()
        await drive.expire()
        a.settings.crossfadeSeconds = 3
        a.later(10)
        await a.sync.sync()
        XCTAssertEqual(a.sync.status, .needsReconnect)
        try await a.connect()
        XCTAssertEqual(a.sync.status, .connected)
        let b = phone()
        try await b.connect()
        XCTAssertEqual(b.settings.crossfadeSeconds, 3)
    }

    func testDeviceSettingsStayPut() async throws {
        let a = phone(), b = phone()
        a.settings.audioCacheLimitBytes = 2_147_483_648
        try await a.connect()
        try await b.connect()
        XCTAssertNotEqual(b.settings.audioCacheLimitBytes, 2_147_483_648)
    }

    func testTheOfferComesOncePerAccount() {
        let a = phone()
        XCTAssertTrue(a.sync.shouldOffer)
        a.sync.markOffered()
        XCTAssertFalse(a.sync.shouldOffer)
        a.account = "youtube-2"
        XCTAssertTrue(a.sync.shouldOffer)
        a.account = nil
        XCTAssertFalse(a.sync.shouldOffer)
    }
}

/// Drive's hidden folder in memory, one per owner.
private actor FakeDrive: ProfileRemote {
    private var folders: [String: [(file: GoogleDriveFile, data: Data)]] = [:]
    private var current = "me"
    private var expired = false
    private(set) var uploads = 0
    private var next = 0

    func switchOwner(_ id: String) { current = id }
    func expire() { expired = true }

    nonisolated func isSignedIn() throws -> Bool { true }
    func signIn(_ attempt: GoogleOAuth.Attempt, callback: URL) async throws { expired = false }
    func signOut() async throws {}
    func owner() async throws -> GoogleDriveOwner { GoogleDriveOwner(id: current, email: "\(current)@example.com") }

    func list() async throws -> [GoogleDriveFile] {
        if expired { throw GoogleDriveError.signedOut }
        return (folders[current] ?? []).map(\.file)
    }

    func download(_ id: String) async throws -> Data {
        guard let found = folders[current]?.first(where: { $0.file.id == id }) else { throw GoogleDriveError.http(404, reason: "") }
        return found.data
    }

    func upload(_ data: Data, name: String, properties: [String: String], replacing id: String?) async throws -> GoogleDriveFile {
        uploads += 1
        next += 1
        let file = GoogleDriveFile(id: id ?? "f\(next)", name: name, properties: properties)
        folders[current, default: []].removeAll { $0.file.id == file.id }
        folders[current, default: []].append((file, data))
        return file
    }

    func delete(_ id: String) async throws { folders[current]?.removeAll { $0.file.id == id } }
}

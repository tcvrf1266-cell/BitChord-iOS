import BitChordCore
import CryptoKit
import Foundation
import InnerTube
import Observation
import UIKit

/// Keeps the settings the same on every device signed in to the same account, with nothing to set
/// up beyond the Google sign-in the app already asks for.
///
/// The account's own storage is the only place every device can reach, so the settings travel in
/// the description of a private playlist on it ("BitChord · settings sync"): compressed, stamped
/// with when they were written, and read back on each device when the app comes to the front. The
/// newer copy wins. Listening history needs none of this: every play is already registered to the
/// account's YouTube Music history (``PlaybackHistoryTracker``), which every device reads.
///
/// Never synced: credentials (they live in the Keychain and are never exported), the search
/// history (too large for the description), and what describes this device rather than the
/// listener (the cache size, network shares, the switch for this sync itself).
@MainActor @Observable
final class SettingsSync {
    private static let playlistTitle = YTMusicRepository.settingsSyncPlaylistTitle
    /// Read by a person who finds the playlist on YouTube Music; the data follows the marker.
    private static let note = "BitChord keeps its settings here so every device signed in to this account shares them. Deleting this playlist only stops that."
    private static let marker = "bitchord-sync:1:"
    /// YouTube refuses a playlist description over 5,000 characters.
    private static let maxDescription = 4_800
    /// How often coming back to the app asks the account again.
    private static let pullInterval: TimeInterval = 300
    private static let excluded: Set<String> = [
        "search_history", "settings_sync", "audio_cache_limit_bytes", "last_player_screen", "last_version_code",
    ]
    private static let excludedFragments = ["token", "password", "secret", "cookie", "api_key", "webdav", "smb", "discord", "lastfm_username"]

    /// The account the last pull finished for (nil until one has): the listening quiz waits for it,
    /// so a device whose account already answered the quiz doesn't ask again.
    private(set) var pulledFor: String?

    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let repository: YTMusicRepository
    @ObservationIgnored private let accounts: YouTubeAccountManager
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var running = false
    @ObservationIgnored private var lastPull: (listener: String, at: Date)?

    init(settings: AppSettings, repository: YTMusicRepository, accounts: YouTubeAccountManager, defaults: UserDefaults = .standard) {
        self.settings = settings
        self.repository = repository
        self.accounts = accounts
        self.defaults = defaults
    }

    private struct Payload: Codable {
        /// When these settings were written, in seconds since 1970.
        var t: Double
        var s: [String: SettingValue]
    }

    // MARK: - Entry points

    /// Coming to the front, or a different account: take a newer copy from the account, then send
    /// anything changed here since the last sync. `force` skips the five-minute spacing.
    func syncNow(force: Bool = false) async {
        guard accounts.isSignedIn, let listener = accounts.listenerKey else { return }
        guard settings.settingsSync else {
            pulledFor = listener
            return
        }
        if !force, let lastPull, lastPull.listener == listener, Date().timeIntervalSince(lastPull.at) < Self.pullInterval {
            return
        }
        guard !running else { return }
        running = true
        defer { running = false }
        do {
            try await pullThenPush(listener: listener)
            lastPull = (listener, Date())
        } catch {
            // A failure doesn't count towards the spacing: the next return to the app tries again.
            DebugLog.w("SettingsSync", "sync failed", error: error)
        }
        pulledFor = listener
    }

    /// Going to the background (or the quiz just answered): send what changed here.
    func push() async {
        guard let listener = activeListener, !running else { return }
        running = true
        defer { running = false }
        do {
            if hasSynced(listener) {
                try await pushIfChanged(listener: listener, knownId: nil)
            } else {
                // Never before this device has read the account's copy: its settings (fresh
                // defaults, on a new install) would replace what another device saved.
                try await pullThenPush(listener: listener)
            }
        } catch {
            DebugLog.w("SettingsSync", "push failed", error: error)
        }
    }

    private func pullThenPush(listener: String) async throws {
        let id = try await playlistId(listener: listener)
        if let id, let remote = try await read(playlistId: id, listener: listener) {
            apply(remote, listener: listener)
        }
        try await pushIfChanged(listener: listener, knownId: id)
    }

    /// Whether this device has met the account's copy at least once (read it, or written the first).
    private func hasSynced(_ listener: String) -> Bool {
        defaults.object(forKey: stampKey(listener)) != nil
    }

    /// `push()`, held open while the app is suspended.
    func pushInBackground() {
        guard activeListener != nil else { return }
        let token = UIApplication.shared.beginBackgroundTask(withName: "settings-sync")
        Task {
            await push()
            UIApplication.shared.endBackgroundTask(token)
        }
    }

    private var activeListener: String? {
        guard settings.settingsSync, accounts.isSignedIn else { return nil }
        return accounts.listenerKey
    }

    // MARK: - Reading and writing

    private func apply(_ remote: Payload, listener: String) {
        let stamp = defaults.double(forKey: stampKey(listener))
        guard remote.t > stamp else { return }
        if digest(of: remote.s) != digest(of: syncedValues()) {
            let applied = settings.mergePrefs(remote.s)
            TrackLog.i("SettingsSync", "applied \(applied) settings from the account", about: nil)
        }
        defaults.set(remote.t, forKey: stampKey(listener))
        defaults.set(digest(of: syncedValues()), forKey: hashKey(listener))
    }

    private func pushIfChanged(listener: String, knownId: String?) async throws {
        let values = syncedValues()
        let hash = digest(of: values)
        guard hash != defaults.string(forKey: hashKey(listener)) else { return }
        let stamp = Date().timeIntervalSince1970
        guard let text = encode(Payload(t: stamp, s: values)) else {
            DebugLog.w("SettingsSync", "settings too large to sync")
            return
        }
        var id = knownId
        if id == nil { id = try await playlistId(listener: listener) }
        if let id {
            do {
                try await repository.setPlaylistDescription(playlistId: id, description: text)
            } catch {
                // Deleted from another device or the web: found again (or made again) next time.
                defaults.removeObject(forKey: playlistKey(listener))
                throw error
            }
        } else {
            let created = try await repository.createPlaylist(title: Self.playlistTitle, privacy: .private, description: text)
            defaults.set(created.removingVLPrefix, forKey: playlistKey(listener))
        }
        defaults.set(hash, forKey: hashKey(listener))
        defaults.set(stamp, forKey: stampKey(listener))
        TrackLog.i("SettingsSync", "sent \(values.count) settings to the account (\(text.count) characters)", about: nil)
    }

    /// The account's sync playlist: remembered once found, looked up by name otherwise.
    private func playlistId(listener: String) async throws -> String? {
        if let saved = defaults.string(forKey: playlistKey(listener)) { return saved }
        guard let id = try await repository.playlistId(titled: Self.playlistTitle) else { return nil }
        defaults.set(id, forKey: playlistKey(listener))
        return id
    }

    private func read(playlistId: String, listener: String) async throws -> Payload? {
        let description: String?
        do {
            description = try await repository.playlistDescription(playlistId: playlistId)
        } catch {
            // Deleted from another device or the web: found again (or made again) next time.
            defaults.removeObject(forKey: playlistKey(listener))
            throw error
        }
        return description.flatMap(decode)
    }

    // MARK: - Payload

    /// The settings that travel: every exported one but the excluded.
    private func syncedValues() -> [String: SettingValue] {
        settings.exportPrefs().filter { key, _ in Self.syncs(key) }
    }

    private static func syncs(_ key: String) -> Bool {
        guard !excluded.contains(key) else { return false }
        let lower = key.lowercased()
        return !excludedFragments.contains { lower.contains($0) }
    }

    private func digest(of values: [String: SettingValue]) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = (try? encoder.encode(values)) ?? Data()
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func encode(_ payload: Payload) -> String? {
        var payload = payload
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        // Too long for the description: the longest values go first (string lists, mostly) until
        // the rest fits.
        while true {
            guard let json = try? encoder.encode(payload),
                  let packed = try? (json as NSData).compressed(using: .zlib) as Data else { return nil }
            let text = Self.note + "\n\n" + Self.marker + packed.base64EncodedString()
            if text.count <= Self.maxDescription { return text }
            guard let longest = payload.s.max(by: { Self.size($0.value) < Self.size($1.value) })?.key else { return nil }
            payload.s.removeValue(forKey: longest)
        }
    }

    private func decode(_ description: String) -> Payload? {
        guard let range = description.range(of: Self.marker) else { return nil }
        let body = description[range.upperBound...].filter { !$0.isWhitespace }
        guard let packed = Data(base64Encoded: String(body)),
              let json = try? (packed as NSData).decompressed(using: .zlib) as Data else { return nil }
        return try? JSONDecoder().decode(Payload.self, from: json)
    }

    private static func size(_ value: SettingValue) -> Int {
        (try? JSONEncoder().encode(value).count) ?? 0
    }

    private func playlistKey(_ listener: String) -> String { "settings_sync_playlist_\(listener)" }
    private func hashKey(_ listener: String) -> String { "settings_sync_hash_\(listener)" }
    private func stampKey(_ listener: String) -> String { "settings_sync_stamp_\(listener)" }
}

private extension String {
    var removingVLPrefix: String { hasPrefix("VL") ? String(dropFirst(2)) : self }
}

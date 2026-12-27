import BitChordCore
import CryptoKit
import Foundation
import Sources

/// Everything the profile sync carries apart from the listening: read from where the app keeps it
/// into one flat list of values, and written back the same way.
///
/// The keys say where a value lives: `set.` a setting, `cred.` a key, password or sign-in (Keychain),
/// `def.` what a feature keeps in the defaults on its own, `src.` a music source.
///
/// Left out: the YouTube Music sign-in (it is what brings the profile), what describes one device
/// (the cache size, the diagnostic log), downloads, and anything the app can fetch again.
@MainActor
struct ProfileValues {
    let settings: AppSettings
    let sources: SourceRegistry
    var defaults: UserDefaults = .standard
    var credentials: any CredentialStoring = KeychainStore()
    /// Called with the keys just written, so whoever keeps a copy of one reads it again.
    var written: (Set<String>) -> Void = { _ in }

    static let settingPrefix = "set."
    static let credentialPrefix = "cred."
    static let defaultPrefix = "def."
    static let sourcePrefix = "src."
    private static let addonPrefix = "src.addon."
    private static let addonOrder = "src.order"

    static let deviceSettings: Set<String> = [
        "settings_sync", "audio_cache_limit_bytes", "last_player_screen", "connect_device_name",
    ]
    static let credentialNames = AppSettings.credentialNames + AIProvider.allCases.map(\.keychainKey) + [DeviceConnect.secretName]
    static let defaultNames = AIPlaylistAccounts.syncedDefaults + [
        "home_pins_v2", "hidden_songs_v1", "muted_artists_v1", "tab_layout_v1",
        "ai_playlist_ids", "ai_playlist_by_minutes", "ai_playlist_song_count", "ai_playlist_minutes", "ai_playlist_use_taste",
        "autoeq_applied_name", "autoeq_applied_bands", LanguageBundle.overrideKey,
    ]

    // MARK: Reading

    func snapshot() -> ProfileSnapshot {
        var out = ProfileSnapshot()
        for (name, value) in settings.exportPrefs() where !Self.deviceSettings.contains(name) {
            out.values[Self.settingPrefix + name] = Self.encode(value)
        }
        for name in Self.credentialNames {
            do {
                if let value = try credentials.string(forKey: name), !value.isEmpty { out.values[Self.credentialPrefix + name] = value }
            } catch {
                // One item that can't be read says nothing about any of them.
                out.unreadable.insert(Self.credentialPrefix)
            }
        }
        for name in Self.defaultNames {
            guard let object = defaults.object(forKey: name),
                  let data = try? PropertyListSerialization.data(fromPropertyList: object, format: .binary, options: 0) else { continue }
            out.values[Self.defaultPrefix + name] = data.base64EncodedString()
        }
        if sources.storeIsReadable {
            for config in sources.configs { out.values[Self.key(of: config)] = Self.encode(config) }
            out.values[Self.addonOrder] = sources.configs.filter(\.kind.isUserAdded).map(Self.key(of:)).joined(separator: ",")
        } else {
            out.unreadable.insert(Self.sourcePrefix)
        }
        return out
    }

    // MARK: Writing

    /// Writes `changes` (nil removes). A value this build can't read is left alone.
    func apply(_ changes: [String: String?]) {
        guard !changes.isEmpty else { return }
        var prefs: [String: SettingValue] = [:]
        var sourceChanges: [String: String?] = [:]
        for (key, value) in changes {
            if let name = key.removing(Self.settingPrefix) {
                guard !Self.deviceSettings.contains(name) else { continue }
                if let value {
                    prefs[name] = Self.decode(SettingValue.self, value)
                } else {
                    defaults.removeObject(forKey: name)
                }
            } else if let name = key.removing(Self.credentialPrefix) {
                guard Self.credentialNames.contains(name) else { continue }
                do {
                    try credentials.setString(value, forKey: name)
                } catch {
                    DebugLog.e("ProfileSync", "couldn't store \(name)", error: error)
                }
            } else if let name = key.removing(Self.defaultPrefix) {
                guard Self.defaultNames.contains(name) else { continue }
                if let value {
                    guard let data = Data(base64Encoded: value),
                          let object = try? PropertyListSerialization.propertyList(from: data, format: nil) else { continue }
                    defaults.set(object, forKey: name)
                } else {
                    defaults.removeObject(forKey: name)
                }
            } else if key.hasPrefix(Self.sourcePrefix) {
                sourceChanges.updateValue(value, forKey: key)
            }
        }
        settings.mergePrefs(prefs)
        // Removals and credentials went in underneath it.
        settings.reload()
        apply(sources: sourceChanges)
        written(Set(changes.keys))
    }

    private func apply(sources changes: [String: String?]) {
        guard !changes.isEmpty else { return }
        var configs = sources.configs
        for (key, value) in changes where key != Self.addonOrder {
            let index = configs.firstIndex { Self.key(of: $0) == key }
            guard let value else {
                if let index, configs[index].kind.isUserAdded { configs.remove(at: index) }
                continue
            }
            guard var config = Self.decode(SourceConfig.self, value) else { continue }
            if let index {
                // The id stays: songs already in this device's queue are filed under it.
                config.id = configs[index].id
                configs[index] = config
            } else {
                configs.append(config)
            }
        }
        if let order = changes[Self.addonOrder] ?? nil {
            let rank = Dictionary(order.split(separator: ",").enumerated().map { (String($0.element), $0.offset) }, uniquingKeysWith: { first, _ in first })
            let addons = configs.enumerated().filter { $0.element.kind.isUserAdded }
                .sorted { (rank[Self.key(of: $0.element)] ?? .max, $0.offset) < (rank[Self.key(of: $1.element)] ?? .max, $1.offset) }
                .map(\.element)
            configs = addons + configs.filter { !$0.kind.isUserAdded }
        }
        sources.replaceAll(configs)
    }

    // MARK: Coding

    /// An addon is known by its address (hashed: it can hold a private key), so the same one set up
    /// by hand on two devices is one source and not two.
    private static func key(of config: SourceConfig) -> String {
        guard config.kind.isUserAdded else { return sourcePrefix + config.kind.rawValue }
        let digest = SHA256.hash(data: Data((config.kind.rawValue + " " + config.baseUrl).utf8))
        return addonPrefix + digest.prefix(10).map { String(format: "%02x", $0) }.joined()
    }

    /// Without the id, which is each device's own.
    private static func encode(_ config: SourceConfig) -> String? {
        var config = config
        config.id = ""
        return encode(value: config)
    }

    private static func encode(_ value: SettingValue) -> String? { encode(value: value) }

    private static func encode(value: some Encodable) -> String? {
        (try? JSONFileStore.makeEncoder().encode(value)).flatMap { String(data: $0, encoding: .utf8) }
    }

    private static func decode<Value: Decodable>(_ type: Value.Type, _ text: String) -> Value? {
        try? JSONDecoder().decode(type, from: Data(text.utf8))
    }
}

private extension String {
    func removing(_ prefix: String) -> String? { hasPrefix(prefix) ? String(dropFirst(prefix.count)) : nil }
}

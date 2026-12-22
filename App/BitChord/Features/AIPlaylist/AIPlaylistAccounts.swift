import BitChordCore
import Foundation
import Observation

/// The AIs the listener has connected: each key in the Keychain (never in the settings or a
/// backup), and which one makes playlists, with the model each uses, in the defaults.
@MainActor
@Observable
final class AIPlaylistAccounts {
    static let shared = AIPlaylistAccounts()

    private nonisolated static let providerKey = "ai_playlist_provider"
    private nonisolated static func modelKey(_ provider: AIProvider) -> String { "ai_playlist_model_\(provider.rawValue)" }
    private static func modelListKey(_ provider: AIProvider) -> String { "ai_playlist_models_\(provider.rawValue)" }
    private static func modelListDateKey(_ provider: AIProvider) -> String { "ai_playlist_models_at_\(provider.rawValue)" }
    nonisolated static let autoRetryKey = "ai_playlist_auto_retry"
    nonisolated static let fastAnswersKey = "ai_playlist_fast_answers"

    /// The most tries one playlist gets, whatever is connected: each costs up to a minute when a
    /// model hangs, and past this the listener is better told.
    static let maxAttempts = 6
    /// How long a model list read from a key stays good.
    static let modelListLifetime: TimeInterval = 24 * 3600

    @ObservationIgnored private let credentials: CredentialStoring
    @ObservationIgnored private let defaults: UserDefaults

    /// The providers with a key saved.
    private(set) var connected: Set<AIProvider> = []
    /// The provider the listener picked for playlists (it may since have been disconnected).
    private(set) var preferred: AIProvider
    /// The listener's own pick of model per provider; absent means Automatic.
    private(set) var models: [AIProvider: String] = [:]
    /// The models each key said it can use, last time it was asked.
    private(set) var modelLists: [AIProvider: [String]] = [:]
    /// When an attempt fails (busy, too slow, no credit, unknown model), go on to the next model
    /// and then the next connected AI instead of stopping.
    private(set) var autoRetry: Bool
    /// Ask thinking models to think briefly: much quicker, and a playlist needs little reasoning.
    private(set) var fastAnswers: Bool

    init(credentials: CredentialStoring = KeychainStore(), defaults: UserDefaults = .standard) {
        self.credentials = credentials
        self.defaults = defaults
        preferred = .gemini
        autoRetry = true
        fastAnswers = true
        reload()
    }

    /// Reads everything again, after the profile sync brought another device's keys and choices.
    func reload() {
        preferred = defaults.string(forKey: Self.providerKey).flatMap(AIProvider.init(rawValue:)) ?? .gemini
        autoRetry = defaults.object(forKey: Self.autoRetryKey) as? Bool ?? true
        fastAnswers = defaults.object(forKey: Self.fastAnswersKey) as? Bool ?? true
        connected = []
        models = [:]
        modelLists = [:]
        for provider in AIProvider.allCases {
            if let key = try? credentials.string(forKey: provider.keychainKey), !key.isEmpty { connected.insert(provider) }
            if let model = defaults.string(forKey: Self.modelKey(provider)), !model.isEmpty { models[provider] = model }
            if let list = defaults.stringArray(forKey: Self.modelListKey(provider)), !list.isEmpty { modelLists[provider] = list }
        }
    }

    /// The defaults that make up the listener's choices here, for the profile sync. The lists of
    /// models a key can use aren't among them: each device asks for its own.
    nonisolated static var syncedDefaults: [String] {
        [providerKey, autoRetryKey, fastAnswersKey] + AIProvider.allCases.map(modelKey)
    }

    /// The provider that will make the next playlist: the picked one while it is connected,
    /// otherwise the first connected one.
    var active: AIProvider? {
        if connected.contains(preferred) { return preferred }
        return AIProvider.allCases.first { connected.contains($0) }
    }

    func isConnected(_ provider: AIProvider) -> Bool { connected.contains(provider) }

    func key(for provider: AIProvider) -> String? {
        guard let key = try? credentials.string(forKey: provider.keychainKey), !key.isEmpty else { return nil }
        return key
    }

    /// Saves `key` (trimmed); nil or blank disconnects the provider.
    func setKey(_ key: String?, for provider: AIProvider) {
        let trimmed = key?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        try? credentials.setString(trimmed.isEmpty ? nil : trimmed, forKey: provider.keychainKey)
        if trimmed.isEmpty {
            connected.remove(provider)
            setModelList([], for: provider)
        } else {
            connected.insert(provider)
            // The first AI connected is the one that makes playlists.
            if !connected.contains(preferred) { select(provider) }
        }
    }

    func select(_ provider: AIProvider) {
        preferred = provider
        defaults.set(provider.rawValue, forKey: Self.providerKey)
    }

    func setAutoRetry(_ on: Bool) {
        autoRetry = on
        defaults.set(on, forKey: Self.autoRetryKey)
    }

    func setFastAnswers(_ on: Bool) {
        fastAnswers = on
        defaults.set(on, forKey: Self.fastAnswersKey)
    }

    /// The model `provider` starts with: the listener's pick, or the best Automatic knows of.
    func model(for provider: AIProvider) -> String {
        models[provider] ?? AIModelLadder.ladder(for: provider, chosen: nil, available: modelLists[provider] ?? []).first
            ?? provider.defaultModel
    }

    /// Whether `provider`'s model is left to Automatic.
    func isAutomaticModel(_ provider: AIProvider) -> Bool { models[provider] == nil }

    /// The listener's pick of model; blank means Automatic.
    func customModel(for provider: AIProvider) -> String { models[provider] ?? "" }

    /// Sets the model; blank goes back to Automatic.
    func setModel(_ model: String, for provider: AIProvider) {
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            models[provider] = nil
            defaults.removeObject(forKey: Self.modelKey(provider))
        } else {
            models[provider] = trimmed
            defaults.set(trimmed, forKey: Self.modelKey(provider))
        }
    }

    /// Remembers what models a key can use (empty forgets them).
    func setModelList(_ list: [String], for provider: AIProvider) {
        if list.isEmpty {
            modelLists[provider] = nil
            defaults.removeObject(forKey: Self.modelListKey(provider))
            defaults.removeObject(forKey: Self.modelListDateKey(provider))
        } else {
            modelLists[provider] = list
            defaults.set(list, forKey: Self.modelListKey(provider))
            defaults.set(Date(), forKey: Self.modelListDateKey(provider))
        }
    }

    /// Reads again, in the background, the model lists of connected keys not read in the last day,
    /// so Automatic knows each key's newest models without making a request wait for the list.
    func refreshModelLists(client: AIPlaylistClient = AIPlaylistClient()) async {
        for provider in AIProvider.allCases where connected.contains(provider) {
            let readAt = defaults.object(forKey: Self.modelListDateKey(provider)) as? Date
            if let readAt, Date().timeIntervalSince(readAt) < Self.modelListLifetime, modelLists[provider] != nil { continue }
            guard let key = key(for: provider) else { continue }
            guard let list = try? await client.models(provider: provider, key: key), !list.isEmpty else { continue }
            setModelList(list, for: provider)
            TrackLog.i("AIPlaylist", "\(provider.shortName) key offers \(list.count) models; Automatic tries "
                       + AIModelLadder.ladder(for: provider, chosen: models[provider], available: list).joined(separator: " → "), about: nil)
        }
    }

    /// The tries a playlist request goes through, in order: the picked AI's model (the listener's
    /// own pick, or the strongest its key offers), then with Automatic retry its next models down
    /// to the fastest, then each other connected AI the same way.
    func plan() -> [AIPlaylistAttempt] {
        guard let first = active else { return [] }
        let providers = [first] + AIProvider.allCases.filter { $0 != first && connected.contains($0) }
        var attempts: [AIPlaylistAttempt] = []
        for provider in providers {
            let ladder = AIModelLadder.ladder(for: provider, chosen: models[provider], available: modelLists[provider] ?? [])
            attempts += ladder.map { AIPlaylistAttempt(provider: provider, model: $0) }
        }
        return Array(attempts.prefix(autoRetry ? Self.maxAttempts : 1))
    }

    /// The last characters of the saved key, to show which one it is without showing it.
    func keyHint(for provider: AIProvider) -> String {
        guard let key = key(for: provider) else { return "" }
        return String(key.suffix(4))
    }
}

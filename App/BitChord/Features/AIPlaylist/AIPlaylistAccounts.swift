import BitChordCore
import Foundation
import Observation

/// The AIs the listener has connected: each key in the Keychain (never in the settings or a
/// backup), and which one makes playlists, with the model each uses, in the defaults.
@MainActor
@Observable
final class AIPlaylistAccounts {
    static let shared = AIPlaylistAccounts()

    private static let providerKey = "ai_playlist_provider"
    private static func modelKey(_ provider: AIProvider) -> String { "ai_playlist_model_\(provider.rawValue)" }

    @ObservationIgnored private let credentials: CredentialStoring
    @ObservationIgnored private let defaults: UserDefaults

    /// The providers with a key saved.
    private(set) var connected: Set<AIProvider> = []
    /// The provider the listener picked for playlists (it may since have been disconnected).
    private(set) var preferred: AIProvider
    private(set) var models: [AIProvider: String] = [:]

    init(credentials: CredentialStoring = KeychainStore(), defaults: UserDefaults = .standard) {
        self.credentials = credentials
        self.defaults = defaults
        preferred = defaults.string(forKey: Self.providerKey).flatMap(AIProvider.init(rawValue:)) ?? .gemini
        for provider in AIProvider.allCases {
            if let key = try? credentials.string(forKey: provider.keychainKey), !key.isEmpty { connected.insert(provider) }
            if let model = defaults.string(forKey: Self.modelKey(provider)), !model.isEmpty { models[provider] = model }
        }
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

    /// The model `provider` uses: the listener's pick, or the provider's default.
    func model(for provider: AIProvider) -> String {
        models[provider] ?? provider.defaultModel
    }

    /// The listener's pick of model; blank goes back to the default.
    func customModel(for provider: AIProvider) -> String { models[provider] ?? "" }

    func setModel(_ model: String, for provider: AIProvider) {
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == provider.defaultModel {
            models[provider] = nil
            defaults.removeObject(forKey: Self.modelKey(provider))
        } else {
            models[provider] = trimmed
            defaults.set(trimmed, forKey: Self.modelKey(provider))
        }
    }

    /// The last characters of the saved key, to show which one it is without showing it.
    func keyHint(for provider: AIProvider) -> String {
        guard let key = key(for: provider) else { return "" }
        return String(key.suffix(4))
    }
}

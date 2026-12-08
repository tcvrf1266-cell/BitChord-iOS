import BitChordCore
import SwiftUI

/// Connect the AIs that make playlists: paste your own API key (it stays in this iPhone's
/// Keychain), check it, pick the model, and choose which AI is used.
struct AIPlaylistAccountsScreen: View {
    @State private var accounts = AIPlaylistAccounts.shared

    var body: some View {
        Form {
            Section {
                Text(L10n.aiAccountsIntro)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if accounts.connected.count > 1, let active = accounts.active {
                Section {
                    Picker(L10n.aiPlaylistProvider, selection: Binding(get: { active }, set: { accounts.select($0) })) {
                        ForEach(AIProvider.allCases.filter { accounts.isConnected($0) }) { option in
                            Text(option.shortName).tag(option)
                        }
                    }
                }
            }
            ForEach(AIProvider.allCases) { provider in
                AIProviderSection(provider: provider, accounts: accounts)
            }
        }
        .navigationTitle(L10n.aiAccountsTitle)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// One provider: its key (pasted, checked, removed) and its model.
private struct AIProviderSection: View {
    let provider: AIProvider
    let accounts: AIPlaylistAccounts
    @State private var keyField = ""
    @State private var modelField = ""
    @State private var checking = false
    @State private var status: String?
    @State private var failed = false
    @State private var available: [String] = []

    var body: some View {
        Section {
            if accounts.isConnected(provider) {
                LabeledContent(L10n.aiKey, value: L10n.aiKeySaved(accounts.keyHint(for: provider)))
                if accounts.active == provider {
                    Label(L10n.aiProviderInUse, systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                } else {
                    Button(L10n.aiProviderUse) { accounts.select(provider) }
                }
                TextField(provider.defaultModel, text: $modelField)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onSubmit { accounts.setModel(modelField, for: provider) }
                if !available.isEmpty {
                    Menu {
                        ForEach(available, id: \.self) { model in
                            Button(model) {
                                modelField = model
                                accounts.setModel(model, for: provider)
                            }
                        }
                    } label: {
                        Label(L10n.aiModelChoose, systemImage: "list.bullet")
                    }
                }
                Button {
                    check(accounts.key(for: provider) ?? "", saveIfValid: false)
                } label: {
                    if checking { ProgressView() } else { Text(L10n.aiKeyCheck) }
                }
                .disabled(checking)
                Button(L10n.aiKeyDisconnect, role: .destructive) {
                    accounts.setKey(nil, for: provider)
                    available = []
                    status = nil
                }
            } else {
                SecureField(L10n.aiKeyPlaceholder, text: $keyField)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button {
                    check(keyField, saveIfValid: true)
                } label: {
                    if checking { ProgressView() } else { Text(L10n.aiKeyConnect) }
                }
                .disabled(checking || keyField.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Link(L10n.aiKeyGet, destination: provider.keyPageURL)
            }
        } header: {
            Text(provider.displayName)
        } footer: {
            if let status {
                Text(status).foregroundStyle(failed ? .red : .secondary)
            } else if accounts.isConnected(provider) {
                Text(L10n.aiModelFooter(provider.defaultModel))
            }
        }
        .onAppear { modelField = accounts.customModel(for: provider) }
        .onChange(of: modelField) { _, value in
            // Cleared by hand: back to the default straight away.
            if value.isEmpty { accounts.setModel("", for: provider) }
        }
    }

    /// Asks the provider for its model list, which proves the key works and fills the picker. A
    /// key the provider refuses is not saved; one that couldn't be checked (offline) is, with a note.
    private func check(_ key: String, saveIfValid: Bool) {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        checking = true
        failed = false
        status = L10n.aiKeyChecking
        let provider = provider
        Task {
            do {
                let models = try await AIPlaylistClient().models(provider: provider, key: key)
                available = models
                status = L10n.aiKeyValid
                if saveIfValid {
                    accounts.setKey(key, for: provider)
                    keyField = ""
                }
            } catch let error as AIPlaylistError {
                if case .invalidKey = error {
                    status = error.localizedDescription
                    failed = true
                } else {
                    if saveIfValid {
                        accounts.setKey(key, for: provider)
                        keyField = ""
                    }
                    status = L10n.aiKeyUnverified(error.localizedDescription)
                }
            } catch {
                if saveIfValid {
                    accounts.setKey(key, for: provider)
                    keyField = ""
                }
                status = L10n.aiKeyUnverified(error.localizedDescription)
            }
            checking = false
        }
    }
}

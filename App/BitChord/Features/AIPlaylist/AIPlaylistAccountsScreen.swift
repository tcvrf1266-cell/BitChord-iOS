import BitChordCore
import SwiftUI

/// Connect the AIs that make playlists: paste your own API key (it stays in this iPhone's
/// Keychain), check it, pick the model (or leave it on Automatic), choose which AI is asked
/// first, and how a request copes with a busy or slow model.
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
                    Picker(L10n.aiPlaylistProviderFirst, selection: Binding(get: { active }, set: { accounts.select($0) })) {
                        ForEach(AIProvider.allCases.filter { accounts.isConnected($0) }) { option in
                            Text(option.shortName).tag(option)
                        }
                    }
                } footer: {
                    Text(L10n.aiProviderFirstFooter)
                }
            }
            Section {
                HStack {
                    Toggle(L10n.aiAutoRetry, isOn: Binding(get: { accounts.autoRetry }, set: { accounts.setAutoRetry($0) }))
                    InfoButton(title: L10n.aiAutoRetry, summary: L10n.aiAutoRetryInfo, details: L10n.aiAutoRetryDetails)
                }
                HStack {
                    Toggle(L10n.aiFastAnswers, isOn: Binding(get: { accounts.fastAnswers }, set: { accounts.setFastAnswers($0) }))
                    InfoButton(title: L10n.aiFastAnswers, summary: L10n.aiFastAnswersInfo, details: L10n.aiFastAnswersDetails)
                }
            } header: {
                Text(L10n.aiBehaviourHeader)
            } footer: {
                Text(accounts.autoRetry ? L10n.aiAutoRetryFooterOn : L10n.aiAutoRetryFooterOff)
            }
            ForEach(AIProvider.allCases) { provider in
                AIProviderSection(provider: provider, accounts: accounts)
            }
        }
        .navigationTitle(L10n.aiAccountsTitle)
        .navigationBarTitleDisplayMode(.inline)
        .task { await accounts.refreshModelLists() }
    }
}

/// One provider: what its key costs, the key (pasted, checked, removed) and its model.
private struct AIProviderSection: View {
    let provider: AIProvider
    let accounts: AIPlaylistAccounts
    @State private var keyField = ""
    @State private var modelField = ""
    @State private var checking = false
    @State private var status: String?
    @State private var failed = false

    private var available: [String] { accounts.modelLists[provider] ?? [] }

    var body: some View {
        Section {
            Label {
                Text(provider.pricing)
                    .font(.footnote)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: provider.hasFreeTier ? "gift" : "creditcard")
                    .foregroundStyle(provider.hasFreeTier ? .green : .orange)
            }
            if accounts.isConnected(provider) {
                LabeledContent(L10n.aiKey, value: L10n.aiKeySaved(accounts.keyHint(for: provider)))
                if accounts.active == provider {
                    Label(L10n.aiProviderInUse, systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                } else {
                    Button(L10n.aiProviderUse) { accounts.select(provider) }
                }
                modelPicker
                TextField(L10n.aiModelCustomPlaceholder, text: $modelField)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onSubmit { accounts.setModel(modelField, for: provider) }
                Button {
                    check(accounts.key(for: provider) ?? "", saveIfValid: false)
                } label: {
                    if checking { ProgressView() } else { Text(L10n.aiKeyCheck) }
                }
                .disabled(checking)
                Button(L10n.aiKeyDisconnect, role: .destructive) {
                    accounts.setKey(nil, for: provider)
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
                Text(accounts.isAutomaticModel(provider)
                     ? L10n.aiModelAutomaticFooter(AIModelLadder.ladder(for: provider, chosen: nil, available: available).joined(separator: " → "))
                     : L10n.aiModelChosenFooter(accounts.model(for: provider)))
            }
        }
        .onAppear { modelField = accounts.customModel(for: provider) }
        .onChange(of: modelField) { _, value in
            // Cleared by hand: back to Automatic straight away.
            if value.isEmpty { accounts.setModel("", for: provider) }
        }
    }

    /// Automatic, or one of the models the key offers.
    private var modelPicker: some View {
        Menu {
            Button {
                modelField = ""
                accounts.setModel("", for: provider)
            } label: {
                if accounts.isAutomaticModel(provider) {
                    Label(L10n.aiModelAutomatic, systemImage: "checkmark")
                } else {
                    Text(L10n.aiModelAutomatic)
                }
            }
            if !available.isEmpty {
                Divider()
                ForEach(available, id: \.self) { model in
                    Button {
                        modelField = model
                        accounts.setModel(model, for: provider)
                    } label: {
                        if accounts.customModel(for: provider) == model {
                            Label(model, systemImage: "checkmark")
                        } else {
                            Text(model)
                        }
                    }
                }
            }
        } label: {
            LabeledContent(L10n.aiModel) {
                Text(accounts.isAutomaticModel(provider) ? L10n.aiModelAutomatic : accounts.model(for: provider))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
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
                if saveIfValid {
                    accounts.setKey(key, for: provider)
                    keyField = ""
                }
                accounts.setModelList(models, for: provider)
                status = L10n.aiKeyValid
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

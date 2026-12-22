import AuthenticationServices
import BitChordCore
import Integrations
import SwiftUI

/// The profile on every device: offered once after signing in to YouTube Music, and opened from
/// Settings → Your data to see how it stands, sync now or disconnect.
struct ProfileSyncSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.webAuthenticationSession) private var webAuthentication
    @State private var connecting = false
    @State private var failure: String?
    @State private var confirmingDisconnect = false

    private var sync: ProfileSync { app.profileSync }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    switch sync.status {
                    case .connected where !connecting: connected
                    default: offer
                    }
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 24)
                .frame(maxWidth: 560, alignment: .leading)
                .frame(maxWidth: .infinity)
                .animation(.snappy(duration: 0.3), value: sync.status)
            }
            .scrollBounceBehavior(.basedOnSize)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(sync.status == .off ? L10n.profileSyncNotNow : L10n.done) { dismiss() }
                        .disabled(connecting)
                }
            }
        }
        .interactiveDismissDisabled(connecting)
        .presentationDetents([.large])
        .onDisappear { app.offerWhatIsDue() }
    }

    // MARK: Not connected

    private var offer: some View {
        VStack(alignment: .leading, spacing: 18) {
            header(symbol: "iphone.and.arrow.forward", title: L10n.profileSyncTitle)
            text(sync.status == .needsReconnect ? L10n.profileSyncReconnectText : L10n.profileSyncIntro)
            text(L10n.profileSyncPrivacy)
            Button {
                Task { await connect() }
            } label: {
                HStack(spacing: 10) {
                    if connecting { ProgressView() }
                    Text(connecting ? L10n.profileSyncWorking : L10n.profileSyncContinue)
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(connecting)
            .padding(.top, 8)
            Text(failure ?? L10n.profileSyncChooseAccount)
                .font(.footnote)
                .foregroundStyle(failure == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.red))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func connect() async {
        connecting = true
        failure = nil
        defer { connecting = false }
        let attempt = GoogleOAuth.Attempt(clientID: ProfileSync.clientID)
        do {
            let hint = app.accounts.account?.email ?? app.accounts.activeSession?.email
            let callback = try await webAuthentication.authenticate(using: attempt.pageURL(hint: hint),
                                                                    callbackURLScheme: attempt.callbackScheme)
            try await sync.connect(attempt, callback: callback)
            Haptics.shared.play(.toggleOn)
        } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
            // Closed on purpose.
        } catch GoogleDriveError.declined {
            failure = L10n.profileSyncDeclined
        } catch {
            DebugLog.w("ProfileSync", "couldn't connect", error: error)
            failure = L10n.profileSyncCouldNotConnect
        }
    }

    // MARK: Connected

    private var connected: some View {
        VStack(alignment: .leading, spacing: 18) {
            header(symbol: "checkmark.icloud", title: L10n.profileSyncOnTitle)
            text(L10n.profileSyncOnText)
            VStack(spacing: 0) {
                if let email = sync.connection?.owner.email, !email.isEmpty {
                    row(L10n.profileSyncAccount, email)
                    Divider()
                }
                row(L10n.profileSyncLast, lastSync)
            }
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            if let problem = sync.problem {
                Label(Self.message(for: problem), systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button {
                Task { await sync.sync() }
            } label: {
                Text(sync.syncing ? L10n.profileSyncSyncing : L10n.profileSyncNow).frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .disabled(sync.syncing)
            Button(L10n.profileSyncDisconnect, role: .destructive) { confirmingDisconnect = true }
                .frame(maxWidth: .infinity)
        }
        .confirmationDialog(L10n.profileSyncDisconnect, isPresented: $confirmingDisconnect, titleVisibility: .visible) {
            Button(L10n.profileSyncDisconnect, role: .destructive) { Task { await sync.disconnect() } }
            Button(L10n.cancel, role: .cancel) {}
        } message: {
            Text(L10n.profileSyncDisconnectText)
        }
    }

    private var lastSync: String {
        guard let date = sync.lastSync else { return sync.syncing ? L10n.profileSyncSyncing : "–" }
        return date.formatted(.dateTime.hour().minute().locale(LanguageBundle.locale))
    }

    static func message(for problem: ProfileSync.Problem) -> String {
        switch problem {
        case .offline: return L10n.profileSyncOffline
        case .storageFull: return L10n.profileSyncStorageFull
        case .newerVersion: return L10n.profileSyncNewerVersion
        case .failed(let reason): return L10n.profileSyncFailed(reason)
        }
    }

    // MARK: Pieces

    private func header(symbol: String, title: String) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            Image(systemName: symbol)
                .font(.system(size: 44))
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            Text(title)
                .font(.largeTitle.bold())
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func text(_ string: String) -> some View {
        Text(string)
            .font(.body)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
            Spacer(minLength: 12)
            Text(value)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
        }
        .padding(16)
        .accessibilityElement(children: .combine)
    }
}

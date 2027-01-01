import BitChordCore
import Connect
import SwiftUI

/// The listener's other devices (``DeviceConnect``): turning the search on, this device's name, which
/// one plays, pairing by code and forgetting. Opened from Settings, from the player's output sheet,
/// and by itself when another device asks to pair.
struct ConnectDevicesSheet: View {
    /// The device just picked in the player: what is asked about it comes first.
    var picked: String?
    @Environment(AppModel.self) private var app
    @Environment(AppSettings.self) private var settings
    @Environment(PlayerController.self) private var player
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var name = ""
    @State private var forgetting: ConnectHub.Device?
    @FocusState private var naming: Bool

    private var hub: ConnectHub { app.connect.hub }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if !settings.connectDevices {
                        offer
                    } else if let pairing = hub.pairing {
                        code(pairing)
                    } else {
                        devices
                    }
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 24)
                .frame(maxWidth: 560, alignment: .leading)
                .frame(maxWidth: .infinity)
                .animation(.snappy(duration: 0.3), value: hub.pairing)
                .animation(.snappy(duration: 0.3), value: hub.devices)
            }
            .scrollBounceBehavior(.basedOnSize)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.done) { dismiss() }
                }
            }
        }
        .presentationDetents([.large])
        .onAppear {
            name = settings.connectDeviceName
            app.connect.screenAppeared()
        }
        .onDisappear {
            saveName()
            // Put away with a code on it: nobody is left to compare it.
            hub.cancelPairing()
            app.connect.screenDisappeared()
        }
        .confirmationDialog(L10n.connectForget, isPresented: forgettingShown, titleVisibility: .visible, presenting: forgetting) { device in
            Button(L10n.connectForget, role: .destructive) { hub.forget(device.id) }
            Button(L10n.cancel, role: .cancel) {}
        } message: { device in
            Text(device.sharesProfile == true && device.standing != .connected ? L10n.connectForgetProfileText(device.name)
                : L10n.connectForgetText(device.name))
        }
        .accessibilityIdentifier("connect.sheet")
    }

    private var forgettingShown: Binding<Bool> {
        Binding { forgetting != nil } set: { if !$0 { forgetting = nil } }
    }

    private func saveName() {
        let chosen = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        if chosen != settings.connectDeviceName { settings.connectDeviceName = chosen }
    }

    // MARK: Off

    private var offer: some View {
        VStack(alignment: .leading, spacing: 18) {
            header(symbol: "tv.and.hifispeaker.fill", title: L10n.connectDevices)
            text(L10n.connectIntro)
            text(L10n.connectPrivacy)
            Button {
                Haptics.shared.play(.toggleOn)
                settings.connectDevices = true
            } label: {
                Text(L10n.connectTurnOn).frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .padding(.top, 8)
            .accessibilityIdentifier("connect.turnOn")
        }
    }

    // MARK: Pairing

    @ViewBuilder
    private func code(_ pairing: ConnectHub.Pairing) -> some View {
        switch pairing {
        case .waiting(let request): code(request, asked: false)
        case .asked(let request): code(request, asked: true)
        case .invited(let computer): invitation(computer)
        }
    }

    /// A computer only calls: the listener goes on there, and the code comes up here by itself.
    @ViewBuilder
    private func invitation(_ computer: ConnectNearby) -> some View {
        header(symbol: ConnectDeviceLook.symbol(form: computer.form, platform: computer.platform), title: computer.name)
        text(L10n.connectPairThere(computer.name))
        step(1, L10n.connectPairThereOpen)
        step(2, L10n.connectPairTherePick(DeviceConnect.name(settings: settings)))
        step(3, L10n.connectPairThereCode)
        ProgressView().frame(maxWidth: .infinity)
        Button(role: .cancel) { hub.cancelPairing() } label: {
            Text(L10n.cancel).frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
        .accessibilityIdentifier("connect.invitation.cancel")
    }

    private func step(_ number: Int, _ string: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(number, format: .number)
                .font(.body.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(.tint)
            Text(string)
                .font(.body)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func code(_ request: ConnectPairingRequest, asked: Bool) -> some View {
        header(symbol: "lock.shield", title: request.peer.name)
        text(asked ? L10n.connectCodeAsked(request.peer.name) : L10n.connectCodeWaiting(request.peer.name))
        Text(Self.spaced(request.code))
            .font(.system(size: 44, weight: .bold, design: .rounded))
            .monospacedDigit()
            .minimumScaleFactor(0.6)
            .lineLimit(1)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 22)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .accessibilityLabel(request.code.map(String.init).joined(separator: " "))
            .accessibilityIdentifier("connect.code")
        if asked {
            Button {
                Haptics.shared.play(.toggleOn)
                hub.acceptPairing()
            } label: {
                Text(L10n.connectAccept).frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            Button(role: .cancel) { hub.cancelPairing() } label: {
                Text(L10n.connectDecline).frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
        } else {
            ProgressView().frame(maxWidth: .infinity)
            Button(role: .cancel) { hub.cancelPairing() } label: {
                Text(L10n.cancel).frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
        }
    }

    /// "123 456"
    static func spaced(_ code: String) -> String {
        guard code.count == 6 else { return code }
        return code.prefix(3) + " " + code.suffix(3)
    }

    // MARK: The list

    @ViewBuilder
    private var devices: some View {
        let speaker = hub.speaker
        header(symbol: "tv.and.hifispeaker.fill", title: L10n.connectDeviceList)
        switch picked.flatMap({ app.connect.question(about: $0) }) ?? app.connect.question() {
        case .profile(let device): profileQuestion(device)
        case .sources(let device): sourcesQuestion(device)
        case nil: EmptyView()
        }
        title(L10n.connectThisDevice)
        card {
            Button { bringBack() } label: {
                ConnectDeviceLine(symbol: ConnectDeviceLook.own, name: DeviceConnect.name(settings: settings),
                                  detail: speaker.isActive ? L10n.connectTapForHere : L10n.connectPlayingHere,
                                  isCurrent: !speaker.isActive)
            }
            .buttonStyle(.plain)
            .disabled(!speaker.isActive)
            Divider().padding(.leading, 64)
            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.connectName)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                TextField(DeviceConnect.ownName, text: $name)
                    .focused($naming)
                    .submitLabel(.done)
                    .autocorrectionDisabled()
                    .onSubmit { saveName() }
                    .onChange(of: naming) { _, now in if !now { saveName() } }
                    .accessibilityLabel(L10n.connectName)
                    .accessibilityIdentifier("connect.name")
            }
            .padding(16)
        }
        title(L10n.connectOtherDevices)
        if hub.isNetworkDenied {
            text(L10n.connectDenied)
            Button {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            } label: {
                Text(L10n.connectOpenSettings).frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
        }
        if !hub.devices.isEmpty {
            card {
                ForEach(hub.devices) { device in
                    if device.id != hub.devices.first?.id { Divider().padding(.leading, 64) }
                    Button {
                        Haptics.shared.play(.select)
                        hub.select(device.id)
                    } label: {
                        ConnectDeviceLine(symbol: ConnectDeviceLook.symbol(device), name: device.name,
                                          detail: ConnectDeviceLook.detail(device, hub: hub),
                                          isCurrent: speaker.peer?.id == device.id, isWorking: hub.connecting == device.id)
                    }
                    .buttonStyle(.plain)
                    .disabled(player.isInParty || device.standing == .away)
                    .contextMenu {
                        if device.standing != .new, device.standing != .calling {
                            // An iPhone or iPad brings its own.
                            if device.platform != "ios" {
                                Toggle(L10n.connectSourcesToggle, systemImage: "waveform", isOn: Binding {
                                    device.sharesSources == true
                                } set: { hub.setSharesSources(device.id, $0) })
                                if let shares = device.sharesProfile {
                                    Toggle(L10n.connectProfileToggle, systemImage: "checkmark.icloud", isOn: Binding {
                                        shares
                                    } set: { hub.setSharesProfile(device.id, $0) })
                                }
                            }
                            Button(L10n.connectForget, systemImage: "trash", role: .destructive) { forgetting = device }
                        }
                    }
                    .accessibilityIdentifier("connect.device")
                }
            }
        }
        if player.isInParty {
            note(L10n.connectParty)
        } else if !hub.isNetworkDenied, !hub.devices.contains(where: { $0.standing != .away }) {
            HStack(spacing: 10) {
                ProgressView()
                Text(L10n.connectLooking).foregroundStyle(.secondary)
            }
            note(L10n.connectNoneHint)
        }
        note(L10n.connectPrivacy)
    }

    private func sourcesQuestion(_ device: ConnectHub.Device) -> some View {
        card {
            VStack(alignment: .leading, spacing: 12) {
                Text(L10n.connectSourcesTitle(device.name))
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                text(L10n.connectSourcesText)
                Button {
                    Haptics.shared.play(.toggleOn)
                    hub.setSharesSources(device.id, true)
                } label: {
                    Text(L10n.connectSourcesYes).frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("connect.sources.yes")
                Button { hub.setSharesSources(device.id, false) } label: {
                    Text(L10n.connectSourcesNo).frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
            .controlSize(.large)
            .padding(16)
        }
    }

    private func profileQuestion(_ device: ConnectHub.Device) -> some View {
        card {
            VStack(alignment: .leading, spacing: 12) {
                Text(L10n.connectProfileTitle(device.name))
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                text(L10n.connectProfileText)
                note(L10n.connectProfileUndo)
                Button {
                    Haptics.shared.play(.toggleOn)
                    hub.setSharesProfile(device.id, true)
                } label: {
                    Text(L10n.connectProfileYes).frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("connect.profile.yes")
                Button { hub.setSharesProfile(device.id, false) } label: {
                    Text(L10n.connectSourcesNo).frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
            .controlSize(.large)
            .padding(16)
        }
    }

    private func bringBack() {
        Haptics.shared.play(.select)
        hub.bringBack()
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

    private func title(_ string: String) -> some View {
        Text(string)
            .font(.headline)
            .padding(.bottom, -8)
            .accessibilityAddTraits(.isHeader)
    }

    private func text(_ string: String) -> some View {
        Text(string)
            .font(.body)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func note(_ string: String) -> some View {
        Text(string)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func card(@ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 0, content: content)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

/// One device in the sheet's cards.
private struct ConnectDeviceLine: View {
    let symbol: String
    let name: String
    let detail: String
    var isCurrent = false
    var isWorking = false

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(isCurrent ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .frame(width: 34)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(.body.weight(isCurrent ? .semibold : .regular))
                    .lineLimit(1)
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            if isWorking {
                ProgressView()
            } else if isCurrent {
                Image(systemName: AppSymbol.check)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.tint)
            }
        }
        .padding(16)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}

/// How a device is drawn and described, in the sheet and in the player.
@MainActor
enum ConnectDeviceLook {
    static var own: String {
        #if targetEnvironment(macCatalyst)
        MacHardware.isLaptop ? "laptopcomputer" : "desktopcomputer"
        #else
        UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
        #endif
    }

    static func symbol(_ device: ConnectHub.Device) -> String { symbol(form: device.form, platform: device.platform) }

    static func symbol(form: String, platform: String) -> String {
        switch form {
        case "tv": return "tv"
        case "tablet": return "ipad"
        case "desktop": return "desktopcomputer"
        case "laptop": return "laptopcomputer"
        case "phone": return "iphone"
        default: break
        }
        switch platform {
        case "ios", "android": return "iphone"
        case "": return "hifispeaker"
        default: return "laptopcomputer"
        }
    }

    static func detail(_ device: ConnectHub.Device, hub: ConnectHub) -> String {
        if hub.speaker.peer?.id == device.id {
            return hub.speaker.isReconnecting ? L10n.connectReconnecting : L10n.connectPlayingThere
        }
        if hub.connecting == device.id { return L10n.connectConnecting }
        switch device.standing {
        case .connected: return device.playing.map { L10n.connectPlays($0.title) } ?? L10n.connectReady
        case .nearby: return L10n.connectConnecting
        case .new, .calling: return L10n.connectNew
        case .away: return L10n.connectAway
        }
    }
}

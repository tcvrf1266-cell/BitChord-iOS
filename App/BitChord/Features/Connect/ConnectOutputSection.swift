import BitChordCore
import Connect
import SwiftUI

// The player's side of BitChord Connect, drawn in the player's white alphas: the devices in the
// output sheet, and the volume of the one that plays.

/// The listener's devices under the phone's own outputs: a tap moves the music there. With the
/// feature off it is one row, the way in.
struct ConnectOutputSection: View {
    @Environment(AppModel.self) private var app
    @Environment(AppSettings.self) private var settings
    @Environment(PlayerController.self) private var player
    @State private var showsDevices = false
    @State private var picks = ConnectPicks()

    private var hub: ConnectHub { app.connect.hub }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L10n.connectDeviceList)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.white.opacity(0.55))
                .padding(.leading, 4)
                .padding(.top, 10)
                .accessibilityAddTraits(.isHeader)
            if settings.connectDevices {
                ForEach(shown) { device in
                    Button {
                        Haptics.shared.play(.select)
                        picks.last = device.id
                        hub.select(device.id)
                    } label: {
                        ConnectOutputRow(symbol: ConnectDeviceLook.symbol(device), title: device.name,
                                         detail: ConnectDeviceLook.detail(device, hub: hub),
                                         isActive: hub.speaker.peer?.id == device.id, isWorking: hub.connecting == device.id)
                    }
                    .buttonStyle(.plain)
                    .disabled(player.isInParty)
                    .opacity(player.isInParty ? 0.5 : 1)
                }
                if player.isInParty {
                    Text(L10n.connectParty)
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.55))
                        .padding(.horizontal, 4)
                        .fixedSize(horizontal: false, vertical: true)
                }
                more(title: L10n.settings, detail: shown.isEmpty ? L10n.connectLooking : L10n.connectDeviceListSubtitle)
            } else {
                more(title: L10n.connectDevices, detail: L10n.connectDevicesSubtitle)
            }
        }
        .onAppear { app.connect.screenAppeared() }
        .onDisappear { app.connect.screenDisappeared() }
        // The code to compare takes the whole sheet, whoever asked.
        .onChange(of: hub.pairing) { _, pairing in if pairing != nil { showsDevices = true } }
        // So does what the device just picked needs to know. One nobody picked waits for the full list.
        .onChange(of: picks.asking { app.connect.question(about: $0) != nil }) { _, asking in
            guard let asking else { return }
            picks.asked.insert(asking)
            showsDevices = true
        }
        .sheet(isPresented: $showsDevices) {
            ConnectDevicesSheet(picked: picks.last)
                .oledSheetBackground()
                .preferredColorScheme(.dark)
        }
    }

    /// Those not on this network are left to the full list.
    private var shown: [ConnectHub.Device] {
        hub.devices.filter { $0.standing != .away || hub.speaker.peer?.id == $0.id }
    }

    private func more(title: String, detail: String) -> some View {
        Button {
            Haptics.shared.play(.select)
            showsDevices = true
        } label: {
            ConnectOutputRow(symbol: "tv.and.hifispeaker.fill", title: title, detail: detail, leads: true)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("output.devices")
    }
}

/// The devices picked while the output sheet is up, and which of them opened the full list with a question.
struct ConnectPicks {
    var last: String?
    var asked: Set<String> = []

    /// The device picked last, when it has a question that hasn't been put to the listener yet:
    /// closing the list without answering isn't asked over again.
    func asking(_ hasQuestion: (String) -> Bool) -> String? {
        guard let last, !asked.contains(last), hasQuestion(last) else { return nil }
        return last
    }
}

/// A row like the sheet's others.
struct ConnectOutputRow: View {
    let symbol: String
    let title: String
    let detail: String
    var isActive = false
    var isWorking = false
    var leads = false

    var body: some View {
        HStack(spacing: 13) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(.white.opacity(isActive ? 1 : 0.7))
                .frame(width: 40, height: 40)
                .background(Circle().fill(Color.white.opacity(isActive ? 0.16 : 0.08)))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body.weight(isActive ? .semibold : .regular))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
            if isWorking {
                ProgressView().tint(.white)
            } else if isActive {
                Image(systemName: AppSymbol.check)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.white)
            } else if leads {
                Image(systemName: AppSymbol.chevronRight)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.35))
                    .flipsForRightToLeftLayoutDirection(true)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.white.opacity(isActive ? 0.1 : 0.05)))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }
}

/// The volume of the device that plays, where the phone's own would be.
struct ConnectVolumeSlider: View {
    let speaker: ConnectSpeaker
    var onDraggingChange: (Bool) -> Void = { _ in }
    /// Under the finger: the other device's answers would pull the bar back and forth.
    @State private var held: Double?

    var body: some View {
        PlayerThinSlider(value: held ?? speaker.volume) { level in
            if held == nil { onDraggingChange(true) }
            held = level
            speaker.setVolume(level)
        } onEnd: {
            letGo()
        } onCancel: {
            letGo()
        }
        .frame(height: 32)
        .accessibilityElement()
        .accessibilityLabel(L10n.connectVolume(speaker.peer?.name ?? ""))
        .accessibilityValue(speaker.volume.formatted(.percent.precision(.fractionLength(0))))
        .accessibilityAdjustableAction { direction in
            speaker.setVolume(min(max(speaker.volume + (direction == .increment ? 0.06 : -0.06), 0), 1))
        }
        .onDisappear { if held != nil { letGo() } }
    }

    private func letGo() {
        held = nil
        onDraggingChange(false)
    }
}

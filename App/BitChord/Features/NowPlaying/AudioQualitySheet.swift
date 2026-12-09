import BitChordCore
import Playback
import PlaybackPolicy
import Sources
import SwiftUI

/// What the player is playing and why, opened from the quality line between the timestamps: the
/// stream as measured, whether Dolby Atmos is playing (and if not, why not), and what "Adapt to
/// connection" allows on the network in hand against what was chosen for it.
struct AudioQualitySheet: View {
    var onPipeline: () -> Void

    @Environment(PlayerController.self) private var player
    @Environment(AppSettings.self) private var settings
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var network: NetworkStatus?

    var body: some View {
        let snapshot = PlayerQuality.snapshot(player: player)
        NavigationStack {
            List {
                Section {
                    nowPlaying(snapshot)
                } header: {
                    Text(L10n.qualityNowPlaying)
                }

                Section {
                    atmosRow(snapshot)
                } header: {
                    Text(L10n.dolbyAtmos)
                } footer: {
                    Text(L10n.qualityAtmosFooter)
                }

                Section {
                    adaptiveRows(snapshot)
                } header: {
                    Text(L10n.adaptiveQuality)
                } footer: {
                    Text(L10n.qualityAdaptiveFooter)
                }

                Section {
                    Button {
                        onPipeline()
                    } label: {
                        Label(L10n.audioPipeline, systemImage: "point.3.connected.trianglepath.dotted")
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .navigationTitle(L10n.qualityTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.done) { dismiss() }
                }
            }
        }
        .task {
            for await status in app.network.statusUpdates() {
                network = status
            }
        }
    }

    // MARK: Now playing

    @ViewBuilder
    private func nowPlaying(_ snapshot: NerdStats.Snapshot?) -> some View {
        let badge = PlayerQuality.badge(player: player, app: app)
        HStack(spacing: 12) {
            Image(systemName: badge?.playerSymbol ?? "waveform")
                .font(.title2)
                .foregroundStyle(.tint)
                .frame(width: 32)
            VStack(alignment: .leading, spacing: 3) {
                Text(badge.map(\.playerLabel) ?? L10n.qualityStandard)
                    .font(.headline)
                if let line = PlayerNerdStatsText.line(snapshot) {
                    Text(line).font(.subheadline).foregroundStyle(.secondary)
                } else {
                    Text(L10n.qualityMeasuring).font(.subheadline).foregroundStyle(.secondary)
                }
                if let source = snapshot?.sourceName {
                    Text(L10n.qualitySource(source)).font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 4)
        if let upgrade = PlayerQuality.upgradeLine(player: player) {
            Label(upgrade.text, systemImage: upgrade.working ? "arrow.up.circle" : "info.circle")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: Dolby Atmos

    private enum AtmosState {
        case playing, unsupported, off, notOffered
    }

    private func atmosState(_ snapshot: NerdStats.Snapshot?) -> AtmosState {
        if snapshot?.isDolbyAtmos == true { return .playing }
        if !DeviceCodecs.shared.playsDolbyAtmos { return .unsupported }
        if !settings.dolbyAtmos { return .off }
        return .notOffered
    }

    @ViewBuilder
    private func atmosRow(_ snapshot: NerdStats.Snapshot?) -> some View {
        let state = atmosState(snapshot)
        HStack(spacing: 12) {
            Image(systemName: state == .playing ? "checkmark.circle.fill" : "circle.slash")
                .foregroundStyle(state == .playing ? Color.green : Color.secondary)
                .frame(width: 32)
            VStack(alignment: .leading, spacing: 3) {
                switch state {
                case .playing:
                    Text(L10n.qualityAtmosPlaying).font(.body.weight(.semibold))
                case .unsupported:
                    Text(L10n.dolbyAtmosUnavailable)
                case .off:
                    Text(L10n.qualityAtmosOff)
                case .notOffered:
                    Text(L10n.qualityAtmosNotOffered)
                }
            }
        }
        if state == .off {
            Toggle(L10n.dolbyAtmos, isOn: Binding(get: { settings.dolbyAtmos }, set: { settings.dolbyAtmos = $0 }))
        }
    }

    // MARK: Adapt to connection

    @ViewBuilder
    private func adaptiveRows(_ snapshot: NerdStats.Snapshot?) -> some View {
        let metered = network?.isMetered == true
        let chosen = metered ? settings.audioQualityCellular : settings.audioQualityWifi
        let reading = app.qualityCeiling.adaptiveReading
        let allowed = app.qualityCeiling.effectiveQuality
        Toggle(isOn: Binding(get: { settings.adaptiveQuality }, set: { settings.adaptiveQuality = $0 })) {
            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.adaptiveQuality)
                Text(network.map { status -> String in
                    let kind = status.isOnline ? (status.isMetered == true ? L10n.onMobileData : L10n.onWifi) : L10n.qualityOffline
                    guard settings.adaptiveQuality, let kbps = reading.kbps else { return kind }
                    return "\(kind) · \(SettingsScreen.speedText(kbps))"
                } ?? " ")
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
        }
        LabeledContent(L10n.qualityChosen, value: chosen.settingsLabel)
        LabeledContent(L10n.qualityAllowedNow) {
            if allowed != chosen {
                Text(L10n.adaptiveQualityLimited(allowed.settingsLabel)).foregroundStyle(.orange)
            } else {
                Text(allowed.settingsLabel)
            }
        }
        LabeledContent(L10n.qualityThisSong, value: Self.songQuality(snapshot))
    }

    /// "FLAC · 1411 kbps", "AAC · 256 kbps"; a dash until the stream is measured.
    static func songQuality(_ snapshot: NerdStats.Snapshot?) -> String {
        guard let snapshot, let codec = NerdStats.codecLabel(snapshot.mimeType) else { return "—" }
        guard let kbps = snapshot.bitrateKbps else { return codec }
        return "\(codec) · \(kbps) kbps"
    }
}

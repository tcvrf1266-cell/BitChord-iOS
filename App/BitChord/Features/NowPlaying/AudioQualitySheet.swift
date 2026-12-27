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
    @State private var hiRes: HiResCheck = .idle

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
                    hiResRow(snapshot)
                } header: {
                    Text(L10n.hiresCheck)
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
        // Why this song isn't in a better copy, when the add-ons can't be asked, or have one that doesn't open.
        let limit = couldBeBetter(snapshot) ? PlayerQuality.addonLimitLine(app: app) : nil
        let refused = couldBeBetter(snapshot) && limit == nil ? PlayerQuality.refusedCopyLine(player: player, app: app) : nil
        let reason = limit ?? refused
        if let upgrade = PlayerQuality.upgradeLine(player: player, app: app), upgrade.text != reason {
            Label(upgrade.text, systemImage: upgrade.working ? "arrow.up.circle" : "info.circle")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        if let reason {
            HStack(spacing: 12) {
                Image(systemName: limit != nil ? "hourglass" : "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .frame(width: 32)
                VStack(alignment: .leading, spacing: 3) {
                    Text(reason).font(.body.weight(.semibold))
                    Text(limit != nil ? L10n.addonLimitExplained : L10n.addonFileRefusedExplained).font(.footnote).foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
        }
    }

    /// Whether an add-on could have more to give than what is playing: a compressed copy under
    /// Lossless, or YouTube's own under High. A video, and what plays elsewhere, never.
    private func couldBeBetter(_ snapshot: NerdStats.Snapshot?) -> Bool {
        guard let snapshot, !NerdStats.isLosslessMime(snapshot.mimeType), !snapshot.isDolbyAtmos,
              player.currentSong?.isVideo == false else { return false }
        return app.qualityCeiling.effectiveQuality == .lossless || player.currentStream?.origin == .youtube
    }

    // MARK: Hi-Res check

    /// The spectral check's state for one item: a result belongs to the song it was run on, so a
    /// track change shows the button again instead of the last song's verdict.
    private enum HiResCheck {
        case idle
        case running(itemID: String)
        case done(itemID: String, verdict: SpectralVerdict)
        case failed(itemID: String)

        var itemID: String? {
            switch self {
            case .idle: nil
            case let .running(id), let .done(id, _), let .failed(id): id
            }
        }
    }

    @ViewBuilder
    private func hiResRow(_ snapshot: NerdStats.Snapshot?) -> some View {
        let playingID = player.engine.currentItem?.id
        let state = hiRes.itemID == playingID ? hiRes : .idle
        HStack(spacing: 12) {
            Group {
                if !NerdStats.isLosslessMime(snapshot?.mimeType) {
                    Label(L10n.hiresCheckLosslessOnly, systemImage: "waveform.badge.magnifyingglass")
                        .foregroundStyle(.secondary)
                } else {
                    switch state {
                    case .idle:
                        Button {
                            runHiResCheck()
                        } label: {
                            Label(L10n.hiresCheckRun, systemImage: "waveform.badge.magnifyingglass")
                        }
                    case .running:
                        HStack(spacing: 10) {
                            ProgressView()
                            Text(L10n.hiresCheckRunning).foregroundStyle(.secondary)
                        }
                    case let .done(_, verdict):
                        hiResVerdict(verdict)
                    case .failed:
                        Button {
                            runHiResCheck()
                        } label: {
                            Label(L10n.hiresCheckFailed, systemImage: "arrow.clockwise")
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            InfoButton(title: L10n.hiresCheck, summary: L10n.hiresCheckInfo,
                       details: L10n.hiresCheckInfoMore, tip: L10n.hiresCheckInfoTip)
        }
    }

    @ViewBuilder
    private func hiResVerdict(_ verdict: SpectralVerdict) -> some View {
        let khz = Self.kilohertz(verdict.ceilingHz)
        let (symbol, colour, title, detail): (String, Color, String, String) = switch verdict.kind {
        case .fullBand: ("checkmark.seal.fill", .green, L10n.hiresCheckFullBand, L10n.hiresCheckFullBandDetail(khz))
        case .lossyOrigin: ("exclamationmark.triangle.fill", .orange, L10n.hiresCheckLossy, L10n.hiresCheckLossyDetail(khz))
        case .upsampledFromCD: ("exclamationmark.triangle.fill", .orange, L10n.hiresCheckUpsampled, L10n.hiresCheckUpsampledDetail(khz))
        case .inconclusive: ("questionmark.circle", .secondary, L10n.hiresCheckInconclusive, L10n.hiresCheckInconclusiveDetail)
        }
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .foregroundStyle(colour)
                .frame(width: 32)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.body.weight(.semibold))
                Text(detail).font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    /// Decodes three short excerpts of the playing song off the main actor; the answer is kept
    /// against the song it was run on.
    private func runHiResCheck() {
        guard let target = player.engine.currentAssetForAnalysis() else { return }
        let itemID = target.itemID
        let asset = target.asset
        let track = player.engine.currentItem?.trackID
        hiRes = .running(itemID: itemID)
        Task {
            let started = ContinuousClock.now
            let result = await Task.detached(priority: .userInitiated) {
                try? await SpectralCheck.run(asset: asset)
            }.value
            // In the log, so a verdict the listener doubts can be read with the song's source.
            if let verdict = result {
                TrackLog.i("SpectralCheck", "Hi-Res check: \(verdict.kind) ceiling=\(Int(verdict.ceilingHz)) Hz rate=\(Int(verdict.sampleRate)) Hz in \(TrackLog.ms(since: started))ms", about: track)
            } else {
                TrackLog.w("SpectralCheck", "Hi-Res check could not read the song after \(TrackLog.ms(since: started))ms", about: track)
            }
            guard hiRes.itemID == itemID else { return }
            hiRes = result.map { .done(itemID: itemID, verdict: $0) } ?? .failed(itemID: itemID)
        }
    }

    /// "21.8 kHz" in the app's language.
    static func kilohertz(_ hz: Double) -> String {
        (hz / 1_000).formatted(.number.precision(.fractionLength(1)).locale(LanguageBundle.locale)) + " kHz"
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

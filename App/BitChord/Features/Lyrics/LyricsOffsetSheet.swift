import BitChordCore
import Lyrics
import SwiftUI

/// The lyrics offset's controls, apart from the view so the rules are testable (Android:
/// LyricsOffsetSheet.kt writing `AppSettings.lyricsOffsetMs`). Positive values delay the lyrics:
/// +500 ms moves the highlight later.
///
/// The same controls set the delay of every song and the song's own (``LyricsDelay``), which moves
/// in finer steps: one song is set by ear against its own voice.
@MainActor
struct LyricsOffsetControl {
    private let read: () -> Int
    private let step: Int
    private let decimals: Int
    private let write: (Int) -> Void

    /// The delay of every song.
    init(settings: AppSettings) {
        self.init(offsetMs: { settings.lyricsOffsetMs }, step: LyricsOffset.stepMs, decimals: 1) { settings.lyricsOffsetMs = $0 }
    }

    /// The song's own, with the lyrics it shows.
    init(delay: LyricsDelay, videoId: String, source: Lyrics.LyricsSource?) {
        self.init(offsetMs: { delay.songMs(videoId: videoId, source: source) }, step: SongLyricDelays.stepMs, decimals: 2) {
            delay.setSong($0, videoId: videoId, source: source)
        }
    }

    private init(offsetMs: @escaping () -> Int, step: Int, decimals: Int, write: @escaping (Int) -> Void) {
        read = offsetMs
        self.step = step
        self.decimals = decimals
        self.write = write
    }

    var offsetMs: Int { read() }
    var readout: String { LyricsOffset.formatted(offsetMs, decimals: decimals, locale: LanguageBundle.locale) }
    var canDecrease: Bool { LyricsOffset.canDecrease(offsetMs) }
    var canIncrease: Bool { LyricsOffset.canIncrease(offsetMs) }
    var canReset: Bool { offsetMs != 0 }
    var fraction: Double { Double(LyricsOffset.fraction(forOffset: offsetMs)) }

    func decrease() { write(LyricsOffset.stepped(offsetMs, by: step, later: false)) }
    func increase() { write(LyricsOffset.stepped(offsetMs, by: step, later: true)) }
    func reset() { write(0) }
    /// The slider snaps to the buttons' step.
    func setFraction(_ fraction: Double) {
        let snapped = LyricsOffset.offset(forFraction: Float(fraction), step: step)
        if snapped != offsetMs { write(snapped) }
    }
}

/// A player drawer for shifting all synced lyrics against the playback clock (ports
/// ui/player/LyricsOffsetSheet.kt): the title and what the number means, the readout, − / slider
/// / +, and Reset under the card.
///
/// Android draws its own frosted drawer with a grab handle and drag-to-dismiss; the system sheet
/// is that control on iOS, so the handle is the sheet's drag indicator. Like every player drawer
/// it is dark whatever the app theme — it rises over the player.
struct LyricsOffsetSheet: View {
    @Environment(AppSettings.self) private var settings
    @Environment(AppModel.self) private var app: AppModel?
    @Environment(PlayerController.self) private var player: PlayerController?

    private enum Scope: Hashable { case song, all }
    @State private var scope = Scope.song

    /// The song playing and where its lyrics came from, when they are timed: there is nothing to
    /// move in plain words.
    private var timedSong: (delay: LyricsDelay, videoId: String, source: Lyrics.LyricsSource?)? {
        guard let app, let videoId = player?.currentSong?.videoId, app.currentLyrics.trackId == videoId else { return nil }
        let session = app.currentLyrics.session
        guard session.lines?.contains(where: { $0.timeMs > 0 }) == true else { return nil }
        return (app.lyricsDelay, videoId, session.source)
    }

    /// 19 sp on Android, so it grows with the reader's text size like the rest of the drawer.
    @ScaledMetric(relativeTo: .title3) private var titleSize: CGFloat = 19

    var body: some View {
        let song = timedSong
        let own = scope == .song ? song : nil
        let control = own.map { LyricsOffsetControl(delay: $0.delay, videoId: $0.videoId, source: $0.source) }
            ?? LyricsOffsetControl(settings: settings)
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(L10n.lyricsOffset)
                    .font(.system(size: titleSize, weight: .bold))
                    .foregroundStyle(.white)
                    .accessibilityAddTraits(.isHeader)
                InfoButton(title: L10n.lyricsOffset, summary: L10n.lyricsOffsetInfo, details: L10n.lyricsOffsetInfoMore,
                           tip: L10n.lyricsOffsetInfoTip)
                    .tint(.white.opacity(0.7))
                Spacer(minLength: 0)
            }
            .padding(.leading, 4)
            Text(L10n.lyricsOffsetDescription)
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.55))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 4)
                .padding(.top, 3)
                .padding(.bottom, 14)

            if song != nil {
                Picker(L10n.lyricsOffset, selection: $scope) {
                    Text(L10n.lyricsOffsetThisSong).tag(Scope.song)
                    Text(L10n.lyricsOffsetAllSongs).tag(Scope.all)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .sensoryFeedback(.selection, trigger: scope)
                .padding(.bottom, 12)
                .accessibilityIdentifier("lyricsOffset.scope")
            }

            VStack(spacing: 8) {
                Text(control.readout)
                    .font(.system(.title, design: .default, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white)
                    .contentTransition(.numericText(value: Double(control.offsetMs)))
                    .animation(.snappy, value: control.offsetMs)
                    .accessibilityIdentifier("lyricsOffset.readout")
                if own != nil, settings.lyricsOffsetMs != 0 {
                    Text(L10n.lyricsOffsetPlusAll(LyricsOffset.formatted(settings.lyricsOffsetMs, locale: LanguageBundle.locale)))
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.55))
                }
                HStack(spacing: 8) {
                    OffsetStepButton(label: "−", accessibility: L10n.decreaseLyricsOffset, enabled: control.canDecrease) {
                        Haptics.shared.play(.select)
                        control.decrease()
                    }
                    .accessibilityIdentifier("lyricsOffset.decrease")
                    // Android's ThinSlider; the system slider is its iOS counterpart.
                    Slider(value: Binding(get: { control.fraction }, set: { control.setFraction($0) }), in: 0...1)
                        .tint(.white)
                        .accessibilityLabel(L10n.lyricsOffset)
                        .accessibilityValue(control.readout)
                    OffsetStepButton(label: "+", accessibility: L10n.increaseLyricsOffset, enabled: control.canIncrease) {
                        Haptics.shared.play(.select)
                        control.increase()
                    }
                    .accessibilityIdentifier("lyricsOffset.increase")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 14)
            .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 16, style: .continuous))

            Button {
                Haptics.shared.play(.tap)
                control.reset()
            } label: {
                Text(L10n.lyricsOffsetReset)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white.opacity(control.canReset ? 0.8 : 0.35))
                    .padding(.horizontal, 18)
                    .padding(.vertical, 9)
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(!control.canReset)
            .padding(.top, 12)
            .accessibilityIdentifier("lyricsOffset.reset")
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.top, 22)
        .padding(.bottom, 20)
        .frame(maxWidth: 640)
        .onDisappear {
            if let song { song.delay.log(videoId: song.videoId, source: song.source) }
        }
        .environment(\.colorScheme, .dark)
        .presentationDragIndicator(.visible)
        .presentationBackground { PlayerDrawerBackground() }
        // A container: without this the identifier lands on every child and hides theirs.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lyrics.offsetSheet")
    }
}

private struct OffsetStepButton: View {
    let label: String
    let accessibility: String
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.title2.weight(.regular))
                .foregroundStyle(.white.opacity(enabled ? 0.85 : 0.25))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(accessibility)
    }
}

/// The dark frosted ground every player drawer stands on (Android: HazeMaterials.regular over
/// #141414, then #121212 at 90 %; solid #121212 with Reduce dynamic blur).
struct PlayerDrawerBackground: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        ZStack {
            if settings.reduceDynamicBlur {
                Color(red: 0x12 / 255, green: 0x12 / 255, blue: 0x12 / 255)
            } else {
                Rectangle().fill(.regularMaterial)
                Color(red: 0x12 / 255, green: 0x12 / 255, blue: 0x12 / 255).opacity(0.9)
            }
        }
        .environment(\.colorScheme, .dark)
        .ignoresSafeArea()
    }
}

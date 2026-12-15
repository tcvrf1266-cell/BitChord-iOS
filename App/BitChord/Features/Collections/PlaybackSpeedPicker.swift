import BitChordCore
import Playback
import SwiftUI

/// The player menu's speed panel (from K007-K/BitChord 67d19ce, restyled to this sheet). The engine
/// already plays at `AppSettings.playbackSpeed` with the pitch kept (spectral time-pitch), and Siri
/// or Control Center could change it; until now the app itself had no control for it.
struct PlaybackSpeedPicker: View {
    let accent: Color
    let divider: Color
    let onBack: () -> Void

    @Environment(PlayerController.self) private var player
    @Environment(AppSettings.self) private var settings

    static let presets: [Float] = [0.5, 0.75, 1, 1.25, 1.5, 2]

    /// "1.25×", in the app's language.
    static func label(for speed: Float) -> String {
        speed.formatted(.number.locale(LanguageBundle.locale).precision(.fractionLength(0...2))) + "×"
    }

    var body: some View {
        let speed = settings.playbackSpeed
        VStack(spacing: 0) {
            SheetPanelHeader(title: L10n.playbackSpeed, subtitle: Self.label(for: speed), onBack: onBack)
            SheetDivider(color: divider)
            VStack(spacing: 14) {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                    ForEach(Self.presets, id: \.self) { preset in
                        presetButton(preset, selected: abs(speed - preset) < 0.001)
                    }
                }
                Slider(value: Binding(
                    get: { Double(settings.playbackSpeed) },
                    set: { player.setSpeed(Float(($0 * 20).rounded() / 20)) }
                ), in: Double(AudioPlayerEngine.speedRange.lowerBound)...Double(AudioPlayerEngine.speedRange.upperBound), step: 0.05) {
                    Text(L10n.playbackSpeed)
                }
                .tint(accent)
                .accessibilityValue(Self.label(for: speed))
                .accessibilityIdentifier("playbackSpeed.slider")
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 14)
            SheetDivider(color: divider)
            SheetActionRow(symbol: "arrow.counterclockwise", label: L10n.reset, value: Self.label(for: 1),
                           accent: accent, enabled: abs(speed - 1) >= 0.001, identifier: "playbackSpeed.reset") {
                Haptics.shared.play(.select)
                player.setSpeed(1)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sheet.playbackSpeed")
    }

    private func presetButton(_ preset: Float, selected: Bool) -> some View {
        Button {
            Haptics.shared.play(.select)
            player.setSpeed(preset)
        } label: {
            Text(Self.label(for: preset))
                .font(CollectionsType.body.monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .frame(maxWidth: .infinity, minHeight: 44)
                .foregroundStyle(selected ? accent : Color.primary)
                .background(selected ? accent.opacity(0.22) : Color.primary.opacity(0.08), in: Capsule())
                .overlay(Capsule().strokeBorder(accent.opacity(selected ? 0.9 : 0), lineWidth: 1.5))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("playbackSpeed.\(preset)")
    }
}

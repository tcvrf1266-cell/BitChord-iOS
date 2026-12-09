import BitChordCore
import SwiftUI
import UIKit

/// Settings → Colour palette: the accent the whole app draws its buttons, switches, progress and
/// highlights in. Apple Music's is the asset catalogue's own accent; the others are tuned for
/// contrast in both light and dark.
enum AccentPalette: String, CaseIterable, Identifiable {
    case appleMusic = "apple_music"
    case spotify
    case tidal
    case claude
    /// Graphite rather than a colour (K007-K/BitChord's monochrome palette). Grey, not black and
    /// white: a switch's white knob and a filled button's white label stay readable on it.
    case monochrome
    case custom

    var id: String { rawValue }

    init(setting: String) {
        self = AccentPalette(rawValue: setting) ?? .appleMusic
    }

    var label: String {
        switch self {
        case .appleMusic: return "Apple Music"
        case .spotify: return "Spotify"
        case .tidal: return "Tidal"
        case .claude: return "Claude"
        case .monochrome: return L10n.paletteMonochrome
        case .custom: return L10n.paletteCustom
        }
    }

    var detail: String {
        switch self {
        case .appleMusic: return L10n.paletteAppleMusicDetail
        case .spotify: return L10n.paletteSpotifyDetail
        case .tidal: return L10n.paletteTidalDetail
        case .claude: return L10n.paletteClaudeDetail
        case .monochrome: return L10n.paletteMonochromeDetail
        case .custom: return L10n.paletteCustomDetail
        }
    }

    /// The accent, or nil for the asset catalogue's (Apple Music's).
    func color(customHex: String) -> Color? {
        switch self {
        case .appleMusic: return nil
        case .spotify: return Self.adaptive(light: 0x14A048, dark: 0x1ED760)
        case .tidal: return Self.adaptive(light: 0x00968F, dark: 0x33FFEE)
        case .claude: return Self.adaptive(light: 0xC15F3C, dark: 0xD97757)
        case .monochrome: return Self.adaptive(light: 0x3A3A3C, dark: 0x8E8E93)
        case .custom: return Self.color(hex: customHex)
        }
    }

    /// What the picker's swatch shows: the accent itself.
    func swatch(customHex: String) -> Color {
        color(customHex: customHex) ?? Self.assetAccent
    }

    static let assetAccent = Color("AccentColor")

    private static func adaptive(light: UInt32, dark: UInt32) -> Color {
        Color(UIColor { traits in
            uiColor(traits.userInterfaceStyle == .dark ? dark : light)
        })
    }

    private static func uiColor(_ rgb: UInt32) -> UIColor {
        UIColor(red: CGFloat((rgb >> 16) & 0xFF) / 255, green: CGFloat((rgb >> 8) & 0xFF) / 255,
                blue: CGFloat(rgb & 0xFF) / 255, alpha: 1)
    }

    /// "#RRGGBB" (or "RRGGBB") as a colour; nil for anything else.
    static func color(hex: String) -> Color? {
        var text = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("#") { text.removeFirst() }
        guard text.count == 6, let value = UInt32(text, radix: 16) else { return nil }
        return Color(uiColor(value))
    }

    /// A colour as "#RRGGBB", resolved for the current appearance.
    static func hex(_ color: Color) -> String {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        UIColor(color).getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        func byte(_ part: CGFloat) -> Int { Int((min(max(part, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(red), byte(green), byte(blue))
    }
}

/// Puts the chosen palette's accent on everything below: `.tint` for controls, the accent colour
/// for views that draw `Color.accentColor`, and the windows' tint for what UIKit draws (alerts,
/// share sheets). Always applied, with the asset's accent standing in for Apple Music's, so a
/// change of palette re-colours the app in place rather than rebuilding it.
struct AccentPaletteTint: ViewModifier {
    let settings: AppSettings

    func body(content: Content) -> some View {
        let chosen = AccentPalette(setting: settings.accentPalette).color(customHex: settings.customAccentHex)
        let accent = chosen ?? AccentPalette.assetAccent
        content
            .tint(accent)
            .accentColor(accent)
            .onAppear { Self.tintWindows(chosen) }
            .onChange(of: "\(settings.accentPalette)|\(settings.customAccentHex)") { _, _ in Self.tintWindows(chosen) }
    }

    @MainActor
    private static func tintWindows(_ color: Color?) {
        let tint = color.map { UIColor($0) } ?? UIColor(named: "AccentColor")
        for scene in UIApplication.shared.connectedScenes {
            guard let windows = (scene as? UIWindowScene)?.windows else { continue }
            for window in windows { window.tintColor = tint }
        }
    }
}

/// The palette picker: each palette with its swatch, a colour well for the custom one, and a
/// small preview drawn in the choice.
struct AccentPaletteSheet: View {
    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss
    @State private var draft: Color = .red
    @State private var pendingHex: String?
    @State private var previewOn = true

    var body: some View {
        let selected = AccentPalette(setting: settings.accentPalette)
        NavigationStack {
            List {
                Section {
                    ForEach(AccentPalette.allCases) { palette in
                        Button {
                            Haptics.shared.play(.select)
                            settings.accentPalette = palette.rawValue
                        } label: {
                            HStack(spacing: 14) {
                                Circle()
                                    .fill(palette.swatch(customHex: settings.customAccentHex))
                                    .frame(width: 26, height: 26)
                                    .overlay(Circle().strokeBorder(.primary.opacity(0.15), lineWidth: 0.5))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(palette.label).foregroundStyle(.primary)
                                    Text(palette.detail).font(.footnote).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 8)
                                if palette == selected {
                                    Image(systemName: "checkmark")
                                        .fontWeight(.semibold)
                                        .foregroundStyle(.tint)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                } footer: {
                    Text(L10n.paletteFooter)
                }
                if selected == .custom {
                    Section {
                        ColorPicker(L10n.paletteCustomColor, selection: $draft, supportsOpacity: false)
                    }
                }
                Section {
                    HStack(spacing: 16) {
                        Button(L10n.palettePreviewButton) {}
                            .buttonStyle(.borderedProminent)
                            .buttonBorderShape(.capsule)
                        Toggle("", isOn: $previewOn).labelsHidden()
                        ProgressView(value: 0.62).frame(maxWidth: .infinity)
                    }
                    .padding(.vertical, 4)
                } header: {
                    Text(L10n.palettePreview)
                }
            }
            .navigationTitle(L10n.colorPalette)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.done) { dismiss() }
                }
            }
        }
        .onAppear { draft = AccentPalette.color(hex: settings.customAccentHex) ?? AccentPalette.assetAccent }
        .onChange(of: draft) { _, color in pendingHex = AccentPalette.hex(color) }
        // The colour well streams every step of a drag: the app is re-tinted once it settles.
        .task(id: pendingHex) {
            guard let hex = pendingHex, hex != settings.customAccentHex else { return }
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            settings.customAccentHex = hex
        }
    }
}

import Foundation

/// The pages Settings is divided into. Android keeps every setting in one list; with some seventy
/// rows here, the first screen names the pages and each page holds the rows of one subject. The
/// search on the first screen still looks through all of them.
enum SettingsPage: String, CaseIterable, Hashable {
    case audioQuality, playback, downloads
    case theme, player, coversAndLyrics
    case content, storage, yourData, advanced

    var title: String {
        switch self {
        case .audioQuality: return L10n.audioQuality
        case .playback: return L10n.playback
        case .downloads: return L10n.downloads
        case .theme: return L10n.settingsPageTheme
        case .player: return L10n.settingsPagePlayer
        case .coversAndLyrics: return L10n.settingsPageCoversLyrics
        case .content: return L10n.contentPreferences
        case .storage: return L10n.storage
        case .yourData: return L10n.yourData
        case .advanced: return L10n.advancedOptions
        }
    }

    /// What is inside, under the title on the first screen.
    var subtitle: String {
        switch self {
        case .audioQuality: return L10n.settingsPageAudioQualitySubtitle
        case .playback: return L10n.settingsPagePlaybackSubtitle
        case .downloads: return L10n.settingsPageDownloadsSubtitle
        case .theme: return L10n.settingsPageThemeSubtitle
        case .player: return L10n.settingsPagePlayerSubtitle
        case .coversAndLyrics: return L10n.settingsPageCoversLyricsSubtitle
        case .content: return L10n.settingsPageContentSubtitle
        case .storage: return L10n.settingsPageStorageSubtitle
        case .yourData: return L10n.settingsPageYourDataSubtitle
        case .advanced: return L10n.settingsPageAdvancedSubtitle
        }
    }

    var symbol: String {
        switch self {
        case .audioQuality: return "waveform"
        case .playback: return "play.circle"
        case .downloads: return "arrow.down.circle"
        case .theme: return "paintpalette"
        case .player: return "play.square"
        case .coversAndLyrics: return "photo.on.rectangle"
        case .content: return "house"
        case .storage: return "internaldrive"
        case .yourData: return "person.text.rectangle"
        case .advanced: return "gearshape.2"
        }
    }
}

/// One card of the first screen: pages, and the few settings that stay in sight there.
struct SettingsRootSection: Hashable, Identifiable {
    enum Entry: Hashable {
        case page(SettingsPage)
        /// The rows of a group that belongs to no page.
        case group(String)
    }

    let id: String
    var header: String?
    let entries: [Entry]
}

extension SettingsCatalog {
    /// The first screen, top to bottom.
    static var rootSections: [SettingsRootSection] {
        [
            SettingsRootSection(id: "root.account", entries: [.group("account")]),
            SettingsRootSection(id: "root.listening", entries: [.page(.audioQuality), .page(.playback), .page(.downloads)]),
            SettingsRootSection(id: "root.appearance", header: L10n.appearance,
                                entries: [.page(.theme), .page(.player), .page(.coversAndLyrics)]),
            SettingsRootSection(id: "root.app", entries: [.page(.content), .page(.storage), .page(.yourData), .group("language"), .page(.advanced)]),
            SettingsRootSection(id: "root.quiz", entries: [.group("quiz")]),
        ]
    }

    /// The groups on one page, before any search.
    static func groups(on page: SettingsPage, visibility: SettingsVisibility) -> [SettingsGroupSpec] {
        allGroups(visibility: visibility).filter { $0.page == page }
    }
}

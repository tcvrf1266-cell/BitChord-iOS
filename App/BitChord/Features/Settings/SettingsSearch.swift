import Foundation

// Ports SettingsSearch / SettingsGroupScope / SearchableSettingsGroup from ui/screens/SettingsSheet.kt.
//
// Android decided which rows answered the query while composing them; here the same decision is a
// value (`SettingsCatalog.groups`) the screen renders, so the filtering is testable without a view.

/// What is typed into the search field, and whether a group, a row, or anything at all answered.
///
/// A blank query matches everything, so the screen with the field untouched is the screen as it
/// was before there was a field.
struct SettingsSearch {
    /// Trimmed, because a trailing space is a typo rather than a search for something ending in one
    /// — and on a phone keyboard it is one keystroke away from every word typed.
    let needle: String
    /// The words of the query, each of which has to turn up somewhere in the row: "tema scuro" finds
    /// a row that says "tema" in its title and "scuro" among its other words. The small ones ("di",
    /// "the") only count when there is nothing else to go by.
    private let words: [String]

    private static let smallWords: Set<String> = [
        "a", "ai", "al", "alla", "alle", "con", "da", "dal", "dalla", "dei", "del", "dell", "della", "delle", "degli", "di", "e",
        "gli", "i", "il", "in", "l", "la", "le", "lo", "nel", "nella", "per", "su", "sul", "sulla", "un", "una", "uno",
        "an", "and", "for", "from", "my", "of", "on", "the", "to", "with",
    ]

    init(_ query: String) {
        needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let all = needle.split { $0.isWhitespace || $0 == "'" || $0 == "’" }.map(String.init)
        let telling = all.filter { !Self.smallWords.contains($0.lowercased()) }
        words = telling.isEmpty ? all : telling
    }

    var isBlank: Bool { needle.isEmpty }

    /// Whether `keywords` hold every word of the query, ignoring case (and, as iOS search does,
    /// diacritics). The group header counts for every row beneath it: searching "playback" turns up
    /// the playback group entire, not nothing at all.
    func matches(_ keywords: [String?]) -> Bool {
        guard !needle.isEmpty else { return true }
        return words.allSatisfy { word in
            keywords.contains { $0?.range(of: word, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        }
    }
}

/// Every row of the Settings pages.
///
/// Rows Android draws that iOS can't honour are left out, per PORTING.md §3: Output precision and
/// Prefer USB DAC (Android output rules), Liquid Glass (Haze/glass shaders; SwiftUI materials are
/// always on), Export compatible downloads (no shared Music folder), Stop music on close (iOS has
/// no task-removed callback for a playing audio app), the whole Performance group (ProMotion is the
/// system's) and the whole Local music group (MediaStore scanning; Files imports live on the
/// Downloads screen).
enum SettingsRowID: String, CaseIterable, Hashable {
    // No header: the account and the party.
    case account, listenTogether, connectDevices, connectDeviceList
    // Audio quality
    case source, onWifi, onMobileData, adaptiveQuality, dolbyAtmos, directSourceStream
    // Downloads
    case downloadQuality, downloadWifiOnly, downloadLikedSongs, syncDownloadedPlaylists
    // Playback
    case preferMusicOnly, loudnessNormalization, crossfade, automix, automixSameAlbum, automixLyricSafe,
         automixNewerPlanner, automixMixBars, automixPerformance, skipSilence,
         sleepTimerFadeOut, resumeInCar, spatialAudio, karaokeSeparation, karaokeHighQuality, equalizer
    // Queue
    case playNextOnSwipe, dontRepeatSongs, queueNoDuplicates, shuffleLibraryWhenEmpty
    // Theme & colours
    case theme, pureBlack, pureBlackPlayer, accentPalette, tabLayout, playlistSidebar, reduceAnimation, reduceDynamicBlur, appIcon
    // Player
    case playerTheme, fullScreenCoverArt, artworkGlow, tintedMiniPlayer, showTotalDuration, hideVolumeBar, hideSongStatus, showQueueHistory
    // Covers & lyrics
    case audioFirst, animatedCoverArt, animatedCoverCellular, spotifyCanvas, disableSpotifyCanvas, musicVideoQuality,
         syncedLyrics, lyricsBlur, lyricsSources, translationLanguage, hideLyricsPreview, keepLyricsControls
    // Content preferences
    case hideRecents, hideTopPicks, hideHomeMoods, hideHomeVideos, hiddenSongs
    // Storage
    case songCacheLimit, clearSongCache, clearImageCache
    // Your data
    case profileSync, settingsSync, replay, workOutGenres, exportData, importData
    // Language
    case appLanguage
    // Advanced
    case smartVersionAlignment, showBestPart, showNerdStats, keepDiagnosticLog, shareDiagnosticLog
    // The foot of the screen, under no header.
    case listeningQuiz
}

/// One searchable setting: what somebody might type looking for it, and whether it is drawn as
/// part of the row above it (Android's `divided = false`) rather than as a setting of its own.
struct SettingsRowSpec: Hashable, Identifiable {
    let id: SettingsRowID
    let keywords: [String]
    var isSubRow = false
}

/// One group of rows under an optional header.
struct SettingsGroupSpec: Hashable, Identifiable {
    let id: String
    let header: String?
    /// The page the group is on; nil for one that stays on the first screen.
    var page: SettingsPage?
    /// The heading its rows were under when Settings was one list, for whoever still looks for it.
    var formerHeader: String?
    var rows: [SettingsRowSpec]
}

/// The switches that decide which rows exist at all, read off `AppSettings`.
struct SettingsVisibility: Hashable {
    /// Automix picks its own overlap, so the crossfade slider goes while it is on.
    var automix = false
    var automixNewerPlanner = false
    /// The cellular and Spotify rows only mean something while animated covers are on.
    var animatedCanvas = true
    /// The lyrics blur, sources and translation rows only mean something while synced lyrics are on.
    var syncedLyrics = true
    /// The app icon row only where the system can change the icon: not on Mac Catalyst, which
    /// keeps one Dock icon.
    var alternateIcons = true
    /// Sharing the log file only means something while it is being kept.
    var diagnosticLog = true
    /// The black player switch only means something while Nero OLED is on.
    var pureBlack = false
    /// The high-quality model's row: while the voice is separated for karaoke, and for as long as
    /// the model is on the phone, so it can always be deleted.
    var karaokeModel = false
    /// The whole profile in Google Drive, in builds that can connect to it.
    var profileSync = false
    /// The list of other devices only means something while they are looked for.
    var connectDevices = false
    /// The settings-only sync steps aside while the whole profile is shared.
    var settingsSync = true
    /// The playlists beside the pages: an iPad's.
    var playlistSidebar = false
}

/// The Settings screen's rows, grouped and filtered.
enum SettingsCatalog {
    /// What an Italian listener types looking for a row whose title says it another way. The words
    /// beside each row below came from Android and are mostly English.
    private static let italianWords: [SettingsRowID: [String]] = [
        .account: ["accesso", "accedi", "esci", "profilo", "intelligenza artificiale", "ai", "chiave", "discord", "spotify"],
        .listenTogether: ["party", "amici", "festa"],
        .source: ["fonti", "server", "nas", "cartella di rete", "muzo", "jiosaavn", "youtube"],
        .onWifi: ["qualità streaming", "ascolto"],
        .onMobileData: ["cellulare", "consumo", "traffico", "qualità streaming"],
        .adaptiveQuality: ["automatica", "segnale", "rete", "lenta", "velocità"],
        .dolbyAtmos: ["3d", "immersivo", "spaziale"],
        .directSourceStream: ["subito", "attesa", "partenza"],
        .downloadQuality: ["scaricare", "scaricati", "offline"],
        .downloadWifiOnly: ["dati mobili", "cellulare", "consumo"],
        .downloadLikedSongs: ["preferiti", "mi piace", "automatico"],
        .syncDownloadedPlaylists: ["scaricate", "aggiorna", "sincronizza"],
        .preferMusicOnly: ["video musicali", "canzoni"],
        .loudnessNormalization: ["normalizza", "livello", "forte", "piano"],
        .crossfade: ["crossfade", "sfumare", "passaggio", "transizione", "pausa tra i brani"],
        .automix: ["dissolvenza", "transizione", "passaggio", "dj", "mixare"],
        .automixPerformance: ["batteria", "consumo", "velocità"],
        .skipSilence: ["pause", "vuoti", "silenzio"],
        .sleepTimerFadeOut: ["timer", "spegnimento", "dormire", "sonno", "notte"],
        .spatialAudio: ["surround", "ampio", "cuffie", "stereo"],
        .equalizer: ["bassi", "alti", "acuti", "medi", "toni", "suono", "cuffie", "preimpostazione"],
        .theme: ["scuro", "chiaro", "notte", "aspetto"],
        .playlistSidebar: ["barra", "laterale", "sinistra", "elenco"],
        .tabLayout: ["barra", "menu", "libreria", "radio", "sposta", "nascondi"],
        .reduceAnimation: ["movimento", "fluido", "transizioni"],
        .reduceDynamicBlur: ["trasparenza", "vetro", "prestazioni", "leggibile"],
        .fullScreenCoverArt: ["immagine", "player", "intero"],
        .showTotalDuration: ["tempo", "rimanente", "minuti"],
        .playerTheme: ["sfondo", "colori", "sfumatura"],
        .animatedCoverArt: ["video", "movimento", "canvas"],
        .animatedCoverCellular: ["cellulare", "consumo"],
        .musicVideoQuality: ["risoluzione", "video musicali", "definizione"],
        .syncedLyrics: ["parole", "karaoke", "traduzione", "testo"],
        .hideLyricsPreview: ["parole", "riga", "anteprima", "testi"],
        .lyricsBlur: ["parole", "sfocatura"],
        .lyricsSources: ["parole", "fonti", "servizi"],
        .translationLanguage: ["testi", "tradurre", "parole"],
        .hideRecents: ["ascoltati", "privacy"],
        .hideTopPicks: ["consigli", "consigliati", "scelti per te"],
        .hideHomeMoods: ["generi", "umore"],
        .hideHomeVideos: ["video musicali"],
        .songCacheLimit: ["spazio", "memoria", "archiviazione"],
        .clearSongCache: ["spazio", "memoria", "cancella", "libera", "elimina"],
        .clearImageCache: ["spazio", "memoria", "cancella", "libera", "elimina", "copertine"],
        .replay: ["statistiche", "ascolti", "classifica"],
        .workOutGenres: ["genere", "statistiche"],
        .exportData: ["backup", "salva", "copia di sicurezza"],
        .importData: ["backup", "ripristina", "carica", "copia di sicurezza"],
        .playNextOnSwipe: ["scorri", "trascina", "gesto", "coda"],
        .dontRepeatSongs: ["ripetizione", "consigliati", "ripetuti"],
        .hideVolumeBar: ["cursore", "audio"],
        .showQueueHistory: ["ascoltati", "precedenti"],
        .hideSongStatus: ["in riproduzione da"],
        .appLanguage: ["italiano", "inglese", "traduzione"],
        .smartVersionAlignment: ["sincronizza", "salto", "cambio versione"],
        .showBestPart: ["ritornello"],
        .showNerdStats: ["bitrate", "formato", "dettagli tecnici"],
        .keepDiagnosticLog: ["log", "errori", "problema", "segnala"],
        .shareDiagnosticLog: ["log", "errori", "problema", "segnala", "invia"],
        .appIcon: ["logo", "schermata home"],
        .listeningQuiz: ["gusti", "benvenuto", "iniziale"],
    ]

    /// Every group, on any page, that has a row answering `search`, with only those rows. An
    /// empty result is the "no settings match" state.
    static func groups(visibility: SettingsVisibility, search: SettingsSearch) -> [SettingsGroupSpec] {
        allGroups(visibility: visibility).compactMap { group in
            var filtered = group
            filtered.rows = group.rows.filter { search.matches([group.header, group.page?.title, group.formerHeader] + $0.keywords) }
            return filtered.rows.isEmpty ? nil : filtered
        }
    }

    /// Every group and row that exists for these switches, before any search.
    static func allGroups(visibility v: SettingsVisibility) -> [SettingsGroupSpec] {
        func row(_ id: SettingsRowID, _ title: String, _ extra: String..., sub: Bool = false) -> SettingsRowSpec {
            SettingsRowSpec(id: id, keywords: [title] + extra + (italianWords[id] ?? []), isSubRow: sub)
        }
        var playback = [
            row(.preferMusicOnly, L10n.preferMusicOnly, "video", "audio", "music video"),
            row(.loudnessNormalization, L10n.loudnessNormalization, "loudness", "volume", "normalize", "replaygain", "lufs"),
        ]
        if !v.automix {
            playback.append(row(.crossfade, L10n.crossfade, "fade", "gapless"))
        }
        playback.append(row(.automix, L10n.automix, "crossfade", "smart fade", "mix"))
        if v.automix {
            playback.append(row(.automixSameAlbum, L10n.automixSameAlbum, "album", "gapless", "live", "concerto", sub: true))
            playback.append(row(.automixLyricSafe, L10n.automixLyricSafe, "lyrics", "vocals", "voice", "words",
                                "testo", "testi", "voci", "cantato", sub: true))
            playback.append(row(.automixNewerPlanner, L10n.automixNewerPlanner, "automix", "computer", "windows", "tv", "nuovo", sub: true))
            if v.automixNewerPlanner {
                playback.append(row(.automixMixBars, L10n.automixMixBars, "automix", "bars", "seconds", "length",
                                    "battute", "secondi", "lunghezza", sub: true))
            }
        }
        playback += [
            row(.automixPerformance, L10n.automixPerformance, "cpu", "battery"),
            row(.skipSilence, L10n.skipSilence, "silence"),
            row(.sleepTimerFadeOut, L10n.sleepTimerFadeOut, "sleep", "timer", "fade"),
            row(.resumeInCar, L10n.resumeInCar, "car", "carplay", "resume", "reconnect", "auto", "riprendi", "macchina"),
            row(.spatialAudio, L10n.spatialAudio, "surround", "3d"),
            row(.karaokeSeparation, L10n.karaokeSeparation, "karaoke", "vocals", "voice", "instrumental", "stems",
                "voce", "voci", "base", "strumentale", "cantare"),
        ]
        if v.karaokeModel {
            playback.append(row(.karaokeHighQuality, L10n.karaokeHighQuality, "karaoke", "model", "download", "delete", "storage",
                                "voice", "modello", "scarica", "elimina", "cancella", "spazio", "voce", sub: true))
        }
        playback.append(row(.equalizer, L10n.equalizer, "eq", "bass", "treble"))

        var theme = [
            row(.theme, L10n.theme, "dark mode", "light mode"),
            row(.pureBlack, L10n.pureBlack, "oled", "amoled", "black", "battery", "dark mode", "nero", "batteria", "scuro"),
        ]
        if v.pureBlack {
            theme.append(row(.pureBlackPlayer, L10n.pureBlackPlayer, "oled", "black", "player", "background",
                             "nero", "sfondo", sub: true))
        }
        theme += [
            row(.tabLayout, L10n.layoutTitle, "tabs", "tab bar", "sections", "order", "reorder", "schede", "sezioni", "ordine", "home", "library"),
        ]
        if v.playlistSidebar {
            theme.append(row(.playlistSidebar, L10n.playlistSidebar, "sidebar", "ipad", "playlist", "barra", "laterale"))
        }
        theme += [
            row(.accentPalette, L10n.colorPalette, "colour", "color", "palette", "accent", "apple music", "spotify", "tidal", "claude", "colore", "tema"),
            row(.reduceAnimation, L10n.reduceAnimation, "motion"),
            row(.reduceDynamicBlur, L10n.reduceDynamicBlur, "blur", "performance"),
        ]
        if v.alternateIcons { theme.append(row(.appIcon, L10n.appIcon, "icon", "launcher", "logo")) }

        let player = [
            row(.playerTheme, L10n.playerTheme, "background", "player", "mesh", "gradient", "legacy", "simple", "blur"),
            row(.fullScreenCoverArt, L10n.fullScreenCoverArt, "artwork", "player"),
            row(.artworkGlow, L10n.artworkGlow, "glow", "shadow", "cover", "artwork", "player", "effects",
                "bagliore", "ombra", "copertina", "effetti"),
            row(.tintedMiniPlayer, L10n.tintedMiniPlayer, "mini player", "colour", "color", "tint", "effects",
                "colore", "colorato", "effetti"),
            row(.showTotalDuration, L10n.showTotalDuration, "seek bar", "remaining time", "duration", "song length"),
            row(.hideVolumeBar, L10n.hideVolumeBar, "volume", "player"),
            row(.hideSongStatus, L10n.hideSongStatus, "player", "playing from", "played by"),
            row(.showQueueHistory, L10n.showQueueHistory, "player", "queue", "history", "previously played"),
        ]

        var covers = [
            // Carries the keywords of the rows that only appear once it is on, so searching
            // "spotify" with animated covers off turns up the switch that brings that row back.
            row(.audioFirst, L10n.audioFirst, "audio", "data", "canvas", "video", "connection", "priorità", "connessione", "dati"),
            row(.animatedCoverArt, L10n.animatedCoverArt, "canvas", "video", "spotify"),
        ]
        if v.animatedCanvas {
            covers += [
                row(.animatedCoverCellular, L10n.animatedCoverCellular, "canvas", "cellular", sub: true),
                row(.spotifyCanvas, L10n.integrateSpotifyCanvas, "spotify", "canvas", sub: true),
                row(.disableSpotifyCanvas, L10n.disableSpotifyCanvas, "spotify", "canvas", "disable", sub: true),
            ]
        }
        covers.append(row(.musicVideoQuality, L10n.videoQuality, "music video", "video", "quality", "player"))

        var lyrics = [
            row(.syncedLyrics, L10n.syncedLyrics, "lyrics", "translation", "lrclib"),
            row(.hideLyricsPreview, L10n.hideLyricsPreview, "lyrics", "hide", "preview", "strip"),
            row(.keepLyricsControls, L10n.keepLyricsControls, "lyrics", "controls", "full screen", "testo", "controlli"),
        ]
        if v.syncedLyrics {
            lyrics += [
                row(.lyricsBlur, L10n.blurUnfocusedLyrics, "lyrics", "blur"),
                row(.lyricsSources, L10n.lyricsSources, "lyrics", "lrclib", "musixmatch"),
                row(.translationLanguage, L10n.translationLanguage, "lyrics", "translate"),
            ]
        }

        #if targetEnvironment(macCatalyst)
        let mobileData: [SettingsRowSpec] = [] // a Mac has none
        #else
        let mobileData = [row(.onMobileData, L10n.onMobileData, "cellular", "streaming quality")]
        #endif

        return [
            SettingsGroupSpec(id: "account", header: nil, rows: [
                // The row opens the scrobbling screen, so the services it signs into are worth
                // typing even though none is named on the row.
                row(.account, L10n.accountIntegrations, "scrobbling", "last.fm", "listenbrainz"),
                row(.listenTogether, L10n.listenTogether, "jam", "party", "sync", "friends"),
                row(.connectDevices, L10n.connectDevices, "connect", "tv", "device", "remote", "ipad", "pc", "computer", "speaker", "airplay",
                    "dispositivi", "telecomando", "televisione", "casse"),
            ] + (v.connectDevices ? [
                row(.connectDeviceList, L10n.connectDeviceList, "connect", "tv", "pair", "code", "device", "name",
                    "abbina", "codice", "dispositivi", "nome", sub: true),
            ] : [])),
            SettingsGroupSpec(id: "audioQuality", header: L10n.audioQuality, page: .audioQuality, rows: [
                row(.source, L10n.source, L10n.sourcesSubtitle, "addon", "lossless"),
                row(.onWifi, L10n.onWifi, "wi-fi", "streaming quality"),
            ] + mobileData + [
                row(.adaptiveQuality, L10n.adaptiveQuality, L10n.adaptiveQualitySubtitle, "signal", "slow", "automatic",
                    "speed", "streaming quality"),
                row(.dolbyAtmos, L10n.dolbyAtmos, "surround", "e-ac-3"),
                row(.directSourceStream, L10n.directSourceStream, L10n.directSourceStreamSubtitle, "addon", "lossless", "atmos", "youtube", "fallback"),
            ]),
            SettingsGroupSpec(id: "downloads", header: L10n.downloads, page: .downloads, rows: [
                row(.downloadQuality, L10n.downloadQuality, "offline", "lossless"),
                row(.downloadWifiOnly, L10n.downloadWifiOnly, "wi-fi", "cellular", sub: true),
                row(.downloadLikedSongs, L10n.downloadLikedSongs, L10n.downloadLikedSongsSubtitle, "offline", "liked"),
                row(.syncDownloadedPlaylists, L10n.syncDownloadedPlaylists, L10n.syncDownloadedPlaylistsSubtitle,
                    "offline", "playlist", "sync", "update"),
            ]),
            SettingsGroupSpec(id: "playback", header: L10n.playback, page: .playback, rows: playback),
            SettingsGroupSpec(id: "queue", header: L10n.queue, page: .playback, formerHeader: L10n.miscellaneous, rows: [
                row(.playNextOnSwipe, L10n.playNextOnSwipe, "swipe", "queue"),
                row(.dontRepeatSongs, L10n.dontRepeatSongs, "radio", "suggestions"),
                row(.queueNoDuplicates, L10n.queueNoDuplicates, "queue", "duplicate", "twice", "coda", "doppioni"),
                row(.shuffleLibraryWhenEmpty, L10n.shuffleLibraryWhenEmpty, "queue", "empty", "shuffle", "car", "carplay",
                    "headphones", "coda", "vuota", "casuale", "auto", "cuffie"),
            ]),
            SettingsGroupSpec(id: "theme", header: L10n.settingsPageTheme, page: .theme, formerHeader: L10n.appearance, rows: theme),
            SettingsGroupSpec(id: "player", header: L10n.settingsPagePlayer, page: .player, formerHeader: L10n.appearance, rows: player),
            SettingsGroupSpec(id: "covers", header: L10n.settingsCovers, page: .coversAndLyrics, formerHeader: L10n.appearance, rows: covers),
            SettingsGroupSpec(id: "lyrics", header: L10n.settingsLyrics, page: .coversAndLyrics, formerHeader: L10n.appearance, rows: lyrics),
            SettingsGroupSpec(id: "content", header: L10n.contentPreferences, page: .content, rows: [
                row(.hideRecents, L10n.hideRecents, "home", "recently played"),
                row(.hideTopPicks, L10n.hideTopPicks, "home", "top picks", "stations"),
                row(.hideHomeMoods, L10n.hideHomeMoods, "home", "mood"),
                row(.hideHomeVideos, L10n.hideHomeVideos, "home", "video", "music video"),
                row(.hiddenSongs, L10n.hiddenSongs, "hidden", "hide", "nascosti", "nascondi", "song", "video", "artist", "artista", "consiglia"),
            ]),
            SettingsGroupSpec(id: "storage", header: L10n.storage, page: .storage, rows: [
                row(.songCacheLimit, L10n.songCacheLimit, "cache", "space"),
                row(.clearSongCache, L10n.clearSongCache, "cache", "free space"),
                row(.clearImageCache, L10n.clearImageCache, "cache", "artwork", "free space"),
            ]),
            SettingsGroupSpec(id: "yourData", header: L10n.yourData, page: .yourData, rows: (v.profileSync ? [
                row(.profileSync, L10n.profileSync, "sync", "account", "devices", "ipad", "cloud", "google", "drive", "backup",
                    "sincronizza", "dispositivi", "profilo"),
            ] : []) + (v.settingsSync ? [
                row(.settingsSync, L10n.settingsSync, "sync", "account", "devices", "ipad", "cloud", "google",
                    "sincronizza", "dispositivi"),
            ] : []) + [
                row(.replay, L10n.replay, "stats", "history", "wrapped"),
                row(.workOutGenres, L10n.workOutGenres, "genre", "replay"),
                row(.exportData, L10n.exportData, "backup"),
                row(.importData, L10n.importData, "backup", "restore"),
            ]),
            SettingsGroupSpec(id: "language", header: L10n.language, rows: [
                row(.appLanguage, L10n.appLanguage, "locale", "translate"),
            ]),
            SettingsGroupSpec(id: "advanced", header: L10n.advancedOptions, page: .advanced, rows: [
                row(.smartVersionAlignment, L10n.smartVersionAlignment, "alignment", "sync", "waveform", "video", "audio", "skit", "intro"),
                row(.showBestPart, L10n.showBestPart, "best part", "chorus", "most replayed", "skip"),
                row(.showNerdStats, L10n.showNerdStats, "debug", "bitrate", "codec"),
                row(.keepDiagnosticLog, L10n.keepDiagnosticLog, "debug", "logs", "bug report", "support"),
            ] + (v.diagnosticLog ? [row(.shareDiagnosticLog, L10n.shareDiagnosticLog, "debug", "logs", "bug report", "support", "export")] : [])),
            SettingsGroupSpec(id: "quiz", header: nil, rows: [
                row(.listeningQuiz, L10n.listeningQuizRedo, "quiz", "onboarding", "setup", "questions", "domande",
                    "configura", "welcome"),
            ]),
        ]
    }
}

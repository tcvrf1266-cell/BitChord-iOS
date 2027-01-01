import Automix
import BitChordCore
import Lyrics
import PlaybackPolicy
import Replay
import Sources
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// Ports ui/screens/SettingsSheet.kt (SettingsScreen) and the callbacks MainActivity.kt hands it:
// Account & integrations → account screen, Listen Together, Source → Sources, Equalizer, Replay,
// Lyrics sources and Translation language (sheets), Spotify Canvas setup and the app language.
//
// Android's page title ("Settings", displayLarge) and search field under it are the navigation
// bar's large title and its always-visible search field here — the native form of the same
// layout. Rows are grouped in an inset grouped list, which is what Android drew by hand.

/// Settings, with search. Opened from the account avatar (signed out) or the account selector's
/// "Open settings" (`AppRoute.settings`). Without a page it is the first screen, which names the
/// pages and searches all of them; with one it is that page's rows (`AppRoute.settingsPage`).
struct SettingsScreen: View {
    var page: SettingsPage?

    @Environment(AppModel.self) private var app
    @Environment(AppSettings.self) private var settings
    @Environment(AppRouter.self) private var router
    @Environment(PlayerController.self) private var player

    @State private var query = ""
    @State private var metered: Bool?
    @State private var picking: QualityTarget?
    @State private var pickingDownloadQuality = false
    @State private var pickingAutomixPerformance = false
    @State private var pickingAutomixMixBars = false
    @State private var pickingPlayerTheme = false
    @State private var pickingVideoQuality = false
    @State private var pickingDirectSourceStream = false
    @State private var pickingLanguage = false
    @State private var openingSpotifyCanvas = false
    // What the last export or import did, shown on the row that did it rather than as a toast: a
    // backup is the one action here whose outcome nobody can check by looking at the app
    // afterwards. Held per direction, or an import's result reports itself under "Export".
    @State private var exportStatus: String?
    @State private var importStatus: String?
    @State private var confirmImport = false
    @State private var exportDocument: SettingsBackupDocument?
    @State private var exportMonths = 0
    @State private var showExporter = false
    @State private var showImporter = false
    /// What each cache holds on disk, for the clear rows; nil until measured.
    @State private var songCacheBytes: Int64?
    @State private var imageCacheBytes: Int64?
    @State private var showingHiddenSongs = false
    @State private var pickingPalette = false
    @State private var editingLayout = false
    @AppStorage(PlaylistSidebar.settingKey) private var playlistSidebar = true
    @State private var askingAboutKaraokeModel = false

    var body: some View {
        content
        .navigationTitle(page?.title ?? L10n.settings)
        .navigationBarTitleDisplayMode(page == nil ? .large : .inline)
        .navigationDestination(isPresented: $openingSpotifyCanvas) { SpotifyCanvasSetupScreen() }
        .task {
            for await status in app.network.statusUpdates() {
                metered = status.isMetered
            }
        }
        .task { await measureCaches() }
        .sheet(item: $picking) { target in qualitySheet(target) }
        .sheet(isPresented: $pickingDownloadQuality) { downloadQualitySheet }
        .sheet(isPresented: $pickingAutomixPerformance) { automixPerformanceSheet }
        .sheet(isPresented: $pickingAutomixMixBars) { automixMixBarsSheet }
        .sheet(isPresented: $pickingPlayerTheme) { playerThemeSheet }
        .confirmationDialog(L10n.videoQuality, isPresented: $pickingVideoQuality, titleVisibility: .visible) {
            ForEach(MusicVideoQuality.allCases, id: \.self) { quality in
                Button(quality.settingsLabel) { settings.musicVideoQuality = quality }
            }
        }
        .confirmationDialog(L10n.karaokeHighQuality, isPresented: $askingAboutKaraokeModel, titleVisibility: .visible) {
            switch app.karaokeModel.state {
            case .notInstalled: Button(L10n.karaokeModelDownload) { app.karaokeModel.start() }
            case .downloading: Button(L10n.karaokeModelCancel, role: .destructive) { app.karaokeModel.cancel() }
            case .installed: Button(L10n.karaokeModelDelete, role: .destructive) { app.karaokeModel.delete() }
            }
        } message: {
            switch app.karaokeModel.state {
            case .notInstalled: Text(L10n.karaokeModelDownloadMessage)
            case .downloading: EmptyView()
            case .installed: Text(L10n.karaokeModelDeleteMessage)
            }
        }
        .sheet(isPresented: $pickingDirectSourceStream) { directSourceStreamSheet }
        .sheet(isPresented: $showingHiddenSongs) { HiddenSongsSheet().oledSheetBackground() }
        .sheet(isPresented: $editingLayout) { TabLayoutEditor().oledSheetBackground() }
        .sheet(isPresented: $pickingPalette) {
            AccentPaletteSheet()
                .presentationDetents([.medium, .large])
                .oledSheetBackground()
        }
        .sheet(isPresented: $pickingLanguage) {
            AppLanguagePicker(selected: AppLanguage.current()) { language in
                app.setLanguage(language.code)
            }
            .oledSheetBackground()
        }
        // Asked before the picker opens rather than after a file is chosen: what is being
        // confirmed is that this device's own history is about to be replaced, whichever file.
        .alert(L10n.importBackupTitle, isPresented: $confirmImport) {
            Button(L10n.chooseFile) { showImporter = true }
            Button(L10n.cancel, role: .cancel) {}
        } message: {
            Text(L10n.importBackupWarning)
        }
        .fileExporter(isPresented: $showExporter, document: exportDocument, contentType: .json,
                      defaultFilename: ReplayBackup.suggestedName()) { result in
            switch result {
            case .success: exportStatus = SettingsBackup.exportStatus(.success(exportMonths))
            case .failure(let error):
                // Cancelling the picker is not a failed export.
                if (error as NSError).code != NSUserCancelledError {
                    exportStatus = SettingsBackup.exportStatus(.failure(error))
                }
            }
            exportDocument = nil
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: SettingsBackupDocument.readableContentTypes) { result in
            guard case .success(let url) = result else { return }
            importStatus = SettingsBackup.importStatus(Result { try backup.restore(from: Self.read(url)) })
        }
    }

    // MARK: - Lists

    @ViewBuilder
    private var content: some View {
        if let page {
            let groups = SettingsCatalog.groups(on: page, visibility: visibility)
            List {
                ForEach(groups) { group in
                    // The page's title already says it when the group is alone there.
                    SettingsGroup(header: groups.count > 1 ? group.header : nil) { rows(of: group) }
                }
            }
            .settingsGroupList()
            .accessibilityIdentifier("screen.settings.\(page.rawValue)")
        } else {
            firstScreen
                .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: L10n.settingsSearchHint)
                .background { SearchFieldRedraw() }
        }
    }

    /// The pages; or, once something is typed, every row that answers it, whichever page it is on.
    private var firstScreen: some View {
        let search = SettingsSearch(query)
        let groups = SettingsCatalog.groups(visibility: visibility, search: search)
        return ScrollViewReader { proxy in
            List {
                if search.isBlank {
                    ForEach(SettingsCatalog.rootSections) { section in
                        SettingsGroup(header: section.header) {
                            ForEach(section.entries, id: \.self) { entry in
                                switch entry {
                                case .page(let page): pageRow(page)
                                case .group(let id):
                                    if let group = groups.first(where: { $0.id == id }) { rows(of: group) }
                                }
                            }
                        }
                        .id(section.id)
                    }
                    // The version line is the page's colophon, not a setting: it goes when the list
                    // is narrowed to a few rows.
                    Section {
                        SettingsColophon()
                            .padding(.top, 8)
                            .padding(.bottom, 16)
                            .listRowBackground(Color.clear)
                    }
                } else {
                    ForEach(groups) { group in
                        SettingsGroup(header: group.header) { rows(of: group) }
                            .id(group.id)
                    }
                    // Read after every group has had its turn at the query, which is what makes
                    // this an accurate "nothing here" rather than a guess.
                    if groups.isEmpty {
                        Section {
                            Text(L10n.settingsSearchEmpty(query))
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity)
                                .multilineTextAlignment(.center)
                                .padding(.vertical, 24)
                                .listRowBackground(Color.clear)
                        }
                    }
                }
            }
            .settingsGroupList()
            // What is left after a keystroke is a different list, and the offset the last one was
            // scrolled to means nothing in it.
            .onChange(of: query) { _, _ in
                if let first = search.isBlank ? SettingsCatalog.rootSections.first?.id : groups.first?.id {
                    proxy.scrollTo(first, anchor: .top)
                }
            }
        }
    }

    private func pageRow(_ page: SettingsPage) -> some View {
        SettingsRow(symbol: page.symbol, title: page.title, subtitle: page.subtitle) {
            router.open(.settingsPage(page))
        }
        .accessibilityIdentifier("settings.page.\(page.rawValue)")
    }

    private func rows(of group: SettingsGroupSpec) -> some View {
        ForEach(Array(group.rows.enumerated()), id: \.element.id) { index, spec in
            let nextIsSub = index + 1 < group.rows.count && group.rows[index + 1].isSubRow
            rowView(spec.id)
                .environment(\.settingsInfo, spec.id.info)
                .id(spec.id)
                .listRowSeparator(nextIsSub ? .hidden : .automatic, edges: .bottom)
                .listRowSeparator(spec.isSubRow && index > 0 ? .hidden : .automatic, edges: .top)
        }
    }

    // MARK: - State

    /// Where the high-quality karaoke model stands: its size, how far the download is, installed.
    private var karaokeModelValue: String {
        switch app.karaokeModel.state {
        case .notInstalled:
            app.karaokeModel.failed ? L10n.karaokeModelRetry : Self.byteText(Int64(KaraokeVoiceModel.byteCount))
        case .downloading(let fraction): fraction.formatted(.percent.precision(.fractionLength(0)))
        case .installed: L10n.karaokeModelInstalled
        }
    }

    private var visibility: SettingsVisibility {
        SettingsVisibility(automix: settings.smartFadeEnabled, automixNewerPlanner: settings.automixNewerPlanner,
                           animatedCanvas: settings.animatedCanvas,
                           syncedLyrics: settings.syncedLyrics,
                           alternateIcons: UIApplication.shared.supportsAlternateIcons,
                           diagnosticLog: settings.keepDiagnosticLog,
                           pureBlack: settings.pureBlack,
                           karaokeModel: settings.karaokeSeparation || app.karaokeModel.state != .notInstalled,
                           profileSync: app.profileSync.status != .unavailable,
                           connectDevices: settings.connectDevices,
                           settingsSync: app.profileSync.status != .connected,
                           playlistSidebar: UIDevice.current.userInterfaceIdiom == .pad)
    }

    private var backup: SettingsBackup {
        SettingsBackup(settings: settings, stats: app.replayStats, searchHistory: app.searchHistory,
                       listeningIsShared: app.profileSync.sharesListening)
    }

    private static func read(_ url: URL) throws -> Data {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return try Data(contentsOf: url)
    }

    // MARK: - Rows

    @ViewBuilder
    private func rowView(_ id: SettingsRowID) -> some View {
        @Bindable var settings = settings
        switch id {
        case .account:
            let account = app.accounts.account
            SettingsRow(symbol: "person.fill", title: L10n.accountIntegrations,
                        subtitle: account.map(\.email).flatMap { $0.isEmpty ? nil : $0 }
                            ?? (app.accounts.isSignedIn ? L10n.signedIn : L10n.notSignedIn)) {
                router.open(.account)
            }
        case .listenTogether:
            let party = app.listenTogether.state
            SettingsRow(symbol: "person.3.fill", title: L10n.listenTogether,
                        subtitle: party.code.map { L10n.listenTogetherInParty($0) } ?? L10n.listenTogetherSubtitle,
                        badge: party.inParty && party.members.count > 1 ? "\(party.members.count)" : nil) {
                router.open(.listenTogether)
            }

        case .connectDevices:
            SettingsToggleRow(symbol: "tv.and.hifispeaker.fill", title: L10n.connectDevices,
                              subtitle: L10n.connectDevicesSubtitle, isOn: $settings.connectDevices)
        case .connectDeviceList:
            SettingsRow(title: L10n.connectDeviceList, subtitle: L10n.connectDeviceListSubtitle,
                        value: app.connect.hub.speaker.peer?.name) { router.present(.connectDevices) }

        case .source:
            SettingsRow(symbol: "puzzlepiece.extension.fill", title: L10n.source, subtitle: L10n.sourcesSubtitle) {
                router.open(.sources)
            }
        case .onWifi:
            SettingsRow(symbol: "wifi", title: L10n.onWifi, value: settings.audioQualityWifi.settingsLabel,
                        badge: metered == false ? L10n.inUse : nil) { picking = .wifi }
        case .onMobileData:
            SettingsRow(symbol: "antenna.radiowaves.left.and.right", title: L10n.onMobileData,
                        value: settings.audioQualityCellular.settingsLabel,
                        badge: metered == true ? L10n.inUse : nil) { picking = .cellular }
        case .adaptiveQuality:
            SettingsToggleRow(symbol: "speedometer", title: L10n.adaptiveQuality, subtitle: adaptiveQualitySubtitle,
                              badge: adaptiveQualityBadge, isOn: $settings.adaptiveQuality)
        case .dolbyAtmos:
            // Greyed rather than hidden where the device can't decode E-AC-3: a missing row reads as
            // a feature the app doesn't have; a disabled one says the phone has no decoder. The
            // stored preference is left untouched either way.
            let supported = DeviceCodecs.shared.playsDolbyAtmos
            SettingsToggleRow(symbol: "hifispeaker.2.fill", title: L10n.dolbyAtmos,
                              subtitle: supported ? L10n.dolbyAtmosSubtitle : L10n.dolbyAtmosUnavailable,
                              enabled: supported,
                              isOn: Binding(get: { settings.dolbyAtmos && supported }, set: { settings.dolbyAtmos = $0 }))
        case .directSourceStream:
            SettingsRow(symbol: "arrow.triangle.branch", title: L10n.directSourceStream,
                        subtitle: L10n.directSourceStreamSubtitle,
                        value: settings.directSourceStream.settingsLabel) { pickingDirectSourceStream = true }

        case .downloadQuality:
            SettingsRow(symbol: "arrow.down.circle", title: L10n.downloadQuality,
                        subtitle: L10n.downloadQualitySubtitle(settings.downloadQuality.perTrack),
                        value: settings.downloadQuality.settingsLabel) { pickingDownloadQuality = true }
        case .downloadWifiOnly:
            SettingsSubToggleRow(title: L10n.downloadWifiOnly,
                                 badge: settings.wifiOnlyDownloads && metered == true ? L10n.blocking : nil,
                                 isOn: $settings.wifiOnlyDownloads)
        case .hideRecents:
            SettingsToggleRow(symbol: "clock.arrow.circlepath", title: L10n.hideRecents, isOn: $settings.hideRecents)
        case .hideTopPicks:
            SettingsToggleRow(symbol: "star.square.on.square", title: L10n.hideTopPicks, isOn: $settings.hideTopPicks)
        case .hideHomeMoods:
            SettingsToggleRow(symbol: "theatermasks", title: L10n.hideHomeMoods, isOn: $settings.hideHomeMoods)
        case .hideHomeVideos:
            SettingsToggleRow(symbol: "play.slash", title: L10n.hideHomeVideos,
                              subtitle: L10n.hideHomeVideosSubtitle, isOn: $settings.hideHomeVideos)
        case .hiddenSongs:
            let count = HiddenSongs.shared.entries.count + MutedArtistsStore.shared.artists.entries.count
            SettingsRow(symbol: "eye.slash", title: L10n.hiddenSongs,
                        subtitle: count == 0 ? L10n.hiddenSongsSubtitle : L10n.hiddenSongsCount(count)) {
                showingHiddenSongs = true
            }
        case .musicVideoQuality:
            SettingsRow(symbol: "play.rectangle", title: L10n.videoQuality,
                        value: settings.musicVideoQuality.settingsLabel) { pickingVideoQuality = true }
        case .downloadLikedSongs:
            SettingsToggleRow(symbol: "heart.circle", title: L10n.downloadLikedSongs,
                              subtitle: L10n.downloadLikedSongsSubtitle, isOn: $settings.downloadLikedSongs)
        case .syncDownloadedPlaylists:
            SettingsToggleRow(symbol: "arrow.triangle.2.circlepath", title: L10n.syncDownloadedPlaylists,
                              subtitle: L10n.syncDownloadedPlaylistsSubtitle, isOn: $settings.syncDownloadedPlaylists)

        case .preferMusicOnly:
            SettingsToggleRow(symbol: "play.rectangle", title: L10n.preferMusicOnly,
                              subtitle: L10n.preferMusicOnlySubtitle, isOn: $settings.preferMusicOnly)
        case .loudnessNormalization:
            SettingsToggleRow(symbol: "speaker.wave.2.fill", title: L10n.loudnessNormalization,
                              subtitle: L10n.loudnessNormalizationSubtitle, isOn: $settings.loudnessNormalization)
        case .crossfade:
            SettingsSliderRow(symbol: "water.waves", title: L10n.crossfade, subtitle: L10n.crossfadeSubtitle,
                              value: settings.crossfadeSeconds == 0 ? L10n.off : L10n.secondsShort(settings.crossfadeSeconds),
                              sliderValue: Binding(get: { Double(settings.crossfadeSeconds) },
                                                   set: { settings.crossfadeSeconds = Int($0.rounded()) }),
                              range: Double(AppSettings.crossfadeRange.lowerBound)...Double(AppSettings.crossfadeRange.upperBound),
                              step: 1)
        case .automix:
            SettingsToggleRow(symbol: "sparkles", title: L10n.automix,
                              subtitle: settings.smartFadeEnabled ? L10n.automixEnabledSubtitle : L10n.automixDisabledSubtitle,
                              isOn: $settings.smartFadeEnabled)
        case .automixLyricSafe:
            // Off by default: the classic mix follows the beat alone and never moves a cue for
            // the words, which is what keeps it seamless.
            SettingsSubToggleRow(title: L10n.automixLyricSafe, subtitle: L10n.automixLyricSafeSubtitle,
                                 isOn: $settings.automixLyricSafe)
        case .automixSameAlbum:
            SettingsSubToggleRow(title: L10n.automixSameAlbum, subtitle: L10n.automixSameAlbumSubtitle,
                                 isOn: $settings.automixSameAlbum)
        case .automixNewerPlanner:
            SettingsSubToggleRow(title: L10n.automixNewerPlanner, subtitle: L10n.automixNewerPlannerSubtitle,
                                 isOn: $settings.automixNewerPlanner)
        case .automixMixBars:
            SettingsRow(title: L10n.automixMixBars, subtitle: L10n.automixMixBarsSubtitle,
                        value: Self.mixBarsLabel(settings.automixMixBars)) { pickingAutomixMixBars = true }
                .padding(.leading, SettingsMetrics.textInset)
                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 10, trailing: 16))
        case .automixPerformance:
            SettingsRow(symbol: "slider.horizontal.3", title: L10n.automixPerformance,
                        subtitle: L10n.automixPerformanceSubtitle,
                        value: settings.automixPerformanceMode.settingsLabel) { pickingAutomixPerformance = true }
        case .skipSilence:
            // Android explains that silence skipping does nothing on its float output branch; on
            // iOS the detector runs in the app's own tap, so the plain subtitle is always true.
            SettingsToggleRow(symbol: "speaker.slash.fill", title: L10n.skipSilence,
                              subtitle: L10n.skipSilenceSubtitle, isOn: $settings.skipSilence)
        case .sleepTimerFadeOut:
            SettingsToggleRow(symbol: "moon.zzz.fill", title: L10n.sleepTimerFadeOut,
                              subtitle: L10n.sleepTimerFadeOutSubtitle, isOn: $settings.sleepTimerFadeOut)
        case .resumeInCar:
            SettingsToggleRow(symbol: "car.fill", title: L10n.resumeInCar,
                              subtitle: L10n.resumeInCarSubtitle, isOn: $settings.resumeInCar)
        case .spatialAudio:
            // Held off for the length of an Atmos track (the object mix is spatialized already);
            // said on the row because the switch stays where the listener left it.
            // What the switch is (the app's own stereo widening, not iOS's head-tracked Spatial
            // Audio) and when it helps, with a word about the headphones in hand.
            let systemSpatial = AudioOutputStatus.shared.current.systemSpatialAudioEnabled
            SettingsToggleRow(symbol: "dot.radiowaves.left.and.right", title: L10n.spatialAudio,
                              subtitle: player.signalPath == .spatialPassthrough ? L10n.spatialAudioAtmosSubtitle : L10n.spatialAudioExplained,
                              badge: systemSpatial ? L10n.spatialAudioSystemOn : nil,
                              isOn: $settings.spatialAudio)
        case .equalizer:
            SettingsRow(symbol: "slider.vertical.3", title: L10n.equalizer, subtitle: L10n.equalizerSubtitle) {
                router.open(.equalizer)
            }
        case .karaokeSeparation:
            // Off by default: the slider works without it (the instant estimate), and the model
            // costs CPU while the slider is off centre.
            SettingsToggleRow(symbol: "music.mic", title: L10n.karaokeSeparation,
                              subtitle: L10n.karaokeSeparationSubtitle, isOn: $settings.karaokeSeparation)
        case .karaokeHighQuality:
            // Never fetched by itself: the row asks first, says how much, and deletes it again.
            SettingsRow(title: L10n.karaokeHighQuality, subtitle: L10n.karaokeHighQualitySubtitle,
                        value: karaokeModelValue) { askingAboutKaraokeModel = true }
                .padding(.leading, SettingsMetrics.textInset)
                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 10, trailing: 16))

        case .tabLayout:
            SettingsRow(symbol: "square.grid.3x1.below.line.grid.1x2", title: L10n.layoutTitle, subtitle: L10n.layoutSubtitle) {
                editingLayout = true
            }
        case .playlistSidebar:
            SettingsToggleRow(symbol: "sidebar.left", title: L10n.playlistSidebar,
                              subtitle: L10n.playlistSidebarSubtitle, isOn: $playlistSidebar)
        case .accentPalette:
            SettingsRow(symbol: "paintpalette", title: L10n.colorPalette,
                        subtitle: AccentPalette(setting: settings.accentPalette).label) {
                pickingPalette = true
            }
        case .theme:
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: SettingsMetrics.iconGap) {
                    SettingsIcon(symbol: "circle.lefthalf.filled")
                    Text(L10n.theme)
                        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
                    Spacer(minLength: 0)
                    SettingsInfoAccessory(title: L10n.theme)
                }
                Picker(L10n.theme, selection: $settings.themeMode) {
                    ForEach(ThemeMode.allCases) { mode in
                        Text(mode.settingsLabel).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .sensoryFeedback(.selection, trigger: settings.themeMode)
            }
            .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 14, trailing: 16))
        case .pureBlack:
            SettingsToggleRow(symbol: "moon.fill", title: L10n.pureBlack,
                              subtitle: L10n.pureBlackSubtitle, isOn: $settings.pureBlack)
        case .pureBlackPlayer:
            SettingsToggleRow(symbol: "play.rectangle.fill", title: L10n.pureBlackPlayer,
                              subtitle: L10n.pureBlackPlayerSubtitle, isOn: $settings.pureBlackPlayer)
        case .reduceAnimation:
            SettingsToggleRow(symbol: "circle.dashed", title: L10n.reduceAnimation,
                              subtitle: L10n.reduceAnimationSubtitle, isOn: $settings.reduceAnimation)
        case .reduceDynamicBlur:
            SettingsToggleRow(symbol: "drop.halffull", title: L10n.reduceDynamicBlur,
                              subtitle: L10n.reduceDynamicBlurSubtitle, isOn: $settings.reduceDynamicBlur)
        case .artworkGlow:
            SettingsToggleRow(symbol: "rays", title: L10n.artworkGlow,
                              subtitle: L10n.artworkGlowSubtitle, isOn: $settings.artworkGlow)
        case .tintedMiniPlayer:
            SettingsToggleRow(symbol: "paintpalette", title: L10n.tintedMiniPlayer,
                              subtitle: L10n.tintedMiniPlayerSubtitle, isOn: $settings.tintedMiniPlayer)
        case .fullScreenCoverArt:
            // Android hides this where its player can't fill the window; the iOS player always
            // does (a full-screen cover on iPhone and iPad), so the row is always here.
            SettingsToggleRow(symbol: "arrow.up.left.and.arrow.down.right", title: L10n.fullScreenCoverArt,
                              subtitle: L10n.fullScreenCoverArtSubtitle, isOn: $settings.fullBleedArtwork)
        case .showTotalDuration:
            SettingsToggleRow(symbol: "clock", title: L10n.showTotalDuration,
                              subtitle: L10n.showTotalDurationSubtitle, isOn: $settings.showTotalDuration)
        case .playerTheme:
            SettingsRow(symbol: "circle.hexagongrid.fill", title: L10n.playerTheme,
                        subtitle: settings.playerTheme.settingsDetail,
                        value: settings.playerTheme.settingsLabel) { pickingPlayerTheme = true }
        case .audioFirst:
            SettingsToggleRow(symbol: "waveform.badge.exclamationmark", title: L10n.audioFirst,
                              subtitle: L10n.audioFirstSubtitle, isOn: $settings.audioFirst)
        case .animatedCoverArt:
            SettingsToggleRow(symbol: "play.square.stack", title: L10n.animatedCoverArt,
                              subtitle: L10n.animatedCoverArtSubtitle, isOn: $settings.animatedCanvas)
        case .animatedCoverCellular:
            SettingsSubToggleRow(title: L10n.animatedCoverCellular, isOn: $settings.canvasOverCellular)
        case .spotifyCanvas:
            Button { openingSpotifyCanvas = true } label: {
                HStack {
                    Text(L10n.integrateSpotifyCanvas).foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
                    Spacer()
                    SettingsInfoAccessory(title: L10n.integrateSpotifyCanvas)
                    SettingsChevron()
                }
                .padding(.leading, SettingsMetrics.textInset)
                .contentShape(Rectangle())
            }
            .buttonStyle(SettingsRowButtonStyle())
            .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 10, trailing: 16))
        case .syncedLyrics:
            SettingsToggleRow(symbol: "text.alignleft", title: L10n.syncedLyrics,
                              subtitle: L10n.syncedLyricsSubtitle, isOn: $settings.syncedLyrics)
        case .hideLyricsPreview:
            SettingsToggleRow(symbol: "eye.slash", title: L10n.hideLyricsPreview,
                              subtitle: L10n.hideLyricsPreviewSubtitle, isOn: $settings.hideLyricsPreview)
        case .keepLyricsControls:
            SettingsToggleRow(symbol: "playpause", title: L10n.keepLyricsControls,
                              subtitle: L10n.keepLyricsControlsSubtitle, isOn: $settings.keepLyricsControls)
        case .disableSpotifyCanvas:
            SettingsToggleRow(symbol: "nosign", title: L10n.disableSpotifyCanvas,
                              subtitle: L10n.disableSpotifyCanvasSubtitle, isOn: $settings.disableSpotifyCanvas)
        case .lyricsBlur:
            SettingsToggleRow(symbol: "aqi.medium", title: L10n.blurUnfocusedLyrics,
                              subtitle: L10n.blurUnfocusedLyricsSubtitle, isOn: $settings.lyricsBlur)
        case .lyricsSources:
            let names = LyricsSource.offered.filter { settings.lyricsSources.contains($0) }.map(\.label)
            SettingsRow(symbol: "globe", title: L10n.lyricsSources,
                        subtitle: names.isEmpty ? L10n.noLyricsSourcesEnabled : names.joined(separator: ", ")) {
                router.present(.lyricsSources)
            }
        case .translationLanguage:
            SettingsRow(symbol: "character.bubble", title: L10n.translationLanguage,
                        subtitle: settings.translationLanguage.isEmpty
                            ? L10n.translationLanguageSubtitle
                            : TranslationLanguage.displayName(for: settings.translationLanguage, in: LanguageBundle.locale)) {
                router.present(.translationLanguage)
            }

        case .songCacheLimit:
            // Read straight off the setting (as Android's slider is), so a restored backup or any
            // other writer moves the slider too.
            let mb = SongCacheLimit.megabytes(ofBytes: settings.audioCacheLimitBytes)
            SettingsSliderRow(symbol: "internaldrive", title: L10n.songCacheLimit,
                              subtitle: SongCacheLimit.subtitle(megabytes: mb),
                              value: SongCacheLimit.format(megabytes: mb),
                              sliderValue: Binding(get: { Double(SongCacheLimit.megabytes(ofBytes: settings.audioCacheLimitBytes)) },
                                                   set: { settings.audioCacheLimitBytes = SongCacheLimit.bytes(ofMegabytes: Int($0.rounded())) }),
                              range: Double(SongCacheLimit.minMB)...Double(SongCacheLimit.maxMB),
                              step: Double(SongCacheLimit.stepMB))
        case .clearSongCache:
            SettingsRow(symbol: "trash", title: L10n.clearSongCache,
                        subtitle: Self.cacheSubtitle(L10n.clearSongCacheSubtitle, bytes: songCacheBytes)) {
                Task {
                    let freed = await SettingsStorage.clearSongCache(app.audioCache)
                    player.notice = QueueNotice(message: L10n.songCacheClearedFreed(Self.byteText(freed)), symbol: "trash")
                    await measureCaches()
                }
            }
        case .clearImageCache:
            SettingsRow(symbol: "trash", title: L10n.clearImageCache,
                        subtitle: Self.cacheSubtitle(L10n.clearImageCacheSubtitle, bytes: imageCacheBytes)) {
                Task {
                    let freed = await SettingsStorage.clearImageCache(ArtworkImageCache.shared)
                    player.notice = QueueNotice(message: L10n.imageCacheClearedFreed(Self.byteText(freed)), symbol: "trash")
                    await measureCaches()
                }
            }

        case .replay:
            SettingsRow(symbol: "chart.bar.fill", title: L10n.replay, subtitle: L10n.replaySubtitle) {
                router.open(.replay)
            }
        case .workOutGenres:
            SettingsToggleRow(symbol: "tag.fill", title: L10n.workOutGenres,
                              subtitle: !settings.replayGenres ? L10n.replayGenresDisabledSubtitle
                                  : settings.lastfmApiKey.isEmpty ? L10n.replayGenresMusicbrainzOnly : L10n.replayGenresBothSources,
                              isOn: $settings.replayGenres)
        case .exportData:
            SettingsRow(symbol: "square.and.arrow.up", title: L10n.exportData,
                        subtitle: exportStatus ?? L10n.exportDataSubtitle) { startExport() }
        case .importData:
            SettingsRow(symbol: "square.and.arrow.down", title: L10n.importData,
                        subtitle: importStatus ?? L10n.importDataSubtitle) { confirmImport = true }
        case .profileSync:
            SettingsRow(symbol: "checkmark.icloud", title: L10n.profileSync, subtitle: L10n.profileSyncSubtitle,
                        value: app.profileSync.status == .connected ? L10n.connected
                            : app.profileSync.status == .needsReconnect ? L10n.profileSyncReconnect : nil) {
                router.present(.profileSync)
            }
        case .settingsSync:
            SettingsToggleRow(symbol: "arrow.triangle.2.circlepath", title: L10n.settingsSync,
                              subtitle: L10n.settingsSyncSubtitle, isOn: $settings.settingsSync)
        case .listeningQuiz:
            SettingsRow(symbol: "wand.and.stars", title: L10n.listeningQuizRedo,
                        subtitle: L10n.listeningQuizRedoSubtitle) { router.present(.listeningQuiz) }

        case .playNextOnSwipe:
            SettingsToggleRow(symbol: "text.line.first.and.arrowtriangle.forward", title: L10n.playNextOnSwipe,
                              subtitle: settings.swipeToPlayNext ? L10n.swipePlaysNext : L10n.swipeAddsToQueue,
                              isOn: $settings.swipeToPlayNext)
        case .dontRepeatSongs:
            SettingsToggleRow(symbol: "clock.arrow.circlepath", title: L10n.dontRepeatSongs,
                              subtitle: L10n.dontRepeatSongsSubtitle, isOn: $settings.dontRepeatSuggestions)
        case .queueNoDuplicates:
            SettingsToggleRow(symbol: "square.stack.3d.up.slash", title: L10n.queueNoDuplicates,
                              subtitle: L10n.queueNoDuplicatesSubtitle, isOn: $settings.queueNoDuplicates)
        case .shuffleLibraryWhenEmpty:
            SettingsToggleRow(symbol: "shuffle", title: L10n.shuffleLibraryWhenEmpty,
                              subtitle: L10n.shuffleLibraryWhenEmptySubtitle, isOn: $settings.shuffleLibraryWhenEmpty)
        case .hideVolumeBar:
            SettingsToggleRow(symbol: "speaker.slash", title: L10n.hideVolumeBar,
                              subtitle: L10n.hideVolumeBarSubtitle, isOn: $settings.hideVolumeBar)
        case .showQueueHistory:
            SettingsToggleRow(symbol: "clock.arrow.circlepath", title: L10n.showQueueHistory,
                              subtitle: L10n.showQueueHistorySubtitle, isOn: $settings.showQueueHistory)
        case .hideSongStatus:
            SettingsToggleRow(symbol: "eye.slash", title: L10n.hideSongStatus,
                              subtitle: L10n.hideSongStatusSubtitle, isOn: $settings.hideSongStatus)

        case .appLanguage:
            SettingsRow(symbol: "globe", title: L10n.appLanguage, subtitle: AppLanguage.current().name()) {
                pickingLanguage = true
            }

        case .smartVersionAlignment:
            SettingsToggleRow(symbol: "waveform", title: L10n.smartVersionAlignment,
                              subtitle: L10n.smartVersionAlignmentSubtitle, isOn: $settings.smartVersionAlignment)
        case .showBestPart:
            SettingsToggleRow(symbol: "music.note", title: L10n.showBestPart,
                              subtitle: L10n.showBestPartSubtitle, isOn: $settings.showBestPart)
        case .showNerdStats:
            SettingsToggleRow(symbol: "chart.bar.xaxis", title: L10n.showNerdStats,
                              subtitle: L10n.showNerdStatsSubtitle, isOn: $settings.showNerdStats)
        case .keepDiagnosticLog:
            SettingsToggleRow(symbol: "doc.text", title: L10n.keepDiagnosticLog,
                              subtitle: L10n.keepDiagnosticLogSubtitle, isOn: $settings.keepDiagnosticLog)
        case .shareDiagnosticLog:
            // Turning the log on writes its first line at once, so the file is there to share even
            // when this row was drawn before it. It is copied under a name saying which IPA, which
            // signature and when (bitchord_full_Enterprise_2026-12-12_16-43.log) only once the
            // share is picked.
            let log = SharedDiagnosticLog()
            ShareLink(item: log, preview: SharePreview(log.previewName)) {
                SettingsRow(symbol: "square.and.arrow.up", title: L10n.shareDiagnosticLog,
                            subtitle: L10n.shareDiagnosticLogSubtitle)
            }
            .buttonStyle(SettingsRowButtonStyle())
        case .appIcon:
            AppIconPickerRow()
        }
    }

    private func startExport() {
        do {
            let (data, months) = try backup.export()
            exportDocument = SettingsBackupDocument(data: data)
            exportMonths = months
            showExporter = true
        } catch {
            exportStatus = SettingsBackup.exportStatus(.failure(error))
        }
    }

    // MARK: - Sheets

    private func qualitySheet(_ target: QualityTarget) -> some View {
        let selected = target == .wifi ? settings.audioQualityWifi : settings.audioQualityCellular
        // Best first — the option most people want shouldn't be last.
        return SettingsChoiceSheet(
            symbol: target.symbol,
            title: L10n.audioQuality,
            subtitle: L10n.audioQualityConnection(target.title.lowercased(with: LanguageBundle.locale)),
            options: AudioQuality.allCases.reversed().map {
                SettingsChoice(value: $0, label: $0.settingsLabel, detail: $0.settingsDetail)
            },
            selected: selected
        ) { quality in
            // Writes the one ceiling being edited and nothing else: which sources a rung consults
            // is read per stream off the connection in force (AudioQuality.permits).
            switch target {
            case .wifi: settings.audioQualityWifi = quality
            case .cellular: settings.audioQualityCellular = quality
            }
        }
    }

    /// What the adaptive row does, and what the connection in hand measures now.
    private var adaptiveQualitySubtitle: String {
        guard settings.adaptiveQuality, let kbps = app.qualityCeiling.adaptiveReading.kbps else { return L10n.adaptiveQualitySubtitle }
        return L10n.adaptiveQualityMeasured(L10n.adaptiveQualitySubtitle, Self.speedText(kbps))
    }

    /// "Limited to High" while the connection holds streams below the quality chosen for it.
    private var adaptiveQualityBadge: String? {
        guard settings.adaptiveQuality, let cap = app.qualityCeiling.adaptiveReading.cap else { return nil }
        let chosen = metered == true ? settings.audioQualityCellular : settings.audioQualityWifi
        guard AdaptiveQuality.lower(chosen, cap) != chosen else { return nil }
        return L10n.adaptiveQualityLimited(cap.settingsLabel)
    }

    /// What the song and image caches hold on disk, read away from the main thread (the image
    /// half lists every file).
    private func measureCaches() async {
        if let cache = app.audioCache { songCacheBytes = await cache.usage().diskBytes }
        imageCacheBytes = await Task.detached(priority: .utility) { ArtworkImageCache.shared.diskUsage() }.value
    }

    /// "312 MB" for a byte count.
    nonisolated static func byteText(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(bytes, 0), countStyle: .file)
    }

    /// A clear row's subtitle with what the cache holds now, once that is known.
    static func cacheSubtitle(_ base: String, bytes: Int64?) -> String {
        guard let bytes else { return base }
        return "\(base) · \(L10n.cacheInUse(byteText(bytes)))"
    }

    /// 850 kbit/s, 4.2 Mbit/s, 45 Mbit/s.
    nonisolated static func speedText(_ kbps: Double) -> String {
        if kbps >= 10_000 { return String(format: "%.0f Mbit/s", kbps / 1_000) }
        if kbps >= 1_000 { return String(format: "%.1f Mbit/s", kbps / 1_000) }
        return String(format: "%.0f kbit/s", kbps)
    }

    private var downloadQualitySheet: some View {
        // Priced per track rather than per hour: a download is paid for once.
        SettingsChoiceSheet(
            symbol: "arrow.down.circle",
            title: L10n.downloadQuality,
            subtitle: L10n.downloadQualityDialogSubtitle,
            options: DownloadQuality.allCases.reversed().map {
                SettingsChoice(value: $0, label: $0.settingsLabel, detail: L10n.qualityPerTrack($0.detail, $0.perTrack))
            },
            selected: settings.downloadQuality
        ) { settings.downloadQuality = $0 }
    }

    private var directSourceStreamSheet: some View {
        SettingsChoiceSheet(
            symbol: "arrow.triangle.branch",
            title: L10n.directSourceStream,
            subtitle: L10n.directSourceStreamSubtitle,
            options: DirectSourceStream.allCases.map {
                SettingsChoice(value: $0, label: $0.settingsLabel, detail: $0.settingsDetail)
            },
            selected: settings.directSourceStream
        ) { settings.directSourceStream = $0 }
    }

    private var playerThemeSheet: some View {
        SettingsChoiceSheet(
            symbol: "circle.hexagongrid.fill",
            title: L10n.playerTheme,
            subtitle: nil,
            options: PlayerTheme.allCases.map {
                SettingsChoice(value: $0, label: $0.settingsLabel, detail: $0.settingsDetail)
            },
            selected: settings.playerTheme
        ) { settings.playerTheme = $0 }
    }

    private var automixPerformanceSheet: some View {
        SettingsChoiceSheet(
            symbol: "slider.horizontal.3",
            title: L10n.automixPerformance,
            subtitle: L10n.automixPerformanceWarning,
            options: AutomixPerformanceMode.allCases.map {
                SettingsChoice(value: $0, label: $0.settingsLabel, detail: $0.settingsDetail)
            },
            selected: settings.automixPerformanceMode
        ) { settings.automixPerformanceMode = $0 }
    }

    private var automixMixBarsSheet: some View {
        SettingsChoiceSheet(
            symbol: "timer",
            title: L10n.automixMixBars,
            subtitle: L10n.automixMixBarsFooter,
            options: AppSettings.automixMixBarsChoices.map {
                SettingsChoice(value: $0, label: Self.mixBarsLabel($0),
                               detail: $0 == 4 ? L10n.automixMixBars4Detail : L10n.automixMixBars8Detail)
            },
            selected: settings.automixMixBars
        ) { settings.automixMixBars = $0 }
    }

    private static func mixBarsLabel(_ bars: Int) -> String { bars == 4 ? L10n.automixMixBars4 : L10n.automixMixBars8 }
}

/// Which ceiling the open quality sheet is editing.
enum QualityTarget: String, Identifiable {
    case wifi, cellular
    var id: String { rawValue }

    var symbol: String { self == .wifi ? "wifi" : "antenna.radiowaves.left.and.right" }
    var title: String { self == .wifi ? L10n.wifi : L10n.mobileData }
}

// MARK: - Localized labels

extension AudioQuality {
    var settingsLabel: String {
        switch self {
        case .low: return L10n.low
        case .medium: return L10n.medium
        case .high: return L10n.high
        case .lossless: return L10n.lossless
        }
    }

    /// What the rung plays and from where, then what an hour of it weighs.
    var settingsDetail: String {
        switch self {
        case .low: return L10n.audioQualityLowDetail
        case .medium: return L10n.audioQualityMediumDetail
        case .high: return L10n.audioQualityHighDetail
        case .lossless: return L10n.audioQualityLosslessDetail
        }
    }
}

extension DownloadQuality {
    var settingsLabel: String {
        switch self {
        case .standard: return L10n.standard
        case .high: return L10n.high
        case .lossless: return L10n.lossless
        }
    }
}

extension ThemeMode {
    var settingsLabel: String {
        switch self {
        case .system: return L10n.system
        case .light: return L10n.light
        case .dark: return L10n.dark
        }
    }
}

extension DirectSourceStream {
    var settingsLabel: String {
        switch self {
        case .off: return L10n.off
        case .queueOnly: return L10n.directSourceStreamQueueOnly
        case .always: return L10n.directSourceStreamAlways
        }
    }

    var settingsDetail: String {
        switch self {
        case .off: return L10n.directSourceStreamOffSubtitle
        case .queueOnly: return L10n.directSourceStreamQueueOnlySubtitle
        case .always: return L10n.directSourceStreamAlwaysSubtitle
        }
    }
}

extension PlayerTheme {
    var settingsLabel: String {
        switch self {
        case .default: return L10n.playerThemeDefault
        case .legacy: return L10n.playerThemeLegacy
        case .simple: return L10n.playerThemeSimple
        }
    }

    var settingsDetail: String {
        switch self {
        case .default: return L10n.playerThemeDefaultSubtitle
        case .legacy: return L10n.playerThemeLegacySubtitle
        case .simple: return L10n.playerThemeSimpleSubtitle
        }
    }
}

extension AutomixPerformanceMode {
    var settingsLabel: String {
        switch self {
        case .automatic: return L10n.automixModeAutomatic
        case .efficient: return L10n.automixModeEfficient
        case .balanced: return L10n.automixModeBalanced
        case .performance: return L10n.automixModePerformance
        }
    }

    var settingsDetail: String {
        switch self {
        case .automatic: return L10n.automixModeAutomaticSubtitle
        case .efficient: return L10n.automixModeEfficientSubtitle
        case .balanced: return L10n.automixModeBalancedSubtitle
        case .performance: return L10n.automixModePerformanceSubtitle
        }
    }
}

// MARK: - Colophon

/// "BitChord 2.0  GitHub  Original author  Discord  Website" and where the music comes from, centred
/// under the last group.
private struct SettingsColophon: View {
    var body: some View {
        Text(Self.text)
            .font(.caption2)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .tint(Color.accentColor)
    }

    private static var text: AttributedString {
        let links: [(String, String)] = [
            ("GitHub", "https://github.com/TeamBitChord/BitChord"),
            (L10n.colophonAuthor, "https://github.com/kushagrasinghx"),
            ("Discord", "https://discord.gg/pDdKfrdHY6"),
            (L10n.colophonWebsite, "https://bitchord.kushagrasingh.in/"),
        ]
        var result = AttributedString("BitChord \(SettingsBackup.exactVersion)")
        for (label, url) in links {
            result += AttributedString("  ")
            var link = AttributedString(label)
            link.link = URL(string: url)
            link.underlineStyle = .single
            result += link
        }
        result += AttributedString("\n" + L10n.colophonBackend)
        return result
    }
}

extension MusicVideoQuality {
    /// "Off", "Auto", or the height ("720p").
    var settingsLabel: String {
        switch self {
        case .off: return L10n.off
        case .auto: return L10n.videoQualityAuto
        default: return "\(rawValue)p"
        }
    }
}

/// The diagnostic log as the share sheet hands it over: one file under its descriptive name
/// (``DiagnosticLog/shareableCopy(profile:at:)``), made when the receiving app asks for it.
struct SharedDiagnosticLog: Transferable {
    var previewName: String { InstallProfile.current.logFileName(at: Date()) }

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .plainText) { _ in
            SentTransferredFile(DiagnosticLog.shared.shareableCopy() ?? DiagnosticLog.shared.fileURL)
        }
    }
}

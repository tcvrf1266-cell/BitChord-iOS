import BitChordCore
import Downloads
import InnerTube
import OSLog
import Playback
import PlaybackPolicy
import SwiftUI
import Theming
import UniformTypeIdentifiers

private let songMenuQualityLog = Logger(subsystem: "com.music.bitchord", category: "DownloadQuality")

/// The song menu (ports ui/components/SongActionsSheet.kt, with the callbacks MainActivity.kt wires
/// into it).
///
/// Painted in the track's own colours, in groups with a line between them. From the top: the track;
/// the player's version rows (revert / upgrade quality, song ↔ video — only for the playing track
/// opened from the player); play next, add to queue and start radio; keeping it — the account rows
/// (like, dislike, add to playlist, remove from this playlist on an editable playlist page), hidden
/// signed out and for a file on the device, which has no YouTube identity to rate, the download row
/// carrying the download's whole life, and the pin on Home, which needs no account; open album and
/// open artist when the track knows them (resolved on the fly from the player), and share; the
/// player's sleep timer, speed and lyrics offset; audio quality, song info, remove from history and
/// hide; and the player's problem and copy-log rows.
struct SongActionsSheet: View {
    let song: Song

    @Environment(AppModel.self) private var model
    @Environment(PlayerController.self) private var player
    @Environment(\.dismiss) private var dismiss
    @State private var pickingSleepTimer = false
    @State private var pickingSpeed = false
    @State private var showingSongInfo = false
    @State private var viewingAudioQuality = false
    @State private var audioSpecs: DownloadedAudioSpecs?
    @State private var links: Song?
    @State private var resolvingLinks = false
    /// The artists to choose from, once a joint credit has been looked up.
    @State private var artistChoices: [ArtistLink] = []
    @State private var resolvingArtists = false
    @State private var visible = true

    private var localAudioURL: URL? {
        model.downloadLibrary.savedFileURL(for: song.videoId)
            ?? song.localPath.map { URL(fileURLWithPath: $0) }
            ?? song.localUri.flatMap(URL.init(string:)).flatMap { $0.isFileURL ? $0 : nil }
    }

    private var hasAudioQualityInfo: Bool {
        localAudioURL != nil
            || !(song.downloadFormat ?? "").isEmpty
            || song.localUri != nil
            || model.downloadLibrary.records[song.videoId] != nil
    }

    private var resolvedAudioSpecs: DownloadedAudioSpecs? {
        if let audioSpecs { return audioSpecs }
        guard hasAudioQualityInfo else { return nil }
        return DownloadedAudioSpecs.fallback(for: song, fileURL: localAudioURL)
    }

    private var audioSourceLabel: String? {
        if let record = model.downloadLibrary.records[song.videoId] {
            return record.origin == .download ? L10n.qualitySourceDownload : L10n.qualitySourceImport
        }
        if song.localPath != nil || song.localUri != nil {
            return L10n.qualitySourceLocal
        }
        return nil
    }

    @MainActor
    private func loadAudioQualityIfAvailable() async {
        do {
            try Task.checkCancellation()
            guard hasAudioQualityInfo else {
                audioSpecs = nil
                return
            }
            let inspected = await DownloadedAudioInspector.shared.inspect(song, fileURL: localAudioURL)
            guard !Task.isCancelled else { return }
            audioSpecs = inspected
        } catch is CancellationError {
            return
        } catch {
            songMenuQualityLog.error("Failed inspecting song menu quality for \(song.videoId, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    private var store: CollectionsStore { CollectionsStore.shared(for: model) }

    /// "Opened from the player": the player is up and this is its track. Only that copy of the menu
    /// carries the player's rows (sleep timer, lyrics offset, versions, the log).
    private var fromPlayer: Bool {
        model.router.nowPlaying.isPresented && player.currentSong?.videoId == song.videoId
    }

    /// A local file or a finished download has no YouTube identity to rate, save, fetch again or
    /// share a link for.
    private var isOffline: Bool { song.localUri != nil }

    private var albumId: String? { nonEmpty(song.albumId) ?? nonEmpty(links?.albumId) }
    private var artistId: String? { nonEmpty(song.artistId) ?? nonEmpty(links?.artistId) }

    var body: some View {
        ArtworkPaletteReader(artwork: song.thumbnailUrl, artPixels: ArtworkSize.row) { palette in
            ScrollView {
                VStack(spacing: 0) {
                    if pickingSleepTimer {
                        SleepTimerPicker(accent: palette.accentColor, divider: palette.dividerColor) { pickingSleepTimer = false }
                    } else if pickingSpeed {
                        PlaybackSpeedPicker(accent: palette.accentColor, divider: palette.dividerColor) { pickingSpeed = false }
                    } else if !artistChoices.isEmpty {
                        SheetPanelHeader(title: L10n.openArtist, subtitle: song.title) { artistChoices = [] }
                        SheetDivider(color: palette.dividerColor)
                        ForEach(artistChoices, id: \.browseId) { artist in
                            SheetActionRow(symbol: "person", label: artist.name, accent: palette.accentColor,
                                           identifier: "songActions.artist.\(artist.browseId)") {
                                openArtist(artist.browseId, name: artist.name)
                            }
                        }
                    } else if showingSongInfo {
                        SongInfoPanel(song: song, palette: palette) { showingSongInfo = false }
                    } else if viewingAudioQuality, let specs = resolvedAudioSpecs {
                        AudioQualityPanel(
                            specs: specs,
                            sourceLabel: audioSourceLabel,
                            labelColor: palette.onBackgroundVariantColor,
                            valueColor: palette.onBackgroundColor,
                            dividerColor: palette.dividerColor
                        ) {
                            withAnimation(.snappy(duration: 0.25)) {
                                viewingAudioQuality = false
                            }
                        }
                    } else {
                        rows(palette: palette)
                    }
                }
                .padding(.top, 12)
                .padding(.bottom, 24)
            }
            .scrollBounceBehavior(.basedOnSize)
            .presentationBackground { TintedSheetBackground(artwork: song.thumbnailUrl, palette: palette) }
            .presentationDragIndicator(.visible)
            .tint(palette.accentColor)
        }
        .task(id: song.videoId) {
            // The rating the menu shows is refreshed from YouTube as it opens.
            await store.loadSongMenu(song.videoId)
        }
        .task(id: song.videoId) { await resolveLinksIfNeeded() }
        .task(id: "\(song.videoId)|\(song.localPath ?? "")|\(song.downloadFormat ?? "")") {
            await loadAudioQualityIfAvailable()
        }
        .onDisappear {
            visible = false
            // A failure is worth stating once, not again next week.
            if case .failed = store.service.downloadState(song.videoId) { store.service.dismissDownloadFailure(song.videoId) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sheet.songActions")
        .inAppLayoutDirection()
    }

    @ViewBuilder
    private func rows(palette: ArtworkPalette) -> some View {
        SheetTrackHeader(song: song, subtitleColor: palette.onBackgroundVariantColor)
        SheetDivider(color: palette.dividerColor)

        versionRows(palette: palette)

        // What is asked of a song most, first (Android opens with the rating); then keeping it, where it comes from, and at the foot what is rarely needed.
        SheetActionRow(symbol: AppSymbol.playNext, label: L10n.playNext, accent: palette.accentColor, identifier: "songActions.playNext") {
            close()
            player.playNext([song])
        }
        SheetActionRow(symbol: AppSymbol.addToQueue, label: L10n.addToQueue, accent: palette.accentColor, identifier: "songActions.addToQueue") {
            close()
            player.addToQueue([song])
        }
        SheetActionRow(symbol: AppSymbol.radio, label: L10n.startRadio, accent: palette.accentColor, identifier: "songActions.radio") {
            close()
            Task { await player.startRadio(from: song) }
        }
        if keepsSomething { SheetDivider(color: palette.dividerColor, vertical: 6) }
        if store.service.isSignedIn && !isOffline {
            let status = player.likeStatus(of: song)
            let liked = status == .like
            let disliked = status == .dislike
            SheetActionRow(symbol: liked ? AppSymbol.heartFilled : AppSymbol.heart, label: liked ? L10n.removeFromLiked : L10n.like,
                           tint: liked ? palette.accentColor : nil, accent: palette.accentColor, identifier: "songActions.like") {
                // The sheet stays up for a rating: it shows the new state in place.
                Haptics.shared.play(liked ? .toggleOff : .toggleOn)
                let next = player.toggleLike(song)
                Task { await store.ratingChanged(song.videoId, from: status, to: next) }
            }
            SheetActionRow(symbol: disliked ? AppSymbol.dislikeFilled : AppSymbol.dislike,
                           label: disliked ? L10n.undoDislike : L10n.dislike,
                           tint: disliked ? palette.accentColor : nil, accent: palette.accentColor, identifier: "songActions.dislike") {
                Haptics.shared.play(disliked ? .toggleOff : .toggleOn)
                // Disliking the song that is playing skips it (the player's DislikeSkipPolicy).
                let next = player.toggleDislike(song)
                Task { await store.ratingChanged(song.videoId, from: status, to: next) }
            }
            SheetActionRow(symbol: AppSymbol.playlistAdd, label: L10n.addToPlaylist, accent: palette.accentColor,
                           identifier: "songActions.addToPlaylist") {
                // The picker is the next step, replacing this sheet rather than stacking on it.
                model.router.present(.playlistPicker([song]))
            }
        }
        SongDownloadRow(song: song, isOffline: isOffline, accent: palette.accentColor)
        if !isOffline {
            // Songs and videos pin to the top of Home too, to play from there with one tap.
            let onHome = HomePins.shared.containsTrack(song.videoId)
            SheetActionRow(symbol: onHome ? "pin.slash" : AppSymbol.pin, label: onHome ? L10n.unpinFromHome : L10n.pinToHome,
                           accent: palette.accentColor, identifier: "songActions.pinHome") {
                if HomePins.shared.toggle(track: song) {
                    player.notice = QueueNotice(message: onHome ? L10n.removedFromHome : L10n.pinnedToHome, symbol: AppSymbol.pin)
                } else {
                    player.notice = QueueNotice(message: L10n.homePinLimit(HomePins.limit), symbol: AppSymbol.pin)
                }
                close()
            }
        }
        if store.service.isSignedIn && !isOffline {
            if let editable = editablePlaylist {
                SheetActionRow(symbol: "text.badge.minus", label: L10n.removeFromPlaylist, accent: palette.accentColor,
                               identifier: "songActions.removeFromPlaylist") {
                    close()
                    Task { await store.removeFromPlaylist(editable.browseId, song: song) }
                }
            }
        }
        laterRows(palette: palette)
    }

    /// The second half of the menu, on its own so the compiler has less to weigh at once.
    @ViewBuilder
    private func laterRows(palette: ArtworkPalette) -> some View {
        if leadsSomewhere { SheetDivider(color: palette.dividerColor, vertical: 6) }
        if let albumId {
            SheetActionRow(symbol: AppSymbol.album, label: L10n.openAlbum, accent: palette.accentColor, identifier: "songActions.openAlbum") {
                // The track's cover stands in for the album's until the page loads its own.
                openPage(.album(browseId: albumId, seed: BrowseItem(browseId: albumId, title: song.albumName ?? song.title,
                                                                     subtitle: song.artist, thumbnailUrl: song.thumbnailUrl, type: .album)))
            }
        } else if resolvingLinks {
            loadingRow(symbol: AppSymbol.album, label: L10n.openAlbum, palette: palette)
        }
        if resolvingArtists {
            loadingRow(symbol: "person", label: L10n.openArtist, palette: palette)
        } else if let artistId {
            SheetActionRow(symbol: "person", label: L10n.openArtist, accent: palette.accentColor, identifier: "songActions.openArtist") {
                chooseArtist(lead: artistId)
            }
        } else if resolvingLinks {
            loadingRow(symbol: "person", label: L10n.openArtist, palette: palette)
        }
        if !isOffline, !song.videoId.isEmpty, let url = DetailText.shareURL(videoId: song.videoId) {
            ShareLink(item: url, subject: Text(song.title)) {
                SheetActionRowLabel(symbol: AppSymbol.share, label: L10n.share, accent: palette.accentColor)
            }
            .buttonStyle(SheetRowButtonStyle())
            .accessibilityIdentifier("songActions.share")
        }
        if fromPlayer {
            SheetDivider(color: palette.dividerColor, vertical: 6)
            SheetActionRow(symbol: AppSymbol.sleepTimer, label: L10n.sleepTimer, value: sleepTimerStatus,
                           accent: palette.accentColor, identifier: "songActions.sleepTimer") {
                pickingSleepTimer = true
            }
            SheetActionRow(symbol: "gauge.with.dots.needle.50percent", label: L10n.playbackSpeed,
                           value: PlaybackSpeedPicker.label(for: player.settings.playbackSpeed),
                           accent: palette.accentColor, identifier: "songActions.playbackSpeed") {
                pickingSpeed = true
            }
            // Local files use the same lyric clock, so this sits outside the online-only rows.
            SheetActionRow(symbol: "slider.horizontal.3", label: L10n.lyricsOffset, accent: palette.accentColor,
                           identifier: "songActions.lyricsOffset") {
                model.router.present(.lyricsOffset)
            }
        }
        SheetDivider(color: palette.dividerColor, vertical: 6)
        if let specs = resolvedAudioSpecs {
            SheetActionRow(
                symbol: specs.tier.symbol,
                label: L10n.audioQuality,
                value: specs.shortBadge ?? specs.tier.shortLabel,
                accent: palette.accentColor,
                identifier: "songActions.audioQuality"
            ) {
                withAnimation(.snappy(duration: 0.25)) {
                    viewingAudioQuality = true
                }
            }
        }
        SheetActionRow(symbol: "info.circle", label: L10n.songInfo, accent: palette.accentColor, identifier: "songActions.songInfo") {
            showingSongInfo = true
        }
        // Android 1.9: only a history row carries the token (its own menu's DELETE item).
        if let token = song.feedbackToken, store.service.isSignedIn {
            SheetActionRow(symbol: AppSymbol.history, label: L10n.removeFromHistory, accent: palette.accentColor,
                           identifier: "songActions.removeFromHistory") {
                dismiss()
                let store = self.store
                Task { await store.removeFromHistory(song, token: token) }
            }
        }
        if !isOffline {
            // Out of Home, search and the radio's picks on this device (Settings → Hidden songs).
            SheetActionRow(symbol: "eye.slash", label: song.isVideo ? L10n.hideVideo : L10n.hideSong,
                           accent: palette.accentColor, identifier: "songActions.hide") {
                close()
                Haptics.shared.play(.select)
                HiddenSongs.shared.hide(song)
                player.notice = QueueNotice(message: song.isVideo ? L10n.videoHidden : L10n.songHidden, symbol: "eye.slash")
            }
            // Only out of what the app suggests, on every device of the profile (same list to undo).
            if let artist = nonEmpty(song.primaryArtist) {
                let muted = MutedArtistsStore.shared.artists.contains(name: artist, artistId: artistId)
                SheetActionRow(symbol: muted ? "person.crop.circle.badge.checkmark" : "person.crop.circle.badge.minus",
                               label: muted ? L10n.unmuteArtist : L10n.muteArtist,
                               accent: palette.accentColor, identifier: "songActions.muteArtist") {
                    close()
                    MutedArtistsStore.shared.toggle(name: artist, artistId: artistId, thumbnailUrl: nil, player: player)
                }
            }
        }
        if fromPlayer {
            SheetDivider(color: palette.dividerColor, vertical: 6)
            // Last, and only from the player: it is about the track playing now.
            SheetActionRow(symbol: "exclamationmark.bubble", label: L10n.markProblem, accent: palette.accentColor,
                           identifier: "songActions.markProblem") {
                let number = ProblemMarker.mark(from: "song menu")
                player.notice = QueueNotice(message: L10n.problemMarked(number), symbol: nil)
                close()
            }
            SheetActionRow(symbol: "ladybug", label: L10n.copyLog, accent: palette.accentColor, identifier: "songActions.copyLog") {
                let text = TrackLog.shared.forTrack(song)
                UIPasteboard.general.string = text
                let lines = text.split(separator: "\n", omittingEmptySubsequences: false).count
                player.notice = QueueNotice(message: L10n.logCopiedLineCount(lines), symbol: nil)
                close()
            }
        }
    }

    /// Whether the group about keeping the song has a row: a file that was brought in has none.
    private var keepsSomething: Bool {
        !isOffline || store.service.isDownloaded(song.videoId) || store.service.downloadState(song.videoId) != nil
    }

    /// Whether there is an album, an artist or a link to offer.
    private var leadsSomewhere: Bool {
        !isOffline || albumId != nil || artistId != nil || resolvingLinks || resolvingArtists
    }

    /// The version rows: which recording is playing, answered before anything else on the menu.
    @ViewBuilder
    private func versionRows(palette: ArtworkPalette) -> some View {
        let quality = PlayerQualityMenu.row(
            for: song, openedFromPlayer: fromPlayer,
            currentItem: player.currentSong.map { PlayerQualityMenu.CurrentItem(mediaId: $0.videoId, playbackURI: nil) }
        )
        // Offered from the player outside a party (every member plays the same cut). Android showed
        // it only once the other cut was known to exist; the iOS player looks for it when asked and
        // says so if there is none.
        let offersVersion = fromPlayer && !player.isInParty && !isOffline
        if quality != nil || offersVersion {
            switch quality {
            case .revertToOriginal:
                SheetActionRow(symbol: "arrow.uturn.backward", label: L10n.revertToOriginal, accent: palette.accentColor) {
                    player.revertToOriginal()
                    close()
                }
            case .upgradeQuality(let enabled):
                SheetActionRow(symbol: "sparkles", label: L10n.upgradeQuality, accent: palette.accentColor, enabled: enabled) {
                    player.upgradeQuality()
                    close()
                }
            case nil:
                EmptyView()
            }
            if offersVersion {
                SheetActionRow(symbol: song.isVideo ? AppSymbol.musicNote : "video",
                               label: song.isVideo ? L10n.convertToAudio : L10n.convertToVideo, accent: palette.accentColor) {
                    close()
                    Task { await player.switchVersion() }
                }
            }
            SheetDivider(color: palette.dividerColor, vertical: 6)
        }
    }

    private func loadingRow(symbol: String, label: String, palette: ArtworkPalette) -> some View {
        SheetActionRowLabel(symbol: symbol, label: label, enabled: false, trailing: AnyView(ProgressView().controlSize(.small)))
    }

    /// "Remove from this playlist": only on a playlist page the account can edit, for a row that
    /// carries the per-entry id a removal is expressed in, and never from the player.
    private var editablePlaylist: UserPlaylist? {
        guard !fromPlayer, song.setVideoId != nil else { return nil }
        guard let top = model.router.path(for: model.router.selectedTab).last, case .playlist(let browseId, _) = top else { return nil }
        return store.editablePlaylist(browseId)
    }

    private var sleepTimerStatus: String? {
        guard let timer = player.sleepTimer else { return nil }
        if timer.afterTrack { return L10n.afterThisSong }
        guard let remaining = player.sleepTimerRemaining else { return nil }
        let seconds = Int(remaining.rounded(.up))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    /// Only the player's copy of a track is ever missing its album and artist ids and backfills them
    /// — a row opened from a list already has whatever it will ever have.
    private func resolveLinksIfNeeded() async {
        guard fromPlayer, !isOffline, song.albumId == nil || song.artistId == nil else { return }
        resolvingLinks = true
        links = try? await model.repository.trackLinks(videoId: song.videoId)
        resolvingLinks = false
    }

    /// Opens the artist, or asks which one for a song by several (Android 1.11): a row only carries
    /// the first one's page, so the others are looked up when they are wanted. A lookup that finds no
    /// second page, or fails, opens the first as before.
    private func chooseArtist(lead: String) {
        guard !isOffline, song.artist != song.primaryArtist else {
            openArtist(lead, name: song.artist)
            return
        }
        resolvingArtists = true
        Task {
            let found = (try? await model.repository.artistLinks(videoId: song.videoId)) ?? []
            resolvingArtists = false
            // The sheet may have been closed while the answer was on its way.
            guard visible else { return }
            if found.count > 1 {
                artistChoices = found
            } else {
                openArtist(lead, name: song.artist)
            }
        }
    }

    private func openArtist(_ browseId: String, name: String) {
        // Never the track's cover for an artist: that page loads its own picture.
        openPage(.artist(browseId: browseId, seed: BrowseItem(browseId: browseId, title: name, subtitle: L10n.artist,
                                                              thumbnailUrl: nil, type: .artist)))
    }

    private func close() {
        model.router.dismissSheet()
        dismiss()
    }

    /// Navigating takes the player down with the sheet, or the page lands behind a still-covering
    /// player.
    private func openPage(_ route: AppRoute) {
        close()
        model.router.nowPlaying.close()
        model.router.open(route)
    }

    private func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }
}

/// One row carrying the whole life of a download (SongActionsSheet.kt's DownloadRow): start it,
/// watch it, cancel it, delete what it produced. A failure stays legible as a failure whatever the
/// sleeve is tinted.
struct SongDownloadRow: View {
    let song: Song
    let isOffline: Bool
    let accent: Color

    @Environment(AppModel.self) private var model
    @State private var document: DownloadedAudioDocument?
    @State private var exporting = false
    @State private var exportError: String?
    @State private var confirmingImportedDelete = false

    var body: some View {
        VStack(spacing: 0) { rows }
            .fileExporter(isPresented: $exporting, document: document,
                          contentTypes: document.map { [$0.type] } ?? [],
                          defaultFilename: document?.filename) { result in
                document = nil
                if case .failure(let error) = result { report(error) }
            } onCancellation: {
                document = nil
            }
            .alert(L10n.exportToFiles, isPresented: Binding(
                get: { exportError != nil },
                set: { if !$0 { exportError = nil } }
            )) {
                Button(L10n.done, role: .cancel) {}
            } message: {
                Text(exportError ?? "")
            }
    }

    @ViewBuilder private var rows: some View {
        let store = CollectionsStore.shared(for: model)
        let service = store.service
        switch service.downloadState(song.videoId) {
        case .queued:
            // Held for Wi-Fi says why it sits still; a plain "Queued" on a stuck row reads as
            // broken (Android says it in the tap's toast; the row carries it here).
            SheetActionRow(symbol: "arrow.down.circle.dotted",
                           label: DownloadNotice.queuedRowLabel(waitingForWiFi: service.isWaitingForWiFi),
                           value: L10n.cancel, accent: accent,
                           identifier: "songActions.download") {
                service.cancelDownload(song.videoId)
            }
        case .running(let fraction):
            // Indeterminate until the first response names a length: a stuck "0%" reads as broken.
            SheetActionRow(symbol: "arrow.down.circle.dotted", label: L10n.downloadNotificationTitle,
                           value: fraction > 0 ? "\(Int(fraction * 100))%" : nil, tint: accent, accent: accent,
                           identifier: "songActions.download") {
                service.cancelDownload(song.videoId)
            }
        case .failed(let reason):
            SheetActionRow(symbol: "exclamationmark.circle", label: reason, value: L10n.retry, tint: .red, accent: .red,
                           identifier: "songActions.download") {
                store.download(song)
            }
        case nil:
            // A download can be downloaded again; what the listener brought in may have no other copy.
            if confirmingImportedDelete, service.isDownloaded(song.videoId) {
                SheetActionRow(symbol: "trash.fill", label: L10n.deleteDownloadConfirmation(song.title), tint: .red,
                               accent: accent, identifier: "songActions.confirmImportedDelete") {
                    confirmingImportedDelete = false
                    service.deleteDownload(song.videoId)
                }
            } else if service.isDownloaded(song.videoId) {
                SheetActionRow(symbol: AppSymbol.downloaded, label: L10n.savedToDownloads, value: L10n.delete, tint: accent, accent: accent,
                               identifier: "songActions.download") {
                    if model.downloadLibrary.records[song.videoId]?.origin == .imported {
                        confirmingImportedDelete = true
                    } else {
                        service.deleteDownload(song.videoId)
                    }
                }
                // Only what the app downloaded: an imported file is already in Files.
                if model.downloadLibrary.records[song.videoId]?.origin == .download {
                    SheetActionRow(symbol: "square.and.arrow.up", label: L10n.exportToFiles, accent: accent,
                                   identifier: "songActions.exportToFiles", action: exportSong)
                }
            } else if !isOffline {
                SheetActionRow(symbol: AppSymbol.download, label: L10n.download, accent: accent, identifier: "songActions.download") {
                    // Stays open: the row it turns into is the progress.
                    store.download(song)
                }
            }
        }
    }

    /// Hands Files the saved file as it is (tags and artwork included), from the download folder
    /// only (from K007-K/BitChord 64de506).
    private func exportSong() {
        let library = model.downloadLibrary
        do {
            guard library.records[song.videoId]?.origin == .download,
                  let url = library.savedFileURL(for: song.videoId),
                  url.resolvingSymlinksInPath().deletingLastPathComponent().standardizedFileURL
                    == library.store.tracksDirectory.resolvingSymlinksInPath().standardizedFileURL else {
                throw CocoaError(.fileReadNoSuchFile)
            }
            document = try DownloadedAudioDocument(song: song, url: url)
            exporting = true
        } catch {
            report(error)
        }
    }

    private func report(_ error: Error) {
        guard !(error is CancellationError), (error as? CocoaError)?.code != .userCancelled else { return }
        songMenuQualityLog.warning("Audio export failed (\((error as NSError).code, privacy: .public))")
        exportError = L10n.exportFailed(error.localizedDescription)
    }
}

/// A saved download as Files sees it: the bytes on disk, never decoded or read into memory here.
/// A format iOS has no audio type for (FLAC on some systems, DSD) still exports, as plain data
/// under its own name.
private struct DownloadedAudioDocument: FileDocument {
    static let readableContentTypes: [UTType] = []
    static let writableContentTypes: [UTType] = [.audio, .data]

    let url: URL
    let type: UTType
    let filename: String

    init(song: Song, url: URL) throws {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true, (values.fileSize ?? 0) > 0 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.url = url
        type = UTType(filenameExtension: url.pathExtension) ?? .data
        filename = DownloadStore.fileName(for: song, extension: url.pathExtension)
    }

    init(configuration: ReadConfiguration) throws {
        throw CocoaError(.featureUnsupported)
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        try FileWrapper(url: url, options: [])
    }
}

/// End of track or a duration, and a way out once one is running (SongActionsSheet.kt's
/// SleepTimerPicker). "After this song" leads: it is the one people reach for at the end of a listen.
struct SleepTimerPicker: View {
    let accent: Color
    let divider: Color
    let onBack: () -> Void

    @Environment(PlayerController.self) private var player
    @Environment(AppSettings.self) private var settings
    @State private var choosingCustom = false
    @State private var customHours = 1
    @State private var customMinutes = 30

    var body: some View {
        let timer = player.sleepTimer
        VStack(spacing: 0) {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                SheetPanelHeader(title: L10n.sleepTimer, subtitle: subtitle(timer), onBack: onBack)
            }
            SheetDivider(color: divider)
            option(L10n.afterThisSong, selected: timer?.afterTrack == true) {
                player.startSleepTimerAfterTrack()
            }
            ForEach(SleepTimerRequest.presetMinutes, id: \.self) { minutes in
                presetOption(minutes, timer: timer)
            }
            customOption(timer)
            SheetDivider(color: divider)
            fadeOutToggle
            if timer != nil {
                SheetActionRow(symbol: AppSymbol.close, label: L10n.turnOffTimer, accent: accent, identifier: "sleepTimer.off") {
                    player.cancelSleepTimer()
                    onBack()
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sheet.sleepTimer")
    }

    private func subtitle(_ timer: SleepTimerState?) -> String {
        if let remaining = player.sleepTimerRemaining {
            let seconds = Int(remaining.rounded(.up))
            return L10n.pauseCountdown(String(format: "%d:%02d", seconds / 60, seconds % 60))
        }
        return timer?.afterTrack == true ? L10n.pauseAfterSong : L10n.pauseAfterAWhile
    }

    private func presetOption(_ minutes: Int, timer: SleepTimerState?) -> some View {
        let label: String = minutes == 60 ? L10n.oneHour : L10n.minuteCount(minutes)
        let selected: Bool = timer?.presetMinutes == minutes && timer?.afterTrack != true
        return option(label, selected: selected) { player.startSleepTimer(minutes: minutes) }
    }

    /// Android 1.9's custom duration: anything from 5 minutes to 12 hours, picked on two wheels.
    @ViewBuilder
    private func customOption(_ timer: SleepTimerState?) -> some View {
        let custom = timer?.presetMinutes.map { !SleepTimerRequest.presetMinutes.contains($0) } ?? false
        Button {
            Haptics.shared.play(.select)
            withAnimation(.easeInOut(duration: 0.2)) { choosingCustom.toggle() }
        } label: {
            HStack {
                Text(custom ? "\(L10n.sleepTimerCustom) · \(Self.durationLabel(timer?.presetMinutes ?? 0))" : L10n.sleepTimerCustom)
                    .font(CollectionsType.body)
                Spacer()
                if custom {
                    Image(systemName: AppSymbol.check)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(accent)
                } else {
                    Image(systemName: choosingCustom ? "chevron.up" : "chevron.down")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("sleepTimer.custom")
        if choosingCustom {
            HStack(spacing: 0) {
                Picker(L10n.hourCount(customHours), selection: $customHours) {
                    ForEach(0...12, id: \.self) { Text(L10n.hourCount($0)).tag($0) }
                }
                .pickerStyle(.wheel)
                Picker(L10n.minuteCount(customMinutes), selection: $customMinutes) {
                    ForEach(Array(stride(from: 0, through: 55, by: 5)), id: \.self) { Text(L10n.minuteCount($0)).tag($0) }
                }
                .pickerStyle(.wheel)
            }
            .frame(height: 140)
            .padding(.horizontal, 12)
            let total = min(max(customHours * 60 + customMinutes, 5), 12 * 60)
            option("\(L10n.sleepTimerStart) · \(Self.durationLabel(total))", selected: false) {
                player.startSleepTimer(minutes: total)
            }
        }
    }

    static func durationLabel(_ minutes: Int) -> String {
        let hours = minutes / 60
        let rest = minutes % 60
        switch (hours, rest) {
        case (0, _): return L10n.minuteCount(rest)
        case (_, 0): return L10n.hourCount(hours)
        default: return "\(L10n.hourCount(hours)) \(L10n.minuteCount(rest))"
        }
    }

    /// Android 1.10's "Fade out" row: toggles the 30-second volume fade without leaving the picker.
    private var fadeOutToggle: some View {
        let on = settings.sleepTimerFadeOut
        return Button {
            Haptics.shared.play(.select)
            settings.sleepTimerFadeOut.toggle()
        } label: {
            HStack {
                Text(L10n.sleepTimerFadeOut).font(CollectionsType.body)
                Spacer()
                if on {
                    Image(systemName: AppSymbol.check)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(accent)
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 15)
            .contentShape(Rectangle())
        }
        .buttonStyle(SheetRowButtonStyle())
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier("sleepTimer.fadeOut")
    }

    private func option(_ label: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button {
            Haptics.shared.play(.select)
            action()
            onBack()
        } label: {
            HStack {
                Text(label).font(CollectionsType.body)
                Spacer()
                if selected {
                    Image(systemName: AppSymbol.check)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(accent)
                        .accessibilityLabel(L10n.running)
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 15)
            .contentShape(Rectangle())
        }
        .buttonStyle(SheetRowButtonStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

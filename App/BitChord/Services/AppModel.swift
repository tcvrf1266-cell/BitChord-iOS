import AudioCache
import AudioDSP
import Automix
import AVFoundation
import BitChordCore
import Canvas
import Downloads
import Foundation
import InnerTube
import Integrations
import ListenTogether
import Lyrics
import MediaPlayer
import NetworkLibrary
import Observation
import Playback
import PlaybackPolicy
import PlaybackQueue
import Replay
import SwiftUI
import Sources
import StreamResolution
import Theming
import WebKit

// Ports BitChordApplication.kt (process-wide setup) and the service graph MainActivity.kt and
// PlaybackService.kt reached through singletons: one container, created at launch and handed to
// every view through the environment.

/// How the app was launched, for the parts of startup a test run changes.
struct AppLaunchOptions: Hashable {
    /// Restore last session's queue (paused) at launch.
    var restoresQueue = true
    /// Publish Now Playing, take remote commands and own the audio session.
    var integratesWithSystem = true
    /// A UI test run: start from an empty queue so what the test plays is what it sees.
    var isUITest = false

    static let standard = AppLaunchOptions()

    /// Read from the process: `-uitesting` is passed by the XCUITests.
    static var current: AppLaunchOptions {
        var options = AppLaunchOptions()
        if ProcessInfo.processInfo.arguments.contains("-uitesting") {
            options.isUITest = true
            options.restoresQueue = false
        }
        return options
    }
}

/// Everything the app is made of, built once.
///
/// Construction is cheap: the network-facing pieces are lazy, and nothing here talks to the network
/// until a screen or the player asks. What BitChordApplication.kt did eagerly on a background
/// thread (opening the source registry, the stream resolver's disk caches) happens on first use.
@MainActor
@Observable
final class AppModel {
    /// The instance the running app uses, for entry points SwiftUI doesn't reach (App Intents,
    /// CarPlay, the widget's audio intents). Nil in unit tests that build their own.
    private(set) static var current: AppModel?

    // MARK: Core state

    let settings: AppSettings
    let likeState: LikeState
    let searchHistory: SearchHistory
    let router: AppRouter
    let player: PlayerController
    let accounts: YouTubeAccountManager
    let sourceRegistry: SourceRegistry
    /// Whether the app is on screen (ui/ForegroundState.kt): work that only feeds the screen
    /// (position polling, canvas video) stops while it isn't.
    private(set) var isInForeground = true
    /// Bumped after the in-app language changes (LanguageBundle.override), so the whole tree is
    /// rebuilt with the new strings and layout direction without a relaunch.
    var languageRevision = 0

    // MARK: Services

    /// The connection, as the quality ceilings, the Wi-Fi-only gate and the canvas switch see it
    /// (`NetworkStatusProviding`, so a test can stand in `NetworkMonitor`).
    @ObservationIgnored let network: any NetworkStatusProviding
    @ObservationIgnored let innerTube: InnerTubeClient
    @ObservationIgnored let repository: YTMusicRepository
    @ObservationIgnored let streamResolver: StreamResolver
    /// YouTube's own streams (the StreamResolution walk) as a StreamResolving.
    @ObservationIgnored let youTubeStreams: YouTubeStreamResolving
    /// The app's StreamResolving: add-ons, JioSaavn, modules and YouTube raced (Sources).
    @ObservationIgnored let sourceResolver: SourceResolver
    @ObservationIgnored let audioCache: AudioStreamCache?
    @ObservationIgnored let offlineBackup: OfflineBackup
    /// The high-quality karaoke model the listener can download and delete in Settings.
    let karaokeModel = KaraokeModelDownload()
    @ObservationIgnored let qualityCeiling: PlaybackQualityCeiling
    /// Whether the connection is too weak for the audio and the canvas or video together.
    @ObservationIgnored let audioFirstGate: AudioFirstGate
    @ObservationIgnored let engine: AudioPlayerEngine
    @ObservationIgnored let queue: PlaybackQueueController
    @ObservationIgnored let streamFacts: StreamFactsBook
    @ObservationIgnored let dspProcessors: [AudioDSPProcessor]
    @ObservationIgnored let palettes: ArtworkPaletteCache
    @ObservationIgnored let launch: AppLaunchOptions

    /// Lyrics from the sixteen providers, with InnerTube's signed-in client behind the two YouTube ones.
    @ObservationIgnored lazy var lyrics = LyricsRepository(
        session: BitChordHTTP.session,
        innerTube: InnerTubeLyricsClient(client: innerTube),
        store: launch.integratesWithSystem && !launch.isUITest ? .standard : nil
    )

    /// The playing track's lyrics, looked up as the track changes and shared by everything that
    /// shows them (Android: MainViewModel's lyrics state). Follows the player from ``start()``.
    @ObservationIgnored private(set) lazy var currentLyrics = CurrentTrackLyrics(repository: lyrics)

    /// How late the lyrics show, for each song.
    @ObservationIgnored let lyricsDelay: LyricsDelay

    /// The playing track's animated cover for the lock screen: the engine needs its
    /// `MPMediaItemAnimatedArtwork` resolved as the track and the ``CanvasPolicy`` inputs change,
    /// whether or not Now Playing is open. Follows the player from ``start()`` like
    /// ``currentLyrics`` does.
    @ObservationIgnored private(set) lazy var currentCanvas = CurrentTrackCanvas(app: self)

    /// Lyrics for a download's tags.
    @ObservationIgnored private lazy var downloadLyrics: DownloadLyricsProvider = { [lyrics, settings] song in
        let preferences = await MainActor.run { LyricsPreferences(settings: settings) }
        let track = LyricsTrack(videoId: song.videoId, title: song.title, artist: song.artist, album: song.albumName, durationMs: song.durationMillis)
        guard let result = await lyrics.lyrics(for: track, preferences: preferences, onEvent: { _ in }) else { return nil }
        return AppModel.lyricTags(for: result)
    }

    /// Keep duet alignment in BitChord's private field and plain lyrics readable by other players.
    private nonisolated static func lyricTags(for result: LyricsResult) -> DownloadLyrics {
        let enhanced = LRCFormat.enhancedLRC(from: result.lines)
        return DownloadLyrics(plain: LRCFormat.lrc(from: result.lines), enhanced: enhanced.isEmpty ? nil : enhanced)
    }

    /// Downloads: a background URLSession plus the library in Application Support. Created on
    /// first use, and at the latest shortly after launch (``start()``), before iOS can ask about
    /// finished background transfers.
    @ObservationIgnored private(set) lazy var downloads: DownloadManager = {
        let resolver = streamResolver
        let manager = DownloadManager.live(
            settings: settings,
            resolver: sourceResolver,
            network: network,
            library: downloadLibrary,
            lyricsProvider: downloadLyrics,
            refusalHandler: { url, status in await resolver.onPlaybackRefused(url: url, statusCode: status) }
        )
        // An add-on's DASH stream arrives as a converted playlist on this device (`bitchord-hls://`).
        manager.localPlaylist = { SourceManifestFiles.standard.playlistText(for: $0) }
        return manager
    }()

    /// What is saved on this device (downloads and Files imports). Opened on first use: the
    /// first track that needs to know whether it is saved.
    @ObservationIgnored private(set) lazy var downloadLibrary = DownloadLibrary.live()

    /// Artist pictures, pages and genres, kept on this device. Loaded at launch (`start()`).
    @ObservationIgnored private(set) lazy var replayFacts = ReplayArtistFacts.standard(
        genresEnabled: ReplayText.genresAvailable(settings: settings)
    )
    @ObservationIgnored private(set) lazy var replayStats = ReplayListeningStats.standard(facts: replayFacts)
    @ObservationIgnored private(set) lazy var replayRecorder = ReplayListeningRecorder(sink: replayStats)
    /// The lookups behind Replay: the album a track belongs to, and each artist's picture, page
    /// and genres.
    @ObservationIgnored private(set) lazy var replayEnrichment: ReplayEnrichment = {
        let repository = self.repository
        let settings = self.settings
        return ReplayEnrichment(
            stats: replayStats,
            facts: replayFacts,
            trackLinks: { try await repository.trackLinks(videoId: $0) },
            searchArtist: { name in
                let rows = (try? await repository.search(query: name, filter: .artists)) ?? []
                for case .browse(let item) in rows {
                    return ReplayArtistCard(title: item.title, imageUrl: item.thumbnailUrl, browseId: item.browseId)
                }
                return nil
            },
            topTags: { name in
                // Both sources, asked side by side: MusicBrainz's curated genres lead, and Last.fm's
                // listener tags (with the listener's own API key, or the build's) add what it lacks.
                async let brainz = MusicBrainzArtistGenres.fetch(artist: name, session: BitChordHTTP.session)
                let key = await settings.lastfmApiKey
                let tags = key.isEmpty ? [] : await LastFMArtistTags.fetch(artist: name, apiKey: key, session: BitChordHTTP.session)
                return ArtistGenreSources.merge(musicBrainz: await brainz, lastFM: tags)
            }
        )
    }()

    /// The Spotify web player's tokens, minted from the signed-in account's `sp_dc` cookie: shared
    /// by Canvas and the Spotify library.
    @ObservationIgnored private(set) lazy var spotifyTokens = CanvasSpotifyTokenStore(
        session: BitChordHTTP.session,
        cookie: { [settings] in await settings.spotifySpdcToken },
        harvester: SpotifyTokenHarvester())

    /// The signed-in Spotify account's playlists (Android 1.10).
    @ObservationIgnored private(set) lazy var spotifyLibrary = SpotifyLibrary(tokens: spotifyTokens)

    /// Animated cover art (Apple Music, Tidal, community, Spotify). Its own token store, so Disable
    /// Spotify Canvas (Android 1.10) turns Spotify off here without signing the library out.
    @ObservationIgnored private(set) lazy var canvas = CanvasRepository(
        session: BitChordHTTP.session,
        tokens: CanvasSpotifyTokenStore(
            session: BitChordHTTP.session,
            cookie: { [settings] in
                await MainActor.run { settings.disableSpotifyCanvas ? "" : settings.spotifySpdcToken }
            },
            harvester: SpotifyTokenHarvester()))

    /// Listen Together: party membership and the socket. The sync coordinator starts once a party
    /// is joined (see ``partySync``).
    @ObservationIgnored private(set) lazy var partyStore = PartyServerStore.standard(defaultServer: Self.defaultPartyServer)
    @ObservationIgnored private(set) lazy var party = PartyClient(
        store: partyStore,
        urlSession: BitChordHTTP.session,
        identityProvider: PartyIdentityFromAccount(accounts: accounts, store: partyStore)
    )
    @ObservationIgnored private(set) lazy var partyBridge = PartyPlaybackBridge(player: player)
    @ObservationIgnored private(set) lazy var partySync = PartySyncCoordinator(
        client: party,
        bridge: partyBridge,
        stash: PartyQueueStashAdapter(queue: queue)
    )
    /// Listen Together for the Social screens: create/join/leave, members, host controls. Starting
    /// and stopping ``partySync``, the queue's party context and the personal-queue stash follow
    /// from its state by themselves.
    @ObservationIgnored private(set) lazy var listenTogether = ListenTogetherSession(client: party, sync: partySync, player: player)

    // MARK: Automix, versions, upgrades

    /// The playback cache's renditions as files Automix can decode (nil without a cache).
    @ObservationIgnored let automixRenditions: AudioCacheRenditions?
    /// Automix's planner behind the engine's transitions (the engine holds it weakly).
    @ObservationIgnored let automix: AutomixTransitionPlanner
    /// Song ↔ music video alignment behind ``PlayerController/switchVersion()``.
    @ObservationIgnored let versionAlignment: VersionAlignmentService
    /// The second look for a better copy of a track that started below the request.
    @ObservationIgnored let qualityUpgrades: QualityUpgradeController
    /// Read off the main actor by the analyzer: whether it may measure, and how hard.
    @ObservationIgnored private let automixStopped: AtomicFlag
    @ObservationIgnored private let automixBudget: LockedValue<AutomixBudgetSetting>

    /// The settings, kept in step with the other devices signed in to the same account.
    @ObservationIgnored private(set) lazy var settingsSync = SettingsSync(settings: settings, repository: repository, accounts: accounts)
    /// The whole profile, in step across the listener's devices (takes over from ``settingsSync``
    /// once connected). Off in tests, which must not find a real sign-in.
    @ObservationIgnored private(set) lazy var profileSync = ProfileSync(
        clientID: launch.integratesWithSystem ? ProfileSync.clientID : "",
        values: ProfileValues(settings: settings, sources: sourceRegistry, written: { [weak self] keys in self?.profileWritten(keys) }),
        stats: replayStats,
        account: { [accounts] in accounts.isSignedIn ? accounts.activeAccountId : nil }
    )

    /// The listener's other devices as the speaker, and this one as theirs (BitChord Connect).
    /// Nothing touches the network until the setting is on.
    @ObservationIgnored private(set) lazy var connect = DeviceConnect(app: self)

    /// Play-history pings, so plays show in the account's YouTube Music history.
    @ObservationIgnored private(set) lazy var historyTracker: PlaybackHistoryTracker = {
        let resolver = streamResolver
        let network = self.network
        return PlaybackHistoryTracker(
            session: BitChordHTTP.session,
            auth: InnerTubeStreamAuth(client: innerTube),
            signatureTimestamp: { await resolver.signatureTimestamp() },
            isNetworkAvailable: { network.status.isOnline },
            language: { InnerTubeLocale.currentLanguage() }
        )
    }()

    /// Where Listen Together's party server lives unless the listener typed another (Android's
    /// `LISTEN_TOGETHER_SERVER` build default).
    static let defaultPartyServer = "https://bitchord-listen-together.onrender.com"

    @ObservationIgnored private var started = false
    @ObservationIgnored private var observers: [PlaybackEventObserver] = []
    @ObservationIgnored private var trackers: [ChangeTracker] = []
    /// "Download liked songs" (Android 1.10).
    @ObservationIgnored private(set) lazy var likedDownloads = LikedSongsDownloads(
        settings: settings, likeState: likeState, repository: repository,
        isSignedIn: { [innerTube] in await innerTube.isSignedIn },
        download: { [weak self] songs, target in _ = self?.downloads.download(songs, as: target, upgrading: false) }
    )
    /// Settings → Keep playlists updated: new tracks of downloaded playlists, downloaded.
    @ObservationIgnored private(set) lazy var playlistSync = PlaylistSyncDownloads(
        settings: settings, repository: repository, library: downloadLibrary,
        download: { [weak self] songs, target in _ = self?.downloads.download(songs, as: target, upgrading: false) }
    )
    @ObservationIgnored private var outputRouteTask: Task<Void, Never>?
    @ObservationIgnored private let artworkWarmer = PlayerArtworkWarmer()

    init(
        settings: AppSettings,
        likeState: LikeState,
        searchHistory: SearchHistory,
        network: any NetworkStatusProviding,
        innerTube: InnerTubeClient,
        audioCache: AudioStreamCache?,
        launch: AppLaunchOptions
    ) {
        self.settings = settings
        let lyricsDelay = LyricsDelay(settings: settings)
        self.lyricsDelay = lyricsDelay
        self.likeState = likeState
        self.searchHistory = searchHistory
        self.network = network
        self.innerTube = innerTube
        self.audioCache = audioCache
        self.launch = launch
        palettes = .shared
        router = AppRouter()

        let repository = YTMusicRepository(client: innerTube, likeState: likeState)
        self.repository = repository
        accounts = YouTubeAccountManager(
            client: innerTube,
            repository: repository,
            store: YouTubeAuthStore(credentials: KeychainStore()),
            clearBrowserCookies: { await YouTubeBrowserCookies.clearGoogleCookies(in: WKWebsiteDataStore.default().httpCookieStore) }
        )

        // The radio the phone is on stands in for the signal on mobile data until a transfer has
        // measured the connection (see `AdaptiveQuality`).
        let radio = CellularRadio()
        let ceiling = PlaybackQualityCeiling(settings: settings, network: network, radioTechnology: { radio.dataTechnology })
        qualityCeiling = ceiling
        audioFirstGate = AudioFirstGate(ceiling: ceiling)
        streamResolver = StreamResolver.standard(
            session: BitChordHTTP.session,
            configuration: Self.streamConfiguration(ceiling: ceiling),
            poTokens: WebViewPoTokenProvider(),
            auth: InnerTubeStreamAuth(client: innerTube)
        )
        youTubeStreams = YouTubeStreamResolving(resolver: streamResolver)
        sourceRegistry = SourceRegistry(environment: .live(
            settings: settings,
            youTubeSearch: InnerTubeSongSearch(repository: repository),
            youTubeStreams: youTubeStreams
        ))
        sourceResolver = SourceResolver(registry: sourceRegistry, directLookups: .shared)

        // Tests share no figures through the real defaults.
        let facts = StreamFactsBook(defaults: launch.integratesWithSystem ? .standard : nil)
        streamFacts = facts
        let processors = PlaybackDeckID.allCases.map { _ in AudioDSPProcessor(facts: facts) }
        dspProcessors = processors
        engine = AudioPlayerEngine(configuration: AudioPlayerEngine.Configuration(
            audioProcessorFactory: { deck in processors[deck == .a ? 0 : 1] },
            integratesWithSystem: launch.integratesWithSystem,
            remoteCommandCenter: launch.integratesWithSystem ? SystemRemoteCommandCenter(showsSkipIntervals: false, showsFeedbackCommands: true) : nil,
            artworkSession: BitChordHTTP.session
        ))
        queue = PlaybackQueueController(
            settings: settings,
            lastPlayed: .standard(),
            partyStash: .standard(),
            radioSource: InnerTubeRadioSource(repository: repository),
            sleepTimer: SleepTimer()
        )
        let resolver = streamResolver
        let sources = PlaybackSourceFactory(
            resolver: sourceResolver,
            youTube: youTubeStreams,
            cache: audioCache,
            facts: facts,
            request: { ceiling.currentRequest },
            atmosAllowed: { DeviceCodecs.shared.playsDolbyAtmos && Self.atmosSetting.value },
            onRefused: { url, status in Task { await resolver.onPlaybackRefused(url: url, statusCode: status) } }
        )
        sources.isOffline = { [network] in !network.status.isOnline }
        // An add-on's lossless and Atmos arrive as playlists: laid out as one file each, so the
        // cache fetches them once and keeps them.
        sources.segmented = SegmentedSources(session: BitChordHTTP.session) { SourceManifestFiles.standard.playlistText(for: $0) }
        sources.isUnmetered = { [network] in network.status.isOnline && network.status.isMetered != true }
        player = PlayerController(engine: engine, queue: queue, settings: settings, sources: sources, likeState: likeState, processors: processors)
        sources.isPlaying = { [weak player = self.player] videoId in player?.currentSong?.videoId == videoId }
        // A couple of seconds of sound: the track playing has its start before anything ahead is looked up.
        // This device's own sound, whatever another one plays for it.
        sources.isSounding = { [weak engine = self.engine] in
            engine.map { $0.isPlaying && $0.position >= 2 && $0.trackNeedingLink == nil } ?? true
        }
        // Its bytes come first too, for as long as it has only seconds of them.
        let trackNeedingLink: @Sendable () async -> String? = { [weak engine = self.engine] in
            guard let track = await engine?.trackNeedingLink else { return nil }
            // A source-backed row is cached under the source's own track id.
            return SourceRegistry.parseTrackKey(track).map { AudioCacheKey.source($0.configId, track: $0.trackId).trackID } ?? track
        }
        let playingKeys = sources.playingKeys
        if let audioCache {
            Task {
                await audioCache.setTrackNeedingLink(trackNeedingLink)
                await audioCache.setPlayingKey { playingKeys.playingKey.map { AudioCacheKey(rawValue: $0) } }
            }
        }
        // Off: JioSaavn, quick enough to ask for the next track before it plays.
        let quickSources = sourceResolver
        sources.quickCopy = { song, request in try await quickSources.prefetchSubstitute(TrackMatcher.targetOf(song), request: request) }
        offlineBackup = OfflineBackup(cache: audioCache, file: launch.integratesWithSystem && !launch.isUITest ? OfflineBackup.defaultFile : nil)

        // Automix: the analyzer reads the cache's renditions; the planner answers the engine.
        let youTube = youTubeStreams
        let headSource: @Sendable (AudioCacheKey) -> (any AudioRangeDataSource)? = { key in
            // The copy the entry is for: Low's is another file than the one above it.
            HTTPAudioSource(onRefused: { url, status in Task { await resolver.onPlaybackRefused(url: url, statusCode: status) } }) {
                try await youTube.resolveStream(for: Song(videoId: key.trackID, title: "", artist: ""), request: .playback(key.isCapped ? .low : .medium))
            }
        }
        let headKey: @Sendable (String) -> AudioCacheKey = { .youtube(videoId: $0, capped: ceiling.currentRequest.maxKbps != nil) }
        let renditions = audioCache.map { cache in
            AudioCacheRenditions(cache: cache, headSource: headSource, headKey: headKey, playingKey: { playingKeys.key(for: $0) })
        }
        automixRenditions = renditions
        karaokeModel.onChange = { [weak player = self.player] in player?.karaokeModelChanged() }
        // Karaoke separation decodes its own copy of the song from the cache, never the player's.
        if let renditions {
            player.setKaraokeSource { trackID in
                guard let uri = URL(string: "bitchord://watch?v=\(trackID)") else { return nil }
                let all = await renditions.refresh(trackID: trackID)
                let playing = renditions.cacheKey(of: uri)
                guard let rendition = all.first(where: { $0.key == playing }), rendition.cachedPrefix > 0 else { return nil }
                let fraction = rendition.isComplete ? 1
                    : (rendition.contentLength > 0 ? Double(rendition.cachedPrefix) / Double(rendition.contentLength) : 0)
                return KaraokeSource(url: rendition.fileURL, readyFraction: fraction, label: rendition.key)
            }
        }
        let stopped = AtomicFlag(false)
        let budget = LockedValue(AutomixBudgetSetting.automatic)
        automixStopped = stopped
        automixBudget = budget
        let search = InnerTubeSongSearch(repository: repository)
        let automixPlanner = AutomixTransitionPlanner(isStopped: { stopped.value }) {
            // Made with the analyzer, so nothing watches the battery for a listener who never mixes.
            let battery = BatteryMonitor()
            return TrackAnalyzer(
                renditions: renditions,
                store: AutomixAnalysisStore(),
                catalogMatcher: AutomixYouTubeMatcher(search: { try await search.searchSongs($0) }),
                // Also held for a minute after a memory warning: see AppHealthMonitor.
                isStopped: { stopped.value || AppHealthMonitor.analysisHold.value },
                budget: { budget.value },
                conditions: {
                    let reading = battery.reading
                    return .current(batteryLevel: reading.level, charging: reading.charging)
                },
                report: { DebugLog.d("Automix", $0) }
            )
        }

        automixPlanner.lyricSafe = { [settings] in settings.automixLyricSafe }
        automixPlanner.mixesAlbums = { [settings] in settings.automixSameAlbum }
        automixPlanner.mixesLikeComputers = { [settings] in settings.automixNewerPlanner }
        automixPlanner.mixBars = { [settings] in settings.automixMixBars }
        automixPlanner.isShuffled = { [queue] in queue.state.shuffleEnabled }
        automixPlanner.lyricsDelayMs = { [lyricsDelay] in lyricsDelay.totalMs(videoId: $0, source: $1) }
        automix = automixPlanner

        versionAlignment = VersionAlignmentService(
            aligner: VersionAlignmentService.makeAligner(renditions: renditions, session: BitChordHTTP.session),
            cache: audioCache,
            renditions: renditions,
            headSource: headSource,
            headKey: headKey,
            remoteStream: { videoId in
                try? await youTube.resolveStream(for: Song(videoId: videoId, title: "", artist: ""), request: ceiling.currentRequest)
            }
        )

        let upgradeSearch = SourceUpgradeSearch(resolver: sourceResolver, registry: sourceRegistry, request: { ceiling.currentRequest })
        qualityUpgrades = QualityUpgradeController(
            upgrade: QualityUpgrade(search: upgradeSearch, requestForNow: { ceiling.currentRequest }),
            search: upgradeSearch,
            settings: settings
        )

        sources.savedFile = { [weak self] song in self?.savedFile(for: song) }
        lyricsDelay.playingCopy = { [weak self] videoId in
            // A download doesn't say which copy it was made from. The stream is read for the views'
            // sake: it changes with the copy.
            guard let self, self.downloadLibrary.savedFileURL(for: videoId) == nil else { return nil }
            _ = self.player.currentStream
            return self.player.sources.playingCopy(of: videoId)
        }
        sources.forgetMissing = { [weak self] song in self?.downloadLibrary.forgetMissing(song.videoId) }
        // One pass that also drops records whose file is gone, so those tracks stay in the backup.
        offlineBackup.savedSongs = { [weak self] in self?.downloadLibrary.songs(includeImported: false) ?? [] }
        offlineBackup.atmosAllowed = sources.atmosAllowed
        sources.networkSource = { [weak self] song in self?.networkSource(for: song) }
        sources.canSubstitute = { [sourceResolver] request in sourceResolver.canSubstituteForYouTube(request) }
        player.rate = { [weak self] videoId, status in
            guard let self, await self.innerTube.isSignedIn else { return }
            try await self.repository.rate(videoId: videoId, status: status)
        }
        player.versionFinder = { [weak self] song in await self?.otherVersion(of: song) }
        player.libraryForEmptyQueue = { [weak self] in await self?.libraryForEmptyQueue() }
        engine.transitionPlanner = automix
        automix.loopMixLyrics = { [weak self] song, seconds in await self?.loopMixLyrics(for: song, seconds: seconds) }
        player.automix = automix
        player.qualityUpgrades = qualityUpgrades
        qualityUpgrades.renditions = automixRenditions
        qualityUpgrades.copiesMeasured = { [lyricsDelay] in lyricsDelay.copiesMeasured(videoId: $0, shiftMs: $1) }
        qualityUpgrades.follow(ceiling)
        let alignment = versionAlignment
        player.versionAligner = { source, target in await alignment.offset(from: source, to: target) }
        alignment.publishStatus(to: player)
    }

    /// What Play with nothing queued shuffles: the songs on this device (downloads and Files
    /// imports), which play offline, else Liked Music when signed in. Nil when there is neither.
    func libraryForEmptyQueue() async -> (songs: [Song], source: QueueSource)? {
        let saved = downloadLibrary.songs(includeImported: true)
        if !saved.isEmpty {
            return (saved, QueueSource(title: L10n.downloads, type: .browse, id: "downloads"))
        }
        guard await innerTube.isSignedIn else { return nil }
        let repository = repository
        let liked = await withDeadline(.seconds(6)) {
            try? await repository.browseSongs(browseId: YTMusicRepository.likedMusicBrowseId).songs
        } ?? []
        return liked.isEmpty ? nil : (liked, QueueSource(title: L10n.autoLiked, type: .browse, id: YTMusicRepository.likedMusicBrowseId))
    }

    /// The live app: shared settings, the Keychain, the shared InnerTube client, the disk cache.
    static func live(launch: AppLaunchOptions = .current) -> AppModel {
        // Before anything that logs: the file opens with the build and the device, or stays off.
        DiagnosticLog.shared.setEnabled(AppSettings.shared.keepDiagnosticLog, header: DiagnosticLog.launchHeader())
        // The widget reads what plays from the app group. A re-signing tool whose certificate has
        // no app groups drops it, and the widget then says "Nothing played yet" forever.
        let sharedContainer = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: SharedConstants.appGroup) != nil
        TrackLog.i("App", "app group \(SharedConstants.appGroup): "
                   + (sharedContainer ? "available, the widget can follow playback" : "missing, so the widget can't see what plays (the signature has no app groups)"),
                   about: nil)
        // First, before any cache opens: the first launch of a new build drops what the old one
        // wrote, the audio cache an earlier build left in Caches included.
        VersionUpdateWipe.run(settings: .shared)
        // Then whatever is still in Caches (where iOS may purge it) moves to the audio cache's home.
        AudioStreamCache.moveCache()
        let cache: AudioStreamCache?
        do {
            let opened = try AudioStreamCache(configuration: .standard(limitBytes: AppSettings.shared.audioCacheLimitBytes))
            cache = opened
            // Nothing plays yet, so no partial add-on copy has anyone to finish it (Android's start-up
            // `dropForeignEntries(keep = emptySet())`). Whole ones stay.
            Task { await opened.dropPartialAddonEntries(keepingTracks: []) }
        } catch {
            DebugLog.e("App", "the audio cache could not be opened; streaming uncached", error: error)
            cache = nil
        }
        let model = AppModel(
            settings: .shared,
            likeState: .shared,
            searchHistory: .shared,
            network: NetworkMonitor(),
            innerTube: .shared,
            audioCache: cache,
            launch: launch
        )
        current = model
        return model
    }

    /// The resolver's walk (StreamResolution's default catalog: VISIONOS first, then the embedded
    /// player and the cipher tier) and the playback ceiling read live from the per-network setting.
    nonisolated static func streamConfiguration(ceiling: PlaybackQualityCeiling) -> StreamResolver.Configuration {
        var configuration = StreamResolver.Configuration()
        configuration.catalog = streamCatalog
        configuration.playbackCeilingKbps = { ceiling.effectiveQuality.maxKbps ?? Int.max }
        configuration.language = { InnerTubeLocale.currentLanguage() }
        return configuration
    }

    /// StreamResolution's default walk, in its order unless `remote/youtube.json` gives another.
    nonisolated static let streamCatalog = StreamClientProfile.catalog(RemoteValues.atLaunch.streamClients)

    // MARK: - Startup

    /// Everything that can wait until the first frame: restoring the signed-in session and last
    /// session's queue, the cache following its size setting, playback observers.
    func start() {
        guard !started else { return }
        started = true
        Self.atmosSetting.value = settings.dolbyAtmos
        trackers.append(ChangeTracker.track({ [settings] in settings.dolbyAtmos }) { on in Self.atmosSetting.value = on })
        if let audioCache { _ = audioCache.followLimit(of: settings) }
        // The settings switch: off deletes the log file, on starts a fresh one.
        trackers.append(ChangeTracker.track({ [settings] in settings.keepDiagnosticLog }, initial: false) { on in
            DiagnosticLog.shared.setEnabled(on, header: DiagnosticLog.launchHeader())
        })
        // Every change of connection, so a stall or a slow source can be read against the network
        // it happened on.
        let network = self.network
        Task.detached(priority: .utility) {
            var last: String?
            for await status in network.statusUpdates() {
                let described = status.logDescription
                guard described != last else { continue }
                if last != nil, status.isOnline { BitChordHTTP.networkChanged() }
                TrackLog.i("Network", (last == nil ? "connection: " : "connection changed: ") + described, about: nil)
                last = described
            }
        }

        // What YouTube changes now and then, for the next launch. Well after this one, so it never
        // stands beside the first song.
        let remote = RemoteValues.atLaunch
        let walk = Self.streamCatalog.map { "\($0.id) \($0.clientVersion)" }.joined(separator: ", ")
        TrackLog.i("RemoteValues", "\(remote.moods.count) moods; YouTube asked as \(walk)" + (remote.streamClients.isEmpty ? "" : " (order from youtube.json)"), about: nil)
        Task.detached(priority: .utility) {
            try? await Task.sleep(for: .seconds(60))
            await RemoteValuesStore.shared.refresh()
        }

        // Automix measures nothing while it is off or a party is on (every device then moves
        // through the plain transition together), and at the CPU budget the listener chose.
        trackers.append(ChangeTracker.track({ [settings, player] in !settings.smartFadeEnabled || player.isInParty }) { [automixStopped] stopped in
            automixStopped.value = stopped
        })
        // Direct source stream stands aside during a party: every member starts where the host is.
        trackers.append(ChangeTracker.track({ [player] in player.isInParty }) { [qualityCeiling] inParty in qualityCeiling.setInParty(inParty) })
        trackers.append(ChangeTracker.track({ [settings] in settings.automixPerformanceMode }) { [automixBudget] mode in
            automixBudget.value = AutomixBudgetSetting(mode)
        })
        // Settings follow the account: read again whenever a different account or profile signs
        // in, or the sync is turned back on; the listening quiz is offered once that read is in.
        trackers.append(ChangeTracker.track({ [accounts] in accounts.isSignedIn ? accounts.listenerKey : nil }) { [weak self] _ in
            self?.syncAccount(force: true)
        })
        trackers.append(ChangeTracker.track({ [settings] in settings.settingsSync }, initial: false) { [weak self] on in
            if on { self?.syncAccount(force: true) }
        })
        profileSync.start(isInForeground: { [weak self] in self?.isInForeground ?? false })
        listenTogether.start()
        if launch.integratesWithSystem { connect.start() }
        // Keep the audio output route snapshot fresh even while Now Playing is closed (e.g. Discord status).
        outputRouteTask?.cancel()
        outputRouteTask = AudioOutputStatus.shared.followAudioSession()
        // What Replay already knows about each artist, and whether it may ask Last.fm for genres.
        let facts = replayFacts
        Task.detached { facts.load() }
        trackers.append(ChangeTracker.track({ [settings] in ReplayText.genresAvailable(settings: settings) }) { facts.genresEnabled = $0 })
        // Lyrics load when the track changes, whether or not the player is open.
        currentLyrics.follow(player: player, settings: settings)
        // And the lock screen's animated cover is resolved on the same trigger, for the
        // `MPMediaItemAnimatedArtwork` the engine publishes.
        currentCanvas.follow(app: self)
        // What the iOS 18 Control Center controls show: play/pause and whether a timer runs.
        if #available(iOS 18.0, *) {
            trackers.append(ChangeTracker.track({ [player] in player.playWhenReady }) { playing in
                PlayerControlState.publishPlayback(playing)
            })
            trackers.append(ChangeTracker.track({ [player] in player.sleepTimer }) { [player] _ in
                PlayerControlState.publishTimer(of: player)
            })
        }
        // The covers a skip lands on are warmed while this track plays.
        trackers.append(ChangeTracker.track({ [player] in
            PlayerArtworkWarmer.neighbours(in: player.queueState).map(\.videoId)
        }) { [player, artworkWarmer] _ in
            artworkWarmer.schedule(PlayerArtworkWarmer.neighbours(in: player.queueState))
        })

        let observers: [PlaybackEventObserver] = [
            ScrobblingObserver(settings: settings),
            DiscordPresenceObserver(
                settings: settings,
                speed: { [weak self] in self?.player.speed ?? 1 },
                stats: { [weak self] song in
                    // Only the figures measured on this row's own copy: after a track change the
                    // engine still reports the outgoing one's until the sampler runs again.
                    guard let player = self?.player, let stats = player.stats,
                          stats.itemID == player.sources.engineItemID(for: song) else { return nil }
                    return stats
                }
            ),
            ReplayObserver(recorder: replayRecorder, enrichment: replayEnrichment),
            YouTubeHistoryObserver(tracker: historyTracker),
            WidgetSnapshotObserver(player: player),
            OfflineBackupObserver(backup: offlineBackup, upcoming: { [weak self] in
                Array((self?.player.queue.state.upcoming ?? []).prefix(AudioStreamCache.queueDepth))
            }),
        ]
        observers.forEach(player.addObserver)
        self.observers = observers

        if launch.restoresQueue {
            player.restore()
        }
        Task { [weak self] in
            guard let self else { return }
            await self.accounts.restore()
            // Downloads re-attach to their background session soon after launch, off the first frame.
            try? await Task.sleep(for: .seconds(2))
            _ = self.downloads
            self.likedDownloads.start()
            self.playlistSync.start()
        }
        Task.detached(priority: .utility) { [streamResolver] in
            await streamResolver.prewarm()
        }
    }

    /// The app went to the background: write the restart snapshot now.
    func didEnterBackground() {
        player.flushPersistence()
        streamFacts.flushLoudness()
        sendProfile()
    }

    /// Sends what changed here to the listener's other devices, held open if the app is suspended.
    func sendProfile() {
        if profileSync.connection != nil { profileSync.syncInBackground() } else { settingsSync.pushInBackground() }
    }

    /// Brings this device in line with the account's copy: the whole profile where it is
    /// connected, otherwise the settings (at most every five minutes unless `force`). Then offers
    /// what a newly signed-in account hasn't been offered.
    func syncAccount(force: Bool) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.profileSync.syncIfDue(force: force)
            if self.profileSync.connection == nil || self.profileSync.status == .off {
                await self.settingsSync.syncNow(force: force)
            }
            self.offerWhatIsDue()
        }
    }

    /// Once per account, after sign-in, when the app is on screen and nothing but the sign-in page
    /// is presented: the profile on every device, then the listening quiz. The quiz waits for the
    /// account's settings to be read, so one answered on another device isn't asked again here.
    func offerWhatIsDue() {
        guard isInForeground, accounts.isSignedIn, let listener = accounts.listenerKey else { return }
        switch router.sheet {
        case nil, .googleSignIn?: break
        default: return
        }
        if profileSync.shouldOffer {
            profileSync.markOffered()
            router.presentAfterTransition(.profileSync)
        } else if !settings.onboardingDone,
                  settingsSync.pulledFor == listener || profileSync.settledFor == accounts.activeAccountId {
            router.presentAfterTransition(.listeningQuiz)
        }
    }

    /// The profile sync wrote `keys` underneath the stores that keep a copy of them.
    private func profileWritten(_ keys: Set<String>) {
        HomePins.shared.reload()
        HiddenSongs.shared.reload()
        MutedArtistsStore.shared.reload()
        TabLayout.shared.reload()
        AIPlaylistAccounts.shared.reload()
        searchHistory.reload()
        if keys.contains("def." + LanguageBundle.overrideKey) { languageRevision += 1 }
        if keys.contains(ProfileValues.credentialPrefix + DeviceConnect.secretName) { connect.secretChanged() }
        if keys.contains("cred.spotify_spdc_token") {
            let tokens = spotifyTokens
            Task { await tokens.reset() }
        }
    }

    func scenePhaseChanged(_ phase: ScenePhase) {
        isInForeground = phase == .active
        if phase == .active {
            // Activation diagnostics. One cheap line per activation so a user's pasted log can answer:
            // which build, which kind of in-app page was on top (for example the sign-in web view),
            // whether the app published anything to the system, and where the audio is
            // routed. It is kept in Release builds, so it carries no titles, ids or device names.
            let top = router.path(for: router.selectedTab).last.map { route in
                // The case name only: describing the whole route would build its payload (ids, titles) just to cut it off.
                Mirror(reflecting: route).children.first?.label ?? String(describing: route)
            } ?? "root"
            let nowPlayingSet = MPNowPlayingInfoCenter.default().nowPlayingInfo != nil
            // The route is read off the main thread: it is a synchronous call to the audio server, up to
            // 170 ms on Bluetooth, and this runs every time the app comes to the front.
            Task.detached(priority: .utility) {
                let outputs = AVAudioSession.sharedInstance().currentRoute.outputs.prefix(4).map(\.portType.rawValue)
                TrackLog.i("Activation", "bundle=\(Bundle.main.bundleIdentifier ?? "?") top=\(top) np=\(nowPlayingSet) route=\(outputs)")
            }
            if started {
                syncAccount(force: false)
                connect.foreground()
            }
        }
        if phase == .background {
            // Held open until the list is on disk: the process may be suspended a moment from now.
            let token = UIApplication.shared.beginBackgroundTask(withName: "offline-backup")
            Task {
                await offlineBackup.flush()
                UIApplication.shared.endBackgroundTask(token)
            }
            didEnterBackground()
        }
    }

    /// Changes the in-app language (nil follows the system) and rebuilds the UI in it.
    func setLanguage(_ code: String?) {
        LanguageBundle.override = code
        languageRevision += 1
    }

    // MARK: - Links

    /// A URL opened into the app (`onOpenURL`, a Universal Link, the Share Extension).
    func open(_ url: URL) {
        guard let link = DeepLink.parse(url) else { return }
        handle(link)
    }

    func handle(_ link: DeepLink) {
        let repository = self.repository
        router.handle(link, player: player) { videoId in
            try? await repository.trackLinks(videoId: videoId)
        }
    }

    // MARK: - Files and shares behind rows

    private func savedFile(for song: Song) -> SavedAudioFile? {
        let library = downloadLibrary
        guard let url = library.savedFileURL(for: song.videoId) else { return nil }
        let record = library.records[song.videoId]
        let isYouTube = record.map { $0.origin == .download && url.pathExtension.lowercased() == "m4a" && ($0.downloadFormat?.hasPrefix("AAC") ?? true) } ?? false
        return SavedAudioFile(url: url, isYouTubeOrigin: isYouTube)
    }

    private func networkSource(for song: Song) -> (any AudioRangeDataSource)? {
        if SmbConfig.isSmbId(song.videoId), let stream = song.localUri, SmbConfig.isSmbUrl(stream), settings.isSMBConfigured {
            let credentials = SmbCredentials(host: settings.smbHost, share: settings.smbShare, basePath: settings.smbBasePath,
                                             username: settings.smbUsername, password: settings.smbPassword)
            let client = SmbClient(credentials: credentials, pool: smbPool(for: credentials))
            let source = SmbAudioSource(streamURL: stream, client: client)
            return NetworkShareAudioSource(contentInfo: { try await source.contentInfo() }, read: { try await source.read($0) })
        }
        if WebDavConfig.isWebDavId(song.videoId), let file = WebDavConfig.fileUrlOf(song.videoId), settings.isWebDAVConfigured {
            let credentials = WebDavCredentials(url: settings.webdavUrl, username: settings.webdavUsername, password: settings.webdavPassword)
            let source = WebDavAudioSource(fileURL: file, client: WebDavClient(), credentials: credentials)
            return NetworkShareAudioSource(contentInfo: { try await source.contentInfo() }, read: { try await source.read($0) })
        }
        return nil
    }

    @ObservationIgnored private var smbPools: [SmbCredentials: SmbConnectionPool] = [:]
    /// What dials a share; tests stand in a share held in memory. Set before the first read.
    @ObservationIgnored var smbSessionFactory: any SmbSessionFactory = AmSmbSessionFactory()

    /// One pooled SMB session per credentials set, as NetworkLibrary expects.
    func smbPool(for credentials: SmbCredentials) -> SmbConnectionPool {
        if let pool = smbPools[credentials] { return pool }
        let pool = SmbConnectionPool(credentials: credentials, factory: smbSessionFactory)
        smbPools[credentials] = pool
        return pool
    }

    // MARK: - Versions

    /// The music video for a song, or the song for a music video (InnerTube's resolveAudio /
    /// resolveVideo with Sources' track matcher).
    private func otherVersion(of song: Song) async -> Song? {
        if song.isVideo {
            let audio = await repository.resolveAudio(for: song, using: TrackMatcherVersions())
            return audio.videoId == song.videoId ? nil : audio
        }
        return await repository.resolveVideo(for: song, using: TrackMatcherVersions())
    }

    /// The Dolby Atmos switch, readable from the stream factory's background closures.
    nonisolated static let atmosSetting = AtomicFlag(true)
}

/// A Bool readable from any thread.
final class AtomicFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Bool

    init(_ value: Bool) { stored = value }

    var value: Bool {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

/// A value readable and writable from any thread.
final class LockedValue<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value

    init(_ value: Value) { stored = value }

    var value: Value {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

/// NetworkLibrary's SMB and WebDAV byte sources behind AudioCache's protocol ("the app adapts in
/// one line" — NetworkLibrary report): the module can't import AudioCache, so the shapes meet here.
struct NetworkShareAudioSource: AudioRangeDataSource {
    let contentInfoProvider: @Sendable () async throws -> RemoteContentInfo
    let reader: @Sendable (Range<Int64>) async throws -> Data

    init(contentInfo: @escaping @Sendable () async throws -> RemoteContentInfo, read: @escaping @Sendable (Range<Int64>) async throws -> Data) {
        contentInfoProvider = contentInfo
        reader = read
    }

    func contentInfo() async throws -> AudioContentInfo {
        let info = try await contentInfoProvider()
        return AudioContentInfo(contentLength: info.contentLength, mimeType: info.mimeType ?? RemoteMimeTypes.mimeType(forExtension: info.fileExtension))
    }

    func read(_ range: Range<Int64>) async throws -> Data {
        try await reader(range)
    }
}

/// Sources' track matcher as InnerTube's version matcher (song ↔ music video).
struct TrackMatcherVersions: SongVersionMatching {
    func searchQueries(for song: Song) -> [String] {
        TrackMatcher.queries(TrackMatcher.targetOf(song))
    }

    func bestMatch(among candidates: [Song], for song: Song) -> Song? {
        TrackMatcher.best(candidates, TrackMatcher.targetOf(song))
    }

    func bestOfficialAudio(forVideo song: Song, among candidates: [Song]) -> Song? {
        TrackMatcher.bestOfficialAudioForVideo(candidates, TrackMatcher.targetOf(song))
    }

    func readingsOfTitle(of song: Song) -> [Song] {
        TrackMatcher.readingsOfTitle(TrackMatcher.targetOf(song)).map { reading in
            var read = song
            read.title = reading.title
            read.artist = reading.artist
            return read
        }
    }

    func sameRecording(among candidates: [Song], asReading reading: Song) -> Song? {
        TrackMatcher.sameRecording(candidates, TrackMatcher.targetOf(reading))
    }
}

extension AppModel {
    /// A track's synced lyrics for Automix's loop mix (Android's `PlaybackService.loopMixLyrics`),
    /// which lets a loop be vouched instrumental by when its lines are sung rather than by the vocal
    /// model. Only with synced lyrics switched on, and never for longer than four seconds: the
    /// vocal mask stands in for whatever doesn't come.
    func loopMixLyrics(for song: Song, seconds: Double) async -> LyricsResult? {
        let preferences = LyricsPreferences(settings: settings)
        guard preferences.syncedLyricsEnabled else { return nil }
        let track = LyricsTrack(
            videoId: song.videoId, title: song.title, artist: song.artist, album: song.albumName,
            durationMs: seconds > 0 ? Int(seconds * 1_000) : song.durationMillis,
            localFileURL: PlaybackSourceFactory.localFileURL(of: song)
        )
        let repository = lyrics
        return await withTaskGroup(of: LyricsResult?.self) { group in
            group.addTask { await repository.lyrics(for: track, preferences: preferences) }
            group.addTask {
                try? await Task.sleep(for: .seconds(4))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }
}

extension LyricsPreferences {
    /// The listener's lyric settings as the Lyrics module reads them.
    @MainActor
    init(settings: AppSettings) {
        // Core and Lyrics each declare `LyricsSource` with the same raw values (Android's enum
        // names); settings hold Core's, the repository takes its own.
        self.init(
            syncedLyricsEnabled: settings.syncedLyrics,
            enabledSources: Set(settings.lyricsSources.compactMap { Lyrics.LyricsSource(rawValue: $0.rawValue) }),
            sourceOrder: settings.lyricsSourceOrder.compactMap { Lyrics.LyricsSource(rawValue: $0.rawValue) },
            prioritizeSyllableSync: settings.prioritizeSyllableSync,
            offsetMs: settings.lyricsOffsetMs,
            translationLanguage: settings.translationLanguage,
            blurUnfocusedLines: settings.lyricsBlur,
            paxSenixAPIKey: settings.paxSenixApiKey
        )
    }
}

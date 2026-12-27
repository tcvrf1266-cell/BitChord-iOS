import BitChordCore
import Connect
import Foundation
import Integrations
import Lyrics
import PlaybackQueue
import Sources
import UIKit

/// BitChord Connect in the app: ``ConnectHub`` on this device's player, network and settings.
///
/// Devices of the listener's own profile (``ProfileSync``) recognise each other by a secret the
/// profile carries; any other device with BitChord, a television or a computer, is paired once by
/// comparing a code. All of it stays on the local network, and with the setting off there is no
/// announcement, no search and no permission question.
@MainActor
final class DeviceConnect {
    /// The profile's secret, in the Keychain and in the profile (``ProfileValues/credentialNames``).
    nonisolated static let secretName = "connect_profile_secret"
    private static let identityKey = "connect_device_identity"

    let hub: ConnectHub
    private unowned let app: AppModel
    private let credentials: any CredentialStoring
    private var trackers: [ChangeTracker] = []
    private var secret: Data?
    /// Screens up that show the devices, and so a code by themselves.
    private var screens = 0

    init(app: AppModel, network: any ConnectNetwork = ConnectLocalNetwork(), credentials: any CredentialStoring = KeychainStore(),
         defaults: UserDefaults = .standard) {
        self.app = app
        self.credentials = credentials
        let settings = app.settings
        let id = Self.deviceID(defaults: defaults)
        let holder = SecretHolder()
        hub = ConnectHub(
            queue: app.queue, player: app.player, network: network, store: ConnectDeviceStore(credentials: credentials), defaults: defaults,
            identity: {
                ConnectIdentity(id: id, name: Self.name(settings: settings), platform: Self.platform, form: Self.form,
                                app: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
            },
            accountSecret: { holder.owner?.secret }
        )
        holder.owner = self
        hub.onNotice = { [weak self] in self?.show($0) }
        hub.onFavorite = { [likeState = app.likeState] id, liked in likeState.set(liked ? .like : .indifferent, for: id) }
        hub.lyrics = { [weak self] in await self?.lyrics(for: $0) ?? ConnectLyrics(id: $0.id, found: false) }
        hub.sources = { [registry = app.sourceRegistry] in Self.shared(registry) }
        hub.profile = { [sync = app.profileSync] in Self.profile(sync, credentials) }
        hub.onProfileAsked = { [weak self, router = app.router] in
            if self?.screens == 0 { router.presentAfterTransition(.connectDevices) }
        }
        app.player.remoteSpeaker = hub.speaker
    }

    @MainActor
    private final class SecretHolder {
        weak var owner: DeviceConnect?
    }

    func start() {
        guard trackers.isEmpty else { return }
        secret = readSecret()
        app.player.addObserver(self)
        let settings = app.settings, player = app.player, sync = app.profileSync, router = app.router, hub = hub, registry = app.sourceRegistry
        trackers = [
            ChangeTracker.track({ settings.connectDevices }) { on in
                if on { hub.start() } else { hub.stop() }
            },
            ChangeTracker.track({ settings.connectDeviceName }, initial: false) { _ in hub.identityChanged() },
            ChangeTracker.track({ Self.shared(registry) }, initial: false) { _ in hub.sourcesChanged() },
            ChangeTracker.track({ sync.status == .connected ? sync.connection : nil }, initial: false) { if $0 != nil { hub.profileChanged() } },
            // The profile's secret is made once a sync has shown there is none yet.
            ChangeTracker.track({ settings.connectDevices && sync.connection != nil && sync.lastSync != nil }) { [weak self] ready in
                if ready { self?.makeSecretIfNeeded() }
            },
            // Every member of a party hears its own device.
            ChangeTracker.track({ player.isInParty }, initial: false) { inParty in
                if inParty, hub.speaker.isActive { hub.bringBack() }
            },
            // Another device asks to pair: its code comes up wherever the listener is.
            ChangeTracker.track({ hub.pairing }, initial: false) { [weak self] pairing in
                if case .asked? = pairing, self?.screens == 0 { router.presentAfterTransition(.connectDevices) }
            },
        ]
    }

    func foreground() { hub.foreground() }

    func screenAppeared() { screens += 1 }
    func screenDisappeared() { screens = max(screens - 1, 0) }

    #if targetEnvironment(macCatalyst)
    private static let platform = "macos"
    private static var form: String { MacHardware.isLaptop ? "laptop" : "desktop" }
    #else
    private static let platform = "ios"
    private static var form: String { UIDevice.current.userInterfaceIdiom == .pad ? "tablet" : "phone" }
    #endif

    /// "iPhone" or "iPad" unless the listener chose a name: iOS keeps the real one from apps.
    static func name(settings: AppSettings) -> String {
        let chosen = settings.connectDeviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        return chosen.isEmpty ? ownName : String(chosen.prefix(40))
    }

    /// What this device is called while the listener hasn't named it.
    static var ownName: String {
        #if targetEnvironment(macCatalyst)
        MacHardware.name
        #else
        UIDevice.current.name
        #endif
    }

    /// Random, and new on a phone that was set up from another one's backup.
    private static func deviceID(defaults: UserDefaults) -> String {
        let vendor = UIDevice.current.identifierForVendor?.uuidString ?? ""
        let kept = defaults.dictionary(forKey: identityKey) as? [String: String]
        if let kept, let id = kept["id"], vendor.isEmpty || kept["vendor"] == vendor { return id }
        let id = ConnectCrypto.randomID()
        defaults.set(["id": id, "vendor": vendor], forKey: identityKey)
        return id
    }

    // MARK: Sources

    /// The add-ons in use here, for a television or a computer to play from; nil while the stored
    /// ones can't be read.
    private static func shared(_ registry: SourceRegistry) -> [ConnectAddon]? {
        guard registry.storeIsReadable else { return nil }
        return SourceRegistry.enabledConfigs(registry.configs).filter { $0.kind == .addon }
            .map { ConnectAddon(url: $0.baseUrl, name: $0.displayName, quality: $0.pickedQuality) }
    }


    // MARK: The profile

    /// This device's sign-in to the listener's profile, for a television or a computer of theirs.
    private static func profile(_ sync: ProfileSync, _ credentials: any CredentialStoring) -> ConnectProfileGrant? {
        guard sync.status == .connected, let token = try? credentials.string(forKey: GoogleDriveAppFolder.credentialKey) else { return nil }
        return ConnectProfileGrant(client: ProfileSync.clientID, token: token)
    }

    // MARK: What the listener has yet to answer

    enum Question: Equatable {
        /// It is waiting to hear whether it may use the listener's profile.
        case profile(ConnectHub.Device)
        /// Paired by code, and not yet told whether it may use the sources.
        case sources(ConnectHub.Device)
    }

    /// What is still to be answered about the device with this id, and with none about any of them.
    func question(about id: String? = nil) -> Question? {
        let devices = id.map { id in hub.devices.filter { $0.id == id } } ?? hub.devices
        return Self.question(devices, hasSources: Self.shared(app.sourceRegistry)?.isEmpty == false)
    }

    static func question(_ devices: [ConnectHub.Device], hasSources: Bool) -> Question? {
        if let device = devices.first(where: \.asksForProfile) { return .profile(device) }
        guard hasSources else { return nil }
        // The profile brings the sources with it.
        return devices.first { $0.standing == .connected && $0.sharesSources == nil && $0.sharesProfile != true && $0.platform != "ios" }
            .map(Question.sources)
    }

    // MARK: The profile's secret

    private func readSecret() -> Data? {
        guard let text = try? credentials.string(forKey: Self.secretName), let data = Data(base64Encoded: text), data.count >= 32 else { return nil }
        return data
    }

    private func makeSecretIfNeeded() {
        guard readSecret() == nil else { return secretChanged() }
        let made = ConnectCrypto.random(32)
        do {
            try credentials.setString(made.base64EncodedString(), forKey: Self.secretName)
        } catch {
            DebugLog.w("Connect", "the profile's secret could not be saved", error: error)
            return
        }
        DebugLog.i("Connect", "made the profile's secret: its other devices will recognise this one after their next sync")
        secretChanged()
    }

    /// Another device's secret came in with the profile, or this one just made it.
    func secretChanged() {
        let now = readSecret()
        guard now != secret else { return }
        secret = now
        hub.identityChanged()
    }

    // MARK: What the listener is told

    private func show(_ notice: ConnectHub.Notice) {
        let player = app.player
        switch notice {
        case .connectFailed(let name, let failure):
            let message = switch failure {
            case .declined: L10n.connectDeclined(name)
            case .busy: L10n.connectBusy(name)
            case .timedOut: L10n.connectNoAnswer(name)
            case .version: L10n.connectVersion(name)
            default: L10n.connectUnreachable(name)
            }
            player.notice = QueueNotice(message: message, symbol: AppSymbol.error)
        case .nothingToPlay(let name): player.notice = QueueNotice(message: L10n.connectCannotPlay(name), symbol: AppSymbol.error)
        case .lost(let name): player.notice = QueueNotice(message: L10n.connectLost(name), symbol: AppSymbol.error)
        case .playingHereNow(let name): player.notice = QueueNotice(message: L10n.connectPlayingHereNow(name), symbol: "tv.and.hifispeaker.fill")
        case .passedOver(let title, let name): player.notice = QueueNotice(message: L10n.connectPassedOver(title, name), symbol: AppSymbol.error)
        }
    }

    // MARK: Lyrics for a computer

    /// From what this device has on screen where it is the same song, else a lookup of its own: a
    /// computer takes "none" for an answer and doesn't look again.
    private func lyrics(for request: ConnectLyricsRequest) async -> ConnectLyrics {
        let track = LyricsTrack(videoId: request.id, title: request.title, artist: request.artist, album: request.album,
                                durationMs: Int(clamping: request.durationMs))
        guard let found = await app.lyrics.lyrics(for: track, preferences: LyricsPreferences(settings: app.settings)), !found.lines.isEmpty else {
            return ConnectLyrics(id: request.id, found: false)
        }
        return ConnectLyrics(id: request.id, found: true, source: Self.sourceID(found.source), label: found.source.label, lines: found.lines.map(Self.line))
    }

    /// What the computer app calls the same database.
    private static func sourceID(_ source: LyricsSource) -> String {
        switch source {
        case .biniLyrics: return "bini"
        case .youtubeTranscript: return "youtube-captions"
        default: return source.rawValue.lowercased().replacingOccurrences(of: "_", with: "-")
        }
    }

    private static func line(_ line: LyricLine) -> ConnectLyrics.Line {
        ConnectLyrics.Line(timeMs: line.timeMs, text: line.text,
                           words: line.words.map { ConnectLyrics.Word(startMs: $0.startMs, endMs: $0.endMs, text: $0.text) },
                           sungUntilMs: line.sungUntilMs, background: line.background.map(Self.line),
                           alignment: line.alignment == .end ? "end" : "start")
    }
}

extension DeviceConnect: PlaybackEventObserver {
    func playback(didStart song: Song, durationMs: Int64, isPlaying: Bool, previous: Song?, previousListened: Bool, previousPositionMs: Int64) {
        if isPlaying { hub.playedHere() }
    }

    func playback(didChangeLike status: LikeStatus, song: Song) { hub.liked(song.videoId, status == .like) }
}

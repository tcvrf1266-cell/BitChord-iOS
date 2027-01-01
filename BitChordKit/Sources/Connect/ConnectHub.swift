import BitChordCore
import Foundation
import Observation
import PlaybackQueue

/// This device's own player, for handing the music over and taking it back.
@MainActor
public protocol ConnectLocalPlayer: ConnectPlayer {
    /// False in a Listen Together party: every member hears its own device.
    var connectMayMove: Bool { get }
    /// Stops the audio here because another device has it from now on.
    func connectHandedOver()
    /// The music is here again: the queue's current song at `positionMs`.
    func connectTookBack(atMs positionMs: Int64, play: Bool)
}

/// Every device of the listener's, and which one plays: finds them, keeps a sealed session with each,
/// and moves the music between them.
///
/// Whoever is found on the network and known (paired by code, or of the same profile) is connected to
/// without being asked. A session that drops is looked for again; the device playing gets
/// ``graceSeconds`` before the music is shown as paused here. It never starts by itself.
@MainActor
@Observable
public final class ConnectHub {
    public struct Device: Identifiable, Equatable, Sendable {
        public enum Standing: Equatable, Sendable {
            /// In session: a tap moves the music at once.
            case connected
            /// Seen on the network and known; being connected to.
            case nearby
            /// Seen on the network, never paired.
            case new
            /// A computer that calls this device and doesn't know it: it can't be called back, so
            /// pairing starts on its side.
            case calling
            /// Known, not seen.
            case away
        }

        public var id: String
        public var name: String
        public var platform: String
        public var form: String
        public var standing: Standing
        /// What it plays by itself or for another device.
        public var playing: ConnectTrack?
        /// Whether it uses this device's sources; nil while the listener hasn't been asked.
        public var sharesSources: Bool?
        /// Whether it is signed in to the listener's profile through this device; nil while they haven't been asked.
        public var sharesProfile: Bool?
        /// It is waiting for the listener to say whether it may.
        public var asksForProfile = false

        public init(id: String, name: String, platform: String, form: String, standing: Standing, playing: ConnectTrack? = nil,
                    sharesSources: Bool? = nil, sharesProfile: Bool? = nil, asksForProfile: Bool = false) {
            self.id = id
            self.name = name
            self.platform = platform
            self.form = form
            self.standing = standing
            self.playing = playing
            self.sharesSources = sharesSources
            self.sharesProfile = sharesProfile
            self.asksForProfile = asksForProfile
        }
    }

    public enum Pairing: Equatable, Sendable {
        /// This device asked: the other shows the same code and has to accept.
        case waiting(ConnectPairingRequest)
        /// Another device asks to pair with this one.
        case asked(ConnectPairingRequest)
        /// This device was told to pair with one that only calls: the listener goes on there.
        case invited(ConnectNearby)
    }

    public enum Notice: Equatable, Sendable {
        case connectFailed(name: String, ConnectFailure)
        case nothingToPlay(name: String)
        case lost(name: String)
        case playingHereNow(name: String)
        case passedOver(title: String, name: String)
    }

    // MARK: What the screens show

    /// In session, nearby, then away; by name.
    public private(set) var devices: [Device] = []
    public private(set) var pairing: Pairing?
    /// The device a tap is still connecting to.
    public private(set) var connecting: String?
    /// The user hasn't let the app use the local network.
    public private(set) var isNetworkDenied = false
    public private(set) var isRunning = false
    public let speaker: ConnectSpeaker

    // MARK: Collaborators

    @ObservationIgnored public var onNotice: (@MainActor (Notice) -> Void)?
    /// This device's own answer to another's question about a track's lyrics.
    @ObservationIgnored public var lyrics: (@MainActor (ConnectLyricsRequest) async -> ConnectLyrics)?
    @ObservationIgnored public var onFavorite: (@MainActor (_ id: String, _ liked: Bool) -> Void)?
    /// The add-ons played from here, in the listener's order; nil while they can't be read.
    @ObservationIgnored public var sources: (@MainActor () -> [ConnectAddon]?)?
    /// This device's sign-in to the listener's profile; nil while it has none.
    @ObservationIgnored public var profile: (@MainActor () -> ConnectProfileGrant?)?
    /// The listener asked for their profile on another device just now, and has to say yes on this one.
    @ObservationIgnored public var onProfileAsked: (@MainActor () -> Void)?
    @ObservationIgnored public let store: ConnectDeviceStore
    @ObservationIgnored private let queue: PlaybackQueueController
    @ObservationIgnored private let receiver: ConnectReceiver
    @ObservationIgnored private weak var player: (any ConnectLocalPlayer)?
    @ObservationIgnored private let network: any ConnectNetwork
    @ObservationIgnored private let identity: @MainActor () -> ConnectIdentity
    @ObservationIgnored private let accountSecret: @MainActor () -> Data?
    @ObservationIgnored private let now: @MainActor () -> TimeInterval

    // MARK: State

    private final class Session {
        let link: ConnectLink
        let since: TimeInterval
        var heard: TimeInterval
        var pinged: TimeInterval?
        var state: ConnectState?
        var queue: ConnectQueue?
        var reader: Task<Void, Never>?

        init(link: ConnectLink, at time: TimeInterval) {
            self.link = link
            since = time
            heard = time
        }
    }

    @ObservationIgnored private var sessions: [String: Session] = [:]
    @ObservationIgnored private var nearby: [String: ConnectNearby] = [:]
    @ObservationIgnored private var dialling: [String: Task<Void, Never>] = [:]
    /// Failed or dropped connections in a row, and when the next try is due.
    @ObservationIgnored private var retries: [String: (count: Int, due: TimeInterval)] = [:]
    /// Computers that called without being known here, and when they last did.
    @ObservationIgnored private var callers: [String: (who: ConnectNearby, at: TimeInterval)] = [:]
    /// The caller picked here: the music goes there once it has paired.
    @ObservationIgnored private var invited: String?
    /// Said it doesn't know this device: only a code helps.
    @ObservationIgnored private var strangers: Set<String> = []
    @ObservationIgnored private var askingForProfile: Set<String> = []
    @ObservationIgnored private var events: Task<Void, Never>?
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var pairingAnswer: CheckedContinuation<Bool, Never>?
    @ObservationIgnored private var selection = 0
    @ObservationIgnored private var lostAt: TimeInterval?
    @ObservationIgnored private var lastSent: (state: ConnectState, at: TimeInterval)?
    @ObservationIgnored private var lastSentQueue: ConnectQueue?
    /// The device whose queue plays here.
    @ObservationIgnored private var servedBy: String?
    /// The last device picked, taken up again when it is found still playing while nothing plays here.
    @ObservationIgnored private var remembered: String? {
        didSet { if remembered != oldValue { defaults.set(remembered, forKey: Self.rememberedKey) } }
    }
    @ObservationIgnored private let defaults: UserDefaults

    static let rememberedKey = "connect_last_speaker"
    static let graceSeconds: TimeInterval = 12
    static let quietSeconds: TimeInterval = 15
    static let deadSeconds: TimeInterval = 25
    static let driftMs: Int64 = 700
    /// How long a caller stays listed: an open computer calls every 12 seconds.
    static let callerSeconds: TimeInterval = 90
    static let maxCallers = 8

    public init(queue: PlaybackQueueController, player: any ConnectLocalPlayer, network: any ConnectNetwork, store: ConnectDeviceStore,
                defaults: UserDefaults, identity: @escaping @MainActor () -> ConnectIdentity, accountSecret: @escaping @MainActor () -> Data? = { nil },
                now: @escaping @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.queue = queue
        self.player = player
        self.network = network
        self.store = store
        self.defaults = defaults
        self.identity = identity
        self.accountSecret = accountSecret
        self.now = now
        receiver = ConnectReceiver(queue: queue, player: player)
        remembered = defaults.string(forKey: Self.rememberedKey)
        let outbox = Outbox()
        speaker = ConnectSpeaker(queue: queue, now: now) { outbox.send?($0, $1) }
        outbox.send = { [weak self] id, message in self?.sessions[id]?.link.send(message) }
        speaker.onUnplayable = { [weak self] song, peer in self?.onNotice?(.passedOver(title: song.title, name: peer.name)) }
        speaker.onRefused = { [weak self] peer in
            self?.log("\(peer.name) could not play the queue")
            self?.onNotice?(.nothingToPlay(name: peer.name))
            self?.bringBack(telling: false)
        }
        observeQueue()
    }

    private final class Outbox {
        var send: (@MainActor (String, ConnectMessage) -> Void)?
    }

    private func log(_ line: String) { DebugLog.i("Connect", line) }

    // MARK: - Running

    public func start() {
        guard !isRunning else { return }
        isRunning = true
        log("on: listening and looking for devices (\(store.records.count) known)")
        openNetwork()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                // Four times a second while a scrubber may be following another device's clock.
                try? await Task.sleep(nanoseconds: self?.sessions.isEmpty == false ? 250_000_000 : 1_000_000_000)
                self?.tick()
            }
        }
    }

    /// Off: the sessions end, and music playing on another device plays on there, shown paused here.
    public func stop() {
        guard isRunning else { return }
        isRunning = false
        log("off")
        cancelPairing()
        cancelSelection()
        if speaker.isActive { letGo() }
        ticker?.cancel()
        ticker = nil
        events?.cancel()
        events = nil
        network.stop()
        dialling.values.forEach { $0.cancel() }
        dialling = [:]
        for session in sessions.values { end(session, reason: "off") }
        sessions = [:]
        nearby = [:]
        callers = [:]
        strangers = []
        retries = [:]
        lostAt = nil
        isNetworkDenied = false
        serve(nil)
        refreshDevices()
    }

    /// Back on screen after a time suspended: sockets and the announcement may be dead without
    /// anyone having said so.
    public func foreground() {
        guard isRunning else { return }
        retries = [:]
        strangers = []
        openNetwork()
        if lostAt != nil { lostAt = now() }
        for session in sessions.values {
            session.heard = min(session.heard, now() - Self.quietSeconds)
            session.pinged = nil
            probe(session)
        }
    }

    /// The name, or the profile's secret, changed: what others are told is out of date.
    public func identityChanged() {
        guard isRunning else { return }
        strangers = []
        let name = identity().name
        sessions.values.forEach { $0.link.send(.device(name: name)) }
        openNetwork()
    }

    private func openNetwork() {
        events?.cancel()
        let stream = network.start(as: identity())
        events = Task { [weak self] in
            for await event in stream {
                guard let self, !Task.isCancelled else { return }
                self.handle(event)
            }
        }
    }

    private func handle(_ event: ConnectNetworkEvent) {
        switch event {
        case .nearby(let found):
            let own = identity().id
            let before = Set(nearby.keys)
            nearby = Dictionary(found.filter { $0.id != own }.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
            for id in nearby.keys where !before.contains(id) {
                retries[id] = nil
                strangers.remove(id)
                log("found \(nearby[id]?.name ?? id) (\(nearby[id]?.platform ?? "?"))")
            }
            for id in before where nearby[id] == nil { log("\(name(of: id)) is no longer announced") }
            dialKnown()
            refreshDevices()
        case .incoming(let socket):
            answer(socket)
        case .permission(let granted):
            guard isNetworkDenied == granted else { return }
            isNetworkDenied = !granted
            log(granted ? "local network allowed" : "the local network is not allowed for BitChord in iOS Settings")
        }
    }

    // MARK: - Connecting

    private var keys: ConnectKeys { ConnectKeys(paired: store.keys, accountSecret: accountSecret()) }

    /// Connects to every known device in reach that has no session yet.
    private func dialKnown() {
        guard isRunning else { return }
        let me = identity(), own = me.id
        for device in nearby.values where sessions[device.id] == nil && dialling[device.id] == nil && !strangers.contains(device.id) {
            guard store.record(device.id)?.key != nil || accountSecret() != nil else { continue }
            if let retry = retries[device.id], now() < retry.due { continue }
            // Two iPhones each see the other: the one with the smaller id dials, the other only if it
            // hasn't heard from it soon. A Mac running this same app leaves it to the iPhone, which
            // takes it for a computer and dials at once.
            let isTheirs = device.platform == me.platform ? device.id < own : device.platform == "ios" && me.platform == "macos"
            if isTheirs, retries[device.id] == nil {
                retries[device.id] = (0, now() + 3)
                continue
            }
            connect(to: device.id)
        }
    }

    private func connect(to id: String) {
        dialling[id] = Task { [weak self] in
            guard let self else { return }
            do {
                let link = try await open(id, pairing: nil)
                dialling[id] = nil
                adopt(link)
            } catch {
                dialling[id] = nil
                guard !Task.isCancelled else { return }
                failed(id, error)
            }
            refreshDevices()
        }
    }

    private func open(_ id: String, pairing: (@Sendable (ConnectPairingRequest) -> Void)?) async throws -> ConnectLink {
        do {
            return try await open(id, keys: keys, pairing: pairing)
        } catch ConnectFailure.unpaired where pairing != nil {
            // It holds another key than this device's: they pair afresh.
            return try await open(id, keys: ConnectKeys(), pairing: pairing)
        }
    }

    private func open(_ id: String, keys: ConnectKeys, pairing: (@Sendable (ConnectPairingRequest) -> Void)?) async throws -> ConnectLink {
        let socket = try await network.dial(id)
        return try await withTaskCancellationHandler {
            try await ConnectHandshake.dial(socket, as: identity(), keys: keys, pairing: pairing)
        } onCancel: {
            socket.close(reason: "cancelled")
        }
    }

    private func failed(_ id: String, _ error: any Error) {
        let name = nearby[id]?.name ?? store.record(id)?.name ?? id
        if case ConnectFailure.unpaired = error {
            strangers.insert(id)
            log("\(name) doesn't know this device: a code is needed")
            return
        }
        let count = min((retries[id]?.count ?? 0) + 1, 6)
        retries[id] = (count, now() + min(pow(2, Double(count)), 60))
        log("\(name) could not be reached (\(error)), try \(count)")
    }

    private func answer(_ socket: any ConnectSocket) {
        let own = identity(), keys = keys
        let caller = Caller()
        Task { [weak self] in
            do {
                let link = try await ConnectHandshake.answer(socket, as: own, keys: keys, stranger: { [weak self] hello in
                    await self?.called(by: hello, caller) ?? false
                }) { [weak self] request in
                    guard let self else { return false }
                    return try await self.ask(request)
                }
                guard let self, self.isRunning else { return link.close(reason: "off") }
                self.adopt(link)
            } catch {
                // An unknown computer hangs up after every hello, and was logged when it was first listed.
                if caller.isListed, case ConnectFailure.closed = error { return }
                self?.log("\(caller.name ?? "a device") that called was not let in (\(error))")
            }
        }
    }

    /// Who is calling, as far as they have said.
    @MainActor
    private final class Caller {
        var name: String?
        var isListed = false
    }

    /// A device this one doesn't know says hello: a computer is listed, and told when it is the one just picked.
    private func called(by hello: ConnectHello, _ caller: Caller) -> Bool {
        guard isRunning else { return false }
        caller.name = hello.name
        // Any other device is announced, and listed for as long as it is.
        guard hello.isComputer else { return false }
        if callers[hello.id] == nil {
            guard callers.count < Self.maxCallers else { return false }
            log("\(hello.name) (\(hello.platform) \(hello.app)) calls and isn't paired: listed")
        }
        caller.isListed = true
        callers[hello.id] = (ConnectNearby(id: hello.id, name: hello.name, platform: hello.platform, form: hello.form), now())
        refreshDevices()
        return invited == hello.id
    }

    /// The session replaces an older one with the same device. When two devices dial each other at
    /// once, both keep the connection the smaller id opened.
    private func adopt(_ link: ConnectLink) {
        let id = link.peer.id
        if let old = sessions[id] {
            let own = identity().id
            func preferred(_ link: ConnectLink) -> Bool { link.dialled == (own < id) }
            if now() - old.since < 5, preferred(old.link), !preferred(link) {
                link.close(reason: "duplicate")
                return
            }
            end(old, reason: "replaced")
        }
        store.keep(link.peer, key: link.newKey)
        callers[id] = nil
        retries[id] = nil
        strangers.remove(id)
        let session = Session(link: link, at: now())
        sessions[id] = session
        let name = name(of: id)
        log("connected to \(name) (\(link.peer.platform) \(link.peer.app), \(link.newKey != nil ? "paired" : link.sameProfile ? "same profile" : "known"))")
        session.reader = Task { [weak self] in
            do {
                while !Task.isCancelled {
                    let message = try await link.receive()
                    guard let self, self.sessions[id] === session else { return }
                    session.heard = self.now()
                    session.pinged = nil
                    self.received(message, from: id, session)
                }
            } catch {
                self?.dropped(session, id, error)
            }
        }
        link.send(.control(ConnectControl("sync")))
        // Taken back while it was away. It only heeds the device that gave it the sign-in.
        if store.record(id)?.sharesProfile == false { link.send(.profile(.withdrawn)) }
        publish(to: session)
        if speaker.peer?.id == id {
            lostAt = nil
            speaker.reconnected(as: peer(id))
        }
        refreshDevices()
        if invited == id { paired(id) }
    }

    /// The computer picked here has paired: what it was picked for.
    private func paired(_ id: String) {
        invited = nil
        selection += 1
        let token = selection
        Task { [weak self] in
            // What it plays arrives right behind the connection.
            try? await Task.sleep(nanoseconds: 400_000_000)
            if let self, selection == token, sessions[id] != nil { move(to: id) }
        }
    }

    private func end(_ session: Session, reason: String) {
        session.reader?.cancel()
        session.link.close(reason: reason)
    }

    private func dropped(_ session: Session, _ id: String, _ error: any Error) {
        guard sessions[id] === session else { return }
        sessions[id] = nil
        session.link.close(reason: "dropped")
        log("lost \(name(of: id)) after \(Int(now() - session.since)) s (\(error))")
        if servedBy == id { serve(nil) }
        if speaker.peer?.id == id {
            speaker.connectionLost()
            lostAt = now()
        }
        retries[id] = (1, now() + 1)
        refreshDevices()
    }

    private func probe(_ session: Session) {
        guard session.pinged == nil else { return }
        session.pinged = now()
        session.link.send(.ping(Int64(now() * 1_000)))
    }

    private func name(of id: String) -> String { store.record(id)?.name ?? sessions[id]?.link.peer.name ?? nearby[id]?.name ?? callers[id]?.who.name ?? id }

    private func peer(_ id: String) -> ConnectSpeaker.Peer {
        guard let hello = sessions[id]?.link.peer else { return ConnectSpeaker.Peer(id: id, name: name(of: id)) }
        return ConnectSpeaker.Peer(hello, name: name(of: id))
    }

    // MARK: - Pairing

    /// Another device wants in: the screen shows the code until the listener answers, the other side
    /// gives up or the time is over.
    private func ask(_ request: ConnectPairingRequest) async throws -> Bool {
        switch pairing {
        case nil, .invited: break
        case .asked, .waiting: throw ConnectFailure.busy
        }
        guard isRunning else { throw ConnectFailure.busy }
        if invited != request.peer.id { invited = nil }
        log("\(request.peer.name) asks to pair")
        pairing = .asked(request)
        let accepted = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled { continuation.resume(returning: false) } else { pairingAnswer = continuation }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.answerPairing(false, to: request) }
        }
        if pairing == .asked(request) { pairing = nil }
        return accepted
    }

    public func acceptPairing() {
        if case .asked(let request)? = pairing { answerPairing(true, to: request) }
    }

    /// Declines a device that asks, or gives up on one being asked.
    public func cancelPairing() {
        switch pairing {
        case .asked(let request): answerPairing(false, to: request)
        case .waiting: cancelSelection()
        case .invited: uninvite()
        case nil: break
        }
    }

    private func answerPairing(_ accepted: Bool, to request: ConnectPairingRequest) {
        guard pairing == .asked(request) else { return }
        pairing = nil
        if !accepted { invited = nil }
        pairingAnswer?.resume(returning: accepted)
        pairingAnswer = nil
    }

    private func uninvite() {
        invited = nil
        if case .invited? = pairing { pairing = nil }
    }

    public func forget(_ id: String) {
        log("forgot \(name(of: id))")
        if speaker.peer?.id == id { letGo() }
        if let session = sessions.removeValue(forKey: id) {
            if sharesSources(id) == true { session.link.send(.addons([])) }
            if store.record(id)?.sharesProfile == true { session.link.send(.profile(.withdrawn)) }
            end(session, reason: "forgotten")
        }
        if servedBy == id { serve(nil) }
        askingForProfile.remove(id)
        store.forget(id)
        strangers.insert(id)
        refreshDevices()
    }

    // MARK: - Sources

    /// An add-on's address can carry its user's token: a device of the same profile holds it already,
    /// one paired by code may be somebody else's and gets it only once the listener says so.
    private func sharesSources(_ id: String) -> Bool? {
        store.record(id)?.sharesSources ?? (sessions[id]?.link.sameProfile == true ? true : nil)
    }

    private func sendSources(to id: String, _ session: Session) {
        guard sharesSources(id) == true else { return session.link.send(.addons([])) }
        // Unread is not none: the other device would drop the ones it has.
        guard let list = sources?() else { return }
        session.link.send(.addons(list))
        log("\(name(of: id)) was given \(list.count) sources")
    }

    /// The listener's answer for a device: it finds the best copy of a song by itself with this
    /// device's add-ons, or gives back the ones it had.
    public func setSharesSources(_ id: String, _ shares: Bool) {
        store.setSharesSources(id, shares)
        log("\(name(of: id)) \(shares ? "may" : "may not") use this device's sources")
        if let session = sessions[id] { sendSources(to: id, session) }
        refreshDevices()
    }

    /// The add-ons here changed: the devices that use them follow.
    public func sourcesChanged() {
        for (id, session) in sessions where sharesSources(id) == true { sendSources(to: id, session) }
    }

    // MARK: - The profile

    /// Never by itself, not even to a device of the same profile: whoever holds the sign-in reads all
    /// of the profile, keys included, until it is taken back.
    private func answerProfileRequest(from id: String, asked: Bool, _ session: Session) {
        let answer = store.record(id)?.sharesProfile
        guard let grant = profile?() else { return session.link.send(.profile(.unavailable)) }
        if answer == true {
            session.link.send(.profile(.given(grant)))
            log("\(name(of: id)) was given the profile's sign-in")
        } else if answer == false, !asked {
            session.link.send(.profile(.declined))
        } else {
            askingForProfile.insert(id)
            session.link.send(.profile(.asking))
            refreshDevices()
            if asked { onProfileAsked?() }
        }
    }

    /// The listener's answer for a device. A no after a yes signs it out of the profile, at once when
    /// it is connected and otherwise the next time it is.
    public func setSharesProfile(_ id: String, _ shares: Bool) {
        let before = store.record(id)?.sharesProfile
        store.setSharesProfile(id, shares)
        askingForProfile.remove(id)
        log("\(name(of: id)) \(shares ? "may" : "may not") use the listener's profile")
        if let session = sessions[id] {
            if !shares {
                session.link.send(.profile(before == true ? .withdrawn : .declined))
            } else {
                answerProfileRequest(from: id, asked: false, session)
            }
        }
        refreshDevices()
    }

    /// This device signed in to the profile again, perhaps with another account: the ones it shares it with follow.
    public func profileChanged() {
        guard profile?() != nil else { return }
        for (id, session) in sessions where store.record(id)?.sharesProfile == true { answerProfileRequest(from: id, asked: false, session) }
    }

    // MARK: - Choosing where the music plays

    /// A tap on a device: connects (pairing first if it has to), then hands it the music, or becomes
    /// the remote of what it already plays when nothing plays here.
    public func select(_ id: String) {
        guard isRunning, speaker.peer?.id != id || speaker.isReconnecting else { return }
        guard player?.connectMayMove != false else { return }
        cancelSelection()
        selection += 1
        let token = selection
        if sessions[id] != nil {
            move(to: id)
            return
        }
        if nearby[id] == nil, let caller = callers[id] {
            log("\(caller.who.name) was picked: waiting for it to ask for a code")
            invited = id
            pairing = .invited(caller.who)
            return
        }
        connecting = id
        dialling[id]?.cancel()
        dialling[id] = Task { [weak self] in
            guard let self else { return }
            do {
                let link = try await open(id) { request in
                    Task { @MainActor [weak self] in
                        guard let self, self.selection == token, self.pairing == nil else { return }
                        self.pairing = .waiting(request)
                    }
                }
                guard selection == token, !Task.isCancelled else { return link.close(reason: "cancelled") }
                dialling[id] = nil
                finishSelection()
                adopt(link)
                // What it plays arrives right behind the connection.
                try? await Task.sleep(nanoseconds: 400_000_000)
                if selection == token, sessions[id] != nil { move(to: id) }
            } catch {
                guard selection == token else { return }
                dialling[id] = nil
                finishSelection()
                failed(id, error)
                if !Task.isCancelled { onNotice?(.connectFailed(name: name(of: id), error as? ConnectFailure ?? .unreachable)) }
            }
            refreshDevices()
        }
    }

    private func finishSelection() {
        connecting = nil
        if case .waiting? = pairing { pairing = nil }
    }

    private func cancelSelection() {
        uninvite()
        guard let id = connecting else { return }
        selection += 1
        dialling[id]?.cancel()
        dialling[id] = nil
        finishSelection()
    }

    private func move(to id: String) {
        guard let session = sessions[id], let player, player.connectMayMove else { return }
        let peer = peer(id)
        let here = player.connectPlayback
        if speaker.isActive, speaker.peer?.id != id {
            // From one device to another, by way of this one's queue.
            let back = speaker.leave(telling: true)
            lostAt = nil
            hand(to: peer, positionMs: back?.positionMs ?? 0, play: back?.wasPlaying ?? false)
        } else if !(here.isLoaded && here.isPlaying), let state = session.state, state.active, state.playing,
                  speaker.attach(to: peer, state: state, queue: session.queue) {
            player.connectHandedOver()
            remembered = id
            log("became the remote of \(peer.name), which was already playing")
        } else {
            hand(to: peer, positionMs: here.isLoaded ? here.positionMs : queue.playheadPositionMs, play: here.isPlaying)
        }
        refreshDevices()
    }

    /// The queue was sent a second time already, in this hand-over.
    @ObservationIgnored private var handedAgain = false

    private func hand(to peer: ConnectSpeaker.Peer, positionMs: Int64, play: Bool) {
        guard speaker.start(on: peer, positionMs: positionMs, play: play) else {
            log("nothing here that \(peer.name) could play")
            onNotice?(.nothingToPlay(name: peer.name))
            return
        }
        serve(nil)
        handedAgain = false
        player?.connectHandedOver()
        remembered = peer.id
        speaker.shuffleChanged(to: queue.state.shuffleEnabled)
        sessions[peer.id]?.link.send(.control(ConnectControl("autoplay", autoplay: queue.isAutoplayEnabled)))
        log("handed \(queue.state.songs.count) songs to \(peer.name) at \(positionMs / 1_000) s\(peer.followsQueue ? "" : " (it won't take queue edits)")")
    }

    /// "This device": the music comes back here, playing on if it was.
    public func bringBack() { bringBack(telling: true) }

    private func bringBack(telling: Bool) {
        guard let name = speaker.peer?.name else { return cancelSelection() }
        cancelSelection()
        let back = speaker.leave(telling: telling)
        lostAt = nil
        remembered = nil
        log("took the music back from \(name) at \((back?.positionMs ?? 0) / 1_000) s")
        player?.connectTookBack(atMs: back?.positionMs ?? 0, play: telling && back?.wasPlaying == true)
        refreshDevices()
    }

    /// Stops being the remote and leaves the other device playing.
    private func letGo() {
        let back = speaker.leave(telling: false)
        lostAt = nil
        player?.connectTookBack(atMs: back?.positionMs ?? 0, play: false)
    }

    // MARK: - What the others say

    private func received(_ message: ConnectMessage, from id: String, _ session: Session) {
        let isSpeaker = speaker.peer?.id == id
        switch message {
        case .state(let state):
            session.state = state
            if isSpeaker {
                speaker.received(state)
            } else if remembered == id, state.active, state.playing, !speaker.isActive, connecting == nil {
                resume(id)
            }
            refreshDevices()
        case .queue(let theirs):
            session.queue = theirs
            // Its own queue while it plays for this device; its edits while this one plays for it.
            if isSpeaker {
                speaker.received(theirs)
            } else if servedBy == id || session.state?.active != true, !speaker.isActive, receiver.apply(theirs), servedBy != id {
                // The remote of a moment ago, back after the connection dropped.
                serve(id)
            }
        case .load(let load):
            receive(load, from: id, session)
        case .control(let control):
            receive(control, session)
        case .release(let stop):
            guard servedBy == id else { return }
            serve(nil)
            if stop { player?.connectStop() }
            log("\(name(of: id)) took the music back")
        case .error(let code, _):
            if isSpeaker { speaker.receivedError(code) }
        case .ping(let at):
            session.link.send(.pong(at))
        case .device(let name):
            store.rename(id, to: name)
            refreshDevices()
        case .addonsRequest:
            sendSources(to: id, session)
        case .profileRequest(let asked):
            answerProfileRequest(from: id, asked: asked, session)
        case .favorite(let song, let liked):
            if ConnectProtocol.isPortable(song) { onFavorite?(song, liked) }
        case .lyricsRequest(let request):
            guard ConnectProtocol.isPortable(request.id), let lyrics else {
                session.link.send(.lyrics(ConnectLyrics(id: request.id, found: false)))
                return
            }
            Task { session.link.send(.lyrics(await lyrics(request))) }
        case .hello, .pair, .ready, .pong, .addons, .profile, .lyrics, .unknown:
            break
        }
    }

    /// The device picked last time is found still playing, and nothing plays here: this is its
    /// remote again (the app was closed meanwhile, or the connection was lost for long).
    private func resume(_ id: String) {
        guard let player, player.connectMayMove, !player.connectPlayback.isPlaying else { return }
        Task { [weak self] in
            // The queue comes right behind the state.
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard let self, let session = self.sessions[id], let state = session.state, state.active, state.playing, self.remembered == id,
                  !self.speaker.isActive, self.connecting == nil, self.player?.connectPlayback.isPlaying == false,
                  self.speaker.attach(to: self.peer(id), state: state, queue: session.queue) else { return }
            self.player?.connectHandedOver()
            self.log("\(self.name(of: id)) is still playing: its remote again")
        }
    }

    private func receive(_ load: ConnectLoad, from id: String, _ session: Session) {
        guard player?.connectMayMove != false else {
            session.link.send(.error(code: "unplayable"))
            return
        }
        if speaker.peer?.id == id, speaker.isHandingOver, !handedAgain {
            // An idle Android becomes the remote of a device it finds playing. Handed the music just
            // then, it passes the queue on to the device it follows, which is this one. The second
            // time it has the queue it follows, lets go of it and plays.
            handedAgain = true
            log("\(name(of: id)) handed the songs straight back; sending them again")
            speaker.handAgain()
            return
        }
        if speaker.isActive {
            speaker.leave(telling: false)
            lostAt = nil
        }
        cancelSelection()
        remembered = nil
        guard receiver.load(load) else {
            session.link.send(.error(code: "unplayable"))
            return
        }
        serve(id)
        log("\(name(of: id)) plays \(load.tracks.count) songs here")
        onNotice?(.playingHereNow(name: name(of: id)))
        publish()
    }

    private func receive(_ control: ConnectControl, _ session: Session) {
        switch control.action {
        case "sync":
            publish(to: session)
        case "autoplay":
            guard let on = control.autoplay, on != queue.isAutoplayEnabled, player?.connectMayMove != false else { return }
            queue.toggleAutoplay()
        default:
            // A device that is only the remote of another has nothing of its own to move.
            guard !speaker.isActive else { return }
            receiver.apply(control)
            log("\(session.link.peer.name): \(control.action)")
            publish()
        }
    }

    private func serve(_ id: String?) {
        servedBy = id
        queue.isAutoplayHeldElsewhere = id != nil
    }

    // MARK: - What this device says

    /// Tells every device what this one is doing now, if it isn't what they'd expect.
    private func publishIfChanged() {
        guard !sessions.isEmpty else {
            lastSent = nil
            return
        }
        let state = receiver.state
        if let last = lastSent {
            var before = last.state, after = state
            let expected = before.positionMs(after: now() - last.at)
            before.positionMs = 0
            after.positionMs = 0
            if before == after, abs(expected - state.positionMs) < Self.driftMs, now() - last.at < Self.quietSeconds { return }
        }
        lastSent = (state, now())
        sessions.values.forEach { $0.link.send(.state(state)) }
    }

    private func publish() {
        let state = receiver.state
        lastSent = (state, now())
        sessions.values.forEach { $0.link.send(.state(state)) }
        publishQueue()
    }

    private func publish(to session: Session) {
        session.link.send(.state(receiver.state))
        if !speaker.isActive, let window = receiver.window { session.link.send(.queue(window)) }
    }

    private func publishQueue() {
        guard !speaker.isActive, !sessions.isEmpty else {
            lastSentQueue = nil
            return
        }
        guard let window = receiver.window, window != lastSentQueue else { return }
        lastSentQueue = window
        sessions.values.forEach { $0.link.send(.queue(window)) }
    }

    /// The queue screen, AutoPlay, repeat and shuffle all end up in the queue's own state.
    private func observeQueue() {
        withObservationTracking {
            _ = queue.state
            _ = queue.isAutoplayEnabled
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.queueChanged()
                self?.observeQueue()
            }
        }
    }

    @ObservationIgnored private var seen: (repeatMode: RepeatMode, shuffle: Bool, autoplay: Bool)?

    private func queueChanged() {
        guard isRunning else { return }
        let state = queue.state, autoplay = queue.isAutoplayEnabled
        let before = seen
        seen = (state.repeatMode, state.shuffleEnabled, autoplay)
        if speaker.isActive {
            speaker.repeatChanged(to: state.repeatMode)
            speaker.shuffleChanged(to: state.shuffleEnabled)
            speaker.upcomingChanged()
        } else {
            publishQueue()
        }
        if let before, before.autoplay != autoplay {
            let targets = speaker.peer.map { [$0.id] } ?? servedBy.map { [$0] } ?? []
            targets.forEach { sessions[$0]?.link.send(.control(ConnectControl("autoplay", autoplay: autoplay))) }
        }
    }

    /// This device liked or unliked a song (and told YouTube): the others repaint their heart.
    public func liked(_ id: String, _ liked: Bool) {
        guard ConnectProtocol.isPortable(id) else { return }
        sessions.values.forEach { $0.link.send(.favorite(id: id, liked: liked)) }
    }

    /// Something started here by the listener's own hand: the device picked last time isn't it any more.
    public func playedHere() { if !speaker.isActive { remembered = nil } }

    // MARK: - The clock

    private func tick() {
        speaker.tick()
        for (id, session) in sessions {
            let quiet = now() - session.heard
            if quiet > Self.deadSeconds || session.pinged.map({ now() - $0 > 5 }) == true {
                dropped(session, id, ConnectFailure.timedOut)
            } else if quiet >= Self.quietSeconds {
                probe(session)
            }
        }
        publishIfChanged()
        dialKnown()
        let silent = callers.filter { $0.key != invited && now() - $0.value.at > Self.callerSeconds }
        if !silent.isEmpty {
            for (id, caller) in silent {
                callers[id] = nil
                log("\(caller.who.name) stopped calling")
            }
            refreshDevices()
        }
        if let lostAt, speaker.isActive, now() - lostAt > Self.graceSeconds, let name = speaker.peer?.name {
            log("\(name) did not come back: paused here")
            letGo()
            onNotice?(.lost(name: name))
            refreshDevices()
        }
    }

    // MARK: - The list

    private func refreshDevices() {
        var list: [Device] = []
        for id in Set(sessions.keys).union(nearby.keys).union(callers.keys).union(store.records.map(\.id)) {
            let hello = sessions[id]?.link.peer, record = store.record(id), found = nearby[id] ?? callers[id]?.who
            let standing: Device.Standing = if hello != nil { .connected } else if nearby[id] != nil {
                strangers.contains(id) || (record?.key == nil && accountSecret() == nil) ? .new : .nearby
            } else if callers[id] != nil { .calling } else { .away }
            let state = sessions[id]?.state
            list.append(Device(id: id, name: name(of: id), platform: hello?.platform ?? record?.platform ?? found?.platform ?? "",
                               form: hello?.form ?? record?.form ?? found?.form ?? "", standing: standing,
                               playing: state?.active == true && state?.playing == true ? state?.track : nil,
                               sharesSources: sharesSources(id), sharesProfile: record?.sharesProfile,
                               asksForProfile: hello != nil && askingForProfile.contains(id)))
        }
        func rank(_ device: Device) -> Int {
            switch device.standing {
            case .connected: 0
            case .nearby, .new, .calling: 1
            case .away: 2
            }
        }
        list.sort { (rank($0), $0.name.lowercased(), $0.id) < (rank($1), $1.name.lowercased(), $1.id) }
        if list != devices { devices = list }
    }
}

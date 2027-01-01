import XCTest
import BitChordCore
import PlaybackQueue
@testable import Connect

/// Devices in one house: each hub with its own queue and player, on a network that lives in memory.
@MainActor
final class ConnectHubTests: XCTestCase {
    /// Who is on the network, and the sockets between them.
    private final class House: @unchecked Sendable {
        private let lock = NSLock()
        private var rooms: [String: (nearby: ConnectNearby, events: AsyncStream<ConnectNetworkEvent>.Continuation)] = [:]
        private var open: [(String, String, PipeSocket)] = []

        func join(_ who: ConnectNearby, _ events: AsyncStream<ConnectNetworkEvent>.Continuation) {
            lock.withLock { rooms[who.id] = (who, events) }
            tell()
        }

        func leave(_ id: String) {
            let gone = lock.withLock { () -> [PipeSocket] in
                rooms[id] = nil
                defer { open.removeAll { $0.0 == id || $0.1 == id } }
                return open.filter { $0.0 == id || $0.1 == id }.map(\.2)
            }
            gone.forEach { $0.close(reason: "gone") }
            tell()
        }

        private func tell() {
            let (all, events) = lock.withLock { (rooms.values.map(\.nearby), rooms.values.map(\.events)) }
            events.forEach { $0.yield(.nearby(all)) }
        }

        func dial(from: String, to id: String) throws -> PipeSocket {
            guard let room = lock.withLock({ rooms[id] }) else { throw ConnectFailure.unreachable }
            let (near, far) = PipeSocket.pair()
            lock.withLock { open.append((from, id, near)) }
            room.events.yield(.incoming(far))
            return near
        }
    }

    private final class Wire: ConnectNetwork, @unchecked Sendable {
        let house: House
        var id = ""
        init(_ house: House) { self.house = house }
        func start(as identity: ConnectIdentity) -> AsyncStream<ConnectNetworkEvent> {
            id = identity.id
            let (stream, continuation) = AsyncStream<ConnectNetworkEvent>.makeStream()
            house.join(ConnectNearby(id: identity.id, name: identity.name, platform: identity.platform, form: identity.form), continuation)
            return stream
        }
        func dial(_ other: String) async throws -> any ConnectSocket { try house.dial(from: id, to: other) }
        func stop() { house.leave(id) }
    }

    @MainActor
    private final class Home: ConnectLocalPlayer {
        let queue: PlaybackQueueController
        var hub: ConnectHub!
        var connectPlayback = ConnectPlayback()
        var connectMayMove = true
        var secret: Data?
        var notices: [ConnectHub.Notice] = []
        /// How far this device's clock is ahead.
        var later: TimeInterval = 0

        init(_ id: String, in house: House, secret: Data? = nil) {
            let defaults = UserDefaults(suiteName: "connect-\(UUID().uuidString)")!
            let settings = AppSettings(defaults: defaults)
            settings.autoplay = false
            queue = PlaybackQueueController(settings: settings)
            self.secret = secret
            hub = ConnectHub(queue: queue, player: self, network: Wire(house), store: ConnectDeviceStore(credentials: InMemoryCredentialStore()),
                             defaults: defaults, identity: { ConnectIdentity(id: id, name: id.uppercased(), platform: "ios", form: "phone", app: "1") },
                             accountSecret: { [unowned self] in self.secret },
                             now: { [unowned self] in ProcessInfo.processInfo.systemUptime + later })
            hub.onNotice = { [unowned self] in notices.append($0) }
            queue.onCurrentItemChange = { [unowned self] change in
                if hub.speaker.isActive {
                    hub.speaker.itemChanged(change)
                    return
                }
                connectPlayback.isLoaded = change.song != nil
                connectPlayback.positionMs = change.startPositionMs
                connectPlayback.durationMs = 200_000
                if change.playback != .keep { connectPlayback.isPlaying = change.playback == .play }
            }
        }

        func connectPlay() { connectPlayback.isPlaying = true }
        func connectPause() { connectPlayback.isPlaying = false }
        func connectSeek(toMs ms: Int64) { connectPlayback.positionMs = ms }
        func connectSetVolume(_ level: Double) { connectPlayback.volume = level }
        func connectStop() { connectPlayback = ConnectPlayback() }
        func connectHandedOver() { connectPlayback = ConnectPlayback() }
        func connectTookBack(atMs ms: Int64, play: Bool) {
            connectPlayback = ConnectPlayback(isLoaded: queue.currentSong != nil, isPlaying: play, positionMs: ms, durationMs: 200_000)
        }
        func playSongs(_ numbers: ClosedRange<Int>) {
            queue.setItems(numbers.map { Song(videoId: String(format: "song%07d", $0), title: "T\($0)", artist: "A") }, startIndex: 0, playback: .play)
        }
        var ids: [String] { queue.state.songs.map(\.videoId) }
    }

    private final class Box<Value>: @unchecked Sendable {
        private let lock = NSLock()
        private var held: Value?
        var value: Value? {
            get { lock.withLock { held } }
            set { lock.withLock { held = newValue } }
        }
    }

    private var homes: [Home] = []

    override func tearDown() async throws {
        await MainActor.run {
            homes.forEach { $0.hub.stop() }
            homes = []
        }
    }

    private func home(_ id: String, in house: House, secret: Data? = nil) -> Home {
        let home = Home(id, in: house, secret: secret)
        homes.append(home)
        home.hub.start()
        return home
    }

    private func wait(_ what: String, seconds: Double = 5, line: UInt = #line, until done: () -> Bool) async {
        for _ in 0..<Int(seconds * 50) {
            if done() { return }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("never: \(what)", line: line)
    }

    private let secret = Data(repeating: 5, count: 32)

    private func standing(_ home: Home, _ id: String) -> ConnectHub.Device.Standing? { home.hub.devices.first { $0.id == id }?.standing }

    // MARK: Finding each other

    func testDevicesOfTheSameProfileFindEachOtherAndMoveTheMusic() async {
        let house = House()
        let phone = home("a-phone", in: house, secret: secret), tablet = home("b-tablet", in: house, secret: secret)
        await wait("connected") { standing(phone, "b-tablet") == .connected && standing(tablet, "a-phone") == .connected }
        XCTAssertNil(phone.hub.pairing)

        phone.playSongs(1...4)
        phone.connectPlayback.positionMs = 30_000
        phone.hub.select("b-tablet")
        await wait("playing there") { phone.hub.speaker.isPlaying }
        XCTAssertEqual(tablet.ids, phone.ids)
        XCTAssertTrue(tablet.connectPlayback.isPlaying)
        XCTAssertEqual(tablet.connectPlayback.positionMs, 30_000)
        XCTAssertFalse(phone.connectPlayback.isLoaded, "silent here")
        XCTAssertTrue(tablet.queue.isAutoplayHeldElsewhere)
        XCTAssertEqual(tablet.notices, [.playingHereNow(name: "A-PHONE")])

        phone.queue.skipToNext()
        await wait("next there") { tablet.queue.currentSong?.title == "T2" }
        phone.queue.addToQueue(Song(videoId: "song0000009", title: "T9", artist: "A"))
        await wait("the edit there") { tablet.ids == phone.ids }
        _ = tablet.queue.trackDidFinish()
        await wait("followed here") { phone.queue.currentSong?.videoId == tablet.queue.currentSong?.videoId && phone.queue.currentSong?.title != "T2" }
        phone.hub.speaker.pause()
        await wait("paused there") { !tablet.connectPlayback.isPlaying }
        phone.hub.speaker.play()
        await wait("playing again") { tablet.connectPlayback.isPlaying && phone.hub.speaker.isPlaying }

        phone.hub.bringBack()
        XCTAssertTrue(phone.connectPlayback.isPlaying && phone.connectPlayback.isLoaded)
        await wait("silent there") { !tablet.connectPlayback.isLoaded }
        XCTAssertFalse(tablet.queue.isAutoplayHeldElsewhere)
    }

    func testAStrangerIsPairedByCodeOnceAndKnownAfterwards() async {
        let house = House()
        let phone = home("a-phone", in: house), tv = home("tv", in: house)
        await wait("seen") { standing(phone, "tv") == .new }
        phone.playSongs(1...2)
        phone.hub.select("tv")
        await wait("codes") { phone.hub.pairing != nil && tv.hub.pairing != nil }
        guard case .waiting(let mine)? = phone.hub.pairing, case .asked(let theirs)? = tv.hub.pairing else { return XCTFail("no codes") }
        XCTAssertEqual(mine.code, theirs.code)
        XCTAssertEqual(theirs.peer.name, "A-PHONE")
        tv.hub.acceptPairing()
        await wait("playing there") { phone.hub.speaker.isPlaying }
        XCTAssertNil(phone.hub.pairing)
        XCTAssertNil(tv.hub.pairing)
        XCTAssertEqual(tv.ids, phone.ids)
        XCTAssertNotNil(phone.hub.store.record("tv")?.key)
        XCTAssertEqual(phone.hub.store.record("tv")?.key, tv.hub.store.record("a-phone")?.key)

        // Forgotten on the TV: the phone is asked for a code again.
        tv.hub.forget("a-phone")
        await wait("lost") { standing(phone, "tv") == .new }
        phone.hub.bringBack()
        phone.hub.select("tv")
        await wait("codes again") { tv.hub.pairing != nil && phone.hub.pairing != nil }
        tv.hub.cancelPairing()
        await wait("told") { phone.notices.contains(.connectFailed(name: "TV", .declined)) }
        XCTAssertNil(phone.hub.pairing)
        XCTAssertNil(phone.hub.connecting)
    }

    func testGivingUpOnThePhoneTakesTheQuestionOffTheOtherScreen() async {
        let house = House()
        let phone = home("a-phone", in: house), tv = home("tv", in: house)
        await wait("seen") { standing(phone, "tv") == .new }
        phone.hub.select("tv")
        await wait("codes") { phone.hub.pairing != nil && tv.hub.pairing != nil }
        phone.hub.cancelPairing()
        XCTAssertNil(phone.hub.pairing)
        await wait("the question gone") { tv.hub.pairing == nil }
        XCTAssertNil(phone.hub.connecting)
        XCTAssertTrue(phone.notices.isEmpty)
    }

    // MARK: Computers, which call and never listen

    /// What a computer does with every device it finds: hello, and off again when it isn't known there.
    private func knock(_ computer: ConnectIdentity, at id: String, in house: House) async {
        let socket: PipeSocket
        do { socket = try house.dial(from: computer.id, to: id) } catch { return XCTFail("nobody there") }
        do {
            _ = try await ConnectHandshake.dial(socket, as: computer, keys: ConnectKeys())
            XCTFail("let in")
        } catch {
            XCTAssertEqual(error as? ConnectFailure, .unpaired)
        }
    }

    private let computer = ConnectIdentity(id: "pc", name: "PC", platform: "windows", form: "desktop", app: "2")

    func testAComputerThatCallsIsListedAndPairedFromHere() async throws {
        let house = House()
        let phone = home("a-phone", in: house)
        await knock(computer, at: "a-phone", in: house)
        await wait("listed") { standing(phone, "pc") == .calling }
        XCTAssertEqual(phone.hub.devices.first?.name, "PC")
        await knock(ConnectIdentity(id: "guest", name: "Guest", platform: "ios", form: "phone", app: "1"), at: "a-phone", in: house)
        XCTAssertNil(standing(phone, "guest"), "a phone is announced: listed while it is")
        XCTAssertNil(phone.hub.pairing, "nobody picked it")
        phone.playSongs(1...2)

        phone.hub.select("pc")
        guard case .invited(let invited)? = phone.hub.pairing else { return XCTFail("what to do there isn't shown") }
        XCTAssertEqual(invited.name, "PC")
        let hello = Box<ConnectHello>()
        let calling = Task { [computer] in
            try await ConnectHandshake.dial(try house.dial(from: "pc", to: "a-phone"), as: computer, keys: ConnectKeys()) { hello.value = $0.peer }
        }
        await wait("the code") { if case .asked? = phone.hub.pairing { true } else { false } }
        XCTAssertEqual(hello.value?.invites, true, "the computer can say so on its own screen")
        phone.hub.acceptPairing()
        let link = try await calling.value
        await wait("the music there") { phone.hub.speaker.peer?.id == "pc" }
        XCTAssertNil(phone.hub.pairing)
        XCTAssertEqual(standing(phone, "pc"), .connected)
        XCTAssertNotNil(phone.hub.store.record("pc")?.key)

        // Forgotten: its next call brings it back to the list, as a new one, and no music goes there by itself.
        phone.hub.forget("pc")
        link.close(reason: "forgotten")
        XCTAssertNil(standing(phone, "pc"))
        await knock(computer, at: "a-phone", in: house)
        await wait("listed again") { standing(phone, "pc") == .calling }
        XCTAssertNil(phone.hub.pairing)
        XCTAssertFalse(phone.hub.speaker.isActive)
    }

    func testAnInvitationGivenUpIsForgotten() async throws {
        let house = House()
        let phone = home("a-phone", in: house)
        await knock(computer, at: "a-phone", in: house)
        await wait("listed") { standing(phone, "pc") == .calling }
        phone.playSongs(1...2)
        phone.hub.select("pc")
        phone.hub.cancelPairing()
        XCTAssertNil(phone.hub.pairing)

        // Paired later from the computer's side: the music stays where it is.
        let hello = Box<ConnectHello>()
        let calling = Task { [computer] in
            try await ConnectHandshake.dial(try house.dial(from: "pc", to: "a-phone"), as: computer, keys: ConnectKeys()) { hello.value = $0.peer }
        }
        await wait("the code") { if case .asked? = phone.hub.pairing { true } else { false } }
        XCTAssertNil(hello.value?.invites)
        phone.hub.acceptPairing()
        let link = try await calling.value
        await wait("connected") { standing(phone, "pc") == .connected }
        try? await Task.sleep(nanoseconds: 600_000_000)
        XCTAssertFalse(phone.hub.speaker.isActive)
        link.close(reason: "done")
    }

    func testAComputerThatStopsCallingLeavesTheList() async {
        let house = House()
        let phone = home("a-phone", in: house)
        await knock(computer, at: "a-phone", in: house)
        await wait("listed") { standing(phone, "pc") == .calling }
        phone.later = ConnectHub.callerSeconds - 5
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        XCTAssertEqual(standing(phone, "pc"), .calling)
        phone.later = ConnectHub.callerSeconds + 1
        await wait("gone") { standing(phone, "pc") == nil }
    }

    // MARK: Losing and finding again

    func testAShortDropKeepsTheRemote() async {
        let house = House()
        let phone = home("a-phone", in: house, secret: secret), tablet = home("b-tablet", in: house, secret: secret)
        await wait("connected") { standing(phone, "b-tablet") == .connected }
        phone.playSongs(1...3)
        phone.hub.select("b-tablet")
        await wait("playing there") { phone.hub.speaker.isPlaying }
        house.leave("b-tablet")
        await wait("noticed") { phone.hub.speaker.isReconnecting }
        XCTAssertTrue(phone.hub.speaker.isActive)
        _ = tablet.queue.trackDidFinish()
        tablet.hub.foreground()
        await wait("back", seconds: 9) { !phone.hub.speaker.isReconnecting && phone.queue.currentSong?.title == "T2" }
        XCTAssertTrue(phone.hub.speaker.isPlaying)
        XCTAssertFalse(phone.connectPlayback.isLoaded)
        // Its edits still count there.
        phone.queue.addToQueue(Song(videoId: "song0000009", title: "T9", artist: "A"))
        await wait("the edit there") { tablet.ids.contains("song0000009") }
    }

    func testADeviceGoneForGoodLeavesTheMusicPausedHere() async {
        let house = House()
        let phone = home("a-phone", in: house, secret: secret), tablet = home("b-tablet", in: house, secret: secret)
        await wait("connected") { standing(phone, "b-tablet") == .connected }
        phone.playSongs(1...3)
        phone.hub.select("b-tablet")
        await wait("playing there") { phone.hub.speaker.isPlaying }
        tablet.hub.stop()
        await wait("given up", seconds: ConnectHub.graceSeconds + 5) { !phone.hub.speaker.isActive }
        XCTAssertTrue(phone.connectPlayback.isLoaded)
        XCTAssertFalse(phone.connectPlayback.isPlaying, "never starts by itself")
        XCTAssertEqual(phone.notices, [.lost(name: "B-TABLET")])
    }

    // MARK: Several devices

    func testMovingOnToAThirdDeviceStopsTheSecond() async {
        let house = House()
        let phone = home("a-phone", in: house, secret: secret), tablet = home("b-tablet", in: house, secret: secret)
        let tv = home("c-tv", in: house, secret: secret)
        await wait("connected") { standing(phone, "b-tablet") == .connected && standing(phone, "c-tv") == .connected }
        phone.playSongs(1...3)
        phone.hub.select("b-tablet")
        await wait("playing there") { phone.hub.speaker.isPlaying }
        phone.hub.select("c-tv")
        await wait("playing on the third") { phone.hub.speaker.isPlaying && phone.hub.speaker.peer?.id == "c-tv" }
        await wait("the second is silent") { !tablet.connectPlayback.isLoaded }
        XCTAssertTrue(tv.connectPlayback.isPlaying)
        XCTAssertEqual(phone.hub.devices.first { $0.id == "c-tv" }?.playing?.title, "T1")
    }

    func testAnIdlePhoneBecomesTheRemoteOfWhatIsPlaying() async {
        let house = House()
        let phone = home("a-phone", in: house, secret: secret), tv = home("tv", in: house, secret: secret)
        tv.playSongs(5...8)
        await wait("seen playing") { phone.hub.devices.first { $0.id == "tv" }?.playing != nil }
        XCTAssertFalse(phone.hub.speaker.isActive, "only when asked")
        phone.hub.select("tv")
        XCTAssertTrue(phone.hub.speaker.isActive)
        await wait("the same queue") { phone.ids == tv.ids }
        XCTAssertTrue(tv.connectPlayback.isPlaying)
    }

    func testAPartyKeepsTheMusicWhereItIs() async {
        let house = House()
        let phone = home("a-phone", in: house, secret: secret), tablet = home("b-tablet", in: house, secret: secret)
        await wait("connected") { standing(phone, "b-tablet") == .connected }
        phone.playSongs(1...3)
        phone.connectMayMove = false
        phone.hub.select("b-tablet")
        XCTAssertFalse(phone.hub.speaker.isActive)
        phone.connectMayMove = true
        tablet.connectMayMove = false
        phone.hub.select("b-tablet")
        await wait("refused") { phone.notices == [.nothingToPlay(name: "B-TABLET")] }
        XCTAssertTrue(phone.connectPlayback.isLoaded && !phone.hub.speaker.isActive)
    }

    // MARK: An Android that follows by itself

    /// An idle Android becomes the remote of a device it finds playing. Handed the music at that very
    /// moment, it passes the queue it is given on to the device it follows: the one that sent it.
    func testAQueueHandedStraightBackIsSentAgain() async throws {
        let house = House()
        let phone = home("a-phone", in: house, secret: secret)
        phone.playSongs(1...4)
        let identity = ConnectIdentity(id: "tv", name: "TV", platform: "android", form: "tv", app: "1")
        let tv = try await ConnectHandshake.dial(house.dial(from: "tv", to: "a-phone"), as: identity, keys: ConnectKeys(accountSecret: secret))
        let loads = Loads()
        Task {
            while let message = try? await tv.receive() {
                if case .load(let load) = message { loads.append(load) }
            }
        }
        await wait("connected") { standing(phone, "tv") == .connected }
        phone.connectPlayback.positionMs = 90_000
        phone.hub.select("tv")
        await wait("handed over") { loads.all.count == 1 }

        var echo = loads.all[0]
        echo.positionMs = 0
        tv.send(.load(echo))
        tv.send(.control(ConnectControl("play")))
        tv.send(.control(ConnectControl("seek", positionMs: 0)))
        await wait("sent again") { loads.all.count == 2 }
        XCTAssertEqual(loads.all[1].index, loads.all[0].index)
        XCTAssertGreaterThanOrEqual(loads.all[1].positionMs, 90_000)
        XCTAssertTrue(loads.all[1].playing)
        XCTAssertEqual(phone.hub.speaker.peer?.id, "tv")
        XCTAssertFalse(phone.connectPlayback.isPlaying, "nothing starts here")

        // It plays now: from here on, a queue it sends is somebody's choice over there.
        let track = loads.all[1].tracks[loads.all[1].index]
        tv.send(.state(ConnectState(active: true, playing: true, track: track, positionMs: 90_000, durationMs: 200_000)))
        await wait("playing there") { phone.hub.speaker.isPlaying }
        tv.send(.load(echo))
        await wait("playing here") { phone.connectPlayback.isPlaying }
        XCTAssertFalse(phone.hub.speaker.isActive)
        tv.close(reason: "done")
    }

    func testADeviceThatKeepsHandingItBackHasItsWay() async throws {
        let house = House()
        let phone = home("a-phone", in: house, secret: secret)
        phone.playSongs(1...4)
        let identity = ConnectIdentity(id: "tv", name: "TV", platform: "android", form: "tv", app: "1")
        let tv = try await ConnectHandshake.dial(house.dial(from: "tv", to: "a-phone"), as: identity, keys: ConnectKeys(accountSecret: secret))
        let loads = Loads()
        Task {
            while let message = try? await tv.receive() {
                if case .load(let load) = message {
                    loads.append(load)
                    tv.send(.load(load))
                }
            }
        }
        await wait("connected") { standing(phone, "tv") == .connected }
        phone.hub.select("tv")
        await wait("back here") { !phone.hub.speaker.isActive && phone.connectPlayback.isPlaying }
        XCTAssertEqual(loads.all.count, 2, "sent again once, not for ever")
        tv.close(reason: "done")
    }

    private final class Loads: @unchecked Sendable {
        private let lock = NSLock()
        private var loads: [ConnectLoad] = []
        func append(_ load: ConnectLoad) { lock.withLock { loads.append(load) } }
        var all: [ConnectLoad] { lock.withLock { loads } }
    }

    // MARK: Sources

    /// A television's side of a session: connected to `home`, listing the add-ons it was given.
    private func television(calling home: Home, in house: House, keys: ConnectKeys = ConnectKeys()) async throws -> (ConnectLink, Lists) {
        let tv = ConnectIdentity(id: "tv", name: "TV", platform: "android", form: "tv", app: "1")
        async let dialled = ConnectHandshake.dial(house.dial(from: "tv", to: "a-phone"), as: tv, keys: keys, pairing: { _ in })
        if keys.accountSecret == nil {
            await wait("asked") { home.hub.pairing != nil }
            home.hub.acceptPairing()
        }
        let link = try await dialled, lists = Lists()
        Task {
            while let message = try? await link.receive() {
                if case .addons(let addons) = message { lists.append(addons.map(\.url)) }
            }
        }
        link.send(.addonsRequest)
        return (link, lists)
    }

    private final class Lists: @unchecked Sendable {
        private let lock = NSLock()
        private var lists: [[String]] = []
        func append(_ list: [String]) { lock.withLock { lists.append(list) } }
        var all: [[String]] { lock.withLock { lists } }
    }

    func testADevicePairedByCodeGetsTheSourcesOnceTheListenerSaysSo() async throws {
        let house = House()
        let phone = home("a-phone", in: house)
        var mine = ["https://one.example/key", "https://two.example"]
        phone.hub.sources = { mine.map { ConnectAddon(url: $0, name: "") } }
        let (link, lists) = try await television(calling: phone, in: house)
        XCTAssertEqual(link.peer.features?.contains(ConnectProtocol.sourcesFeature), true)
        await wait("an answer") { lists.all.count == 1 }
        XCTAssertEqual(lists.all, [[]], "nobody said it may")
        XCTAssertNil(phone.hub.devices.first { $0.id == "tv" }?.sharesSources, "to be asked")

        phone.hub.setSharesSources("tv", true)
        await wait("the sources") { lists.all.last == mine }
        XCTAssertEqual(phone.hub.devices.first { $0.id == "tv" }?.sharesSources, true)
        mine.removeFirst()
        phone.hub.sourcesChanged()
        await wait("the change") { lists.all.last == ["https://two.example"] }
        phone.hub.sources = { nil }
        phone.hub.sourcesChanged()
        phone.hub.setSharesSources("tv", false)
        await wait("taken back") { lists.all.last == [] }
        XCTAssertEqual(lists.all.count, 4, "a list that couldn't be read is not an empty one")
        link.close(reason: "done")
    }

    func testADeviceOfTheSameProfileGetsTheSourcesUnasked() async throws {
        let house = House()
        let phone = home("a-phone", in: house, secret: secret)
        phone.hub.sources = { [ConnectAddon(url: "https://one.example/key", name: "One", quality: "27")] }
        let (link, lists) = try await television(calling: phone, in: house, keys: ConnectKeys(accountSecret: secret))
        await wait("the sources") { lists.all == [["https://one.example/key"]] }
        link.close(reason: "done")
    }

    // MARK: The profile

    private final class Answers: @unchecked Sendable {
        private let lock = NSLock()
        private var answers: [ConnectProfileAnswer] = []
        func append(_ answer: ConnectProfileAnswer) { lock.withLock { answers.append(answer) } }
        var all: [ConnectProfileAnswer] { lock.withLock { answers } }
    }

    private func answers(on link: ConnectLink) -> Answers {
        let answers = Answers()
        Task {
            while let message = try? await link.receive() {
                if case .profile(let answer) = message { answers.append(answer) }
            }
        }
        return answers
    }

    private func dialled(by home: Home, in house: House) async throws -> ConnectLink {
        let tv = ConnectIdentity(id: "tv", name: "TV", platform: "android", form: "tv", app: "1")
        async let link = ConnectHandshake.dial(house.dial(from: "tv", to: "a-phone"), as: tv, keys: ConnectKeys(accountSecret: secret), pairing: { _ in })
        return try await link
    }

    func testTheProfileIsGivenOnlyOnceTheListenerSaysSoAndTakenBack() async throws {
        let house = House()
        let phone = home("a-phone", in: house, secret: secret)
        var grant: ConnectProfileGrant?
        var asked = 0
        phone.hub.profile = { grant }
        phone.hub.onProfileAsked = { asked += 1 }
        func device() -> ConnectHub.Device? { phone.hub.devices.first { $0.id == "tv" } }

        let link = try await dialled(by: phone, in: house), heard = answers(on: link)
        XCTAssertEqual(link.peer.features?.contains(ConnectProtocol.profileFeature), true)
        link.send(.profileRequest(asked: true))
        await wait("nothing to give") { heard.all == [.unavailable] }
        XCTAssertEqual(device()?.asksForProfile, false)

        let mine = ConnectProfileGrant(client: "client", token: "token")
        grant = mine
        link.send(.profileRequest(asked: false))
        await wait("the question, even for a device of the same profile") { heard.all.last == .asking && device()?.asksForProfile == true }
        XCTAssertEqual(asked, 0, "it connected by itself: nothing comes up on the screen")

        phone.hub.setSharesProfile("tv", false)
        await wait("the no") { heard.all.last == .declined }
        link.send(.profileRequest(asked: false))
        await wait("the same no") { heard.all.count == 4 }
        XCTAssertEqual(heard.all.last, .declined)
        XCTAssertEqual(device()?.asksForProfile, false)

        link.send(.profileRequest(asked: true))
        await wait("asked again by hand") { asked == 1 && device()?.asksForProfile == true }
        phone.hub.setSharesProfile("tv", true)
        await wait("the sign-in") { heard.all.last == .given(mine) }
        XCTAssertEqual(device()?.asksForProfile, false)

        let newer = ConnectProfileGrant(client: "client", token: "newer")
        grant = newer
        phone.hub.profileChanged()
        await wait("the new sign-in") { heard.all.last == .given(newer) }

        link.close(reason: "away")
        await wait("gone") { device()?.standing != .connected }
        phone.hub.setSharesProfile("tv", false)
        let back = try await dialled(by: phone, in: house), later = answers(on: back)
        await wait("taken back when it returns") { later.all == [.withdrawn] }
        back.close(reason: "done")
    }

    func testTheProfileOnTheWire() throws {
        let given = ConnectMessage.profile(.given(ConnectProfileGrant(client: "c", token: "hidden")))
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: ConnectProtocol.encode(given)) as? [String: String])
        XCTAssertEqual(fields, ["t": "profile", "answer": "given", "client": "c", "token": "hidden"])
        for message: ConnectMessage in [given, .profile(.asking), .profile(.declined), .profile(.unavailable), .profile(.withdrawn),
                                        .profileRequest(asked: true)] {
            XCTAssertEqual(ConnectProtocol.decode(try ConnectProtocol.encode(message)), message)
        }
        XCTAssertFalse("\(given)".contains("hidden"), "a sign-in must not reach the log")
    }

    func testOffMeansNoNetworkAtAll() async {
        let house = House()
        let phone = Home("a-phone", in: house, secret: secret)
        homes.append(phone)
        let tablet = home("b-tablet", in: house, secret: secret)
        try? await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertTrue(tablet.hub.devices.isEmpty)
        phone.hub.select("b-tablet")
        XCTAssertNil(phone.hub.connecting)
    }
}

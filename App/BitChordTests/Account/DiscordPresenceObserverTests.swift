import BitChordCore
import BitChordTestSupport
import Integrations
import XCTest
@testable import BitChord

/// The Discord card against the settings and the network, from playback events to the frames
/// Discord is sent. No connection leaves the simulator: each socket is one in memory.
@MainActor
final class DiscordPresenceObserverTests: XCTestCase {
    private let song = Song(videoId: "discord0001", title: "Title", artist: "Artist", durationText: "3:00")

    /// Switched off in the middle of a song, the card used to stay up until the song changed.
    func testSwitchedOffMidSongTheCardComesDownAtTheNextTick() async throws {
        let (observer, settings, gateway) = makeObserver()
        observer.playback(didStart: song, durationMs: 180_000, isPlaying: true, previous: nil, previousListened: false, previousPositionMs: 0)
        await waitUntil("the card is up") { gateway.cards(token: "one") == ["Title"] }

        settings.discordRpcEnabled = false
        observer.playback(progress: song, positionMs: 5_000, durationMs: 180_000, isPlaying: true)
        await waitUntil("the card is cleared and the socket hung up") {
            gateway.cards(token: "one") == ["Title", ""] && gateway.closed(token: "one")
        }

        settings.discordRpcEnabled = true
        observer.playback(progress: song, positionMs: 6_000, durationMs: 180_000, isPlaying: true)
        await waitUntil("switched on again, it is back in the same song") { gateway.cards(token: "one") == ["Title", "", "Title"] }
    }

    /// The account signed in before kept its own card, for as long as the app ran.
    func testAnotherAccountTakesTheCardOver() async throws {
        let (observer, settings, gateway) = makeObserver()
        observer.playback(didStart: song, durationMs: 180_000, isPlaying: true, previous: nil, previousListened: false, previousPositionMs: 0)
        await waitUntil("the first account's card is up") { gateway.cards(token: "one") == ["Title"] }

        settings.discordToken = "two"
        observer.playback(progress: song, positionMs: 5_000, durationMs: 180_000, isPlaying: true)
        await waitUntil("the second account's card is up") { gateway.cards(token: "two") == ["Title"] }
        await waitUntil("and the first account's is gone") { gateway.closed(token: "one") }
        XCTAssertEqual(gateway.cards(token: "one"), ["Title", ""])
    }

    /// Offline, the wait between attempts grows to a minute; the network coming back ends it.
    func testTheNetworkComingBackPutsTheCardUpAtOnce() async throws {
        let network = FakeNetworkMonitor(.offline)
        let (observer, _, gateway) = makeObserver(network: network)
        gateway.reachable = false
        observer.playback(didStart: song, durationMs: 180_000, isPlaying: true, previous: nil, previousListened: false, previousPositionMs: 0)
        await waitUntil("the first attempt fails") { gateway.dials >= 1 }
        // The card's own push may ask once more; after that nothing tries again by itself.
        try await Task.sleep(for: .milliseconds(500))
        let failed = gateway.dials

        gateway.reachable = true
        network.send(.wifi)
        await waitUntil("the card is up without waiting the time out", timeout: 5) { gateway.cards(token: "one") == ["Title"] }
        XCTAssertEqual(gateway.dials, failed + 1)
    }

    private func makeObserver(network: FakeNetworkMonitor = FakeNetworkMonitor()) -> (DiscordPresenceObserver, AppSettings, FakeDiscord) {
        let settings = makeTestSettings()
        settings.discordRpcEnabled = true
        settings.discordToken = "one"
        let gateway = FakeDiscord()
        let http = HTTPRecordingStub { _ in .json("[]") }
        let observer = DiscordPresenceObserver(
            settings: settings, network: network, speed: { 1 }, stats: { _ in nil },
            makeClient: { token in
                let socket = DiscordGatewaySocket(token: token, makeTransport: { _ in try gateway.dial(token) },
                                                  // An hour: only the network can end a wait here.
                                                  backoffSleep: { _ in _ = try? await Task.sleep(for: .seconds(3_600)) })
                return DiscordPresenceClient(token: token, session: http.session, socket: socket)
            }
        )
        return (observer, settings, gateway)
    }
}

/// Discord's side: opens a session on every connection and keeps the cards each account was sent.
private final class FakeDiscord: @unchecked Sendable {
    private let lock = NSLock()
    private var online = true
    private var dialled = 0
    private var sent: [String: [String]] = [:]
    private var hungUp: Set<String> = []

    var reachable: Bool {
        get { lock.withLock { online } }
        set { lock.withLock { online = newValue } }
    }
    var dials: Int { lock.withLock { dialled } }

    /// The song named by each card the account was sent, "" for a cleared one.
    func cards(token: String) -> [String] { lock.withLock { sent[token] ?? [] } }
    func closed(token: String) -> Bool { lock.withLock { hungUp.contains(token) } }

    func dial(_ token: String) throws -> Connection {
        try lock.withLock {
            dialled += 1
            guard online else { throw URLError(.notConnectedToInternet) }
        }
        return Connection(token: token, discord: self)
    }

    fileprivate func received(_ text: String, token: String) {
        guard let frame = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
              frame["op"] as? Int == 3, let data = frame["d"] as? [String: Any] else { return }
        let activity = (data["activities"] as? [[String: Any]])?.first
        lock.withLock { sent[token, default: []].append(activity?["details"] as? String ?? "") }
    }

    fileprivate func hangUp(_ token: String) { lock.withLock { _ = hungUp.insert(token) } }

    actor Connection: DiscordGatewayTransport {
        private let token: String
        private let discord: FakeDiscord
        private var frames = [
            #"{"op":10,"d":{"heartbeat_interval":41250}}"#,
            #"{"op":0,"s":1,"t":"READY","d":{"session_id":"SID","resume_gateway_url":"wss://resume.test"}}"#,
        ]
        private var waiter: CheckedContinuation<String, any Error>?
        private var closed = false

        init(token: String, discord: FakeDiscord) {
            self.token = token
            self.discord = discord
        }

        func send(_ text: String) { discord.received(text, token: token) }

        func receive() async throws -> String {
            if closed { throw DiscordTransportClosed() }
            if !frames.isEmpty { return frames.removeFirst() }
            return try await withCheckedThrowingContinuation { waiter = $0 }
        }

        func close() {
            guard !closed else { return }
            closed = true
            discord.hangUp(token)
            waiter?.resume(throwing: DiscordTransportClosed())
            waiter = nil
        }
    }
}

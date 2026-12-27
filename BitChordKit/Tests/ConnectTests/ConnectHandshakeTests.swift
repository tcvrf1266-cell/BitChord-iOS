import XCTest
@testable import Connect

/// Two ends of a socket that lives in memory.
final class PipeSocket: ConnectSocket, @unchecked Sendable {
    private let lock = NSLock()
    private var inbox: [ConnectFrame] = []
    private var waiter: CheckedContinuation<ConnectFrame, any Error>?
    private var closedFor: String?
    /// Set once by `pair`; the two keep each other for as long as the test runs.
    private var peer: PipeSocket?

    static func pair() -> (PipeSocket, PipeSocket) {
        let a = PipeSocket(), b = PipeSocket()
        a.peer = b
        b.peer = a
        return (a, b)
    }

    func send(_ frame: ConnectFrame) { peer?.deliver(frame) }

    private func deliver(_ frame: ConnectFrame) {
        lock.lock()
        guard closedFor == nil else { return lock.unlock() }
        if let waiting = waiter {
            waiter = nil
            lock.unlock()
            waiting.resume(returning: frame)
        } else {
            inbox.append(frame)
            lock.unlock()
        }
    }

    func receive() async throws -> ConnectFrame {
        try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            if !inbox.isEmpty {
                let frame = inbox.removeFirst()
                lock.unlock()
                continuation.resume(returning: frame)
            } else if let closedFor {
                lock.unlock()
                continuation.resume(throwing: ConnectFailure.closed(closedFor))
            } else {
                waiter = continuation
                lock.unlock()
            }
        }
    }

    /// Both ends are closed before either is told: the first to hear closes too, for a reason of its
    /// own, and must find the other already closed.
    func close(reason: String) {
        let other = peer
        let mine = shut(reason), theirs = other?.shut(reason)
        mine?.resume(throwing: ConnectFailure.closed(reason))
        theirs?.resume(throwing: ConnectFailure.closed(reason))
    }

    private func shut(_ reason: String) -> CheckedContinuation<ConnectFrame, any Error>? {
        lock.lock()
        defer { lock.unlock() }
        guard closedFor == nil else { return nil }
        closedFor = reason
        defer { waiter = nil }
        return waiter
    }
}

final class ConnectHandshakeTests: XCTestCase {
    private let phone = ConnectIdentity(id: "iphone-1", name: "iPhone", platform: "ios", form: "phone", app: "1.0")
    private let tv = ConnectIdentity(id: "tv-1", name: "TV", platform: "android", form: "tv", app: "1.12")

    private final class Box<Value>: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: Value?
        var value: Value? {
            get { lock.lock(); defer { lock.unlock() }; return stored }
            set { lock.lock(); stored = newValue; lock.unlock() }
        }
    }

    private typealias Outcome = Result<ConnectLink, any Error>

    private func shake(phone phoneKeys: ConnectKeys, tv tvKeys: ConnectKeys, pairing: Bool = false,
                       accept: @escaping @Sendable (ConnectPairingRequest) async throws -> Bool = { _ in false }) async -> (dialled: Outcome, answered: Outcome, code: String?) {
        let phone = phone, tv = tv
        let (near, far) = PipeSocket.pair()
        let shown = Box<String>()
        async let answered = outcome { try await ConnectHandshake.answer(far, as: tv, keys: tvKeys, accept: accept) }
        let show: @Sendable (ConnectPairingRequest) -> Void = { shown.value = $0.code }
        async let dialled = outcome { try await ConnectHandshake.dial(near, as: phone, keys: phoneKeys, pairing: pairing ? show : nil) }
        return (await dialled, await answered, shown.value)
    }

    @Sendable private func outcome(_ body: () async throws -> ConnectLink) async -> Outcome {
        do { return .success(try await body()) } catch { return .failure(error) }
    }

    private func failure(_ outcome: Outcome) -> ConnectFailure? {
        if case .failure(let error) = outcome { return error as? ConnectFailure }
        return nil
    }

    private func assertTalks(_ one: ConnectLink, _ other: ConnectLink, line: UInt = #line) async throws {
        one.send(.control(ConnectControl("pause")))
        one.send(.ping(5))
        let first = try await other.receive()
        let second = try await other.receive()
        XCTAssertEqual([first, second], [.control(ConnectControl("pause")), .ping(5)], line: line)
        other.send(.pong(5))
        let back = try await one.receive()
        XCTAssertEqual(back, .pong(5), line: line)
    }

    func testPairingShowsTheSameCodeOnBothAndLeavesTheSameKey() async throws {
        let asked = Box<ConnectPairingRequest>()
        let result = await shake(phone: ConnectKeys(), tv: ConnectKeys(), pairing: true) { asked.value = $0; return true }
        let dialled = try result.dialled.get(), answered = try result.answered.get()
        XCTAssertEqual(asked.value?.code, result.code)
        XCTAssertEqual(asked.value?.peer.name, "iPhone")
        XCTAssertEqual(result.code?.count, 6)
        XCTAssertNotNil(dialled.newKey)
        XCTAssertEqual(dialled.newKey, answered.newKey)
        XCTAssertTrue(dialled.dialled)
        XCTAssertFalse(answered.dialled)
        try await assertTalks(dialled, answered)
        try await assertTalks(answered, dialled)

        let again = await shake(phone: ConnectKeys(paired: ["tv-1": dialled.newKey!]), tv: ConnectKeys(paired: ["iphone-1": answered.newKey!]))
        let resumed = try again.dialled.get()
        XCTAssertNil(resumed.newKey)
        try await assertTalks(resumed, try again.answered.get())
    }

    func testARefusalAndABusyScreenAreTold() async {
        let refused = await shake(phone: ConnectKeys(), tv: ConnectKeys(), pairing: true) { _ in false }
        XCTAssertEqual(failure(refused.dialled), .declined)
        XCTAssertEqual(failure(refused.answered), .declined)
        let busy = await shake(phone: ConnectKeys(), tv: ConnectKeys(), pairing: true) { _ in throw ConnectFailure.busy }
        XCTAssertEqual(failure(busy.dialled), .busy)
    }

    func testTheQuestionGoesAwayWhenTheOtherSideGivesUp() async throws {
        let phone = phone, tv = tv
        let (near, far) = PipeSocket.pair()
        let dismissed = expectation(description: "the question is cancelled")
        let asked = expectation(description: "the question is shown")
        async let answered = outcome {
            try await ConnectHandshake.answer(far, as: tv, keys: ConnectKeys()) { _ in
                asked.fulfill()
                try? await Task.sleep(nanoseconds: 60_000_000_000)
                if Task.isCancelled { dismissed.fulfill() }
                return false
            }
        }
        async let dialled = outcome { try await ConnectHandshake.dial(near, as: phone, keys: ConnectKeys(), pairing: { _ in }) }
        await fulfillment(of: [asked], timeout: 5)
        near.close(reason: "cancelled")
        await fulfillment(of: [dismissed], timeout: 5)
        let outcomes = await (dialled, answered)
        XCTAssertEqual(failure(outcomes.0), .closed("cancelled"))
        XCTAssertEqual(failure(outcomes.1), .closed("cancelled"))
    }

    func testAnUnknownDeviceIsNotLetInWithoutPairing() async {
        let result = await shake(phone: ConnectKeys(), tv: ConnectKeys())
        XCTAssertEqual(failure(result.dialled), .unpaired)
        XCTAssertNotNil(failure(result.answered))
        // Forgotten on the TV: the phone still has the key.
        let forgotten = await shake(phone: ConnectKeys(paired: ["tv-1": Data(repeating: 1, count: 32)]), tv: ConnectKeys())
        XCTAssertEqual(failure(forgotten.dialled), .unpaired)
        // Different keys on the two sides.
        let mismatched = await shake(phone: ConnectKeys(paired: ["tv-1": Data(repeating: 1, count: 32)]),
                                     tv: ConnectKeys(paired: ["iphone-1": Data(repeating: 2, count: 32)]))
        XCTAssertEqual(failure(mismatched.dialled), .unpaired)
        XCTAssertEqual(failure(mismatched.answered), .unpaired)
    }

    func testTheProfilesOwnDevicesNeedNoCode() async throws {
        let secret = Data(repeating: 9, count: 32)
        let result = await shake(phone: ConnectKeys(accountSecret: secret), tv: ConnectKeys(accountSecret: secret))
        let dialled = try result.dialled.get(), answered = try result.answered.get()
        XCTAssertTrue(dialled.sameProfile && answered.sameProfile)
        XCTAssertNil(dialled.newKey)
        try await assertTalks(dialled, answered)

        // Also when an old pairing differs between them.
        let both = await shake(phone: ConnectKeys(paired: ["tv-1": Data(repeating: 1, count: 32)], accountSecret: secret),
                               tv: ConnectKeys(accountSecret: secret))
        try await assertTalks(try both.dialled.get(), try both.answered.get())

        // Another profile's secret opens nothing.
        let stranger = await shake(phone: ConnectKeys(accountSecret: secret), tv: ConnectKeys(accountSecret: Data(repeating: 8, count: 32)))
        XCTAssertEqual(failure(stranger.dialled), .unpaired)
    }

    func testMessagesOutOfAnotherAppAreReadLeniently() {
        let state = ConnectProtocol.decode(Data(#"{"t":"state","active":true,"playing":true,"track":{"id":"dQw4w9WgXcQ","title":"A","new":1},"positionMs":1500,"durationMs":3000,"volume":0.5,"repeat":"later","rate":1.0}"#.utf8))
        guard case .state(let read)? = state else { return XCTFail("not a state") }
        XCTAssertEqual(read.track?.title, "A")
        XCTAssertEqual(read.repeatMode, .off)
        XCTAssertEqual(read.positionMs(after: 1), 2_500)
        XCTAssertEqual(read.positionMs(after: 60), 3_000)
        XCTAssertNil(ConnectProtocol.decode(Data("nonsense".utf8)))
    }

    func testEveryMessageComesBackAsItWasSent() throws {
        let track = ConnectTrack(id: "dQw4w9WgXcQ", title: "A", artist: "B", durationMs: 1_000, explicit: true, tier: "AUTOPLAY")
        let messages: [ConnectMessage] = [
            .state(ConnectState(active: true, playing: true, track: track, positionMs: 5, durationMs: 10, volume: 0.3, repeat: .one, shuffle: true, rate: 1.1)),
            .queue(ConnectQueue(tracks: [track], index: 0)),
            .load(ConnectLoad(tracks: [track], index: 0, positionMs: 7, playing: false, repeat: .all)),
            .control(ConnectControl("jump", id: track.id, index: 3)),
            .release(stop: true),
            .lyrics(ConnectLyrics(id: track.id, found: true, source: "x", lines: [.init(timeMs: 1, text: "la", words: [.init(startMs: 1, endMs: 2, text: "la")], background: .init(timeMs: 1, text: "oh"))])),
            .ping(1), .pong(2),
        ]
        for message in messages { XCTAssertEqual(ConnectProtocol.decode(try ConnectProtocol.encode(message)), message) }
    }
}

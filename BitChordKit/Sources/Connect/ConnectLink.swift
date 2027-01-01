import CryptoKit
import Foundation

public enum ConnectFrame: Equatable, Sendable {
    case text(String)
    case binary(Data)
}

/// A WebSocket, whichever API is under it.
public protocol ConnectSocket: AnyObject, Sendable {
    /// Queues the frame; frames leave in the order of the calls. A failure shows as the socket closing.
    func send(_ frame: ConnectFrame)
    /// The next frame. Throws once the socket is closed, by either side.
    func receive() async throws -> ConnectFrame
    func close(reason: String)
}

public enum ConnectFailure: Error, Equatable, Sendable {
    case unreachable
    case timedOut
    case closed(String)
    /// The other side speaks something else.
    case protocolError
    case version
    /// It holds no key for this device any more (or never did).
    case unpaired
    case declined
    case busy

    init(code: String) {
        self = switch code {
        case "declined": .declined
        case "busy": .busy
        case "version": .version
        case "unpaired": .unpaired
        default: .protocolError
        }
    }
}

/// Who this device is to the others.
public struct ConnectIdentity: Equatable, Sendable {
    public var id: String
    public var name: String
    public var platform: String
    public var form: String
    public var app: String

    public init(id: String, name: String, platform: String, form: String, app: String) {
        self.id = id
        self.name = name
        self.platform = platform
        self.form = form
        self.app = app
    }

    func hello(nonce: Data, known: Bool? = nil, account: String?, invites: Bool? = nil) -> ConnectHello {
        ConnectHello(id: id, name: name, platform: platform, form: form, app: app, nonce: nonce.base64EncodedString(),
                     known: known, account: account, features: [ConnectProtocol.queueFeature, ConnectProtocol.sourcesFeature, ConnectProtocol.profileFeature],
                     invites: invites)
    }
}

/// The keys a handshake may use: one per device paired by code, and the profile's own secret.
public struct ConnectKeys: Sendable {
    public var paired: [String: Data]
    public var accountSecret: Data?

    public init(paired: [String: Data] = [:], accountSecret: Data? = nil) {
        self.paired = paired
        self.accountSecret = accountSecret
    }
}

/// A new device asking to pair, for the listener to accept: both screens show `code`.
public struct ConnectPairingRequest: Equatable, Sendable {
    public var peer: ConnectHello
    public var code: String
}

/// A live, sealed session with one device.
public final class ConnectLink: Sendable {
    public let peer: ConnectHello
    /// This side opened the connection.
    public let dialled: Bool
    /// The pairing just made, to keep; nil when resuming one, or with the profile's secret.
    public let newKey: Data?
    /// Let in by the profile's secret rather than by a code.
    public let sameProfile: Bool
    private let socket: any ConnectSocket
    private let channel: ConnectChannel

    fileprivate init(peer: ConnectHello, dialled: Bool, newKey: Data? = nil, sameProfile: Bool = false, socket: any ConnectSocket, channel: ConnectChannel) {
        self.peer = peer
        self.dialled = dialled
        self.newKey = newKey
        self.sameProfile = sameProfile
        self.socket = socket
        self.channel = channel
    }

    public func send(_ message: ConnectMessage) {
        guard let data = try? ConnectProtocol.encode(message) else { return }
        try? channel.seal(data) { socket.send(.binary($0)) }
    }

    /// The next message; frames that can't be opened or read are skipped. Throws once closed.
    public func receive() async throws -> ConnectMessage {
        while true {
            guard case .binary(let data) = try await socket.receive() else { continue }
            guard let plain = channel.open(data), let message = ConnectProtocol.decode(plain) else { continue }
            return message
        }
    }

    public func close(reason: String) { socket.close(reason: reason) }
}

/// Both ends of the handshake described at the top of ConnectMessages.swift. Whatever goes wrong,
/// the socket is closed before the error is thrown.
public enum ConnectHandshake {
    static let answerSeconds: TimeInterval = 5

    /// Says hello to a device that listens and resumes its session, or, where `pairing` is given and
    /// neither knows the other, pairs with it: `pairing` is handed the code to show.
    public static func dial(_ socket: any ConnectSocket, as own: ConnectIdentity, keys: ConnectKeys,
                            pairing: (@Sendable (ConnectPairingRequest) -> Void)? = nil) async throws -> ConnectLink {
        try await closingOnFailure(socket) {
            let nonce = ConnectCrypto.random(ConnectCrypto.nonceBytes)
            let proof = keys.accountSecret.map { ConnectCrypto.accountProof(secret: $0, role: .dialler, id: own.id, nonces: [nonce]) }
            try send(.hello(own.hello(nonce: nonce, account: proof)), to: socket)
            guard case .hello(let peer) = try await answer(from: socket) else { throw ConnectFailure.protocolError }
            guard peer.v == ConnectProtocol.version else { throw ConnectFailure.version }
            guard let peerNonce = Data(base64Encoded: peer.nonce), peer.id != own.id else { throw ConnectFailure.protocolError }

            if peer.known == true, let known = key(for: peer, own: own, keys: keys, role: .listener, nonces: [nonce, peerNonce]) {
                let channel = Self.channel(key: known.key, client: nonce, server: peerNonce, dialling: true)
                try sendSealed(.ready(name: own.name), on: channel, to: socket)
                try await sealedReady(on: channel, from: socket)
                return ConnectLink(peer: peer, dialled: true, sameProfile: known.sameProfile, socket: socket, channel: channel)
            }

            guard let pairing else { throw ConnectFailure.unpaired }
            let mine = P256.KeyAgreement.PrivateKey()
            let ownKey = mine.publicKey.x963Representation
            try send(.pair(publicKey: ownKey.base64EncodedString()), to: socket)
            guard case .pair(let offered) = try await answer(from: socket) else { throw ConnectFailure.protocolError }
            guard let theirs = Data(base64Encoded: offered), let shared = try? ConnectCrypto.agree(mine, peer: theirs) else { throw ConnectFailure.protocolError }
            let transcript = ConnectCrypto.transcript(clientId: own.id, serverId: peer.id, clientNonce: nonce, serverNonce: peerNonce,
                                                      clientKey: ownKey, serverKey: theirs)
            pairing(ConnectPairingRequest(peer: peer, code: ConnectCrypto.pairingCode(shared: shared, transcript: transcript)))
            let key = ConnectCrypto.pairingKey(shared: shared, transcript: transcript)
            let channel = Self.channel(key: key, client: nonce, server: peerNonce, dialling: true)
            try await sealedReady(on: channel, from: socket, within: ConnectProtocol.pairingSeconds + 5)
            try sendSealed(.ready(name: own.name), on: channel, to: socket)
            return ConnectLink(peer: peer, dialled: true, newKey: key, socket: socket, channel: channel)
        }
    }

    /// Answers a device that dialled in. `accept` is asked about a new one, with the code to show; it
    /// is cancelled when the other side gives up or 90 seconds have gone, and throws
    /// ``ConnectFailure/busy`` when another pairing is already being asked about. `stranger` is told of
    /// a caller that isn't known here, whether or not it goes on to pair, and says if it is being waited for.
    public static func answer(_ socket: any ConnectSocket, as own: ConnectIdentity, keys: ConnectKeys,
                              stranger: @Sendable (ConnectHello) async -> Bool = { _ in false },
                              accept: @escaping @Sendable (ConnectPairingRequest) async throws -> Bool) async throws -> ConnectLink {
        try await closingOnFailure(socket) {
            guard case .hello(let peer) = try await answer(from: socket) else { throw ConnectFailure.protocolError }
            guard peer.v == ConnectProtocol.version else {
                try send(.error(code: "version", message: "BitChord \(own.app) speaks Connect v\(ConnectProtocol.version)"), to: socket)
                throw ConnectFailure.version
            }
            guard let peerNonce = Data(base64Encoded: peer.nonce), !peer.id.isEmpty, peer.id != own.id else { throw ConnectFailure.protocolError }
            let nonce = ConnectCrypto.random(ConnectCrypto.nonceBytes)
            let known = key(for: peer, own: own, keys: keys, role: .dialler, nonces: [peerNonce])
            let proof = known?.sameProfile == true
                ? keys.accountSecret.map { ConnectCrypto.accountProof(secret: $0, role: .listener, id: own.id, nonces: [peerNonce, nonce]) } : nil
            let invites = known == nil ? await stranger(peer) : false
            try send(.hello(own.hello(nonce: nonce, known: known != nil, account: proof, invites: invites ? true : nil)), to: socket)

            // A known dialler proves its key with a sealed ready; a new one offers a public key.
            switch try await receive(from: socket, within: answerSeconds) {
            case .binary(let data):
                guard let known else {
                    try send(.error(code: "unpaired"), to: socket)
                    throw ConnectFailure.unpaired
                }
                let channel = Self.channel(key: known.key, client: peerNonce, server: nonce, dialling: false)
                guard let plain = channel.open(data), case .ready? = ConnectProtocol.decode(plain) else {
                    try send(.error(code: "unpaired"), to: socket)
                    throw ConnectFailure.unpaired
                }
                try sendSealed(.ready(name: own.name), on: channel, to: socket)
                return ConnectLink(peer: peer, dialled: false, sameProfile: known.sameProfile, socket: socket, channel: channel)

            case .text(let text):
                guard case .pair(let offered)? = ConnectProtocol.decode(Data(text.utf8)) else { throw ConnectFailure.protocolError }
                let mine = P256.KeyAgreement.PrivateKey()
                let ownKey = mine.publicKey.x963Representation
                guard let theirs = Data(base64Encoded: offered), let shared = try? ConnectCrypto.agree(mine, peer: theirs) else { throw ConnectFailure.protocolError }
                try send(.pair(publicKey: ownKey.base64EncodedString()), to: socket)
                let transcript = ConnectCrypto.transcript(clientId: peer.id, serverId: own.id, clientNonce: peerNonce, serverNonce: nonce,
                                                          clientKey: theirs, serverKey: ownKey)
                let request = ConnectPairingRequest(peer: peer, code: ConnectCrypto.pairingCode(shared: shared, transcript: transcript))
                // Read while the listener decides: the dialler has nothing to say until then, so this ends
                // early only when it gives up, and otherwise brings its sealed ready.
                let decision = Decision()
                let next = Task {
                    do {
                        return try await socket.receive()
                    } catch {
                        decision.settle(.failure(error))
                        throw error
                    }
                }
                let question = Task {
                    do { decision.settle(.success(try await accept(request))) } catch { decision.settle(.failure(error)) }
                }
                let deadline = Task {
                    if (try? await Task.sleep(nanoseconds: UInt64(ConnectProtocol.pairingSeconds * 1_000_000_000))) != nil { decision.settle(.success(false)) }
                }
                defer {
                    question.cancel()
                    deadline.cancel()
                }
                let accepted: Bool
                do {
                    accepted = try await decision.value()
                } catch ConnectFailure.busy {
                    try send(.error(code: "busy"), to: socket)
                    throw ConnectFailure.busy
                }
                guard accepted else {
                    try send(.error(code: "declined"), to: socket)
                    throw ConnectFailure.declined
                }
                let key = ConnectCrypto.pairingKey(shared: shared, transcript: transcript)
                let channel = Self.channel(key: key, client: peerNonce, server: nonce, dialling: false)
                try sendSealed(.ready(name: own.name), on: channel, to: socket)
                try checkReady(try await within(answerSeconds, of: socket) { try await next.value }, on: channel)
                return ConnectLink(peer: peer, dialled: false, newKey: key, socket: socket, channel: channel)
            }
        }
    }

    // MARK: Pieces

    /// The key the two share. The profile's secret wins where the other side has just proved it, so
    /// both ends pick the same one even when they were also paired by code.
    private static func key(for peer: ConnectHello, own: ConnectIdentity, keys: ConnectKeys, role: ConnectCrypto.Role,
                            nonces: [Data]) -> (key: Data, sameProfile: Bool)? {
        if let secret = keys.accountSecret,
           ConnectCrypto.provesAccount(peer.account, secret: secret, role: role, id: peer.id, nonces: nonces) {
            return (ConnectCrypto.accountKey(secret: secret, own.id, peer.id), true)
        }
        return keys.paired[peer.id].map { ($0, false) }
    }

    private static func channel(key: Data, client: Data, server: Data, dialling: Bool) -> ConnectChannel {
        let keys = ConnectCrypto.sessionKeys(pairingKey: key, clientNonce: client, serverNonce: server)
        return dialling ? ConnectChannel(sendKey: keys.client, receiveKey: keys.server) : ConnectChannel(sendKey: keys.server, receiveKey: keys.client)
    }

    private static func send(_ message: ConnectMessage, to socket: any ConnectSocket) throws {
        socket.send(.text(String(decoding: try ConnectProtocol.encode(message), as: UTF8.self)))
    }

    private static func sendSealed(_ message: ConnectMessage, on channel: ConnectChannel, to socket: any ConnectSocket) throws {
        try channel.seal(try ConnectProtocol.encode(message)) { socket.send(.binary($0)) }
    }

    /// The next message in the clear; an error the other side reports is thrown.
    private static func answer(from socket: any ConnectSocket) async throws -> ConnectMessage {
        guard case .text(let text) = try await receive(from: socket, within: answerSeconds),
              let message = ConnectProtocol.decode(Data(text.utf8)) else { throw ConnectFailure.protocolError }
        if case .error(let code, _) = message { throw ConnectFailure(code: code) }
        return message
    }

    private static func sealedReady(on channel: ConnectChannel, from socket: any ConnectSocket, within seconds: TimeInterval = answerSeconds) async throws {
        try checkReady(try await receive(from: socket, within: seconds), on: channel)
    }

    private static func checkReady(_ frame: ConnectFrame, on channel: ConnectChannel) throws {
        switch frame {
        case .binary(let data):
            guard let plain = channel.open(data), case .ready? = ConnectProtocol.decode(plain) else { throw ConnectFailure.unpaired }
        case .text(let text):
            if case .error(let code, _)? = ConnectProtocol.decode(Data(text.utf8)) { throw ConnectFailure(code: code) }
            throw ConnectFailure.protocolError
        }
    }

    private static func receive(from socket: any ConnectSocket, within seconds: TimeInterval) async throws -> ConnectFrame {
        try await within(seconds, of: socket) { try await socket.receive() }
    }

    /// The socket is closed when the time is up, which is what ends the wait.
    private static func within(_ seconds: TimeInterval, of socket: any ConnectSocket, _ wait: () async throws -> ConnectFrame) async throws -> ConnectFrame {
        let expired = Flag()
        let timer = Task {
            guard (try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))) != nil else { return }
            expired.set()
            socket.close(reason: "timeout")
        }
        defer { timer.cancel() }
        do {
            return try await wait()
        } catch {
            throw expired.isSet ? ConnectFailure.timedOut : error
        }
    }

    private static func closingOnFailure(_ socket: any ConnectSocket, _ body: () async throws -> ConnectLink) async throws -> ConnectLink {
        do {
            return try await body()
        } catch {
            socket.close(reason: (error as? ConnectFailure).map { "\($0)" } ?? "error")
            throw error
        }
    }

    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
        func set() { lock.lock(); value = true; lock.unlock() }
    }

    /// The first answer to arrive: the listener's, the deadline's or the other side hanging up.
    private final class Decision: @unchecked Sendable {
        private let lock = NSLock()
        private var result: Result<Bool, any Error>?
        private var waiter: CheckedContinuation<Bool, any Error>?

        func settle(_ outcome: Result<Bool, any Error>) {
            lock.lock()
            guard result == nil else { return lock.unlock() }
            result = outcome
            let waiting = waiter
            waiter = nil
            lock.unlock()
            waiting?.resume(with: outcome)
        }

        func value() async throws -> Bool {
            try await withCheckedThrowingContinuation { continuation in
                lock.lock()
                if let result {
                    lock.unlock()
                    continuation.resume(with: result)
                } else {
                    waiter = continuation
                    lock.unlock()
                }
            }
        }
    }
}

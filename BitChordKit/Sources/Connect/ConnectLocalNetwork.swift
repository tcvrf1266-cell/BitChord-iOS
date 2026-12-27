import BitChordCore
import Foundation
import Network

/// ``ConnectNetwork`` on Network.framework: a WebSocket listener announced over Bonjour, a browser
/// for the others, and sockets to them. Nothing exists before ``start(as:)`` or after ``stop()``.
public final class ConnectLocalNetwork: ConnectNetwork, @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.music.bitchord.connect")
    // All on `queue`.
    private var listener: NWListener?
    private var browser: NWBrowser?
    private var events: AsyncStream<ConnectNetworkEvent>.Continuation?
    private var endpoints: [String: NWEndpoint] = [:]
    /// The listener before this one, holding its port until iOS says it is gone, and who to announce then.
    private var closing: NWListener?
    private var waitingToListen: ConnectIdentity?

    /// kDNSServiceErr_PolicyDenied: Local Network is off for BitChord in iOS Settings.
    private static let policyDenied: Int32 = -65_570

    public init() {}

    public func start(as identity: ConnectIdentity) -> AsyncStream<ConnectNetworkEvent> {
        let (stream, continuation) = AsyncStream<ConnectNetworkEvent>.makeStream()
        queue.async { [self] in
            close()
            events = continuation
            if closing == nil { listen(as: identity, on: Self.usualPort) } else { waitingToListen = identity }
            browse()
        }
        return stream
    }

    public func stop() {
        queue.async { [self] in close() }
    }

    private func close() {
        waitingToListen = nil
        if let listener {
            closing = listener
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                if case .cancelled = state { self?.closed(listener) }
            }
            listener.cancel()
            // Never without a listener for want of a word from the old one.
            queue.asyncAfter(deadline: .now() + 1) { [weak self, weak listener] in self?.closed(listener) }
        }
        listener = nil
        browser?.cancel()
        browser = nil
        events?.finish()
        events = nil
        endpoints = [:]
    }

    /// The old listener let go of its port.
    private func closed(_ old: NWListener?) {
        guard closing === old else { return }
        closing = nil
        guard let identity = waitingToListen else { return }
        waitingToListen = nil
        listen(as: identity, on: Self.usualPort)
    }

    /// The port others reach this device on; nil while it doesn't listen.
    func listeningPort() async -> UInt16? {
        await withCheckedContinuation { continuation in
            queue.async { [self] in continuation.resume(returning: listener?.state == .ready ? listener?.port?.rawValue : nil) }
        }
    }

    private static var usualPort: NWEndpoint.Port { NWEndpoint.Port(rawValue: ConnectProtocol.defaultPort) ?? .any }

    // MARK: Being found

    private func listen(as identity: ConnectIdentity, on port: NWEndpoint.Port) {
        let parameters = Self.webSocket()
        parameters.allowLocalEndpointReuse = true
        let made: NWListener
        do {
            made = try NWListener(using: parameters, on: port)
        } catch {
            DebugLog.w("Connect", "could not listen", error: error)
            return
        }
        var record = NWTXTRecord()
        record["id"] = identity.id
        record["v"] = String(ConnectProtocol.version)
        record["platform"] = identity.platform
        record["form"] = identity.form
        made.service = NWListener.Service(name: identity.name, type: ConnectProtocol.serviceType, txtRecord: record)
        made.newConnectionHandler = { [weak self] connection in
            guard let self else { return connection.cancel() }
            let socket = ConnectNetworkSocket(connection)
            socket.start(on: queue)
            events?.yield(.incoming(socket))
        }
        made.stateUpdateHandler = { [weak self, weak made] state in
            guard let self, let made, made === listener else { return }
            switch state {
            case .failed(let error):
                made.cancel()
                listener = nil
                // The usual port taken (an older listener not gone yet): any other is announced as well.
                DebugLog.w("Connect", "the listener on port \(port) failed", error: error)
                if port != .any { listen(as: identity, on: .any) }
            case .waiting(let error):
                noteDenial(error)
            default:
                break
            }
        }
        listener = made
        made.start(queue: queue)
    }

    // MARK: Finding the others

    private func browse() {
        let made = NWBrowser(for: .bonjourWithTXTRecord(type: ConnectProtocol.serviceType, domain: nil), using: .tcp)
        made.browseResultsChangedHandler = { [weak self, weak made] results, _ in
            guard let self, let made, made === browser else { return }
            var found: [ConnectNearby] = []
            endpoints = [:]
            for result in results {
                guard case .service(let name, _, _, _) = result.endpoint, case .bonjour(let record) = result.metadata,
                      let id = record["id"], !id.isEmpty, endpoints[id] == nil else { continue }
                endpoints[id] = result.endpoint
                found.append(ConnectNearby(id: id, name: name, platform: record["platform"] ?? "", form: record["form"] ?? ""))
            }
            events?.yield(.nearby(found))
        }
        made.stateUpdateHandler = { [weak self, weak made] state in
            guard let self, let made, made === browser else { return }
            switch state {
            case .ready: events?.yield(.permission(true))
            case .waiting(let error): noteDenial(error)
            case .failed(let error):
                DebugLog.w("Connect", "the search for devices failed; starting it again", error: error)
                made.cancel()
                browser = nil
                queue.asyncAfter(deadline: .now() + 2) { [weak self] in
                    guard let self, events != nil, browser == nil else { return }
                    browse()
                }
            default: break
            }
        }
        browser = made
        made.start(queue: queue)
    }

    private func noteDenial(_ error: NWError) {
        if case .dns(let code) = error, code == Self.policyDenied { events?.yield(.permission(false)) }
    }

    // MARK: Dialling

    public func dial(_ id: String) async throws -> any ConnectSocket {
        let endpoint = await withCheckedContinuation { continuation in
            queue.async { [self] in continuation.resume(returning: endpoints[id]) }
        }
        guard let endpoint else {
            DebugLog.d("Connect", "not dialled: no address on the network any more")
            throw ConnectFailure.unreachable
        }
        // Android's listener answers only on its own path, and a path needs an address: the service is
        // resolved by connecting to it once.
        let probe = ConnectNetworkSocket(NWConnection(to: endpoint, using: Self.tcp(ipv4Only: true)))
        let address: NWEndpoint?
        do {
            try await probe.open(on: queue, within: 5)
            address = probe.remoteEndpoint
            probe.close(reason: "")
        } catch {
            probe.close(reason: "")
            DebugLog.d("Connect", "its announced address doesn't answer (\(error))")
            throw ConnectFailure.unreachable
        }
        guard case .hostPort(let host, let port)? = address, case .ipv4(let ip) = host,
              let numbers = "\(ip)".split(separator: "%").first,
              let url = URL(string: "ws://\(numbers):\(port.rawValue)\(ConnectProtocol.path)") else { throw ConnectFailure.unreachable }
        let socket = ConnectNetworkSocket(NWConnection(to: .url(url), using: Self.webSocket()))
        do {
            try await socket.open(on: queue, within: 5)
        } catch {
            socket.close(reason: "")
            DebugLog.d("Connect", "port \(port.rawValue) answers, but not as BitChord Connect (\(error))")
            throw ConnectFailure.unreachable
        }
        return socket
    }

    private static func tcp(ipv4Only: Bool = false) -> NWParameters {
        let options = NWProtocolTCP.Options()
        options.noDelay = true
        options.enableKeepalive = true
        options.keepaliveIdle = 10
        options.keepaliveInterval = 5
        options.keepaliveCount = 3
        let parameters = NWParameters(tls: nil, tcp: options)
        parameters.serviceClass = .responsiveData
        if ipv4Only, let ip = parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options { ip.version = .v4 }
        return parameters
    }

    private static func webSocket() -> NWParameters {
        let options = NWProtocolWebSocket.Options()
        options.autoReplyPing = true
        options.maximumMessageSize = ConnectProtocol.maxFrameBytes
        let parameters = tcp()
        parameters.defaultProtocolStack.applicationProtocols.insert(options, at: 0)
        return parameters
    }
}

/// One WebSocket. Every callback runs on the queue it was started on.
final class ConnectNetworkSocket: ConnectSocket, @unchecked Sendable {
    private let connection: NWConnection
    private let lock = NSLock()
    private var opening: CheckedContinuation<Void, any Error>?
    private var isClosed = false

    init(_ connection: NWConnection) { self.connection = connection }

    var remoteEndpoint: NWEndpoint? { connection.currentPath?.remoteEndpoint }

    func start(on queue: DispatchQueue) {
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready: self?.opened(.success(()))
            case .failed(let error):
                self?.opened(.failure(error))
                // What ends a receive still waiting.
                self?.connection.cancel()
            case .cancelled: self?.opened(.failure(ConnectFailure.closed("cancelled")))
            default: break
            }
        }
        connection.start(queue: queue)
    }

    func open(on queue: DispatchQueue, within seconds: TimeInterval) async throws {
        queue.asyncAfter(deadline: .now() + seconds) { [weak self] in self?.opened(.failure(ConnectFailure.timedOut)) }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            lock.withLock { opening = continuation }
            start(on: queue)
        }
    }

    private func opened(_ result: Result<Void, any Error>) {
        let waiting = lock.withLock { () -> CheckedContinuation<Void, any Error>? in
            defer { opening = nil }
            return opening
        }
        waiting?.resume(with: result)
    }

    func send(_ frame: ConnectFrame) {
        let content: Data, opcode: NWProtocolWebSocket.Opcode
        switch frame {
        case .text(let text): (content, opcode) = (Data(text.utf8), .text)
        case .binary(let data): (content, opcode) = (data, .binary)
        }
        let context = NWConnection.ContentContext(identifier: "frame", metadata: [NWProtocolWebSocket.Metadata(opcode: opcode)])
        connection.send(content: content, contentContext: context, isComplete: true, completion: .contentProcessed { [weak self] error in
            if error != nil { self?.connection.cancel() }
        })
    }

    func receive() async throws -> ConnectFrame {
        while true {
            let (content, opcode) = try await message()
            switch opcode {
            case .text: return .text(String(decoding: content ?? Data(), as: UTF8.self))
            case .binary: return .binary(content ?? Data())
            case .close:
                connection.cancel()
                throw ConnectFailure.closed(content.map { String(decoding: $0, as: UTF8.self) } ?? "")
            default: continue
            }
        }
    }

    private func message() async throws -> (Data?, NWProtocolWebSocket.Opcode) {
        try await withCheckedThrowingContinuation { continuation in
            connection.receiveMessage { content, context, _, error in
                if let error { return continuation.resume(throwing: error) }
                guard let metadata = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata else {
                    return continuation.resume(throwing: ConnectFailure.closed("ended"))
                }
                continuation.resume(returning: (content, metadata.opcode))
            }
        }
    }

    func close(reason: String) {
        guard lock.withLock({ () -> Bool in
            defer { isClosed = true }
            return !isClosed
        }) else { return }
        guard connection.state == .ready, !reason.isEmpty else { return connection.cancel() }
        let metadata = NWProtocolWebSocket.Metadata(opcode: .close)
        metadata.closeCode = .protocolCode(.normalClosure)
        let context = NWConnection.ContentContext(identifier: "close", metadata: [metadata])
        // Behind whatever was sent just before: a refusal has to arrive first.
        connection.send(content: Data(reason.utf8.prefix(120)), contentContext: context, isComplete: true,
                        completion: .contentProcessed { [connection] _ in connection.cancel() })
        DispatchQueue.global().asyncAfter(deadline: .now() + 1) { [connection] in connection.cancel() }
    }
}

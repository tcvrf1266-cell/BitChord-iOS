import Foundation
import FoundationNetworking

// On Linux a URLProtocol is asked about a request before the session's own headers are on it, and
// the tests' stubs find their owner by such a header. So each session gets a protocol class of its
// own, which puts the headers on and hands the request to the stub.

private enum End {}
private enum Zero<T> {}
private enum One<T> {}

private struct Route { var classes: [URLProtocol.Type]; var headers: [String: String] }
private let lock = NSLock()
nonisolated(unsafe) private var routes: [ObjectIdentifier: Route] = [:]
nonisolated(unsafe) private var count = 0

private func protocolClass(_ n: Int, _ tag: any Any.Type) -> Routed.Type {
    func open<T>(_: T.Type) -> Routed.Type {
        if n == 0 { return RoutedOf<T>.self }
        return n % 2 == 0 ? protocolClass(n / 2, Zero<T>.self) : protocolClass(n / 2, One<T>.self)
    }
    return _openExistential(tag, do: open)
}

class Routed: URLProtocol, @unchecked Sendable {
    private var inner: URLProtocol?
    private var forward: Forward?
    private static func route() -> Route { lock.withLock { routes[ObjectIdentifier(self)]! } }
    fileprivate static func dressed(_ request: URLRequest) -> URLRequest {
        var r = request
        for (k, v) in route().headers where r.value(forHTTPHeaderField: k) == nil { r.setValue(v, forHTTPHeaderField: k) }
        return r
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canInit(with task: URLSessionTask) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let kind = type(of: self), request = kind.dressed(self.request)
        guard let stub = kind.route().classes.first(where: { $0.canInit(with: request) }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL)); return
        }
        let forward = Forward(self); self.forward = forward
        inner = stub.init(request: stub.canonicalRequest(for: request), cachedResponse: nil, client: forward)
        inner?.startLoading()
    }
    override func stopLoading() { inner?.stopLoading(); inner = nil }
}
private final class RoutedOf<T>: Routed, @unchecked Sendable {}

private final class Forward: NSObject, URLProtocolClient, @unchecked Sendable {
    let owner: Routed
    // Handed on in one piece: on Linux a data task answered by a protocol keeps only the last piece.
    private var body = Data()
    init(_ owner: Routed) { self.owner = owner }
    func urlProtocol(_ p: URLProtocol, wasRedirectedTo request: URLRequest, redirectResponse: URLResponse) { owner.client?.urlProtocol(owner, wasRedirectedTo: request, redirectResponse: redirectResponse) }
    func urlProtocol(_ p: URLProtocol, cachedResponseIsValid cachedResponse: CachedURLResponse) {}
    func urlProtocol(_ p: URLProtocol, didReceive response: URLResponse, cacheStoragePolicy policy: URLCache.StoragePolicy) { owner.client?.urlProtocol(owner, didReceive: response, cacheStoragePolicy: policy) }
    func urlProtocol(_ p: URLProtocol, didLoad data: Data) { body.append(data) }
    func urlProtocolDidFinishLoading(_ p: URLProtocol) { owner.client?.urlProtocol(owner, didLoad: body); owner.client?.urlProtocolDidFinishLoading(owner) }
    func urlProtocol(_ p: URLProtocol, didFailWithError error: Error) { owner.client?.urlProtocol(owner, didFailWithError: error) }
    func urlProtocol(_ p: URLProtocol, didReceive challenge: URLAuthenticationChallenge) {}
    func urlProtocol(_ p: URLProtocol, didCancel challenge: URLAuthenticationChallenge) {}
}

extension URLSession {
    private static func routed(_ configuration: URLSessionConfiguration) -> URLSessionConfiguration {
        let own = (configuration.protocolClasses ?? []).compactMap { $0 as? URLProtocol.Type }.filter { !"\($0)".hasPrefix("_") }
        guard !own.isEmpty, !(own[0] is Routed.Type) else { return configuration }
        let copy = configuration.copy() as! URLSessionConfiguration
        let type = lock.withLock { () -> Routed.Type in count += 1; return protocolClass(count, End.self) }
        var headers: [String: String] = [:]
        for (k, v) in configuration.httpAdditionalHeaders ?? [:] { headers["\(k)"] = "\(v)" }
        lock.withLock { routes[ObjectIdentifier(type)] = Route(classes: own, headers: headers) }
        copy.protocolClasses = [type]
        return copy
    }
    public convenience init(routed configuration: URLSessionConfiguration) { self.init(configuration: Self.routed(configuration)) }
    public convenience init(routed configuration: URLSessionConfiguration, delegate: (any URLSessionDelegate)?, delegateQueue: OperationQueue?) {
        self.init(configuration: Self.routed(configuration), delegate: delegate, delegateQueue: delegateQueue)
    }
}

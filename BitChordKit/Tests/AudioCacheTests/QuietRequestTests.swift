import BitChordCore
import XCTest
@testable import AudioCache

/// A request that brings nothing is asked again well before the session's 30 s, which is how long
/// reads hung after mobile data gave way to Wi-Fi (log of 2026-12-26).
final class QuietRequestTests: XCTestCase {
    private let url = URL(string: "https://files.example.com/song.flac")!
    private let body = patternData(count: 300_000)

    override func setUp() {
        super.setUp()
        QuietServer.reset(body: body)
    }

    private func source(_ watch: HTTPAudioSource.SilenceWatch) -> HTTPAudioSource {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [QuietServer.self]
        let source = HTTPAudioSource(stream: stream(url, length: body.count, mimeType: "audio/flac"), session: URLSession(configuration: configuration))
        source.silenceWatch = watch
        return source
    }

    private static let quick = HTTPAudioSource.SilenceWatch(tick: .milliseconds(50), beforeAnswer: 10, midBody: 6, acrossNetworks: 2)

    func testARequestThatGoesQuietIsAskedAgainFromWhereItGot() async throws {
        QuietServer.quietAfter = [100_000]
        let data = try await source(Self.quick).read(0..<Int64(body.count))
        XCTAssertEqual(data, body, "every byte once")
        XCTAssertEqual(QuietServer.starts, [0, 100_000])
    }

    func testARequestNeverAnsweredIsAskedAgain() async throws {
        QuietServer.quietAfter = [-1]
        let data = try await source(Self.quick).read(0..<Int64(body.count))
        XCTAssertEqual(data, body)
        XCTAssertEqual(QuietServer.starts, [0, 0])
    }

    /// Two in a row, then a server that is only slow gets the time it always had.
    func testAThirdQuietRequestIsLeftToAnswer() async throws {
        QuietServer.quietAfter = [-1, -1]
        QuietServer.answerDelay = 1.5
        let data = try await source(Self.quick).read(0..<Int64(body.count))
        XCTAssertEqual(data, body)
        XCTAssertEqual(QuietServer.starts, [0, 0, 0])
    }

    func testAChangeOfNetworkShortensTheWait() async throws {
        QuietServer.quietAfter = [100_000]
        let patient = HTTPAudioSource.SilenceWatch(tick: .milliseconds(50), beforeAnswer: 10_000, midBody: 10_000, acrossNetworks: 4)
        let source = source(patient)
        let length = Int64(body.count)
        let reading = Task { try await source.read(0..<length) }
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(QuietServer.starts, [0], "on the same network it is given its time")

        BitChordHTTP.networkChanged()

        let data = try await reading.value
        XCTAssertEqual(data, body)
        XCTAssertEqual(QuietServer.starts, [0, 100_000])
    }
}

/// Serves ranges of one file, going quiet for good where told to.
private final class QuietServer: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var body = Data()
    nonisolated(unsafe) private static var asked: [Int] = []
    /// For each of the first requests, the file offset it goes quiet at; -1 for one never answered.
    nonisolated(unsafe) static var quietAfter: [Int] = []
    /// How long a request that isn't quiet takes to answer.
    nonisolated(unsafe) static var answerDelay: TimeInterval = 0

    static var starts: [Int] { lock.withLock { asked } }

    static func reset(body: Data) {
        lock.withLock {
            self.body = body
            asked = []
            quietAfter = []
            answerDelay = 0
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let range = request.value(forHTTPHeaderField: "Range").flatMap(RangeServer.parseRange) else { return }
        let (body, quietAt, delay): (Data, Int?, TimeInterval) = Self.lock.withLock {
            Self.asked.append(Int(range.lowerBound))
            let index = Self.asked.count - 1
            return (Self.body, Self.quietAfter.indices.contains(index) ? Self.quietAfter[index] : nil, Self.answerDelay)
        }
        if quietAt == -1 { return }
        if quietAt == nil, delay > 0 { Thread.sleep(forTimeInterval: delay) }
        let start = Int(range.lowerBound), end = Int(min(range.upperBound, Int64(body.count)))
        let response = HTTPURLResponse(url: request.url!, statusCode: 206, httpVersion: "HTTP/1.1", headerFields: [
            "Content-Type": "audio/flac", "Content-Length": String(end - start), "Content-Range": "bytes \(start)-\(end - 1)/\(body.count)",
        ])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body.subdata(in: start..<(quietAt ?? end)))
        if quietAt == nil { client?.urlProtocolDidFinishLoading(self) }
    }
}

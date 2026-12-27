#if canImport(UIKit)
import XCTest
@testable import Connect

/// The real listener, which only Apple's systems have.
final class ConnectLocalNetworkTests: XCTestCase {
    /// The app starts it afresh each time it comes back on screen, and iOS frees a port a moment after
    /// the listener on it is cancelled.
    func testStartingAfreshKeepsTheUsualPort() async throws {
        let network = ConnectLocalNetwork()
        let identity = ConnectIdentity(id: "test-\(UUID().uuidString)", name: "Test", platform: "ios", form: "phone", app: "1")
        var streams: [AsyncStream<ConnectNetworkEvent>] = []
        for round in 1...3 {
            streams.append(network.start(as: identity))
            var port: UInt16?
            for _ in 0..<100 where port == nil {
                try await Task.sleep(nanoseconds: 50_000_000)
                port = await network.listeningPort()
            }
            XCTAssertEqual(port, ConnectProtocol.defaultPort, "start \(round)")
        }
        network.stop()
        try await Task.sleep(nanoseconds: 100_000_000)
        let port = await network.listeningPort()
        XCTAssertNil(port)
    }
}
#endif

import XCTest
@testable import ListenTogether

final class BentInputTests: XCTestCase {
    func testMessages() throws {
        try bend("party", bendable(".json"), as: .json) { data, _ in
            _ = try? JSONDecoder().decode(PartyServerMessage.self, from: data)
            _ = try? JSONDecoder().decode(PartySnapshot.self, from: data)
        }
    }

    /// Every address and code let through makes the URLs that ``PartyClient`` builds without asking.
    func testAddressesAndInvites() throws {
        let typed = [
            "https://a.example.com:8080/x/y", "192.168.1.5:80", "[::1]:80", "http://localhost:3000",
            "bitchord://party/ABC123?server=https://a.test", "https://bitchord.kushagrasingh.in/invite/ABC123",
        ]
        try bend("party-typed", typed.map { Data($0.utf8) }, as: .text) { _, text in
            if case .valid(let server) = PartyServerConfig.parseAndNormalizeServerUrl(text), !server.isEmpty {
                XCTAssertNotNil(URL(string: "\(server)/healthz"), text)
                XCTAssertNotNil(URL(string: "\(PartyServerConfig.wsBase(httpBase: server))/ws/parties/x"), text)
            }
            if let invite = JamInviteLink.parseInvite(text) {
                XCTAssertNotNil(URL(string: "https://a.test/api/parties/\(invite.code)/leave"), text)
            }
        }
    }
}

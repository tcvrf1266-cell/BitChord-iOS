import XCTest
@testable import StreamResolution

final class BentInputTests: XCTestCase {
    func testAnswers() throws {
        try bend("player", bendable(".json"), as: .json) { data, _ in
            _ = try? PlayerResponse.decode(data)
            _ = PlayerConfigTable.parse(data)
            _ = try? PoTokenChallenge.parseChallengeData(data)
            _ = try? PoTokenChallenge.parseIntegrityTokenData(data)
        }
    }

    func testPages() throws {
        try bend("shell", bendable(".html", "sw_js_data.txt"), as: .text) { _, text in
            _ = MusicShellFacts.parse(text)
            _ = InnerTubeStreamExtractor.parseEmbedConfig(text)
        }
    }
}

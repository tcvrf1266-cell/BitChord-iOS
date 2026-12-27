import XCTest
@testable import Integrations

final class BentInputTests: XCTestCase {
    func testDiscordMessages() throws {
        let messages = [
            #"{"op":10,"d":{"heartbeat_interval":41250},"s":null,"t":null}"#,
            #"{"op":0,"s":3,"t":"READY","d":{"session_id":"x","resume_gateway_url":"wss://x","user":{"id":"1","username":"u"}}}"#,
        ]
        try bend("discord", messages.map { Data($0.utf8) }, as: .json) { _, text in _ = try? DiscordGatewayPayload.decode(text) }
    }

    func testDurations() throws {
        try bend("durations", ["3:45", "1:02:03"].map { Data($0.utf8) }, as: .text) { _, text in _ = ScrobbleTiming.parseDurationMs(text) }
    }
}

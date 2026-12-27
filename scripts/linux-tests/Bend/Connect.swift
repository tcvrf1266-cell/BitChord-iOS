import XCTest
@testable import Connect

final class BentInputTests: XCTestCase {
    func testMessages() throws {
        let bodies = [
            #"{"type":"state","active":true,"playing":true,"positionMs":1000,"durationMs":200000,"rate":1.0,"volume":0.5,"track":{"id":"x","title":"T","artist":"A","durationMs":200000}}"#,
            #"{"type":"queue","index":1,"tracks":[{"id":"x","title":"T"}]}"#, #"{"type":"control","action":"seek","positionMs":10,"value":0.5}"#,
            #"{"type":"load","index":0,"positionMs":0,"tracks":[{"id":"x"}]}"#,
        ].map { Data($0.utf8) }
        let decoder = JSONDecoder()
        try bend("connect", bodies + [ConnectProtocol.encode(.ping(3)), ConnectProtocol.encode(.pong(3))], as: .json) { data, _ in
            _ = ConnectProtocol.decode(data)
            if let state = try? decoder.decode(ConnectState.self, from: data) { _ = (state.positionMs(after: 5), state.repeatMode) }
            _ = try? decoder.decode(ConnectQueue.self, from: data)
            _ = try? decoder.decode(ConnectLoad.self, from: data)
            _ = try? decoder.decode(ConnectControl.self, from: data)
        }
    }
}

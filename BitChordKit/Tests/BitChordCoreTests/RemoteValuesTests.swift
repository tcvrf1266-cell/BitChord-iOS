import BitChordTestSupport
import XCTest
@testable import BitChordCore

final class RemoteValuesTests: XCTestCase {
    private let good = #"{"format":1,"moods":{"Chill":"ggMPOg1uX1JOQWZFeDByc2Jm"}}"#

    func testReadsMoodsAndStreamClients() throws {
        let values = try XCTUnwrap(RemoteValues(Data(#"""
        {"format":1,"later":true,"moods":{"Chill":"ggMPOg1uX1JOQWZFeDByc2Jm"},
         "streamClients":[{"id":"ios_producer","version":"0.148.1"},{"id":"visionos"}]}
        """#.utf8)))
        XCTAssertEqual(values.moods, ["Chill": "ggMPOg1uX1JOQWZFeDByc2Jm"])
        XCTAssertEqual(values.streamClients, [.init(id: "ios_producer", version: "0.148.1"), .init(id: "visionos")])
    }

    func testAValueThatMakesNoSenseIsLeftOutAlone() throws {
        let values = try XCTUnwrap(RemoteValues(Data(#"""
        {"format":1,"moods":{"Chill":"a b&c=/../..","Sad":7,"Focus":"ggMPOg1uX0NvNGNhWThMYWRh"},
         "streamClients":[{"version":"1.0"},{"id":"visionos","version":"1.03; rm"}]}
        """#.utf8)))
        XCTAssertEqual(values.moods, ["Focus": "ggMPOg1uX0NvNGNhWThMYWRh"])
        XCTAssertEqual(values.streamClients, [.init(id: "visionos")])
    }

    func testAFileOfAnotherShapeIsNotRead() {
        XCTAssertNil(RemoteValues(Data("<html>404</html>".utf8)))
        XCTAssertNil(RemoteValues(Data(#"{"moods":{}}"#.utf8)), "no format")
        XCTAssertNil(RemoteValues(Data(#"{"format":2,"moods":{}}"#.utf8)))
        XCTAssertNil(RemoteValues(Data((#"{"format":1,"moods":{}}"# + String(repeating: " ", count: 20_000)).utf8)), "too big")
    }

    private func store(_ stub: URLProtocolStub, _ defaults: UserDefaults, build: String = "1", now: Date = .now) -> RemoteValuesStore {
        RemoteValuesStore(defaults: defaults, session: stub.makeSession(), build: build, now: { now })
    }

    private func makeDefaults() throws -> UserDefaults {
        let name = "RemoteValuesTests.\(UUID().uuidString)"
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: name) }
        return try XCTUnwrap(UserDefaults(suiteName: name))
    }

    func testTheLastGoodCopyStaysWhenTheNextAnswerIsNoGood() async throws {
        let stub = URLProtocolStub(), defaults = try makeDefaults()
        XCTAssertNil(store(stub, defaults).saved())
        stub.register(url: RemoteValuesStore.url, response: .text(good))
        await store(stub, defaults).refresh()
        XCTAssertEqual(store(stub, defaults).saved()?.moods.count, 1)

        let later = Date.now.addingTimeInterval(7 * 3600)
        for bad in [URLProtocolStub.Response(statusCode: 404, body: Data(good.utf8)), .text("not json"), .text(#"{"format":9}"#)] {
            stub.reset()
            stub.register(url: RemoteValuesStore.url, response: bad)
            await store(stub, defaults, now: later).refresh()
            XCTAssertEqual(stub.requests.count, 1)
            XCTAssertEqual(store(stub, defaults).saved()?.moods.count, 1)
        }
    }

    func testAsksAgainOnlyAfterSixHoursOrForAnotherBuild() async throws {
        let stub = URLProtocolStub(), defaults = try makeDefaults()
        stub.register(url: RemoteValuesStore.url, response: .text(good))
        await store(stub, defaults).refresh()
        await store(stub, defaults).refresh()
        XCTAssertEqual(stub.requests.count, 1)
        await store(stub, defaults, now: .now.addingTimeInterval(6 * 3600 + 1)).refresh()
        XCTAssertEqual(stub.requests.count, 2)
        XCTAssertNil(store(stub, defaults, build: "2").saved(), "a new build starts from its own values")
        await store(stub, defaults, build: "2").refresh()
        XCTAssertEqual(stub.requests.count, 3)
        XCTAssertNotNil(store(stub, defaults, build: "2").saved())
    }
}

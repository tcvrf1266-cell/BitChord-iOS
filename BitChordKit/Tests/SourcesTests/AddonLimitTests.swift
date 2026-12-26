import XCTest
import BitChordCore
import BitChordTestSupport
@testable import Sources

/// An addon account at its request limit: what is known about it, and who is asked in its place.
/// The case is the log of 2026-12-26, with two Muzo accounts on one server and the first exhausted:
/// it answered 404 to streams the second one had in FLAC, then 429 to the search.
final class AddonLimitTests: XCTestCase {
    private var server: FakeAddonServer!
    private var defaults: UserDefaults!
    private var suite = ""
    private let manifest = #"{"id":"com.test.addon","name":"Muzo Data","version":"1.0","resources":["search","stream"]}"#
    private let rows = #"{"tracks":[{"id":"vid12345678","title":"Smooth Criminal","artist":"Michael Jackson","duration":257}]}"#
    private let flac = #"{"url":"https://cdn.test/a.flac","codec":"flac"}"#

    override func setUp() async throws {
        server = FakeAddonServer()
        suite = "AddonLimitTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        for key in ["key-one", "key-two"] { server.route("/\(key)/manifest.json", .json(manifest)) }
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
    }

    private func client(_ key: String = "key-one") -> AddonClient {
        AddonClient(baseUrl: FakeAddonServer.base + "/" + key, session: server.stub.makeSession(),
                    usage: AddonUsageLedger(defaults: defaults), atmosWanted: { false })
    }

    private func refuse(_ key: String, retryAfter: String = "3600") {
        server.route("/\(key)/search", .json(#"{"error":"Daily quota reached for \#(key)"}"#, status: 429, headers: ["Retry-After": retryAfter]))
    }

    private func serve(_ key: String) {
        server.route("/\(key)/search", .json(rows))
        server.route("/\(key)/stream/vid12345678", .json(flac))
    }

    @MainActor
    private func registry() -> SourceRegistry {
        let registry = SourceRegistry(store: nil, environment: SourceEnvironment(session: server.stub.makeSession(), dolbyAtmosEnabled: { false }))
        for key in ["key-one", "key-two"] {
            registry.add(SourceConfig(id: key, kind: .addon, label: "Muzo Data", baseUrl: FakeAddonServer.base + "/" + key))
        }
        return registry
    }

    private let song = TrackMatcher.Target("Smooth Criminal", "Michael Jackson", durationSec: 257)

    // MARK: What is known

    func testALimitIsKnownUntilWhenTheAddonSaidAndTheManifestDoesNotLiftIt() async throws {
        let client = client()
        XCTAssertEqual(client.activity(), AddonActivity())
        refuse("key-one")
        _ = await client.search("a", tier: "LOSSLESS")
        _ = await client.manifest()

        XCTAssertTrue(client.isResting)
        XCTAssertTrue(client.isAtLimit)
        let ends = try XCTUnwrap(client.activity().limitEnds)
        XCTAssertEqual(ends.timeIntervalSinceNow, 3_600, accuracy: 30, "the hour it asked for, not the five minutes it is left alone")
        // Past the rest but not the hour, the limit still stands; past the hour it doesn't.
        XCTAssertTrue(client.activity(now: Date().addingTimeInterval(600)).atLimit)
        XCTAssertFalse(client.activity(now: Date().addingTimeInterval(3_700)).atLimit)
    }

    func testAnAnsweredSearchLiftsTheLimit() async {
        let client = client()
        refuse("key-one", retryAfter: "9")
        _ = await client.search("a", tier: "LOSSLESS")
        XCTAssertTrue(client.activity().atLimit)
        await client.clear()
        XCTAssertEqual(client.activity(), AddonActivity(), "an edited source starts over")
        serve("key-one")
        _ = await client.search("a", tier: "LOSSLESS")
        XCTAssertFalse(client.activity().atLimit)
    }

    func testTheDaysAllowanceIsReadFromUsageAndAskedAtMostOnceAMinute() async {
        server.route("/key-one/usage", .json(#"{"remainingToday":61.75,"dailyLimit":100,"tier":"free"}"#))
        let client = client()
        await client.refreshAllowance()
        await client.refreshAllowance()
        XCTAssertEqual(server.requests(to: "/key-one/usage").count, 1)
        XCTAssertEqual(client.activity().allowance, AddonAllowance(remainingToday: 61.75, dailyLimit: 100))
        XCTAssertFalse(client.activity().atLimit)
        XCTAssertNil(client.activity(now: Date().addingTimeInterval(48 * 3_600)).allowance, "yesterday's count says nothing about today")
    }

    func testAnAllowanceSpentIsALimitBeforeAnySearchIsRefused() async {
        server.route("/key-one/usage", .json(#"{"remainingToday":0,"dailyLimit":100}"#))
        let client = client()
        await client.refreshAllowance()
        XCTAssertTrue(client.activity().atLimit)
        XCTAssertNil(client.activity().limitEnds, "it didn't say when")
    }

    func testAnAddonWithoutUsageIsNoWorseForIt() async {
        let client = client()
        await client.refreshAllowance()
        XCTAssertEqual(client.activity(), AddonActivity())
        XCTAssertFalse(client.isResting)
    }

    // MARK: Who is asked

    /// The first account's 404 and 429 used to end the lookup, and the song stayed on YouTube's copy.
    @MainActor
    func testTheLookupThatFindsTheLimitAsksTheOtherAccount() async throws {
        refuse("key-one")
        serve("key-two")
        let registry = registry()
        let resolver = SourceResolver(registry: registry)
        let first = try XCTUnwrap(registry.instance("key-one"))
        let found = try await resolver.matchAndStream(first, song, .lossless)
        XCTAssertEqual(found?.format.isLossless, true)
        XCTAssertEqual(found?.sourceConfigId, "key-two")
        XCTAssertEqual(registry.active().filter { $0.kind == .addon }.map(\.configId), ["key-two"], "and it answers from then on")
        XCTAssertNil(registry.addonsAtLimit(), "one account can still be asked")
    }

    @MainActor
    func testWithEveryAccountAtItsLimitTheLookupEndsAndSaysSo() async throws {
        refuse("key-one", retryAfter: "3600")
        refuse("key-two", retryAfter: "1800")
        let registry = registry()
        let resolver = SourceResolver(registry: registry)
        let first = try XCTUnwrap(registry.instance("key-one"))
        let found = try await resolver.matchAndStream(first, song, .lossless)
        XCTAssertNil(found)
        XCTAssertEqual(server.requests(to: "/key-one/search").count, 1)
        XCTAssertEqual(server.requests(to: "/key-two/search").count, 1)
        let limit = try XCTUnwrap(registry.addonsAtLimit())
        XCTAssertEqual(limit.name, "Muzo Data")
        XCTAssertEqual(try XCTUnwrap(limit.until).timeIntervalSinceNow, 1_800, accuracy: 30, "the first to be available again")
    }

    /// A plain miss is the catalogue's answer: the second account has the same one, and asking it
    /// would spend its searches too.
    @MainActor
    func testAMissIsNotAskedOfTheOtherAccount() async throws {
        server.route("/key-one/search", .json(#"{"tracks":[]}"#))
        serve("key-two")
        let registry = registry()
        let first = try XCTUnwrap(registry.instance("key-one"))
        let found = try await SourceResolver(registry: registry).matchAndStream(first, song, .lossless)
        XCTAssertNil(found)
        XCTAssertTrue(server.requests(to: "/key-two/search").isEmpty)
    }
}

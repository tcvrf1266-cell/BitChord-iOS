import XCTest
import BitChordCore
import BitChordTestSupport
@testable import Sources

/// The day's count of requests each addon was really sent, kept apart from the lookups a cooldown
/// held back (which the log reports in the same words but which cost the addon's quota nothing).
final class AddonUsageLedgerTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suite: String!

    override func setUp() {
        super.setUp()
        suite = "AddonUsageLedgerTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    private static let noon = Date(timeIntervalSince1970: 1_797_163_200) // 2026-12-13 12:00 UTC

    func testTheDayIsTheUTCDay() {
        XCTAssertEqual(AddonUsageLedger.dayKey(Self.noon), "2026-12-13")
        XCTAssertEqual(AddonUsageLedger.dayKey(Self.noon.addingTimeInterval(12 * 3_600 - 1)), "2026-12-13")
        XCTAssertEqual(AddonUsageLedger.dayKey(Self.noon.addingTimeInterval(12 * 3_600)), "2026-12-14")
    }

    func testTheCallIsTheEndpointNeverTheIdOrTheKey() {
        XCTAssertEqual(AddonUsageLedger.callName("/search"), "search")
        XCTAssertEqual(AddonUsageLedger.callName("/stream/dQw4w9WgXcQ"), "stream")
        XCTAssertEqual(AddonUsageLedger.callName("/manifest.json"), "manifest")
        XCTAssertEqual(AddonUsageLedger.callName(""), "root")
    }

    func testOutcomesFollowTheStatus() {
        XCTAssertEqual(AddonUsageLedger.Outcome.of(status: 200), .ok)
        XCTAssertEqual(AddonUsageLedger.Outcome.of(status: 404), .notFound)
        XCTAssertEqual(AddonUsageLedger.Outcome.of(status: 429), .rateLimited)
        XCTAssertEqual(AddonUsageLedger.Outcome.of(status: 522), .serverError)
        XCTAssertEqual(AddonUsageLedger.Outcome.of(status: 403), .refused)
        XCTAssertFalse(AddonUsageLedger.Outcome.notSent.reachedServer)
        XCTAssertTrue(AddonUsageLedger.Outcome.cancelled.reachedServer)
    }

    func testCountsSurviveARelaunchAndStartOverOnANewDay() {
        let clock = LockedBox(Self.noon)
        let ledger = AddonUsageLedger(defaults: defaults, now: { clock.value })
        ledger.record(host: "a.test", call: "search", outcome: .ok)
        ledger.record(host: "a.test", call: "search", outcome: .rateLimited)
        ledger.record(host: "a.test", call: "search", outcome: .notSent)
        ledger.record(host: "a.test", call: "stream", outcome: .ok)

        let relaunched = AddonUsageLedger(defaults: defaults, now: { clock.value })
        XCTAssertEqual(relaunched.sent(host: "a.test", call: "search"), 2, "the held-back lookup was never sent")
        XCTAssertEqual(relaunched.sent(host: "a.test", call: "stream"), 1)

        clock.value = Self.noon.addingTimeInterval(24 * 3_600)
        XCTAssertEqual(relaunched.today(), [:], "yesterday's requests are not today's")
        relaunched.record(host: "a.test", call: "search", outcome: .ok)
        XCTAssertEqual(relaunched.today(), ["a.test search ok": 1])
    }

    func testTheSummaryReadsPerHostWithWhatWasNotSentApart() {
        let ledger = AddonUsageLedger(defaults: defaults, now: { Self.noon })
        XCTAssertEqual(ledger.summary(), "none")
        ledger.record(host: "muzo.test", call: "search", outcome: .ok)
        ledger.record(host: "muzo.test", call: "search", outcome: .ok)
        ledger.record(host: "muzo.test", call: "search", outcome: .rateLimited)
        ledger.record(host: "muzo.test", call: "stream", outcome: .ok)
        ledger.record(host: "muzo.test", call: "search", outcome: .notSent)
        ledger.record(host: "muzo.test", call: "stream", outcome: .notSent)
        XCTAssertEqual(ledger.summary(), "muzo.test: search 3 sent (ok 2, 429 1), stream 1 sent (ok 1); 2 not sent (cooling down)")
    }

    // MARK: On the wire

    func testTheClientCountsWhatItSendsAndWhatACooldownHoldsBack() async {
        let server = FakeAddonServer()
        let ledger = AddonUsageLedger(defaults: defaults)
        let client = AddonClient(baseUrl: FakeAddonServer.base + "/secret-key", session: server.stub.makeSession(),
                                 usage: ledger, atmosWanted: { false })
        server.route("/secret-key/search", .json(#"{"tracks":[]}"#))
        _ = await client.probeSearch()
        // A pause longer than a retry waits sends the addon into a cooldown at once.
        server.route("/secret-key/search", .json("{}", status: 429, headers: ["Retry-After": "600"]))
        _ = await client.probeSearch()
        _ = await client.probeSearch()

        XCTAssertEqual(server.requests(to: "/secret-key/search").count, 2, "the third lookup was held back")
        XCTAssertEqual(ledger.today(), [
            "addon.test search ok": 1,
            "addon.test search 429": 1,
            "addon.test search not-sent": 1,
        ])
        XCTAssertFalse(ledger.summary().contains("secret-key"), "the path, which carries the key, is never kept")
    }
}

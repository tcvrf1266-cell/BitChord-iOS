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

    // MARK: Muzo Data 2.0.0

    private let muzoKey = "muzo_live_0123"
    private func muzo() -> AddonClient { client("addon/" + muzoKey) }
    private func quota(_ remaining: String, cost: String? = "1", limit: String = "100") -> [String: String] {
        var headers = ["X-RateLimit-Limit": limit, "X-RateLimit-Remaining": remaining, "X-RateLimit-Stream": "unlimited"]
        headers["X-RateLimit-Cost"] = cost
        return headers
    }

    /// 2.0.0 answers 404 to `/usage`, so the Sources screen lost the count (log 2026-12-27); its
    /// account API still has it, for the key in a header.
    func testAKeyOnMuzosOwnServerIsAskedAboutAtItsAccountAPI() async throws {
        server.route("/api/v1/user/usage", .json(#"{"remainingToday":40.5,"dailyLimit":100,"usageToday":59.5}"#))
        let client = muzo()
        await client.refreshAllowance()
        XCTAssertEqual(client.activity().allowance, AddonAllowance(remainingToday: 40.5, dailyLimit: 100))
        let asked = try XCTUnwrap(server.requests(to: "/api/v1/user/usage").first)
        XCTAssertEqual(asked.value(forHTTPHeaderField: "X-API-Key"), muzoKey)
        XCTAssertNil(asked.url?.query())
    }

    /// After a search the headers said 98 and the account API still 100 (2026-12-27).
    func testTheAccountAPIRunningBehindDoesNotRaiseWhatAnAnswerSaid() async {
        let client = muzo()
        server.route("/addon/\(muzoKey)/search", .json(rows, headers: quota("98")))
        server.route("/api/v1/user/usage", .json(#"{"remainingToday":100,"dailyLimit":100}"#))
        _ = await client.search("a", tier: "LOSSLESS")
        await client.refreshAllowance()
        XCTAssertEqual(client.activity().allowance?.remainingToday, 98)
    }

    func testAnotherAddonsAddressIsNeverTakenForAMuzoKey() async {
        for path in ["key-one", "addon/secret", "muzo_live_1", "deep/addon/muzo_live_1"] { await client(path).refreshAllowance() }
        XCTAssertTrue(server.requests(to: "/api/v1/user/usage").isEmpty)
    }

    func testWhatIsLeftIsReadOffEveryAnswer() async {
        let client = muzo()
        server.route("/addon/\(muzoKey)/search", .json(rows, headers: quota("99.75", cost: "0.25")))
        server.route("/addon/\(muzoKey)/stream/missing", .json(#"{"error":"queued"}"#, status: 404, headers: quota("98.75")))
        _ = await client.search("a", tier: "LOSSLESS")
        XCTAssertEqual(client.activity().allowance, AddonAllowance(remainingToday: 99.75, dailyLimit: 100))
        _ = await client.stream("missing", tier: "LOSSLESS")
        XCTAssertEqual(client.activity().allowance?.remainingToday, 98.75)
        // Neither place has it: what the answers said stays.
        await client.refreshAllowance()
        XCTAssertEqual(client.activity().allowance?.remainingToday, 98.75)
        XCTAssertFalse(client.isAtLimit)
    }

    func testTheLastRequestOfTheDayPutsTheAccountAtItsLimit() async {
        let client = muzo()
        server.route("/addon/\(muzoKey)/stream/a", .json(flac, headers: quota("0")))
        _ = await client.stream("a", tier: "LOSSLESS")
        XCTAssertTrue(client.isAtLimit)
        XCTAssertTrue(client.activity().atLimit)
        XCTAssertFalse(client.activity(now: Date().addingTimeInterval(48 * 3_600)).atLimit)
    }

    /// The usual meaning of these headers is a minute's or an hour's worth, not a day's.
    func testAnotherServersRateHeadersAreNotADaysCount() async {
        server.route("/key-one/search", .json(rows, headers: ["X-RateLimit-Limit": "60", "X-RateLimit-Remaining": "0"]))
        server.route("/key-two/search", .json(rows, headers: quota("0").merging(["X-RateLimit-Reset": "30"]) { $1 }))
        for key in ["key-one", "key-two"] {
            let client = client(key)
            _ = await client.search("a", tier: "LOSSLESS")
            XCTAssertNil(client.activity().allowance)
            XCTAssertFalse(client.isAtLimit)
        }
        server.route("/key-one/stream/a", .json(flac, headers: quota("unlimited", limit: "unlimited")))
        let unlimited = client()
        _ = await unlimited.stream("a", tier: "LOSSLESS")
        XCTAssertNil(unlimited.activity().allowance)
    }

    // MARK: Files that don't open

    @MainActor
    private func found(_ url: String, mirrors: [String]) -> ResolvedStream {
        var stream = ResolvedStream(url: URL(string: url)!, origin: .addon, format: StreamFormat(codec: "flac"))
        stream.mirrors = mirrors.compactMap(URL.init(string:))
        stream.sourceConfigId = "key-one"
        return stream
    }

    func testAnAddonsOtherServersComeWithItsAnswer() async throws {
        server.route("/key-one/stream/a", .json(#"{"url":"https://cdn1.test/a?sig=1","urls":["https://cdn1.test/a?sig=1","https://cdn2.test/a?sig=1"],"format":"flac"}"#))
        let source = AddonSource(config: SourceConfig(id: "key-one", kind: .addon, label: "Muzo Data", baseUrl: FakeAddonServer.base + "/key-one"),
                                 environment: SourceEnvironment(session: server.stub.makeSession(), dolbyAtmosEnabled: { false }))
        let stream = try await source.stream(trackId: "a", tier: .lossless)
        XCTAssertEqual(stream?.mirrors, [URL(string: "https://cdn2.test/a?sig=1")!])
    }

    @MainActor
    func testARefusedFileIsAskedOfTheNextServer() async {
        server.route("cdn1.test/a", .json(#"{"error":"Missing bearer token"}"#, status: 401))
        server.route("cdn2.test/a", .data(Data("fLaC".utf8), status: 206))
        let registry = registry()
        let sounding = await SourceResolver(registry: registry).soundingCopy(of: found("https://cdn1.test/a", mirrors: ["https://cdn2.test/a"]))
        XCTAssertEqual(sounding?.url.host(), "cdn2.test")
        XCTAssertNil(sounding?.mirrors)
        XCTAssertEqual((registry.instance("key-one") as? AddonSource)?.activity.files, .open)
    }

    /// 22 songs in five minutes found in FLAC, and refused by the server holding them; with the older
    /// add-on 14 of 28 opened, and Sources still said that its files don't (log 2026-12-27).
    @MainActor
    func testRefusedFilesAreToldApartFromSomeRefusedFiles() async {
        for file in ["ok", "d", "e", "f", "g", "h", "i", "j"] {
            server.route("cdn1.test/" + file, .data(Data("fLaC".utf8), status: 206))
        }
        let registry = registry()
        let resolver = SourceResolver(registry: registry)
        func files() -> AddonActivity.Files? { (registry.instance("key-one") as? AddonSource)?.activity.files }
        for file in ["a?sig=1", "a?sig=2", "a?sig=3", "b"] {
            let sounding = await resolver.soundingCopy(of: found("https://cdn1.test/" + file, mirrors: []))
            XCTAssertNil(sounding)
        }
        XCTAssertEqual(files(), .open, "two songs, however often one of them was asked for")
        _ = await resolver.soundingCopy(of: found("https://cdn1.test/c", mirrors: []))
        XCTAssertEqual(files(), .allRefused)
        _ = await resolver.soundingCopy(of: found("https://cdn1.test/ok", mirrors: []))
        XCTAssertEqual(files(), .someRefused)
        for file in ["d", "e", "f", "g", "h", "i", "j"] {
            _ = await resolver.soundingCopy(of: found("https://cdn1.test/" + file, mirrors: []))
        }
        XCTAssertEqual(files(), .open, "the refusals are too long ago to say anything")
    }

    /// The player said "no better copy" of songs the add-on had in FLAC.
    @MainActor
    func testTheSongWhoseFileWasRefusedIsRememberedUntilItOpens() async {
        let resolver = SourceResolver(registry: registry())
        let flac = found("https://cdn1.test/a", mirrors: [])
        _ = await resolver.soundingCopy(of: flac, for: "jxHq7y23tw0")
        XCTAssertEqual(resolver.refusedCopy(for: "jxHq7y23tw0"), .init(source: "Muzo Data", format: flac.format))
        XCTAssertNil(resolver.refusedCopy(for: "E0ozmU9cJDg"))
        server.route("cdn1.test/a", .data(Data("fLaC".utf8), status: 206))
        _ = await resolver.soundingCopy(of: flac, for: "jxHq7y23tw0")
        XCTAssertNil(resolver.refusedCopy(for: "jxHq7y23tw0"))
    }

    func testAPageInTheAudiosPlaceIsNotASong() async {
        server.route("cdn1.test/a", .data(Data("<!doctype html>".utf8), headers: ["Content-Type": "audio/flac"]))
        let stream = ResolvedStream(url: URL(string: "https://cdn1.test/a")!, origin: .addon, format: StreamFormat(codec: "flac"))
        let sounding = await SourceResolver(registry: await registry()).soundingCopy(of: stream)
        XCTAssertNil(sounding)
    }

    func testARefusalsWordsAreItsErrorOrItsPagesTitleWithoutAddresses() {
        XCTAssertEqual(SourceResolver.refusalWords(in: Data(#"{"error":"Invalid signature for https://cdn.test/a?sig=secret"}"#.utf8)), "Invalid signature for ***")
        XCTAssertEqual(SourceResolver.refusalWords(in: Data("<html><head><title>404 – Hugging Face</title>".utf8)), "404 – Hugging Face")
        XCTAssertNil(SourceResolver.refusalWords(in: Data("fLaC".utf8)))
    }

    func testAFilesPlaceIsLoggedWithoutItsIdOrSignature() {
        XCTAssertEqual(SourceResolver.place(URL(string: "https://cdn.test/muzo/cnd/2/flac/lossless/R-hYM3BqTbA?exp=1&sig=secret")!),
                       "cdn.test/muzo/cnd/2/flac/lossless/***")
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

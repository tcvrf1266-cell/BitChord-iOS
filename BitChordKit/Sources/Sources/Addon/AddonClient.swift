import Foundation
import BitChordCore

// Ports data/sources/addon/AddonClient.kt.

/// Why an addon call didn't produce an answer. The split mirrors ``SourceHealth``: a rejection is
/// something retrying won't fix, unavailability is a server having a bad minute, and not-found is
/// the protocol's way of saying "I don't hold that" — a miss, not a fault.
public enum AddonError: LocalizedError, Hashable, Sendable {
    /// Android `AddonException`: the addon or its URL is wrong in a way retrying won't fix.
    case rejected(String)
    /// Android `AddonUnavailable`: down, overloaded, rate limiting. Worth asking again next track.
    case unavailable(String)
    /// Android `AddonNotFound`: the addon answered and does not have what was asked for.
    case notFound

    public var errorDescription: String? {
        switch self {
        case .rejected(let reason), .unavailable(let reason): return reason
        case .notFound: return "Not held by this addon"
        }
    }
}

/// One addon server, and every question the app knows how to ask it.
///
/// Three endpoints, all GETs returning JSON. One instance is held per configured source, so the
/// manifest and the answers shaped by it survive across tracks; everything goes through
/// ``SharedCalls`` so a caller that gives up (the resolver races sources and cancels the losers)
/// doesn't waste a request that already reached somebody's server.
final class AddonClient: @unchecked Sendable {
    /// Where this addon lives, with `/manifest.json` and trailing slashes off.
    let baseUrl: String

    private let session: URLSession
    /// Where every request sent (and every one held back) is counted for the day.
    private let usage: AddonUsageLedger
    /// The `quality` value the listener chose for this addon, or nil for the best it lists.
    private let pickedQuality: String?
    private let atmosWanted: @Sendable () async -> Bool
    private let manifests: SharedCalls<AddonManifest>
    private let searches: SharedCalls<AddonSearchResponse>
    private let streams: SharedCalls<AddonStream>

    /// When this addon may be spoken to again after a 429. Per instance, not per request: a 429 is
    /// a statement about the server, so a search drawing one holds back the stream lookup queued
    /// behind it too, and the addon gets the quiet it asked for.
    private let quietLock = NSLock()
    private var quietUntil: Date = .distantPast
    /// Until when the addon is left alone altogether: set when a 429 outlasts the retries, or asks
    /// for a longer pause than a retry waits. A call in that window fails at once (the race plays
    /// YouTube) instead of queueing yet another request behind the limit, which is what kept the
    /// limit on: a run of skips piled half a dozen searches onto one addon (log 2026-12-08).
    private var cooldownUntil: Date = .distantPast
    /// Cooldowns in a row without an answer in between; each doubles the next.
    private var cooldownStrikes = 0
    /// Why the addon is being left alone: what a call refused during the cooldown reports.
    private var cooldownReason = AddonClient.rateLimited
    /// Set when a 429 sends the addon into a cooldown, cleared by the next search or stream it
    /// answers. Outlasts the cooldown on purpose: an account whose daily quota is gone answers 404
    /// to streams it holds, so asking it first again every five minutes cost those songs their FLAC
    /// while the second account had them (log 2026-12-26). See ``SourceRegistry/accountTurns(_:)``.
    private var atLimit = false
    /// When the limit ends, as `Retry-After` put it: not capped, unlike the cooldown.
    private var statedLimitEnd: Date?
    /// The day's quota as the addon last told it, and when.
    private var allowance: (at: Date, value: AddonAllowance)?
    private var allowanceAskedAt: Date = .distantPast
    /// Where the quota can still be asked for, first choice first. A place that turned out not to
    /// have it is dropped; with none left, only the headers of an answer can tell.
    private var usagePlaces = UsagePlace.allCases
    private enum UsagePlace: CaseIterable { case addon, account }
    /// The last files it sent to, oldest first, and whether each opened. See ``noteFile(_:opened:)``.
    private var recentFiles: [(file: String, opened: Bool)] = []
    /// Origin-down answers in a row (see `originDown`); the second sends the addon into a cooldown.
    private var downStrikes = 0
    /// The derived request parameters, per tier, with when they were derived. See `settings(for:)`.
    private var settingsMemo: [String: (at: Date, params: [(String, String)])] = [:]
    /// Long enough to cover one resolve's burst of settings calls, short enough that a fresh
    /// manifest (new TTL) is picked up on the very next look.
    private static let settingsMemoLifetime: TimeInterval = 1

    init(
        baseUrl rawBaseUrl: String,
        session: URLSession,
        usage: AddonUsageLedger = .shared,
        pickedQuality: String? = nil,
        atmosWanted: @escaping @Sendable () async -> Bool
    ) {
        baseUrl = Self.normalizeBase(rawBaseUrl)
        self.session = session
        self.usage = usage
        self.pickedQuality = pickedQuality
        self.atmosWanted = atmosWanted
        let log: @Sendable (String) -> Void = { SourcesLog.d($0) }
        manifests = SharedCalls(ttl: Self.manifestTTL, log: log)
        searches = SharedCalls(ttl: Self.searchTTL, log: log)
        streams = SharedCalls(ttl: Self.streamTTL, log: log)
    }

    // MARK: Manifest

    /// What the addon says it is, or a failure explaining why it can't be used.
    ///
    /// Strict about two things: an addon with no `id` can't be stored or told apart from another,
    /// and one that can't be searched can't take a track from a query to audio. Failing here means
    /// the Sources screen can say so while the user is still looking at the URL they pasted.
    func manifest() async -> Result<AddonManifest, Error> {
        let base = baseUrl
        return await manifests.get(base, describe: { "▶ addon manifest(\(Self.redact(base)))" }) { [self] in
            let fetched: Result<AddonManifest, Error> = await fetch(Self.manifestURL(base), as: AddonManifest.self)
            switch fetched {
            case .success(let manifest):
                if manifest.id.nonBlank == nil {
                    return .failure(AddonError.rejected("That URL answered, but not with an addon manifest"))
                }
                if !manifest.isPlayable {
                    let declared = manifest.resources.joined(separator: ", ")
                    return .failure(AddonError.rejected("This addon declares \(declared) — BitChord needs search"))
                }
                return .success(manifest)
            case .failure(AddonError.notFound):
                // A manifest 404 is not "no such track", it is "no addon here".
                return .failure(AddonError.rejected("No manifest at that URL"))
            case .failure(let error):
                return .failure(error)
            }
        }
    }

    /// Whether `/search` answers, asked without reference to a manifest — the second opinion for
    /// an addon that never published one. Returns the row count; zero is a success.
    func probeSearch() async -> Result<Int, Error> {
        guard let url = endpoint(["search"], [("q", Self.probeQuery)]) else {
            return .failure(AddonError.rejected("That is not a usable address"))
        }
        return await fetch(url, as: AddonSearchResponse.self).map(\.tracks.count)
    }

    // MARK: Search and stream

    /// Tracks the addon holds for `query`. The protocol has no limit parameter; trimming is the
    /// caller's job.
    func search(_ query: String, tier: String) async -> Result<[AddonTrack], Error> {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return .success([]) }
        let params = await settings(for: tier)
        guard let url = endpoint(["search"], params + [("q", trimmed)]) else {
            return .failure(AddonError.rejected("That is not a usable address"))
        }
        let base = baseUrl
        // The parameters are in the key because they are in the request: the same query at a
        // different quality is a different question.
        return await searches.get(
            sharedCallKey(trimmed, Self.describe(params)),
            describe: { "▶ addon search(\(Self.redact(base))) q=\"\(trimmed)\" tier=\(tier)" }
        ) { [self] in
            await fetch(url, as: AddonSearchResponse.self)
        }.map(\.tracks)
    }

    /// A playable URL for one of this addon's own track ids. The id goes in as one path segment, so
    /// an id holding `/` or `?` can't rewrite the request into another endpoint.
    func stream(_ trackId: String, tier: String) async -> Result<AddonStream, Error> {
        let params = await settings(for: tier)
        guard let url = endpoint(["stream", trackId], params) else {
            return .failure(AddonError.rejected("That is not a usable address"))
        }
        let base = baseUrl
        return await streams.get(
            sharedCallKey(trackId, Self.describe(params)),
            describe: { "▶ addon stream(\(Self.redact(base))) id=\(trackId) tier=\(tier)" }
        ) { [self] in
            await fetch(url, as: AddonStream.self)
        }
    }

    // MARK: Settings passthrough

    /// The query parameters that travel with every request.
    ///
    /// The addon's declared defaults go on first, because that is what the reference host sends
    /// when the user changed nothing. Then `quality` is set to what is actually being asked for,
    /// negotiated against the addon's own option list when it enumerates one (an addon whose
    /// options are `high|normal|low` understands none of `LOSSLESS/HIGH/LOW`). A lossless request
    /// carries the listener's own pick instead, while the addon still lists it: one it dropped would
    /// land on its fallback. Below Lossless the request says what a file may cost, and a pick doesn't
    /// overrule that (Android `settingsFor`). The manifest is read
    /// best-effort: a briefly unreachable manifest costs a tier hint, not the search. Last comes the
    /// `atmos` hint.
    private func settings(for tier: String) async -> [(String, String)] {
        var params = await derivedSettings(for: tier)
        // Exactly `auto`: `1`/`true` select the spec's strict mode, where a track with no immersive
        // mix is an error rather than a stereo answer. Never an override: an addon that declared
        // its own `atmos` setting has said what it wants. Only sent when an Atmos answer would be
        // accepted (the device decodes it and the listener wants it). Asked on every call rather
        // than memoised with the rest, so a listener switching Atmos, or the audio route changing
        // to one that decodes it, is heard by the next request.
        if !params.contains(where: { $0.0 == Self.atmosKey }) {
            if await atmosWanted() { params.append((Self.atmosKey, Self.atmosAuto)) }
        } else if await atmosWanted(), let index = params.firstIndex(where: { $0.0 == Self.atmosKey }),
                  await declaredAtmosOptions().contains(where: { $0.caseInsensitiveCompare(Self.atmosAuto) == .orderedSame }) {
            // An addon whose own `atmos` setting offers `auto` but defaults to stereo: the listener
            // asked for Atmos in Settings, and `auto` still answers stereo where there's no
            // immersive mix, so nothing is lost by asking. Its other values are left alone (a
            // strict "on" would turn a stereo-only track into an error).
            params[index].1 = Self.atmosAuto
        }
        return params
    }

    /// The values the addon's manifest offers for its own `atmos` setting (empty: none declared).
    private func declaredAtmosOptions() async -> [String] {
        let declared = (try? await manifest().get())?.settings ?? []
        return declared.first { $0.key == Self.atmosKey }?.options ?? []
    }

    /// What the manifest and the tier decide, without the `atmos` hint.
    private func derivedSettings(for tier: String) async -> [(String, String)] {
        // The derived parameters change only when the manifest does, and the manifest is fetched
        // once per TTL — so deriving them once per tier, briefly, is the same answer. A single
        // match asks several times (searches, streams, retries) and used to re-derive each time.
        if let memo = quietLock.withLock({ settingsMemo[tier] }),
           Date().timeIntervalSince(memo.at) < Self.settingsMemoLifetime {
            return memo.params
        }
        let known = try? await manifest().get()
        let declared = known?.settings ?? []
        var params: [(String, String)] = []
        func set(_ key: String, _ value: String) {
            if let index = params.firstIndex(where: { $0.0 == key }) {
                params[index].1 = value
            } else {
                params.append((key, value))
            }
        }
        for setting in declared {
            guard let key = setting.key.nonBlank, let value = setting.defaultValue else { continue }
            set(key, value)
        }
        if tier.nonBlank != nil {
            let quality = declared.first { $0.key == Self.qualityKey }
            let options = quality?.options ?? []
            let picked = tier == Self.tierLossless ? pickedQuality.flatMap { known == nil || options.contains($0) ? $0 : nil } : nil
            set(Self.qualityKey, picked ?? Self.matchTier(tier, options: options, labels: quality?.optionLabels ?? [:]) ?? tier)
        }
        // Once per manifest read: whether this addon says anything about immersive audio at all,
        // the first thing to look at when Dolby Atmos never arrives from it.
        let atmos = declared.first { $0.key == Self.atmosKey }
        SourcesLog.d("addon \(Self.redact(baseUrl)) settings for \(tier.nonBlank ?? "any tier"): "
            + "quality=\(params.first { $0.0 == Self.qualityKey }?.1 ?? "-") "
            + "of \(declared.first { $0.key == Self.qualityKey }?.options ?? []) (picked \(pickedQuality ?? "automatic")), atmos "
            + (atmos.map { "declared (default \($0.defaultValue ?? "none"), options \($0.options))" } ?? "not declared; the auto hint is sent when Atmos is on"))
        quietLock.withLock { settingsMemo[tier] = (Date(), params) }
        return params
    }

    /// The option that best answers a request for `tier`, matched on what an option says rather
    /// than its position; failing a word match, the first listed.
    static func matchTier(_ tier: String, options: [String], labels: [String: String] = [:]) -> String? {
        guard !options.isEmpty else { return nil }
        let upper = tier.uppercased()
        // An option's value with its label: "27 hi-res 24-bit / 192 khz".
        let words: (String) -> String = { value in
            guard let label = labels[value] else { return value.lowercased() }
            return "\(value) \(label)".lowercased()
        }
        if upper == tierLossless {
            // The best lossless the addon has: Hi-Res above CD resolution, whatever order it lists
            // them in; with no lossless option at all, its high tier rather than whichever comes
            // first (K007-K/BitChord cf53c876). `max(by:)` keeps the first of equal scores.
            let scored = options.map { (option: $0, score: losslessScore(value: $0, text: words($0))) }.filter { $0.score > 0 }
            if let best = scored.max(by: { $0.score < $1.score }) { return best.option }
            return options.first { option in highWords.contains { words(option).contains($0) } } ?? options.first
        }
        if let exact = options.first(where: { $0.caseInsensitiveCompare(tier) == .orderedSame }) { return exact }
        let wanted = upper == tierLow ? lowWords : highWords
        return options.first { option in wanted.contains { words(option).contains($0) } } ?? options.first
    }

    // MARK: Transport

    /// `{base}/{segments…}?{params}`, every part properly encoded.
    func endpoint(_ segments: [String], _ params: [(String, String)]) -> URL? {
        guard var components = URLComponents(string: baseUrl), let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https", components.host?.isEmpty == false else { return nil }
        var path = components.percentEncodedPath.trimmingTrailing("/")
        for segment in segments {
            path += "/" + (segment.addingPercentEncoding(withAllowedCharacters: Self.segmentAllowed) ?? segment)
        }
        components.percentEncodedPath = path
        var query = components.percentEncodedQuery.map { $0.isEmpty ? [] : [$0] } ?? []
        for (key, value) in params {
            query.append(Self.queryEncode(key) + "=" + Self.queryEncode(value))
        }
        components.percentEncodedQuery = query.isEmpty ? nil : query.joined(separator: "&")
        return components.url
    }

    private func fetch<T: Decodable>(_ url: URL, as type: T.Type) async -> Result<T, Error> {
        let started = ContinuousClock.now
        // The host and the endpoint (`/search`, `/stream/<id>`), never the token-bearing base path.
        let call = Self.redact(url.absoluteString) + endpoint(of: url)
        let trace = CallTrace()
        do {
            let data = try await body(url, trace: trace)
            let decoded = try JSONDecoder().decode(T.self, from: data)
            SourcesLog.d("  ✓ addon call \(call) answered in \(TrackLog.ms(since: started))ms\(trace.quota)")
            return .success(decoded)
        } catch {
            if !trace.sent {
                // Held back by a cooldown: the addon never saw it, so it cost nothing.
                if !(error is CancellationError) {
                    SourcesLog.d("  · addon call not sent \(call): \(error.localizedDescription) (cooling down)")
                }
            } else if !(error is CancellationError), (error as? AddonError) != .notFound {
                // A miss is not worth a line; everything else is — this is the only place that
                // knows why an addon didn't answer.
                SourcesLog.w("  ✗ addon call failed \(call) after \(TrackLog.ms(since: started))ms: \(error.localizedDescription)")
            }
            return .failure(error)
        }
    }

    /// The part of `url`'s path after this addon's base: the endpoint, without the token.
    private func endpoint(of url: URL) -> String {
        let full = url.absoluteString.before("?")
        return full.hasPrefix(baseUrl) ? String(full.dropFirst(baseUrl.count)) : ""
    }

    /// One GET, with the addon's own back-pressure honoured. A 429 is waited out rather than
    /// surfaced (every caller reads a failure as "doesn't have the track", which is wrong for a
    /// busy addon); `Retry-After` is believed, otherwise the wait doubles, both capped.
    private func body(_ url: URL, trace: CallTrace) async throws -> Data {
        var attempt = 0
        let host = URL(string: baseUrl)?.host ?? "?"
        let callName = AddonUsageLedger.callName(endpoint(of: url))
        while true {
            let (wait, coolingDown, reason) = quietLock.withLock { (quietUntil.timeIntervalSinceNow, cooldownUntil > Date(), cooldownReason) }
            if coolingDown {
                usage.record(host: host, call: callName, outcome: .notSent)
                throw AddonError.unavailable(reason)
            }
            if wait > 0 { try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }

            var request = URLRequest(url: url)
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue(BitChordHTTP.UserAgent.addon, forHTTPHeaderField: "User-Agent")
            request.timeoutInterval = Self.callTimeout
            trace.sent = true
            let answer: (Data, URLResponse)
            do {
                answer = try await withDeadline(Self.callTimeout) { [session, request] in
                    try await session.data(for: request)
                }
            } catch {
                let cancelled = error is CancellationError || (error as? URLError)?.code == .cancelled
                usage.record(host: host, call: callName, outcome: cancelled ? .cancelled : .failed)
                throw error
            }
            let (data, response) = answer
            let status = (response as? HTTPURLResponse)?.statusCode ?? 200
            usage.record(host: host, call: callName, outcome: .of(status: status))
            if let http = response as? HTTPURLResponse, let told = AddonAllowance(headers: http) {
                quietLock.withLock { allowance = (Date(), told) }
                trace.quota = " (cost \(http.value(forHTTPHeaderField: "X-RateLimit-Cost") ?? "?"), "
                    + "\(told.remainingToday) of \(told.dailyLimit) left today)"
            }
            switch status {
            case 200..<300:
                quietLock.withLock {
                    downStrikes = 0
                    // The manifest goes on answering while searches are refused: it says nothing
                    // about the limit.
                    if callName != Self.manifestCall {
                        cooldownStrikes = 0
                        atLimit = false
                        statedLimitEnd = nil
                    }
                }
                guard let text = String(data: data, encoding: .utf8), text.nonBlank != nil else {
                    throw AddonError.rejected("Empty response")
                }
                return data
            case 404:
                if let words = refusalWords(in: data) {
                    SourcesLog.d("  · addon \(host) said of its 404 to /\(callName): \(words)\(trace.quota)")
                }
                throw AddonError.notFound
            // A 5xx is a bad minute and will be tried again next track; a 4xx is the app asking for
            // something it will never be given. The Sources screen renders the two differently.
            case 500...:
                // The server behind the addon unreachable (Cloudflare's 521/522/523, a gateway's
                // 502/504): every call failed the same way for minutes at a time (328 of them in the
                // logs of 2026-12-09 to 12), each one adding a wait to a track's lookup. Twice in a
                // row leaves the addon alone like a long 429 does.
                if Self.originDown.contains(status) {
                    let pause = quietLock.withLock { () -> TimeInterval? in
                        downStrikes += 1
                        guard downStrikes >= 2 else { return nil }
                        cooldownStrikes = min(cooldownStrikes + 1, 4)
                        let pause = Self.cooldown(stated: nil, strikes: cooldownStrikes)
                        cooldownUntil = max(cooldownUntil, Date().addingTimeInterval(pause))
                        cooldownReason = Self.serverDown
                        return pause
                    }
                    if let pause {
                        SourcesLog.d("addon \(URL(string: baseUrl)?.host ?? "?") is unreachable (HTTP \(status)); left alone for \(Int(pause)) s")
                    }
                }
                throw AddonError.unavailable("HTTP \(status)")
            case 429:
                let header = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Retry-After")
                let stated = Self.statedRetryAfter(header)
                // A short pause is waited out and the call tried again; a long one, or a third
                // refusal, sends the addon into a cooldown and this call back empty-handed.
                if attempt < Self.maxRetries, (stated ?? 0) <= Self.backoffCap {
                    let delay = Self.retryAfter(header, attempt: attempt)
                    quietLock.withLock { quietUntil = max(quietUntil, Date().addingTimeInterval(delay)) }
                    attempt += 1
                } else {
                    let pause = quietLock.withLock { () -> TimeInterval in
                        cooldownStrikes = min(cooldownStrikes + 1, 4)
                        let pause = Self.cooldown(stated: stated, strikes: cooldownStrikes)
                        cooldownUntil = max(cooldownUntil, Date().addingTimeInterval(pause))
                        cooldownReason = Self.rateLimited
                        atLimit = true
                        statedLimitEnd = stated.map { Date().addingTimeInterval($0) }
                        return pause
                    }
                    SourcesLog.d("addon \(URL(string: baseUrl)?.host ?? "?") is rate limiting; left alone for \(Int(pause)) s"
                        + " (Retry-After \(stated.map { "\(Int(min($0, 1e9))) s" } ?? "not stated")"
                        + (refusalWords(in: data).map { "; it said: \($0)" } ?? "") + ")")
                    throw AddonError.unavailable(Self.rateLimited)
                }
            default:
                throw AddonError.rejected("HTTP \(status)")
            }
        }
    }

    /// The `error` an addon wrote in a refusal, for the log: whether a 404 means "not held" or an
    /// account that has run out is something only its own words say. Cut short, and with this
    /// addon's path, which carries the listener's key, taken out.
    private func refusalWords(in data: Data) -> String? {
        struct Refusal: Decodable { let error: String }
        guard data.count < 4_096, var words = (try? JSONDecoder().decode(Refusal.self, from: data))?.error.nonBlank else { return nil }
        for part in URL(string: baseUrl)?.path.split(separator: "/") ?? [] where part.count > 3 {
            words = words.replacingOccurrences(of: part, with: "***")
        }
        return String(words.prefix(160))
    }

    /// Seconds to wait after a 429, from the header when it sent one.
    static func retryAfter(_ header: String?, attempt: Int) -> TimeInterval {
        let backoff = backoffBase * Double(1 << attempt)
        return min(max(statedRetryAfter(header) ?? backoff, backoffBase), backoffCap)
    }

    /// `Retry-After` in seconds, whether it was sent as a number or as an HTTP date (Android 1.12).
    static func statedRetryAfter(_ header: String?, now: Date = Date()) -> TimeInterval? {
        guard let value = header?.trimmingCharacters(in: .whitespaces), !value.isEmpty else { return nil }
        if let seconds = Double(value) { return seconds.isFinite && seconds >= 0 ? seconds : nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter.date(from: value).map { max($0.timeIntervalSince(now), 0) }
    }

    /// How long a rate-limiting addon is left alone: what it asked for, else 30 s doubling with each
    /// cooldown in a row, never past five minutes.
    static func cooldown(stated: TimeInterval?, strikes: Int) -> TimeInterval {
        let doubling = cooldownBase * Double(1 << max(strikes - 1, 0))
        return min(max(stated ?? doubling, cooldownBase), cooldownCap)
    }

    /// In a cooldown after a rate limit (or a run of server errors): calls fail at once until it ends.
    var isResting: Bool { quietLock.withLock { cooldownUntil > Date() } }

    /// Its last word was a rate limit that, as far as anyone said, still stands; or it said the day's
    /// quota is gone, and the next request would be refused.
    var isAtLimit: Bool {
        quietLock.withLock {
            let now = Date()
            return limitStands(now) || allowanceStanding(now)?.isSpent == true
        }
    }

    /// What was told of today's quota; yesterday's says nothing. Call with `quietLock` held.
    private func allowanceStanding(_ now: Date) -> AddonAllowance? {
        guard let allowance, AddonUsageLedger.dayKey(allowance.at) == AddonUsageLedger.dayKey(now) else { return nil }
        return allowance.value
    }

    /// Call with `quietLock` held.
    private func limitStands(_ now: Date) -> Bool {
        atLimit && (statedLimitEnd.map { $0 > now } ?? true || cooldownUntil > now)
    }

    /// How it has been answering, without asking it anything.
    func activity(now: Date = Date()) -> AddonActivity {
        quietLock.withLock {
            var activity = AddonActivity()
            activity.allowance = allowanceStanding(now)
            if recentFiles.count(where: { !$0.opened }) >= Self.refusedFilesToTell {
                activity.files = recentFiles.contains(where: \.opened) ? .someRefused : .allRefused
            }
            let resting = cooldownUntil > now
            if resting, cooldownReason == Self.serverDown {
                activity.downUntil = cooldownUntil
            } else if atLimit, resting || statedLimitEnd.map({ $0 > now }) ?? false {
                activity.atLimit = true
                activity.limitEnds = [statedLimitEnd, resting ? cooldownUntil : nil].compactMap { $0 }.max()
            } else if activity.allowance?.isSpent == true {
                activity.atLimit = true
            }
            return activity
        }
    }

    /// Notes whether the audio this addon sent to was there: `url` is a file of its own, and its
    /// server either sent sound or refused. A few refusals among the last files say the trouble isn't
    /// one song's.
    func noteFile(_ url: URL, opened: Bool) {
        quietLock.withLock {
            // Without the query: a signature makes the same file a new address every time.
            let file = (url.host ?? "") + url.path
            recentFiles.removeAll { $0.file == file }
            recentFiles.append((file, opened))
            recentFiles = recentFiles.suffix(Self.recentFilesKept)
        }
    }

    // MARK: Allowance

    /// Asks what is left of the day, at most once a minute, and never again (until the source is
    /// edited) once nothing that could say does. Outside ``body(_:trace:)``: it is asked while
    /// searches are refused too, which is when it matters, and its own failure says nothing about
    /// searches.
    func refreshAllowance() async {
        let places = quietLock.withLock { () -> [UsagePlace] in
            guard !usagePlaces.isEmpty, Date().timeIntervalSince(allowanceAskedAt) >= Self.allowanceInterval else { return [] }
            allowanceAskedAt = Date()
            return usagePlaces
        }
        for place in places {
            guard let request = usageRequest(place) else {
                quietLock.withLock { usagePlaces.removeAll { $0 == place } }
                continue
            }
            guard await askAllowance(request, at: place) else { return }
        }
    }

    /// One question about the quota. True when `place` doesn't have it and the next may be asked.
    private func askAllowance(_ request: URLRequest, at place: UsagePlace) async -> Bool {
        let host = request.url?.host ?? "?"
        do {
            let (data, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 200
            usage.record(host: host, call: Self.usageCall, outcome: .of(status: status))
            if status == 429 || status >= 500 { return false }
            guard (200..<300).contains(status), let told = try? JSONDecoder().decode(AddonAllowance.self, from: data) else {
                quietLock.withLock { usagePlaces.removeAll { $0 == place } }
                SourcesLog.d("addon \(host) doesn't say what is left of the day \(place == .account ? "from its account API " : "")(HTTP \(status))")
                return true
            }
            // Muzo's account API runs behind: after a search the headers said 98 while it still said
            // 100 (2026-12-27). A lower count read off a recent answer stands.
            let kept = quietLock.withLock { () -> AddonAllowance in
                if let known = allowance, Date().timeIntervalSince(known.at) < Self.allowanceLag, let standing = allowanceStanding(Date()),
                   standing.dailyLimit == told.dailyLimit, standing.remainingToday < told.remainingToday { return standing }
                allowance = (Date(), told)
                return told
            }
            SourcesLog.d("addon \(host) has \(kept.remainingToday) of \(kept.dailyLimit) left today"
                + (kept == told ? "" : " (it said \(told.remainingToday), behind its own answers)"))
        } catch {
            let cancelled = error is CancellationError || (error as? URLError)?.code == .cancelled
            usage.record(host: host, call: Self.usageCall, outcome: cancelled ? .cancelled : .failed)
            // The screen closed before the answer: the next opening may ask at once.
            if cancelled { quietLock.withLock { allowanceAskedAt = .distantPast } }
        }
        return false
    }

    /// The request that asks `place` for the quota, or nil when this addon has no such place.
    ///
    /// Muzo Data 2.0.0 lives at `<its API>/addon/<key>` and dropped `/usage`; its API gives the same
    /// answer at `/api/v1/user/usage`, free of charge, for the key in a header. The key only goes
    /// back to the server its own address names, over https.
    private func usageRequest(_ place: UsagePlace) -> URLRequest? {
        var request: URLRequest
        switch place {
        case .addon:
            guard let url = endpoint([Self.usageCall], []) else { return nil }
            request = URLRequest(url: url)
        case .account:
            guard var parts = URLComponents(string: baseUrl), parts.scheme?.lowercased() == "https" else { return nil }
            let path = parts.path.split(separator: "/").map(String.init)
            guard path.count == 2, path[0] == "addon", path[1].hasPrefix("muzo_") else { return nil }
            parts.path = "/api/v1/user/usage"
            parts.query = nil
            guard let url = parts.url else { return nil }
            request = URLRequest(url: url)
            request.setValue(path[1], forHTTPHeaderField: "X-API-Key")
        }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(BitChordHTTP.UserAgent.addon, forHTTPHeaderField: "User-Agent")
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = Self.allowanceTimeout
        return request
    }

    // MARK: Lifecycle

    /// Everything held about this addon, dropped: reached when the source is edited or removed.
    func clear() async {
        await manifests.clear()
        await searches.clear()
        await streams.clear()
        quietLock.withLock {
            quietUntil = .distantPast
            cooldownUntil = .distantPast
            cooldownStrikes = 0
            downStrikes = 0
            cooldownReason = Self.rateLimited
            atLimit = false
            statedLimitEnd = nil
            allowance = nil
            allowanceAskedAt = .distantPast
            usagePlaces = UsagePlace.allCases
            recentFiles = []
            settingsMemo = [:]
        }
    }

    /// Makes the next catalogue and stream lookups real requests without disturbing one in flight —
    /// the listener's explicit "Upgrade quality", which must recover from a cached empty answer.
    func clearCompletedTrackCalls() async {
        await searches.clearCompleted()
        await streams.clearCompleted()
    }

    // MARK: Constants and URL helpers

    static let tierLossless = "LOSSLESS"
    static let tierHigh = "HIGH"
    static let tierLow = "LOW"

    static let qualityKey = "quality"
    private static let atmosKey = "atmos"
    private static let atmosAuto = "auto"
    private static let losslessWords = ["lossless", "flac", "hifi", "hi-res", "hires", "max", "best"]
    private static let hiResWords = ["hi-res", "hires", "hi_res", "hi res", "24-bit", "24bit", "24 bit", "24/"]
    private static let masterWords = ["master", "studio", "max", "ultra"]
    /// A lossy codec named outright: never a lossless answer, whatever else the option says.
    private static let lossyFormats = ["mp3", "aac", "opus", "ogg", "vorbis", "kbps", "m4a"]
    /// Words that put a "max"/"master" option among the lossy tiers (a bitrate, "normal").
    private static let lossyHints = ["320", "256", "128", "96", "64", "low", "normal", "standard"]

    /// Hi-Res options told apart by the highest sample rate they name.
    private static let hiResRates: [(word: String, bonus: Int)] = [
        ("384", 6), ("352", 5), ("192", 4), ("176", 3), ("96", 2), ("88", 1),
    ]

    /// How good a lossless answer an option promises (`text` is its value and label, lowercased):
    /// Hi-Res, the higher sample rate first, then a "master"/"max" tier that names no lossy format
    /// or bitrate, then plain lossless. 0 for anything else, and always for a lossy codec.
    static func losslessScore(value: String, text: String) -> Int {
        if lossyFormats.contains(where: { text.contains($0) }) { return 0 }
        if hiResWords.contains(where: { text.contains($0) }) {
            return 100 + (hiResRates.filter { text.contains($0.word) }.map(\.bonus).max() ?? 0)
        }
        if masterWords.contains(where: { text.contains($0) }), !lossyHints.contains(where: { text.contains($0) }) { return 90 }
        if value.caseInsensitiveCompare(tierLossless) == .orderedSame { return 20 }
        if losslessWords.contains(where: { text.contains($0) }) { return 10 }
        return 0
    }
    private static let highWords = ["high", "320", "normal", "standard"]
    private static let lowWords = ["low", "96", "128", "min"]

    /// How long a manifest is trusted. The spec's update story is "just update your server", so not
    /// for the session; ten minutes picks up a new settings schema within one sitting.
    static let manifestTTL: TimeInterval = 10 * 60
    /// Whether a catalogue holds a recording doesn't turn over minute to minute.
    static let searchTTL: TimeInterval = 10 * 60
    /// Short, because a stream URL's expiry is not ours to set; covers the two candidates one match
    /// tries in turn and the second look moments later.
    static let streamTTL: TimeInterval = 5 * 60
    private static let maxRetries = 2
    private static let backoffBase: TimeInterval = 0.5
    private static let backoffCap: TimeInterval = 8
    private static let cooldownBase: TimeInterval = 30
    private static let cooldownCap: TimeInterval = 5 * 60
    private static let manifestCall = "manifest"
    private static let usageCall = "usage"
    /// Songs whose file was refused, among the last ``recentFilesKept``, before the Sources screen says so.
    private static let refusedFilesToTell = 3
    private static let recentFilesKept = 10
    private static let allowanceInterval: TimeInterval = 60
    /// How long a count read off an answer outranks a higher one asked for.
    private static let allowanceLag: TimeInterval = 10 * 60
    private static let allowanceTimeout: TimeInterval = 8
    static let rateLimited = "This addon is rate limiting BitChord"
    static let serverDown = "This addon's server is unreachable for now"
    /// Statuses that mean the addon's own server can't be reached, not that the request was bad.
    static let originDown: Set<Int> = [502, 504, 520, 521, 522, 523, 524, 530]
    /// A ceiling on the whole call: a server dribbling a byte at a time never trips an idle timeout.
    /// The spec asks addons to answer search in under 5 s and streams in under 3.
    static let callTimeout: TimeInterval = 20
    /// An ordinary word: a probe that usually comes back full proves more than one that can't.
    private static let probeQuery = "music"

    /// A base URL from whatever was pasted. `https://host/` and `https://host/manifest.json` are
    /// both what people copy; any `.json` filename comes off (a manifest served as `addon.json`
    /// gives the same base), and a token-bearing path is otherwise left intact.
    static func normalizeBase(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).trimmingTrailing("/")
        let lastSegment = trimmed.afterLast("/", missing: "")
        if lastSegment.lowercased().hasSuffix(".json"), trimmed.contains("://") {
            return String(trimmed.dropLast(lastSegment.count)).trimmingTrailing("/")
        }
        return trimmed
    }

    static func manifestURL(_ base: String) -> URL {
        URL(string: base + "/manifest.json") ?? URL(string: "about:blank")!
    }

    /// An addon URL with its path hidden, for logging. The protocol puts a user's private token in
    /// the path, so the path is what a log line must not carry; the host is kept for traceability.
    static func redact(_ url: String) -> String {
        guard let parsed = URL(string: url), let scheme = parsed.scheme, let host = parsed.host(), !host.isEmpty else {
            return "***"
        }
        return "\(scheme)://\(host)/***"
    }

    private static func describe(_ params: [(String, String)]) -> String {
        params.map { "\($0.0)=\($0.1)" }.joined(separator: "&")
    }

    /// RFC 3986 unreserved plus the sub-delims OkHttp leaves alone in a path segment; `/`, `?` and
    /// `#` are encoded.
    private static let segmentAllowed: CharacterSet = {
        var set = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        set.insert(charactersIn: "!$&'()*+,;=:@")
        return set
    }()

    private static let queryAllowed = CharacterSet(
        charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~"
    )

    private static func queryEncode(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: queryAllowed) ?? value
    }
}

/// Runs `operation`, failing with `URLError(.timedOut)` if it hasn't finished within `seconds`.
func withDeadline<T: Sendable>(_ seconds: TimeInterval, _ operation: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await operation() }
        group.addTask {
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            throw URLError(.timedOut)
        }
        defer { group.cancelAll() }
        guard let first = try await group.next() else { throw URLError(.timedOut) }
        return first
    }
}

/// Whether a call got as far as sending a request, which is what decides how its failure is logged.
private final class CallTrace: @unchecked Sendable {
    var sent = false
    /// What the answer said the request cost and left of the day, for its log line; often nothing.
    var quota = ""
}

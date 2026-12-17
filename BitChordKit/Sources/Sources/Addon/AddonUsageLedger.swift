import Foundation

/// How many requests each addon server was actually sent today, by endpoint and answer.
///
/// Addons with a daily quota (Muzo Data counts each search against its free allowance) need the
/// real number of requests, and the log alone overstates it: while an addon is cooling down after a
/// 429, every lookup fails at once without reaching it, yet logs the same "rate limiting" line as a
/// refusal that did (320 such lines in the log of 2026-12-13, most of them never sent). This counts
/// the two apart, and survives relaunches until the day ends, so the heartbeat can say what today
/// has cost so far.
///
/// Days are UTC days, which is how such quotas are usually reset. Only the host is kept, never the
/// path, which carries the listener's key.
public final class AddonUsageLedger: @unchecked Sendable {
    public static let shared = AddonUsageLedger(defaults: .standard)

    /// What became of one call.
    public enum Outcome: String, Sendable, CaseIterable {
        case ok
        case notFound = "404"
        case rateLimited = "429"
        case serverError = "5xx"
        case refused = "4xx"
        /// The request was sent and failed without an answer: a timeout, a dropped connection.
        case failed
        /// The request was sent and the caller gave up on it (the race was won elsewhere).
        case cancelled
        /// Not sent: the addon was cooling down after a 429 or an outage.
        case notSent = "not-sent"

        public static func of(status: Int) -> Outcome {
            switch status {
            case 200..<300: .ok
            case 404: .notFound
            case 429: .rateLimited
            case 500...: .serverError
            default: .refused
            }
        }

        /// Whether the server saw the request (and may have counted it).
        public var reachedServer: Bool { self != .notSent }
    }

    static let defaultsKey = "diagnostics.addonUsage.v1"

    private let defaults: UserDefaults
    private let now: @Sendable () -> Date
    private let lock = NSLock()
    private var day: String
    /// `host call outcome` → count, for `day`.
    private var counts: [String: Int]

    public init(defaults: UserDefaults, now: @escaping @Sendable () -> Date = { Date() }) {
        self.defaults = defaults
        self.now = now
        let stored = defaults.dictionary(forKey: Self.defaultsKey)
        day = stored?["day"] as? String ?? ""
        counts = stored?["counts"] as? [String: Int] ?? [:]
    }

    /// The UTC day `date` falls in, as `yyyy-MM-dd`.
    static func dayKey(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// The endpoint a path after the addon's base names: `search`, `stream`, `manifest`.
    static func callName(_ endpointPath: String) -> String {
        let first = endpointPath.split(separator: "/").first.map(String.init) ?? ""
        let name = first.hasSuffix(".json") ? String(first.dropLast(5)) : first
        return name.isEmpty ? "root" : name
    }

    public func record(host: String, call: String, outcome: Outcome) {
        let today = Self.dayKey(now())
        let key = "\(host) \(call) \(outcome.rawValue)"
        let snapshot: [String: Any] = lock.withLock {
            if day != today {
                day = today
                counts = [:]
            }
            counts[key, default: 0] += 1
            return ["day": day, "counts": counts]
        }
        defaults.set(snapshot, forKey: Self.defaultsKey)
    }

    /// Today's counts, `host call outcome` → count.
    public func today() -> [String: Int] {
        let today = Self.dayKey(now())
        return lock.withLock { day == today ? counts : [:] }
    }

    /// Requests that reached `host` today for `call` (every outcome but not-sent).
    public func sent(host: String, call: String) -> Int {
        today().filter { key, _ in
            let parts = key.split(separator: " ").map(String.init)
            return parts.count == 3 && parts[0] == host && parts[1] == call && Outcome(rawValue: parts[2])?.reachedServer == true
        }.values.reduce(0, +)
    }

    /// One line per host: `host: search 12 sent (ok 10, 429 2), stream 30 sent (ok 30); 210 not sent (cooling down)`.
    /// "none" when nothing was asked today.
    public func summary() -> String {
        let counts = today()
        guard !counts.isEmpty else { return "none" }
        var byHost: [String: [String: [Outcome: Int]]] = [:]
        for (key, count) in counts {
            let parts = key.split(separator: " ").map(String.init)
            guard parts.count == 3, let outcome = Outcome(rawValue: parts[2]) else { continue }
            byHost[parts[0], default: [:]][parts[1], default: [:]][outcome, default: 0] += count
        }
        return byHost.keys.sorted().map { host in
            let calls = byHost[host] ?? [:]
            var notSent = 0
            let described = calls.keys.sorted().compactMap { call -> String? in
                let outcomes = calls[call] ?? [:]
                notSent += outcomes[.notSent] ?? 0
                let sent = outcomes.filter { $0.key.reachedServer }
                let total = sent.values.reduce(0, +)
                guard total > 0 else { return nil }
                let detail = Outcome.allCases.compactMap { outcome in
                    sent[outcome].map { "\(outcome.rawValue) \($0)" }
                }.joined(separator: ", ")
                return "\(call) \(total) sent (\(detail))"
            }
            var line = "\(host): " + (described.isEmpty ? "nothing sent" : described.joined(separator: ", "))
            if notSent > 0 { line += "; \(notSent) not sent (cooling down)" }
            return line
        }.joined(separator: " | ")
    }
}

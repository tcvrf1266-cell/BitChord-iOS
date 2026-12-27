import CryptoKit
import Foundation

// Ports Android 1.10.1's ScrobbleOutbox.kt and the classification half of ScrobbleRetry.kt
// ("fix(scrobble): keep listens queued until the service accepts them"): a listen is written to a
// durable queue before anything is sent, so listening done offline, in a tunnel or during an
// outage is delivered later instead of lost.

/// Which service a queued listen is on its way to. A listen for both is two rows, so one service
/// being down never holds the other's copy back.
public enum ScrobbleProvider: String, Codable, Sendable {
    case lastfm = "LASTFM"
    case listenBrainz = "LISTENBRAINZ"
}

/// A listen accepted by the player but not yet by its service. Nothing secret is kept: `account`
/// is the Last.fm username or a truncated SHA-256 fingerprint of the token.
public struct PendingScrobble: Codable, Hashable, Sendable {
    public var provider: ScrobbleProvider
    public var account: String
    public var artist: String
    public var track: String
    public var album: String?
    public var durationSeconds: Int?
    /// Last.fm's own idempotency key, and the play's wall-clock start.
    public var timestampSeconds: Int64
    /// ListenBrainz's finished-listen body, built when the listen ended.
    public var body: Data?
    public var attempts: Int = 0
    public var nextAttemptAtMs: Int64 = 0
    public var lastError: String?

    public init(provider: ScrobbleProvider, account: String, artist: String, track: String, album: String? = nil,
                durationSeconds: Int? = nil, timestampSeconds: Int64, body: Data? = nil) {
        self.provider = provider
        self.account = account
        self.artist = artist
        self.track = track
        self.album = album
        self.durationSeconds = durationSeconds
        self.timestampSeconds = timestampSeconds
        self.body = body
    }

    /// What makes two rows the same listen: the timestamp is in it, so a duplicate callback for one
    /// play collapses while the same song played again later does not.
    public var key: String {
        [provider.rawValue, account, artist, track, String(timestampSeconds)].joined(separator: "\u{0}")
    }
}

/// What one attempt to deliver a queued listen came to.
public enum ScrobbleDelivery: Sendable, Equatable {
    /// Accepted: the row leaves the queue.
    case sent
    /// May be accepted later: keep it and back off.
    case transient(String, retryAfterMs: Int64? = nil)
    /// Will never be accepted: drop it rather than retry forever.
    case permanent(String)

    /// A Last.fm failure as a retry decision: a bad session or a suspended key can't be fixed by
    /// waiting, an outage or a rate limit can (ScrobbleRetry.classifyLastFm).
    public static func lastFM(_ error: Error) -> ScrobbleDelivery {
        guard let failure = error as? LastFMError else {
            return .transient((error as NSError).localizedDescription)
        }
        let code = failure.code
        let reason = failure.message
        switch code {
        case 29, 429: return .transient("rate limited", retryAfterMs: rateLimitRetryMs)
        case 408, 500...599: return .transient(reason)
        case 8, 11, 16: return .transient(reason)
        case -2: return .transient(reason) // No key yet: it may still be entered.
        default: return .permanent(reason)
        }
    }

    /// A ListenBrainz HTTP status as a retry decision; a negative status is no answer at all.
    public static func listenBrainz(status: Int) -> ScrobbleDelivery {
        switch status {
        case 200...299: return .sent
        case ..<0: return .transient("no response")
        case 429: return .transient("rate limited", retryAfterMs: rateLimitRetryMs)
        case 401, 403: return .permanent("token rejected")
        case 408, 500...599: return .transient("HTTP \(status)")
        case 400...499: return .permanent("HTTP \(status)")
        default: return .transient("HTTP \(status)")
        }
    }

    static let rateLimitRetryMs: Int64 = 5 * 60 * 1_000
}

/// What a drain pass did.
public struct ScrobbleDrainResult: Sendable, Equatable {
    public var sent: Int
    public var dropped: Int
    public var retrying: Int
    public var remaining: Int
}

/// The durable queue of listens waiting for their service. Delivery is at-least-once: Last.fm's
/// timestamp absorbs a resend, ListenBrainz may rarely see a duplicate, which beats losing listens.
public final class ScrobbleOutbox: @unchecked Sendable {
    public static let shared = ScrobbleOutbox(fileURL: ScrobbleOutbox.defaultFileURL)

    private let fileURL: URL?
    private let clock: @Sendable () -> Int64
    private let capacity: Int
    private let baseBackoffMs: Int64
    private let maxBackoffMs: Int64
    private let maxAttempts: Int
    private let lock = NSLock()
    private var loaded = false
    private var events: [PendingScrobble] = []
    private var draining = false

    public init(
        fileURL: URL?,
        clock: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1_000) },
        capacity: Int = 500,
        baseBackoffMs: Int64 = 30_000,
        maxBackoffMs: Int64 = 6 * 60 * 60 * 1_000,
        maxAttempts: Int = 8
    ) {
        self.fileURL = fileURL
        self.clock = clock
        self.capacity = capacity
        self.baseBackoffMs = baseBackoffMs
        self.maxBackoffMs = maxBackoffMs
        self.maxAttempts = maxAttempts
    }

    /// Application Support/scrobble_outbox.json, kept out of iCloud backups like Android keeps it
    /// out of its own.
    public static var defaultFileURL: URL? {
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        return support.appendingPathComponent("scrobble_outbox.json")
    }

    /// Accepts `event` for delivery; false when the same listen is already queued.
    @discardableResult
    public func enqueue(_ event: PendingScrobble) -> Bool {
        lock.withLock {
            loadLocked()
            if events.contains(where: { $0.key == event.key }) { return false }
            var fresh = event
            fresh.attempts = 0
            fresh.nextAttemptAtMs = 0
            fresh.lastError = nil
            events.append(fresh)
            if events.count > capacity { events.removeFirst(events.count - capacity) }
            persistLocked()
            return true
        }
    }

    public func pendingCount(account: String? = nil) -> Int {
        lock.withLock {
            loadLocked()
            guard let account else { return events.count }
            return events.filter { $0.account == account }.count
        }
    }

    /// Sign-out: the listens belong to the account that just left.
    @discardableResult
    public func clear(_ provider: ScrobbleProvider) -> Int { removeWhere { $0.provider == provider } }

    /// Forgets listens of accounts no longer signed in, so none is ever sent under another account.
    @discardableResult
    public func retainAccounts(_ accounts: Set<String>) -> Int { removeWhere { !accounts.contains($0.account) } }

    /// Delivers every due listen of `accounts`, one at a time and outside the lock. Errors other
    /// than cancellation are transient: a bug in a client must not throw a listen away. A drain
    /// already running makes this one a no-op.
    @discardableResult
    public func drain(
        accounts: Set<String>,
        send: @Sendable (PendingScrobble) async -> ScrobbleDelivery
    ) async -> ScrobbleDrainResult {
        let claimed: [PendingScrobble]? = lock.withLock {
            loadLocked()
            guard !draining else { return nil }
            draining = true
            let now = clock()
            return events.filter { accounts.contains($0.account) && $0.nextAttemptAtMs <= now }
        }
        guard let due = claimed else {
            return ScrobbleDrainResult(sent: 0, dropped: 0, retrying: 0, remaining: pendingCount())
        }
        defer { lock.withLock { draining = false } }
        var sent = 0, dropped = 0, retrying = 0
        for event in due {
            if Task.isCancelled { break }
            let outcome = await send(event)
            lock.withLock {
                guard let index = events.firstIndex(where: { $0.key == event.key }) else { return }
                switch outcome {
                case .sent:
                    events.remove(at: index)
                    sent += 1
                case .permanent:
                    events.remove(at: index)
                    dropped += 1
                case let .transient(reason, retryAfter):
                    let attempts = events[index].attempts + 1
                    if attempts >= maxAttempts {
                        events.remove(at: index)
                        dropped += 1
                    } else {
                        events[index].attempts = attempts
                        events[index].lastError = reason
                        events[index].nextAttemptAtMs = clock() + backoffMs(attempt: attempts, retryAfterMs: retryAfter)
                        retrying += 1
                    }
                }
            }
        }
        if !due.isEmpty { lock.withLock { persistLocked() } }
        return ScrobbleDrainResult(sent: sent, dropped: dropped, retrying: retrying, remaining: pendingCount())
    }

    /// When the earliest queued listen of `accounts` may be tried again, if any is queued.
    public func nextAttemptAtMs(accounts: Set<String>) -> Int64? {
        lock.withLock {
            loadLocked()
            return events.filter { accounts.contains($0.account) }.map(\.nextAttemptAtMs).min()
        }
    }

    /// Doubling from the base, capped, with a little jitter; a shorter Retry-After wins.
    func backoffMs(attempt: Int, retryAfterMs: Int64?) -> Int64 {
        if let retryAfterMs, retryAfterMs > 0 { return min(retryAfterMs, maxBackoffMs) }
        let shift = Int64(min(max(attempt - 1, 0), 20))
        let window = min(maxBackoffMs, baseBackoffMs << shift)
        let spread = min(window / 5, 60_000)
        return window + (spread > 0 ? Int64.random(in: 0..<spread) : 0)
    }

    /// A stable, non-reversible id for a credential: 16 hex characters of SHA-256.
    public static func fingerprint(_ secret: String) -> String {
        guard !secret.isEmpty else { return "" }
        let digest = SHA256.hash(data: Data(secret.utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    private func removeWhere(_ predicate: (PendingScrobble) -> Bool) -> Int {
        lock.withLock {
            loadLocked()
            let before = events.count
            events.removeAll(where: predicate)
            let removed = before - events.count
            if removed > 0 { persistLocked() }
            return removed
        }
    }

    private struct Stored: Codable {
        var version: Int
        var events: [PendingScrobble]
    }

    private func persistLocked() {
        guard let fileURL else { return }
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(Stored(version: 1, events: events))
            try data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            var url = fileURL
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? url.setResourceValues(values)
        } catch {
            // A queue that can't be written still holds this session's listens in memory.
        }
    }

    /// Reads the queue, salvaging whatever is readable: a row that no longer decodes is skipped
    /// rather than costing the rest of the backlog.
    private func loadLocked() {
        guard !loaded else { return }
        loaded = true
        guard let fileURL, let data = try? Data(contentsOf: fileURL),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = root["events"] as? [Any] else { return }
        var unique: [String: PendingScrobble] = [:]
        var order: [String] = []
        let decoder = JSONDecoder()
        for row in rows {
            guard let rowData = try? JSONSerialization.data(withJSONObject: row),
                  let event = try? decoder.decode(PendingScrobble.self, from: rowData) else { continue }
            if unique[event.key] == nil { order.append(event.key) }
            unique[event.key] = event
        }
        events = order.compactMap { unique[$0] }
        if events.count > capacity { events.removeFirst(events.count - capacity) }
    }
}

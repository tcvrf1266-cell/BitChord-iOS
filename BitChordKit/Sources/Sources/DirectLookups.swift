import Foundation

/// Which addons file their catalogue under YouTube video ids, so a YouTube track can be asked for
/// by its own id with no search in between.
///
/// Why it matters: an addon may meter searches and not plays. Muzo Data charges 0.25 credit of a
/// free daily quota per search and nothing per `/stream`, and its track ids *are* YouTube ids — in
/// the log of 2026-12-10/12, 205 of 214 stream calls named the very video playing. Every track
/// still paid a search (two when the first query missed), and an evening of listening ran the
/// quota out and played YouTube's AAC until 00:00 UTC. Asked by id, those tracks cost nothing and
/// keep playing after the quota is gone.
///
/// Nothing is assumed of an addon: it is learned. A search whose winning row's id is the YouTube id
/// asked about marks the addon ``State/keyed``. If a direct ask then comes back empty while a search
/// for the same track finds that same id, the addon evidently needs the search first, and it is
/// marked ``State/refused`` for ``refusalLifetime`` so it doesn't pay for two calls per track.
///
/// Kept by source config id in `UserDefaults` (no URL or token in it), so what was learned survives
/// a relaunch. Thread-safe.
public final class DirectLookups: @unchecked Sendable {
    public enum State: Equatable, Sendable {
        case unknown
        case keyed
        case refused(since: Date)
    }

    /// The app's, kept in the standard defaults.
    public static let shared = DirectLookups(defaults: .standard)

    private let defaults: UserDefaults?
    private let now: @Sendable () -> Date
    private let lock = NSLock()
    private var states: [String: String]

    /// `defaults` nil keeps everything in memory (tests).
    public init(defaults: UserDefaults?, now: @escaping @Sendable () -> Date = { Date() }) {
        self.defaults = defaults
        self.now = now
        states = defaults?.dictionary(forKey: Self.defaultsKey) as? [String: String] ?? [:]
    }

    public func state(of configId: String) -> State {
        let stored = lock.withLock { states[configId] }
        guard let stored else { return .unknown }
        if stored == Self.keyedValue { return .keyed }
        if stored.hasPrefix(Self.refusedPrefix), let seconds = TimeInterval(stored.dropFirst(Self.refusedPrefix.count)) {
            let since = Date(timeIntervalSince1970: seconds)
            // A refusal is a reading of the addon as it was; give it another chance after a while.
            return now().timeIntervalSince(since) < Self.refusalLifetime ? .refused(since: since) : .unknown
        }
        return .unknown
    }

    /// Whether `configId` is worth asking by YouTube id before searching.
    public func asksDirectly(_ configId: String) -> Bool {
        state(of: configId) == .keyed
    }

    /// A search on `configId` matched a row whose id is the YouTube id that was asked about.
    public func noteKeyed(_ configId: String) {
        guard state(of: configId) == .unknown else { return }
        set(configId, Self.keyedValue)
        SourcesLog.d("direct lookup: \(configId) files tracks under YouTube ids; asking it by id from now on, without a search")
    }

    /// A direct ask on `configId` came back empty, yet a search found the same id: it only serves
    /// what it was just asked to search for.
    public func noteRefused(_ configId: String) {
        set(configId, Self.refusedPrefix + String(Int(now().timeIntervalSince1970)))
        SourcesLog.w("direct lookup: \(configId) gave nothing by id but found the same id by search; searching first again")
    }

    private func set(_ configId: String, _ value: String) {
        let snapshot: [String: String] = lock.withLock {
            states[configId] = value
            return states
        }
        defaults?.set(snapshot, forKey: Self.defaultsKey)
    }

    static let defaultsKey = "sources.directLookups.v1"
    private static let keyedValue = "keyed"
    private static let refusedPrefix = "refused:"
    /// How long a refusal stands before the addon is given another chance.
    static let refusalLifetime: TimeInterval = 7 * 24 * 60 * 60
}

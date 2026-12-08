import Foundation

/// How fast audio has really been arriving, measured off the transfers the audio cache makes.
///
/// iOS says neither how strong the signal is nor how much the connection carries; the transfers
/// do. Every finished response of at least ``minimumBytes`` is a sample, timed from its first byte
/// to its last (the connection's setup and the server's wait before answering left out) and marked
/// cellular or not by the system's own metrics. The estimate is the fastest of the recent samples
/// on that kind of connection: what the link has carried, so one slow server doesn't drag it down,
/// while a link gone slow shows as soon as every recent sample is.
///
/// YouTube's own hosts are left out: they can pace a download to the music's rate on purpose. That
/// says nothing about the link, and read as one it could hold the lossless sources off a fast
/// connection for good, with nothing else fetched to say otherwise.
public final class ConnectionSpeed: @unchecked Sendable {
    /// The one the app's transfers report to.
    public static let shared = ConnectionSpeed()

    public struct Sample: Hashable, Sendable {
        public var kbps: Double
        public var cellular: Bool
        public var at: Date
    }

    /// Smaller responses are mostly the connection's ramp-up, not its speed.
    public static let minimumBytes: Int64 = 256 * 1_024
    /// Shorter transfers are timed too coarsely to count.
    public static let minimumSeconds: TimeInterval = 0.05
    /// How long a sample speaks for the connection.
    public static let window: TimeInterval = 90
    /// Samples on the connection before there is an estimate: one transfer is too easily a fluke.
    public static let minimumSamples = 2
    /// The most samples held.
    static let kept = 16

    private let lock = NSLock()
    private var samples: [Sample] = []
    private var observers: [UUID: @Sendable () -> Void] = [:]

    public init() {}

    /// Records the responses of a finished transfer.
    public func record(_ metrics: URLSessionTaskMetrics) {
        for transaction in metrics.transactionMetrics {
            guard let start = transaction.responseStartDate, let end = transaction.responseEndDate,
                  !Self.isPacedHost(transaction.request.url?.host) else { continue }
            record(bytes: transaction.countOfResponseBodyBytesReceived, seconds: end.timeIntervalSince(start),
                   cellular: transaction.isCellular, at: end)
        }
    }

    /// Records `bytes` that took `seconds` to arrive, if the transfer was large enough to say anything.
    public func record(bytes: Int64, seconds: TimeInterval, cellular: Bool, at: Date = Date()) {
        guard bytes >= Self.minimumBytes, seconds >= Self.minimumSeconds else { return }
        let sample = Sample(kbps: Double(bytes) * 8 / seconds / 1_000, cellular: cellular, at: at)
        let notify: [@Sendable () -> Void] = lock.withLock {
            samples.append(sample)
            if samples.count > Self.kept { samples.removeFirst(samples.count - Self.kept) }
            return Array(observers.values)
        }
        notify.forEach { $0() }
    }

    /// The connection's speed in kbps, cellular or not, from the samples of the last ``window``
    /// seconds; nil with fewer than ``minimumSamples`` of them.
    public func estimateKbps(cellular: Bool, now: Date = Date()) -> Double? {
        let recent = lock.withLock {
            samples.filter { $0.cellular == cellular && now.timeIntervalSince($0.at) <= Self.window }
        }
        guard recent.count >= Self.minimumSamples else { return nil }
        return recent.map(\.kbps).max()
    }

    /// Calls `onSample` after every sample recorded, on the recording thread, until
    /// ``stopObserving(_:)`` with the token returned.
    public func observe(_ onSample: @escaping @Sendable () -> Void) -> UUID {
        let token = UUID()
        lock.withLock { observers[token] = onSample }
        return token
    }

    public func stopObserving(_ token: UUID) {
        _ = lock.withLock { observers.removeValue(forKey: token) }
    }

    /// Forgets every sample.
    public func reset() {
        lock.withLock { samples.removeAll() }
    }

    /// YouTube's media hosts, which pace what they send.
    static func isPacedHost(_ host: String?) -> Bool {
        guard let host = host?.lowercased() else { return false }
        return host == "googlevideo.com" || host.hasSuffix(".googlevideo.com")
    }
}

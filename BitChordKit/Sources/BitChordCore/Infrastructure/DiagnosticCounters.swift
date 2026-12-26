import Foundation

/// Running tallies of things worth counting rather than reading line by line: audio stalls and
/// hiccups, holds for bytes, user problem marks. The health heartbeat prints them, so a log says
/// "3 stalls this session" in one line instead of leaving it to whoever reads three hours of it.
///
/// Since launch, in memory. A bump is a lock and a dictionary write, so it is fine anywhere but on
/// the audio render thread.
public final class DiagnosticCounters: @unchecked Sendable {
    public static let shared = DiagnosticCounters()

    private let lock = NSLock()
    private var counts: [String: Int] = [:]

    public init() {}

    public func bump(_ key: String, by amount: Int = 1) {
        lock.withLock { counts[key, default: 0] += amount }
    }

    public func value(_ key: String) -> Int {
        lock.withLock { counts[key] ?? 0 }
    }

    public func snapshot() -> [String: Int] {
        lock.withLock { counts }
    }

    /// `key n, key n`, keys in order; "none" when nothing has been counted.
    public func summary() -> String {
        Self.describe(snapshot())
    }

    static func describe(_ counts: [String: Int]) -> String {
        let parts = counts.filter { $0.value != 0 }.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }
        return parts.isEmpty ? "none" : parts.joined(separator: ", ")
    }

    /// Forgets everything. For tests.
    public func reset() {
        lock.withLock { counts = [:] }
    }
}

/// The names of the counters, so a heartbeat and a test agree on them.
public enum DiagnosticCounter {
    /// AVPlayer reported a stall: the buffer ran dry while playing.
    public static let stall = "audio.stall"
    /// The playhead fell behind the wall clock while the player said it was playing, with no
    /// stall reported: audio the listener did not hear.
    public static let hiccup = "audio.hiccup"
    /// The playhead went back while playing, with no seek asked: seconds heard twice.
    public static let backJump = "audio.backJump"
    /// A copy still arriving was stopped at the end of what had arrived.
    public static let holdForBytes = "audio.holdForBytes"
    /// A song gone silent for want of bytes went over to a copy that could play.
    public static let quickerCopy = "audio.quickerCopy"
    /// The listener marked a problem.
    public static let userMark = "user.mark"
}

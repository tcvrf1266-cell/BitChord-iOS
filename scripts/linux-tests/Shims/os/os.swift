import Foundation
public struct OSLogPrivacy: Sendable { public static let `public` = OSLogPrivacy(); public static let `private` = OSLogPrivacy(); public static let auto = OSLogPrivacy() }
public struct OSLogMessage: ExpressibleByStringInterpolation, Sendable {
    public struct StringInterpolation: StringInterpolationProtocol {
        public init(literalCapacity: Int, interpolationCount: Int) {}
        public mutating func appendLiteral(_ s: String) {}
        public mutating func appendInterpolation<T>(_ v: @autoclosure () -> T, privacy: OSLogPrivacy = .auto) {}
    }
    public init(stringLiteral: String) {}
    public init(stringInterpolation: StringInterpolation) {}
}
public struct Logger: Sendable {
    public init(subsystem: String, category: String) {}
    public func debug(_ m: OSLogMessage) {}
    public func info(_ m: OSLogMessage) {}
    public func notice(_ m: OSLogMessage) {}
    public func warning(_ m: OSLogMessage) {}
    public func error(_ m: OSLogMessage) {}
    public func fault(_ m: OSLogMessage) {}
    public func log(_ m: OSLogMessage) {}
}
public final class OSAllocatedUnfairLock<State>: @unchecked Sendable {
    private let mutex = NSLock(); private var state: State
    func rawLock() { mutex.lock() }
    func rawUnlock() { mutex.unlock() }
    public init(initialState: State) { state = initialState }
    public init(uncheckedState: State) { state = uncheckedState }
    public func withLock<R>(_ body: (inout State) throws -> R) rethrows -> R { mutex.lock(); defer { mutex.unlock() }; return try body(&state) }
    public func withLockUnchecked<R>(_ body: (inout State) throws -> R) rethrows -> R { mutex.lock(); defer { mutex.unlock() }; return try body(&state) }
}
extension OSAllocatedUnfairLock where State == Void {
    public func lock() { rawLock() }
    public func unlock() { rawUnlock() }
    public convenience init() { self.init(initialState: ()) }
    public func withLock<R>(_ body: () throws -> R) rethrows -> R { try withLock { (_: inout Void) in try body() } }
}

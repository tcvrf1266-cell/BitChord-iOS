import Foundation
/// No JavaScriptCore on Linux: modules can be listed, not run; the tests that run one are left to the Mac.
actor ModuleScriptPool {
    init(session: URLSession) {}
    func isLoaded(_ moduleId: String) -> Bool { false }
    func load(_ moduleId: String, jsCode: String, fetchBase: String) async throws { throw CocoaError(.featureUnsupported) }
    func call(_ moduleId: String, function: String, argumentsJSON: String, timeout: TimeInterval = 45) async -> Result<String, Error> { .failure(CocoaError(.featureUnsupported)) }
    func unload(_ moduleId: String) {}
    func unloadAll() {}
}
final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value

    init(_ value: Value) { stored = value }

    var value: Value {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

extension LockedBox {
    /// The current value, replaced with nil.
    func take<Wrapped>() -> Wrapped? where Value == Wrapped? {
        lock.withLock {
            let current = stored
            stored = nil
            return current
        }
    }
}


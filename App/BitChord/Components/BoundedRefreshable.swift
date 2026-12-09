import Foundation
import SwiftUI

// Pull to refresh that always gives the page back.
//
// A pull sometimes left the page hanging below its resting place. Two things did it: an action
// that answered at once (signed out, a refresh already running), which ends UIKit's refresh
// control while it is still opening, and an action that waited on a slow network for as long as
// its requests took. The spinner now stays for at least the length of its own animation and at
// most a few seconds; a refresh still running then carries on in the background and updates the
// page when it lands.

extension View {
    /// `refreshable`, held between `shortest` and `longest`. The work itself is never cut short.
    func boundedRefreshable(shortest: Duration = .milliseconds(650), longest: Duration = .seconds(8),
                            _ action: @escaping @MainActor () async -> Void) -> some View {
        refreshable {
            let clock = ContinuousClock()
            let started = clock.now
            // Outside the task SwiftUI hands the pull, which it cancels when the page redraws
            // mid-refresh.
            let work = Task { @MainActor in await action() }
            await RefreshWait.first(of: work, within: longest)
            let elapsed = clock.now - started
            if elapsed < shortest { try? await Task.sleep(for: shortest - elapsed) }
        }
    }
}

enum RefreshWait {
    /// Returns when `work` finishes or `limit` has passed, whichever is first; `work` goes on.
    static func first(of work: Task<Void, Never>, within limit: Duration) async {
        let gate = RefreshGate()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            gate.arm(continuation)
            let timer = Task {
                try? await Task.sleep(for: limit)
                gate.open()
            }
            Task {
                await work.value
                timer.cancel()
                gate.open()
            }
        }
    }
}

/// Resumes its continuation once, for whichever side gets there first.
private final class RefreshGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?

    func arm(_ continuation: CheckedContinuation<Void, Never>) {
        lock.lock()
        self.continuation = continuation
        lock.unlock()
    }

    func open() {
        lock.lock()
        let waiting = continuation
        continuation = nil
        lock.unlock()
        waiting?.resume()
    }
}

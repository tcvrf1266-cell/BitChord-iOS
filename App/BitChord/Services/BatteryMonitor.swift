import Foundation
import UIKit

/// The battery's charge and whether the phone is plugged in, kept current from UIKit's change
/// notices and safe to read from any thread: the Automix analyzer reads it off the main thread to
/// decide how hard to work (see `AutomixAutoBudget`).
final class BatteryMonitor: @unchecked Sendable {
    private let lock = NSLock()
    private var level: Double?
    private var charging = false
    private var observers: [NSObjectProtocol] = []

    @MainActor
    init() {
        // Off by default; on, UIKit posts a notice when the state changes or the charge moves a step.
        UIDevice.current.isBatteryMonitoringEnabled = true
        update()
        let center = NotificationCenter.default
        for name in [UIDevice.batteryStateDidChangeNotification, UIDevice.batteryLevelDidChangeNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.update() }
            })
        }
    }

    deinit {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }

    /// The charge, 0...1 (nil when the system doesn't say, as in the simulator), and whether the
    /// phone is plugged in.
    var reading: (level: Double?, charging: Bool) { lock.withLock { (level, charging) } }

    @MainActor
    private func update() {
        let device = UIDevice.current
        let level = device.batteryLevel >= 0 ? Double(device.batteryLevel) : nil
        let charging = device.batteryState == .charging || device.batteryState == .full
        lock.withLock {
            self.level = level
            self.charging = charging
        }
    }
}

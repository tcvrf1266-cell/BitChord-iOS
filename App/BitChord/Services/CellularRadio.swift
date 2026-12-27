import CoreTelephony
import Foundation

/// The radio the phone's data line is on (5G, LTE, 3G, EDGE…), as CoreTelephony names it: the only
/// public hint of how good the cellular signal is, since a weak one drops the phone to an older
/// radio. Kept current from the system's change notice and safe to read from any thread, which is
/// how the quality ceiling reads it (see `AdaptiveQuality.cap(forRadio:)`).
final class CellularRadio: @unchecked Sendable {
    private let info = CTTelephonyNetworkInfo()
    private let lock = NSLock()
    private var current: String?
    private var observer: NSObjectProtocol?

    init() {
        current = Self.dataTechnology(of: info)
        observer = NotificationCenter.default.addObserver(forName: .CTServiceRadioAccessTechnologyDidChange, object: nil,
                                                          queue: nil) { [weak self] _ in
            guard let self else { return }
            let technology = Self.dataTechnology(of: self.info)
            self.lock.withLock { self.current = technology }
        }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    /// The data line's radio, or nil with no SIM, in the simulator, or before the system says.
    var dataTechnology: String? { lock.withLock { current } }

    /// The radio of the line that carries data: with two SIMs, the other one's says nothing about it.
    private static func dataTechnology(of info: CTTelephonyNetworkInfo) -> String? {
        guard let all = info.serviceCurrentRadioAccessTechnology else { return nil }
        if let line = info.dataServiceIdentifier, let technology = all[line] { return technology }
        return all.values.first
    }
}

import Foundation
import BitChordCore

/// The highest streaming rung a connection carries, so ``PlaybackQualityCeiling`` streams below the
/// quality chosen for the network while the connection can't keep up with it, and goes back once it
/// can. Never above the choice: this only ever lowers it.
///
/// Measured where it can be (``ConnectionSpeed``). On mobile data with nothing measured yet, the
/// radio the phone is on stands in: the only public hint of how good the signal is, since a weak
/// one drops the phone from 4G to 3G or EDGE.
public enum AdaptiveQuality {
    /// The least speed (kbps) each rung needs, highest first: about three times what its streams
    /// run at, room for the read-ahead to stay ahead and for a lossless upgrade to arrive whole
    /// before its swap. Lossless: CD-quality FLAC runs near 1,000 kbps, hi-res 2,500 and more.
    /// High: 320 kbps. Medium: YouTube's 130 to 160 kbps.
    public static let floors: [(quality: AudioQuality, kbps: Double)] = [(.lossless, 3_000), (.high, 900), (.medium, 300)]
    /// How much faster than a rung's floor it takes to climb back to it, so a speed hovering at a
    /// floor doesn't flip the rung from one track to the next.
    public static let climbFactor = 1.5

    /// The rung `kbps` carries, coming from `current` (nil: no limit): straight down to whatever
    /// the speed allows, back up only past ``climbFactor`` times a floor.
    public static func cap(forKbps kbps: Double, current: AudioQuality?) -> AudioQuality {
        let standing = rank(current ?? .lossless)
        for floor in floors {
            let needed = rank(floor.quality) > standing ? floor.kbps * climbFactor : floor.kbps
            if kbps >= needed { return floor.quality }
        }
        return .low
    }

    /// The rung a cellular radio technology carries before anything has been measured on it, by
    /// CoreTelephony's name for it (`CTRadioAccessTechnologyLTE` and so on): 2G low, 3G high, 4G
    /// and 5G no limit (nil), as is anything unknown.
    public static func cap(forRadio technology: String?) -> AudioQuality? {
        guard let technology else { return nil }
        let name = technology.hasPrefix(radioPrefix) ? String(technology.dropFirst(radioPrefix.count)) : technology
        switch name {
        case "GPRS", "Edge", "CDMA1x":
            return .low
        case "WCDMA", "HSDPA", "HSUPA", "CDMAEVDORev0", "CDMAEVDORevA", "CDMAEVDORevB", "eHRPD":
            return .high
        default:
            return nil
        }
    }

    /// The lower of two rungs.
    public static func lower(_ first: AudioQuality, _ second: AudioQuality) -> AudioQuality {
        rank(first) <= rank(second) ? first : second
    }

    static func rank(_ quality: AudioQuality) -> Int {
        AudioQuality.allCases.firstIndex(of: quality) ?? 0
    }

    private static let radioPrefix = "CTRadioAccessTechnology"
}

/// What the adaptive limit stands on, for Settings.
public struct AdaptiveQualityReading: Hashable, Sendable {
    /// The speed measured on the connection in hand, in kbps; nil before enough transfers.
    public var kbps: Double?
    /// The rung it allows; nil for no limit.
    public var cap: AudioQuality?

    public init(kbps: Double?, cap: AudioQuality?) {
        self.kbps = kbps
        self.cap = cap
    }
}

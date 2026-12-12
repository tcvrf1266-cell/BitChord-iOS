import Foundation

/// How this copy of the app was built and signed, read once from the bundle: which IPA it came
/// from (full, with the widget and the share extension, or lite, the app alone) and what kind of
/// certificate signed it. It names the shared diagnostic log and opens it, so a log says which
/// install it came from without being renamed by hand.
public struct InstallProfile: Sendable, Equatable {
    public enum Variant: String, Sendable {
        case full
        case lite
    }

    public enum Signer: String, Sendable {
        /// An enterprise certificate (`ProvisionsAllDevices`), as Feather or ESign install.
        case enterprise = "Enterprise"
        /// Sideloaded by AltStore or SideStore with a free Apple ID (they stamp `ALTDeviceID` into
        /// the Info.plist).
        case altStore = "AltStore"
        /// A paid developer certificate with a list of devices (ad hoc or development), as
        /// Feather or ESign install with a purchased certificate.
        case paid = "Pagato"
        /// Xcode or the simulator, or a profile that couldn't be read.
        case unknown = "Sconosciuto"
    }

    public var variant: Variant
    public var signer: Signer

    public init(variant: Variant, signer: Signer) {
        self.variant = variant
        self.signer = signer
    }

    /// This install.
    public static let current = InstallProfile(bundle: .main)

    public init(bundle: Bundle) {
        let info = bundle.infoDictionary ?? [:]
        let provision = bundle.url(forResource: "embedded", withExtension: "mobileprovision")
            .flatMap { try? Data(contentsOf: $0) }
            .flatMap(Self.provisioningPlist)
        self.init(variant: Self.variant(pluginsDirectory: bundle.builtInPlugInsURL),
                  signer: Self.signer(info: info, provision: provision))
    }

    /// Full when the bundle carries any app extension (the widget, the share extension).
    static func variant(pluginsDirectory: URL?) -> Variant {
        guard let pluginsDirectory,
              let names = try? FileManager.default.contentsOfDirectory(atPath: pluginsDirectory.path) else { return .lite }
        return names.contains { $0.hasSuffix(".appex") } ? .full : .lite
    }

    static func signer(info: [String: Any], provision: [String: Any]?) -> Signer {
        if info["ALTDeviceID"] != nil { return .altStore }
        guard let provision else { return .unknown }
        if (provision["ProvisionsAllDevices"] as? Bool) == true { return .enterprise }
        if provision["ProvisionedDevices"] != nil { return .paid }
        return .unknown
    }

    /// The XML property list inside a `.mobileprovision` (a CMS envelope around plain XML).
    static func provisioningPlist(_ data: Data) -> [String: Any]? {
        guard let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex) else { return nil }
        let xml = data.subdata(in: start.lowerBound..<end.upperBound)
        return (try? PropertyListSerialization.propertyList(from: xml, format: nil)) as? [String: Any]
    }

    /// `bitchord_full_Enterprise_2026-12-12_16-43` (`index` > 0 adds `_part2` and so on, for the
    /// rotated file).
    public func logFileName(at date: Date, timeZone: TimeZone = .current, index: Int = 0) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd_HH-mm"
        let part = index > 0 ? "_part\(index + 1)" : ""
        return "bitchord_\(variant.rawValue)_\(signer.rawValue)_\(formatter.string(from: date))\(part).log"
    }

    /// For the log's opening line.
    public var summary: String { "\(variant.rawValue) IPA, \(signer.rawValue) signature" }
}

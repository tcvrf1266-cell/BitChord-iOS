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
        /// Xcode or the simulator, a profile that couldn't be read, or none at all: some signing
        /// services take it out of the app. Left out of the log's name and opening line, where it
        /// says nothing.
        case unknown = "Sconosciuto"
    }

    public var variant: Variant
    public var signer: Signer
    /// What the provisioning profile says, for the log's opening line: its kind, team, expiry
    /// and device count. Empty when there is none to read.
    public var profileDetails: String

    public init(variant: Variant, signer: Signer, profileDetails: String = "") {
        self.variant = variant
        self.signer = signer
        self.profileDetails = profileDetails
    }

    /// This install.
    public static let current = InstallProfile(bundle: .main)

    public init(bundle: Bundle) {
        let info = bundle.infoDictionary ?? [:]
        let provision = bundle.url(forResource: "embedded", withExtension: "mobileprovision")
            .flatMap { try? Data(contentsOf: $0) }
            .flatMap(Self.provisioningPlist)
        self.init(variant: Self.variant(pluginsDirectory: bundle.builtInPlugInsURL),
                  signer: Self.signer(info: info, provision: provision),
                  profileDetails: provision.map(Self.details) ?? "no provisioning profile in the bundle")
    }

    /// `ad hoc/development profile "iOS Team Provisioning", team X, 3 devices, expires 2027-03-01`.
    static func details(_ provision: [String: Any]) -> String {
        var parts: [String] = []
        let kind = (provision["ProvisionsAllDevices"] as? Bool) == true ? "enterprise"
            : provision["ProvisionedDevices"] != nil ? "ad hoc/development" : "distribution"
        parts.append("\(kind) profile \"\((provision["Name"] as? String) ?? "?")\"")
        if let team = provision["TeamName"] as? String { parts.append("team \(team)") }
        if let devices = provision["ProvisionedDevices"] as? [Any] { parts.append("\(devices.count) devices") }
        if let expiry = provision["ExpirationDate"] as? Date {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd"
            parts.append("expires \(formatter.string(from: expiry))")
        }
        let entitlements = provision["Entitlements"] as? [String: Any] ?? [:]
        let groups = entitlements["com.apple.security.application-groups"] as? [String] ?? []
        parts.append(groups.isEmpty ? "no app groups" : "app groups \(groups.joined(separator: ","))")
        return parts.joined(separator: ", ")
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
        // A profile that lists devices, or any other one that isn't enterprise: a paid developer
        // account (a free Apple ID comes through AltStore/SideStore, caught above). Feather with
        // a paid certificate was read as unknown before this (2026-12-12).
        return .paid
    }

    /// The XML property list inside a `.mobileprovision` (a CMS envelope around plain XML).
    static func provisioningPlist(_ data: Data) -> [String: Any]? {
        guard let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex) else { return nil }
        let xml = data.subdata(in: start.lowerBound..<end.upperBound)
        return (try? PropertyListSerialization.propertyList(from: xml, format: nil)) as? [String: Any]
    }

    /// `bitchord_full_Enterprise_2026-12-12_16-43`, or `bitchord_full_2026-12-12_16-43` when nothing
    /// says who signed it (`index` > 0 adds `_part2` and so on, for the
    /// rotated file).
    public func logFileName(at date: Date, timeZone: TimeZone = .current, index: Int = 0) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd_HH-mm"
        let part = index > 0 ? "_part\(index + 1)" : ""
        let signedBy = signer == .unknown ? "" : "_\(signer.rawValue)"
        return "bitchord_\(variant.rawValue)\(signedBy)_\(formatter.string(from: date))\(part).log"
    }

    /// For the log's opening line.
    public var summary: String {
        "\(variant.rawValue) IPA" + (signer == .unknown ? "" : ", \(signer.rawValue) signature") + (profileDetails.isEmpty ? "" : " (\(profileDetails))")
    }
}

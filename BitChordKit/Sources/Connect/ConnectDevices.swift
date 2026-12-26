import BitChordCore
import Foundation

/// A device this one has connected to before, by code or through the profile.
public struct ConnectDeviceRecord: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var platform: String
    public var form: String
    /// The pairing made by code; nil for a device of the same profile, which needs none.
    public var key: Data?
    /// The listener's answer on whether it may use this device's sources; nil until asked.
    public var sharesSources: Bool?
    /// The same for the listener's profile, which is a sign-in of theirs: a yes of its own.
    public var sharesProfile: Bool?

    public init(id: String, name: String, platform: String, form: String, key: Data? = nil, sharesSources: Bool? = nil,
                sharesProfile: Bool? = nil) {
        self.id = id
        self.name = name
        self.platform = platform
        self.form = form
        self.key = key
        self.sharesSources = sharesSources
        self.sharesProfile = sharesProfile
    }
}

/// The devices known here. In the Keychain, keys and all, and only on this device: a pairing is
/// between two devices, not between profiles.
@MainActor
public final class ConnectDeviceStore {
    static let key = "connect_devices"
    private let credentials: any CredentialStoring
    public private(set) var records: [ConnectDeviceRecord]

    public init(credentials: any CredentialStoring) {
        self.credentials = credentials
        records = (try? credentials.data(forKey: Self.key)).flatMap { try? JSONDecoder().decode([ConnectDeviceRecord].self, from: $0) } ?? []
    }

    public func record(_ id: String) -> ConnectDeviceRecord? { records.first { $0.id == id } }

    /// Remembers `hello`'s device, with the key a new pairing left or the one already held.
    func keep(_ hello: ConnectHello, key: Data?) {
        let known = record(hello.id)
        let updated = ConnectDeviceRecord(id: hello.id, name: hello.name, platform: hello.platform, form: hello.form, key: key ?? known?.key,
                                          sharesSources: known?.sharesSources, sharesProfile: known?.sharesProfile)
        guard updated != known else { return }
        records.removeAll { $0.id == hello.id }
        records.append(updated)
        save()
    }

    func rename(_ id: String, to name: String) {
        guard let index = records.firstIndex(where: { $0.id == id }), records[index].name != name, !name.isEmpty else { return }
        records[index].name = String(name.prefix(80))
        save()
    }

    func setSharesSources(_ id: String, _ shares: Bool) {
        guard let index = records.firstIndex(where: { $0.id == id }), records[index].sharesSources != shares else { return }
        records[index].sharesSources = shares
        save()
    }

    func setSharesProfile(_ id: String, _ shares: Bool) {
        guard let index = records.firstIndex(where: { $0.id == id }), records[index].sharesProfile != shares else { return }
        records[index].sharesProfile = shares
        save()
    }

    func forget(_ id: String) {
        records.removeAll { $0.id == id }
        save()
    }

    var keys: [String: Data] {
        Dictionary(records.compactMap { record in record.key.map { (record.id, $0) } }, uniquingKeysWith: { $1 })
    }

    private func save() {
        do {
            try credentials.setData(records.isEmpty ? nil : JSONEncoder().encode(records), forKey: Self.key)
        } catch {
            DebugLog.w("Connect", "the paired devices could not be saved", error: error)
        }
    }
}

/// A device announcing itself on the network.
public struct ConnectNearby: Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var platform: String
    public var form: String

    public init(id: String, name: String, platform: String, form: String) {
        self.id = id
        self.name = name
        self.platform = platform
        self.form = form
    }
}

public enum ConnectNetworkEvent: Sendable {
    /// Everything that can be reached right now, this device left out.
    case nearby([ConnectNearby])
    case incoming(any ConnectSocket)
    /// The user hasn't let the app use the local network.
    case permission(Bool)
}

/// The local network, for ``ConnectHub``: announces this device, finds the others and opens sockets.
public protocol ConnectNetwork: Sendable {
    /// Listens, announces and browses until ``stop()`` or the next start.
    func start(as identity: ConnectIdentity) -> AsyncStream<ConnectNetworkEvent>
    func dial(_ id: String) async throws -> any ConnectSocket
    func stop()
}

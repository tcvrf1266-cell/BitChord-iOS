import BitChordCore
import CryptoKit
import Foundation
import Integrations
import Replay

/// Where the profile sync keeps the shared copy: the hidden Google Drive folder in the app, a
/// dictionary in tests.
protocol ProfileRemote: Sendable {
    func isSignedIn() throws -> Bool
    func signIn(_ attempt: GoogleOAuth.Attempt, callback: URL) async throws
    func signOut() async throws
    func owner() async throws -> GoogleDriveOwner
    func list() async throws -> [GoogleDriveFile]
    func download(_ id: String) async throws -> Data
    @discardableResult
    func upload(_ data: Data, name: String, properties: [String: String], replacing id: String?) async throws -> GoogleDriveFile
    func delete(_ id: String) async throws
}

extension GoogleDriveAppFolder: ProfileRemote {}

/// How the shared copy is written: JSON with its keys sorted, compressed, named by its fingerprint.
enum ProfileCoding {
    static func pack(_ value: some Encodable) throws -> (data: Data, hash: String) {
        let json = try JSONFileStore.makeEncoder().encode(value)
        return (try (json as NSData).compressed(using: .zlib) as Data, fingerprint(json))
    }

    static func unpack<Value: Decodable>(_ type: Value.Type, from data: Data) throws -> Value {
        try JSONFileStore.makeDecoder().decode(type, from: (data as NSData).decompressed(using: .zlib) as Data)
    }

    static func fingerprint(_ data: Data) -> String {
        SHA256.hash(data: data).prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}

/// The listening half of the profile sync: one file per device and month, moved whole (what goes
/// where is `ReplayDevicePlan`'s decision). Runs off the main thread: a month is up to a few
/// hundred kilobytes to encode.
struct ProfileMonths: Sendable {
    static let kind = "month"

    let stats: ReplayListeningStats
    /// What is known about each month without reading it again. Losing it costs a re-read.
    let records: JSONFileStore
    private static let recordsFile = "months.json"

    struct Record: Codable, Hashable, Sendable {
        /// The file's modification date when this was measured; nil for another device's month.
        var stamp: Double?
        var ms: Int64
        var hash: String
        /// Whether the shared copy has it as it is here.
        var shared: Bool
    }

    struct Moved: Sendable {
        var sent = 0
        var fetched = 0
    }

    func sync(_ remote: any ProfileRemote, files: [GoogleDriveFile], device: String, oldest: String) async throws -> Moved {
        var known = loadRecords()
        var there: [ReplayListeningStats.Shard: (month: ReplaySharedMonth, id: String)] = [:]
        var extras: [String] = []
        for file in files where file.properties["kind"] == Self.kind {
            guard let device = file.properties["device"], let month = file.properties["month"], let hash = file.properties["hash"],
                  let ms = file.properties["ms"].flatMap(Int64.init) else { continue }
            let shard = ReplayListeningStats.Shard(device: device, month: month)
            // Twice when an upload went through and its answer was lost.
            if let twin = there[shard] {
                extras.append(twin.month.ms >= ms ? file.id : twin.id)
                if twin.month.ms >= ms { continue }
            }
            there[shard] = (ReplaySharedMonth(shard: shard, ms: ms, hash: hash), file.id)
        }

        let own = try measureOwn(device: device, known: &known)
        let held = measureHeld(known: &known)
        let plan = ReplayDevicePlan(device: device, own: own, held: held, shared: there.values.map(\.month), oldest: oldest)
        saveRecords(known)

        var moved = Moved()
        // The latest months first: they are what the page opens on.
        for shard in plan.recover.sorted(by: { $0.month > $1.month }) {
            guard let id = there[shard]?.id else { continue }
            stats.raiseOwn(to: try ProfileCoding.unpack(ReplayStoredBucket.self, from: try await remote.download(id)))
            moved.fetched += 1
        }
        for shard in plan.fetch.sorted(by: { $0.month > $1.month }) {
            guard let (month, id) = there[shard] else { continue }
            let bucket = try ProfileCoding.unpack(ReplayStoredBucket.self, from: try await remote.download(id))
            try stats.setOther(shard, bucket)
            known[Self.name(shard)] = Record(stamp: nil, ms: month.ms, hash: month.hash, shared: true)
            saveRecords(known)
            moved.fetched += 1
        }
        for shard in plan.send.union(plan.recover).sorted(by: { $0.month > $1.month }) {
            let stamp = shard.device == device ? stats.ownMonths()[shard.month]?.timeIntervalSince1970 : nil
            guard let bucket = shard.device == device ? stats.ownBucket(shard.month) : stats.otherBucket(shard)?.inFixedOrder() else { continue }
            let packed = try ProfileCoding.pack(bucket)
            let properties = ["kind": Self.kind, "device": shard.device, "month": shard.month,
                              "ms": String(bucket.totalMs), "hash": packed.hash]
            try await remote.upload(packed.data, name: Self.name(shard), properties: properties, replacing: there[shard]?.id)
            known[Self.name(shard)] = Record(stamp: stamp, ms: bucket.totalMs, hash: packed.hash, shared: true)
            saveRecords(known)
            moved.sent += 1
        }
        for id in extras { try await remote.delete(id) }
        return moved
    }

    /// Clears what belongs to the profile being left, before this device joins another's: the
    /// other devices' months, and this device's own that the old profile already has. A month it
    /// doesn't have yet stays, filed under the old device name.
    func leave(device: String) throws {
        let known = loadRecords()
        let settled = Set(stats.ownMonths().compactMap { month, date -> String? in
            let name = Self.name(.init(device: device, month: month))
            guard let record = known[name], record.shared, record.stamp == date.timeIntervalSince1970 else { return nil }
            return name
        })
        for shard in stats.otherShards() where known[Self.name(shard)]?.shared == true { try stats.removeOther(shard) }
        try stats.handOwnMonths(to: device)
        for shard in stats.otherShards() where settled.contains(Self.name(shard)) { try stats.removeOther(shard) }
        forget()
    }

    func forget() { try? records.remove(Self.recordsFile) }

    // MARK: Measuring

    private func measureOwn(device: String, known: inout [String: Record]) throws -> [ReplaySharedMonth] {
        try stats.ownMonths().compactMap { month, date in
            let shard = ReplayListeningStats.Shard(device: device, month: month)
            let stamp = date.timeIntervalSince1970
            if let record = known[Self.name(shard)], record.stamp == stamp {
                return ReplaySharedMonth(shard: shard, ms: record.ms, hash: record.hash)
            }
            guard let bucket = stats.ownBucket(month) else { return nil }
            let hash = try ProfileCoding.pack(bucket).hash
            known[Self.name(shard)] = Record(stamp: stamp, ms: bucket.totalMs, hash: hash, shared: false)
            return ReplaySharedMonth(shard: shard, ms: bucket.totalMs, hash: hash)
        }
    }

    private func measureHeld(known: inout [String: Record]) -> [ReplaySharedMonth] {
        stats.otherShards().compactMap { shard in
            if let record = known[Self.name(shard)], record.stamp == nil {
                return ReplaySharedMonth(shard: shard, ms: record.ms, hash: record.hash)
            }
            guard let bucket = stats.otherBucket(shard), let hash = try? ProfileCoding.pack(bucket.inFixedOrder()).hash else { return nil }
            known[Self.name(shard)] = Record(stamp: nil, ms: bucket.totalMs, hash: hash, shared: false)
            return ReplaySharedMonth(shard: shard, ms: bucket.totalMs, hash: hash)
        }
    }

    private static func name(_ shard: ReplayListeningStats.Shard) -> String { "\(shard.device)_\(shard.month)" }

    private func loadRecords() -> [String: Record] {
        (try? records.load([String: Record].self, from: Self.recordsFile)) ?? [:]
    }

    private func saveRecords(_ value: [String: Record]) {
        try? records.save(value, to: Self.recordsFile)
    }
}

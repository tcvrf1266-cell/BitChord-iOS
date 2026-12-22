import Foundation

// Which months of listening travel between the listener's devices, and what two copies of the same
// month come to. Pure: the profile sync moves the bytes.
//
// A device writes its own months and nobody else's, so there is normally nothing to reconcile: the
// larger copy is the later one. The exceptions (an app restored from an older device backup, a
// month whose file was lost) are settled day by day in `raised(to:)`, which can be applied any
// number of times without counting anything twice.

/// A month as it sits in the shared copy, known without downloading it.
public struct ReplaySharedMonth: Hashable, Sendable {
    public var shard: ReplayListeningStats.Shard
    public var ms: Int64
    public var hash: String

    public init(shard: ReplayListeningStats.Shard, ms: Int64, hash: String) {
        self.shard = shard
        self.ms = ms
        self.hash = hash
    }
}

/// What one sync has to move.
public struct ReplayDevicePlan: Hashable, Sendable {
    /// Months to send: this device's own, and another's when the shared copy lost it.
    public var send: Set<ReplayListeningStats.Shard> = []
    /// Other devices' months to fetch.
    public var fetch: Set<ReplayListeningStats.Shard> = []
    /// This device's months whose shared copy holds more than the file here: fetched, folded in
    /// with ``ReplayStoredBucket/raised(to:)`` and sent back.
    public var recover: Set<ReplayListeningStats.Shard> = []

    public var isEmpty: Bool { send.isEmpty && fetch.isEmpty && recover.isEmpty }

    /// - Parameters:
    ///   - device: this device.
    ///   - own: the months played here.
    ///   - held: the other devices' months already here.
    ///   - shared: everything in the shared copy.
    ///   - oldest: months before this key are left where they are.
    public init(device: String, own: [ReplaySharedMonth], held: [ReplaySharedMonth], shared: [ReplaySharedMonth], oldest: String) {
        let remote = Dictionary(shared.map { ($0.shard, $0) }, uniquingKeysWith: { $0.ms >= $1.ms ? $0 : $1 })
        var known = Set<ReplayListeningStats.Shard>()
        for month in own where month.shard.month >= oldest {
            known.insert(month.shard)
            guard let there = remote[month.shard] else { send.insert(month.shard); continue }
            if there.hash == month.hash { continue }
            if there.ms > month.ms { recover.insert(month.shard) } else { send.insert(month.shard) }
        }
        for month in held where month.shard.month >= oldest {
            known.insert(month.shard)
            guard let there = remote[month.shard] else { send.insert(month.shard); continue }
            if there.hash == month.hash { continue }
            if there.ms < month.ms { send.insert(month.shard) } else { fetch.insert(month.shard) }
        }
        for (shard, _) in remote where !known.contains(shard) && shard.month >= oldest {
            if shard.device == device { recover.insert(shard) } else { fetch.insert(shard) }
        }
    }
}

extension ReplayStoredBucket {
    /// Two copies of the *same device's* month as one: for each day, the fuller of the two. Never
    /// for two devices, whose plays add up instead.
    public func raised(to other: ReplayStoredBucket) -> ReplayStoredBucket {
        guard other.month == month else { return self }
        var out = self
        var tracks = Dictionary(self.tracks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for theirs in other.tracks {
            guard var mine = tracks[theirs.id] else { tracks[theirs.id] = theirs; continue }
            (mine.ms, mine.plays, mine.days) = Self.raise((mine.ms, mine.plays, mine.days), to: (theirs.ms, theirs.plays, theirs.days))
            mine.last = max(mine.last, theirs.last)
            mine.album = mine.album ?? theirs.album
            mine.albumId = mine.albumId ?? theirs.albumId
            mine.artistId = mine.artistId ?? theirs.artistId
            mine.art = mine.art ?? theirs.art
            tracks[theirs.id] = mine
        }
        out.tracks = Array(tracks.values)
        out.artists = Self.raise(artists, to: other.artists) { $0.name.lowercased() }
        out.albums = Self.raise(albums, to: other.albums) { replayAlbumKey(name: $0.name, artist: $0.sub ?? "") }
        out.hours = (0..<24).map { hour in
            max(hour < hours.count ? hours[hour] : 0, hour < other.hours.count ? other.hours[hour] : 0)
        }
        out.days = days.merging(other.days) { max($0, $1) }
        return out.inFixedOrder()
    }

    private typealias Totals = (ms: Int64, plays: Int, days: [String: ReplayDayStats])

    /// Day by day, plus whatever the totals hold that no day accounts for (months recorded before
    /// entries kept their days).
    private static func raise(_ mine: Totals, to theirs: Totals) -> Totals {
        let days = mine.days.merging(theirs.days) { a, b in ReplayDayStats(ms: max(a.ms, b.ms), plays: max(a.plays, b.plays)) }
        func undated(_ totals: Totals) -> (ms: Int64, plays: Int) {
            (max(totals.ms - totals.days.values.reduce(0) { $0 + $1.ms }, 0),
             max(totals.plays - totals.days.values.reduce(0) { $0 + $1.plays }, 0))
        }
        let a = undated(mine), b = undated(theirs)
        return (days.values.reduce(0) { $0 + $1.ms } + max(a.ms, b.ms),
                days.values.reduce(0) { $0 + $1.plays } + max(a.plays, b.plays), days)
    }

    private static func raise(_ mine: [ReplayNameEntry], to theirs: [ReplayNameEntry], key: (ReplayNameEntry) -> String) -> [ReplayNameEntry] {
        var rows = Dictionary(mine.map { (key($0), $0) }, uniquingKeysWith: { first, _ in first })
        for entry in theirs {
            guard var row = rows[key(entry)] else { rows[key(entry)] = entry; continue }
            (row.ms, row.plays, row.days) = raise((row.ms, row.plays, row.days), to: (entry.ms, entry.plays, entry.days))
            row.art = row.art ?? entry.art
            row.id = row.id ?? entry.id
            rows[key(entry)] = row
        }
        return Array(rows.values)
    }
}

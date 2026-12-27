import Foundation

/// What YouTube changes now and then, read from `remote/youtube.json` in the app's repository, so
/// that a change doesn't need a new version of the app.
///
/// It only ever adds to what the app carries: a value that is missing or makes no sense leaves the
/// built-in one. The copy in use is the one saved before launch, so nothing changes under a song.
public struct RemoteValues: Sendable, Equatable {
    /// One of YouTube's identities a song is asked as, by `StreamClientProfile.id`.
    public struct StreamClient: Sendable, Equatable {
        public var id: String
        /// Digits and dots; nil keeps the built-in version.
        public var version: String?

        public init(id: String, version: String? = nil) {
            self.id = id
            self.version = version
        }
    }

    /// YouTube Music's id (`params`) of a mood, by the mood's English name.
    public var moods: [String: String] = [:]
    /// The order to ask YouTube in. Empty: the built-in one.
    public var streamClients: [StreamClient] = []

    public init(moods: [String: String] = [:], streamClients: [StreamClient] = []) {
        self.moods = moods
        self.streamClients = streamClients
    }

    /// The shape of file this app understands. A file that has to change shape takes the next number.
    static let format = 1
    static let maxBytes = 16 * 1024

    /// Nil when the file isn't one this app can read. A single value that makes no sense is left out.
    public init?(_ data: Data) {
        guard data.count <= Self.maxBytes,
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              root["format"] as? Int == Self.format else { return nil }
        moods = (root["moods"] as? [String: Any] ?? [:]).compactMapValues { value in
            (value as? String).flatMap { $0.wholeMatch(of: #/[A-Za-z0-9_=%-]{8,80}/#) == nil ? nil : $0 }
        }
        streamClients = (root["streamClients"] as? [[String: Any]] ?? []).compactMap { entry in
            guard let id = entry["id"] as? String else { return nil }
            let version = entry["version"] as? String
            return StreamClient(id: id, version: version.flatMap { $0.wholeMatch(of: #/[0-9]+(\.[0-9]+){1,4}/#) == nil ? nil : $0 })
        }
    }

    /// The values this launch works with.
    public static let atLaunch = RemoteValuesStore.shared.saved() ?? RemoteValues()
}

/// Fetches ``RemoteValues`` and keeps the last good copy for the next launch.
public final class RemoteValuesStore: @unchecked Sendable {
    public static let shared = RemoteValuesStore()

    static let url = URL(string: "https://raw.githubusercontent.com/tcvrf1266-cell/BitChord-iOS/main/remote/youtube.json")!
    static let maxAge: TimeInterval = 6 * 3600
    static let dataKey = "remoteValues.json"
    static let dateKey = "remoteValues.fetchedAt"
    static let buildKey = "remoteValues.build"

    private let defaults: UserDefaults
    private let session: URLSession
    /// A copy fetched by another build is dropped: this one may carry newer values.
    private let build: String
    private let now: @Sendable () -> Date

    public init(
        defaults: UserDefaults = .standard, session: URLSession = BitChordHTTP.session,
        build: String? = nil, now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.defaults = defaults
        self.session = session
        self.build = build ?? TrackLog.buildDescription()
        self.now = now
    }

    public func saved() -> RemoteValues? {
        guard defaults.string(forKey: Self.buildKey) == build else { return nil }
        return defaults.data(forKey: Self.dataKey).flatMap(RemoteValues.init)
    }

    /// Asks for the file unless the saved copy is recent. An answer that can't be read leaves the
    /// saved copy as it is.
    public func refresh() async {
        if saved() != nil, let date = defaults.object(forKey: Self.dateKey) as? Date,
           (0..<Self.maxAge).contains(now().timeIntervalSince(date)) { return }
        guard let (data, response) = try? await session.data(from: Self.url),
              (response as? HTTPURLResponse)?.statusCode == 200, RemoteValues(data) != nil else {
            DebugLog.w("RemoteValues", "youtube.json not read; the values in use stay")
            return
        }
        defaults.set(data, forKey: Self.dataKey)
        defaults.set(now(), forKey: Self.dateKey)
        defaults.set(build, forKey: Self.buildKey)
    }
}

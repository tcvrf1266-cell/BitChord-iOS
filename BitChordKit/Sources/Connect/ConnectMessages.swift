import Foundation

// BitChord Connect, protocol 1: one device plays, another is its remote. Field for field what
// Android's connect/ConnectProtocol.kt and BitChord-PC's shared/src/connect/protocol.ts send, so an
// iPhone, an Android phone, the TV app and the desktop app all understand each other.
//
// Handshake (text frames, in the clear):
//   1. dialler → hello; listener → hello, saying whether it knows the dialler.
//   2. Known: each sends a sealed ready.
//   3. New: both send pair (a public key) and show a six-digit code; the listener's user accepts,
//      and the listener's sealed ready tells the dialler to keep the key.
// Session (binary frames, sealed by ConnectChannel): the device playing sends state and queue; the
// other mirrors them and sends control. load hands the music over.

public enum ConnectProtocol {
    public static let version = 1
    public static let serviceType = "_bitchord._tcp"
    public static let defaultPort: UInt16 = 47_231
    public static let path = "/connect"
    /// Tracks sent ahead of the playing one, and behind it so "previous" has somewhere to go.
    public static let queueAhead = 150
    public static let queueBehind = 20
    public static let maxFrameBytes = 2 * 1_024 * 1_024
    /// How long a new device waits for its code to be accepted.
    public static let pairingSeconds: TimeInterval = 90

    /// ``ConnectHello/features``: the add-ons this device lists are for the other to play from.
    public static let sourcesFeature = "sources"
    /// ``ConnectHello/features``: this device takes a ``ConnectQueue`` from its remote while it plays.
    public static let queueFeature = "queue"

    /// ``ConnectHello/features``: this device gives its sign-in to the shared profile to one that asks
    /// (``ConnectMessage/profileRequest(asked:)``), once its listener has said yes.
    public static let profileFeature = "profile"

    /// A YouTube video id: the only kind of track another device can open by itself.
    public static func isPortable(_ id: String) -> Bool {
        id.utf8.count == 11 && id.utf8.allSatisfy {
            ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x41 && $0 <= 0x5A) || ($0 >= 0x61 && $0 <= 0x7A) || $0 == 0x2D || $0 == 0x5F
        }
    }

    public static func encode(_ message: ConnectMessage) throws -> Data {
        try JSONEncoder().encode(message)
    }

    /// Nil for a frame this build can't read; an unknown kind decodes as ``ConnectMessage/unknown(_:)``.
    public static func decode(_ data: Data) -> ConnectMessage? {
        try? JSONDecoder().decode(ConnectMessage.self, from: data)
    }
}

public struct ConnectHello: Codable, Equatable, Sendable {
    public var v: Int
    public var id: String
    public var name: String
    /// ios, android, windows, macos, linux.
    public var platform: String
    /// phone, tablet, tv, laptop, desktop.
    public var form: String
    public var app: String
    /// Base64, 16 bytes.
    public var nonce: String
    /// Listener only: it holds a key for the dialler.
    public var known: Bool?
    /// Proof of holding the profile's own secret (``ConnectCrypto/accountProof(secret:role:id:nonces:)``),
    /// so a listener's own devices need no code. Other apps ignore it.
    public var account: String?
    public var features: [String]?
    /// Listener only: its user just picked the dialler, which it doesn't know, and waits for it to ask
    /// to pair. Only the dialler can: a computer calls and never listens. It asks its own user first.
    public var invites: Bool?

    public init(v: Int = ConnectProtocol.version, id: String, name: String, platform: String, form: String, app: String = "",
                nonce: String, known: Bool? = nil, account: String? = nil, features: [String]? = nil, invites: Bool? = nil) {
        self.v = v
        self.id = id
        self.name = name
        self.platform = platform
        self.form = form
        self.app = app
        self.nonce = nonce
        self.known = known
        self.account = account
        self.features = features
        self.invites = invites
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        v = try c.decode(Int.self, forKey: .v)
        id = try c.decode(String.self, forKey: .id)
        name = String((try c.decode(String.self, forKey: .name)).prefix(80))
        platform = c.lenient(String.self, .platform) ?? ""
        form = c.lenient(String.self, .form) ?? ""
        app = c.lenient(String.self, .app) ?? ""
        nonce = try c.decode(String.self, forKey: .nonce)
        known = c.lenient(Bool.self, .known)
        account = c.lenient(String.self, .account)
        features = c.lenient([String].self, .features)
        invites = c.lenient(Bool.self, .invites)
    }

    /// An unpatched Android device plays on with the queue it was given and ignores later edits.
    public var followsQueue: Bool { platform != "android" || features?.contains(ConnectProtocol.queueFeature) == true }
    public var isComputer: Bool { ["windows", "macos", "linux"].contains(platform) }
}

public struct ConnectTrack: Codable, Equatable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var artist: String
    public var artistId: String?
    public var album: String?
    public var albumId: String?
    public var durationMs: Int64?
    public var thumbnail: String?
    public var explicit: Bool
    public var video: Bool
    /// Which part of the queue it stands in (``QueueTier``), left out for the album or playlist
    /// itself. Ours: other apps ignore it.
    public var tier: String?

    public init(id: String, title: String, artist: String = "", artistId: String? = nil, album: String? = nil, albumId: String? = nil,
                durationMs: Int64? = nil, thumbnail: String? = nil, explicit: Bool = false, video: Bool = false, tier: String? = nil) {
        self.id = id
        self.title = title
        self.artist = artist
        self.artistId = artistId
        self.album = album
        self.albumId = albumId
        self.durationMs = durationMs
        self.thumbnail = thumbnail
        self.explicit = explicit
        self.video = video
        self.tier = tier
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = c.lenient(String.self, .title) ?? ""
        artist = c.lenient(String.self, .artist) ?? ""
        artistId = c.lenient(String.self, .artistId)
        album = c.lenient(String.self, .album)
        albumId = c.lenient(String.self, .albumId)
        durationMs = c.milliseconds(.durationMs)
        thumbnail = c.lenient(String.self, .thumbnail)
        explicit = c.lenient(Bool.self, .explicit) ?? false
        video = c.lenient(Bool.self, .video) ?? false
        tier = c.lenient(String.self, .tier)
    }
}

public enum ConnectRepeat: String, Codable, Sendable {
    case off, all, one
}

public struct ConnectState: Codable, Equatable, Sendable {
    /// Something is loaded and this device is the one playing it.
    public var active: Bool
    public var playing: Bool
    public var buffering: Bool
    /// It played the last track and stopped.
    public var ended: Bool
    public var track: ConnectTrack?
    /// As of the moment the frame was sent.
    public var positionMs: Int64
    public var durationMs: Int64
    /// 0…1.
    public var volume: Double
    public var `repeat`: String
    public var shuffle: Bool
    /// How fast the track's clock runs (Automix tempo-matching, playback speed).
    public var rate: Double

    public init(active: Bool, playing: Bool, buffering: Bool = false, ended: Bool = false, track: ConnectTrack? = nil,
                positionMs: Int64 = 0, durationMs: Int64 = 0, volume: Double = 1, repeat mode: ConnectRepeat = .off,
                shuffle: Bool = false, rate: Double = 1) {
        self.active = active
        self.playing = playing
        self.buffering = buffering
        self.ended = ended
        self.track = track
        self.positionMs = positionMs
        self.durationMs = durationMs
        self.volume = volume
        self.repeat = mode.rawValue
        self.shuffle = shuffle
        self.rate = rate
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        active = c.lenient(Bool.self, .active) ?? false
        playing = c.lenient(Bool.self, .playing) ?? false
        buffering = c.lenient(Bool.self, .buffering) ?? false
        ended = c.lenient(Bool.self, .ended) ?? false
        track = c.lenient(ConnectTrack.self, .track)
        positionMs = max(c.milliseconds(.positionMs) ?? 0, 0)
        durationMs = max(c.milliseconds(.durationMs) ?? 0, 0)
        volume = c.fraction(.volume) ?? 1
        `repeat` = c.lenient(String.self, .repeat) ?? "off"
        shuffle = c.lenient(Bool.self, .shuffle) ?? false
        let speed = c.lenient(Double.self, .rate) ?? 1
        rate = speed.isFinite ? min(max(speed, 0.1), 4) : 1
    }

    public var repeatMode: ConnectRepeat { ConnectRepeat(rawValue: `repeat`) ?? .off }

    /// The playhead `elapsed` seconds after the report, run on at its own rate.
    public func positionMs(after elapsed: TimeInterval) -> Int64 {
        guard playing, !buffering, elapsed > 0 else { return positionMs }
        let ran = positionMs + Int64(min(elapsed, 86_400) * 1_000 * rate)
        return durationMs > 0 ? min(ran, durationMs) : ran
    }
}

public struct ConnectQueue: Codable, Equatable, Sendable {
    /// A window of the queue: ``index`` is the playing track's place in it.
    public var tracks: [ConnectTrack]
    public var index: Int

    public init(tracks: [ConnectTrack], index: Int) {
        self.tracks = tracks
        self.index = index
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tracks = c.tracks(.tracks)
        index = c.lenient(Int.self, .index) ?? 0
    }

    public var current: ConnectTrack? { tracks.indices.contains(index) ? tracks[index] : nil }
    public var upcoming: ArraySlice<ConnectTrack> { tracks.indices.contains(index) ? tracks[(index + 1)...] : [] }
}

/// "Play this here": the sender stops being the speaker and becomes the remote.
public struct ConnectLoad: Codable, Equatable, Sendable {
    public var tracks: [ConnectTrack]
    public var index: Int
    public var positionMs: Int64
    public var playing: Bool
    public var `repeat`: String
    public var shuffle: Bool

    public init(tracks: [ConnectTrack], index: Int, positionMs: Int64, playing: Bool, repeat mode: ConnectRepeat = .off, shuffle: Bool = false) {
        self.tracks = tracks
        self.index = index
        self.positionMs = positionMs
        self.playing = playing
        self.repeat = mode.rawValue
        self.shuffle = shuffle
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tracks = c.tracks(.tracks)
        index = c.lenient(Int.self, .index) ?? 0
        positionMs = max(c.milliseconds(.positionMs) ?? 0, 0)
        playing = c.lenient(Bool.self, .playing) ?? true
        `repeat` = c.lenient(String.self, .repeat) ?? "off"
        shuffle = c.lenient(Bool.self, .shuffle) ?? false
    }

    public var repeatMode: ConnectRepeat { ConnectRepeat(rawValue: `repeat`) ?? .off }
}

public struct ConnectControl: Codable, Equatable, Sendable {
    /// play, pause, seek, next, previous, jump, volume, repeat, shuffle, autoplay, stop; sync asks
    /// for a state and a queue and changes nothing. One a device doesn't know is ignored.
    public var action: String
    public var positionMs: Int64?
    /// jump: the track to move to, as the last queue listed it, and its place there.
    public var id: String?
    public var index: Int?
    public var volume: Double?
    public var `repeat`: String?
    public var shuffle: Bool?
    public var autoplay: Bool?

    public init(_ action: String, positionMs: Int64? = nil, id: String? = nil, index: Int? = nil, volume: Double? = nil,
                repeat mode: ConnectRepeat? = nil, shuffle: Bool? = nil, autoplay: Bool? = nil) {
        self.action = action
        self.positionMs = positionMs
        self.id = id
        self.index = index
        self.volume = volume
        self.repeat = mode?.rawValue
        self.shuffle = shuffle
        self.autoplay = autoplay
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        action = try c.decode(String.self, forKey: .action)
        positionMs = c.milliseconds(.positionMs)
        id = c.lenient(String.self, .id)
        index = c.lenient(Int.self, .index)
        volume = c.fraction(.volume)
        `repeat` = c.lenient(String.self, .repeat)
        shuffle = c.lenient(Bool.self, .shuffle)
        autoplay = c.lenient(Bool.self, .autoplay)
    }
}

public struct ConnectAddon: Codable, Equatable, Sendable {
    /// Can carry its user's token: only ever sent sealed.
    public var url: String
    public var name: String
    public var kind: String?
    /// Which of its qualities the listener chose, where it isn't the best it has. Ours.
    public var quality: String?

    public init(url: String, name: String, kind: String? = "addon", quality: String? = nil) {
        self.url = url
        self.name = name
        self.kind = kind
        self.quality = quality
    }
}

/// A computer asking for a track's lyrics, so only one device looks them up.
public struct ConnectLyricsRequest: Codable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var artist: String
    public var durationMs: Int64
    public var album: String?

    public init(id: String, title: String, artist: String, durationMs: Int64, album: String? = nil) {
        self.id = id
        self.title = title
        self.artist = artist
        self.durationMs = durationMs
        self.album = album
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = c.lenient(String.self, .title) ?? ""
        artist = c.lenient(String.self, .artist) ?? ""
        durationMs = c.milliseconds(.durationMs) ?? 0
        album = c.lenient(String.self, .album)
    }
}

public struct ConnectLyrics: Codable, Equatable, Sendable {
    public struct Syllable: Codable, Equatable, Sendable {
        public var startMs: Int
        public var endMs: Int
        public var startChar: Int
        public var endChar: Int

        public init(startMs: Int, endMs: Int, startChar: Int, endChar: Int) {
            self.startMs = startMs
            self.endMs = endMs
            self.startChar = startChar
            self.endChar = endChar
        }
    }

    public struct Word: Codable, Equatable, Sendable {
        public var startMs: Int
        public var endMs: Int
        public var text: String
        public var syllables: [Syllable]

        public init(startMs: Int, endMs: Int, text: String, syllables: [Syllable] = []) {
            self.startMs = startMs
            self.endMs = endMs
            self.text = text
            self.syllables = syllables
        }
    }

    public struct Line: Codable, Equatable, Sendable {
        public var timeMs: Int
        public var text: String
        public var words: [Word]
        public var sungUntilMs: Int?
        /// The backing vocal under the line: none or one.
        private var backing: [Line]
        /// start or end.
        public var alignment: String

        public var background: Line? { backing.first }

        public init(timeMs: Int, text: String, words: [Word] = [], sungUntilMs: Int? = nil, background: Line? = nil, alignment: String = "start") {
            self.timeMs = timeMs
            self.text = text
            self.words = words
            self.sungUntilMs = sungUntilMs
            backing = background.map { [$0] } ?? []
            self.alignment = alignment
        }

        private enum CodingKeys: String, CodingKey { case timeMs, text, words, sungUntilMs, background, alignment }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            timeMs = try c.decode(Int.self, forKey: .timeMs)
            text = c.lenient(String.self, .text) ?? ""
            words = c.lenient([Word].self, .words) ?? []
            sungUntilMs = c.lenient(Int.self, .sungUntilMs)
            backing = c.lenient(Line.self, .background).map { [$0] } ?? []
            alignment = c.lenient(String.self, .alignment) ?? "start"
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(timeMs, forKey: .timeMs)
            try c.encode(text, forKey: .text)
            try c.encode(words, forKey: .words)
            try c.encodeIfPresent(sungUntilMs, forKey: .sungUntilMs)
            try c.encodeIfPresent(backing.first, forKey: .background)
            try c.encode(alignment, forKey: .alignment)
        }
    }

    public var id: String
    /// False is "none anywhere": the computer doesn't look again.
    public var found: Bool
    public var source: String?
    public var label: String?
    public var lines: [Line]

    public init(id: String, found: Bool, source: String? = nil, label: String? = nil, lines: [Line] = []) {
        self.id = id
        self.found = found
        self.source = source
        self.label = label
        self.lines = lines
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        found = c.lenient(Bool.self, .found) ?? false
        source = c.lenient(String.self, .source)
        label = c.lenient(String.self, .label)
        lines = c.lenient([Line].self, .lines) ?? []
    }
}

/// The sign-in to the listener's shared profile, for a television or a computer: Google keeps the
/// app's hidden folder from the sign-in made for screens without a browser.
public struct ConnectProfileGrant: Codable, Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public var client: String
    /// Opens the whole profile: only ever sent sealed, and never written in the log.
    public var token: String

    public init(client: String, token: String) {
        self.client = client
        self.token = token
    }

    public var description: String { "a profile sign-in" }
    public var debugDescription: String { description }
}

public enum ConnectProfileAnswer: Equatable, Sendable {
    case given(ConnectProfileGrant)
    /// The listener is being asked, on this device's screen.
    case asking
    case declined
    /// This device has no profile to share.
    case unavailable
    /// Given before, and taken back: the other device signs out of it.
    case withdrawn

    var word: String {
        switch self {
        case .given: "given"
        case .asking: "asking"
        case .declined: "declined"
        case .unavailable: "unavailable"
        case .withdrawn: "withdrawn"
        }
    }
}

public enum ConnectMessage: Equatable, Sendable {
    case hello(ConnectHello)
    /// Base64 X9.62 uncompressed P-256 point.
    case pair(publicKey: String)
    case ready(name: String?)
    /// declined, busy, version, unplayable, unpaired.
    case error(code: String, message: String? = nil)
    case ping(Int64)
    case pong(Int64)
    case state(ConnectState)
    case queue(ConnectQueue)
    case load(ConnectLoad)
    case control(ConnectControl)
    /// The sender took the music back; the receiver stops being the speaker.
    case release(stop: Bool)
    case device(name: String)
    case addonsRequest
    case addons([ConnectAddon])
    /// `asked`: by the listener just now, rather than by the device when it connected.
    case profileRequest(asked: Bool)
    case profile(ConnectProfileAnswer)
    /// A song liked or unliked on the other device, which has already told YouTube.
    case favorite(id: String, liked: Bool)
    case lyricsRequest(ConnectLyricsRequest)
    case lyrics(ConnectLyrics)
    /// A newer app's message.
    case unknown(String)
}

extension ConnectMessage: Codable {
    private enum Key: String, CodingKey {
        case t, pub, name, code, message, at, stop, addons, id, liked, asked, answer
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        let kind = try c.decode(String.self, forKey: .t)
        switch kind {
        case "hello": self = .hello(try ConnectHello(from: decoder))
        case "pair": self = .pair(publicKey: try c.decode(String.self, forKey: .pub))
        case "ready": self = .ready(name: c.lenient(String.self, .name))
        case "error": self = .error(code: c.lenient(String.self, .code) ?? "", message: c.lenient(String.self, .message))
        case "ping": self = .ping(c.milliseconds(.at) ?? 0)
        case "pong": self = .pong(c.milliseconds(.at) ?? 0)
        case "state": self = .state(try ConnectState(from: decoder))
        case "queue": self = .queue(try ConnectQueue(from: decoder))
        case "load": self = .load(try ConnectLoad(from: decoder))
        case "control": self = .control(try ConnectControl(from: decoder))
        case "release": self = .release(stop: c.lenient(Bool.self, .stop) ?? true)
        case "device": self = .device(name: String((try c.decode(String.self, forKey: .name)).prefix(80)))
        case "addonsRequest": self = .addonsRequest
        case "addons": self = .addons(c.lenient([ConnectAddon].self, .addons) ?? [])
        case "profileRequest": self = .profileRequest(asked: c.lenient(Bool.self, .asked) ?? false)
        case "profile":
            switch c.lenient(String.self, .answer) {
            case "given": self = .profile(.given(try ConnectProfileGrant(from: decoder)))
            case "asking": self = .profile(.asking)
            case "declined": self = .profile(.declined)
            case "withdrawn": self = .profile(.withdrawn)
            default: self = .profile(.unavailable)
            }
        case "favorite": self = .favorite(id: try c.decode(String.self, forKey: .id), liked: c.lenient(Bool.self, .liked) ?? false)
        case "lyricsRequest": self = .lyricsRequest(try ConnectLyricsRequest(from: decoder))
        case "lyrics": self = .lyrics(try ConnectLyrics(from: decoder))
        default: self = .unknown(kind)
        }
    }

    public var kind: String {
        switch self {
        case .hello: "hello"
        case .pair: "pair"
        case .ready: "ready"
        case .error: "error"
        case .ping: "ping"
        case .pong: "pong"
        case .state: "state"
        case .queue: "queue"
        case .load: "load"
        case .control: "control"
        case .release: "release"
        case .device: "device"
        case .addonsRequest: "addonsRequest"
        case .addons: "addons"
        case .profileRequest: "profileRequest"
        case .profile: "profile"
        case .favorite: "favorite"
        case .lyricsRequest: "lyricsRequest"
        case .lyrics: "lyrics"
        case .unknown(let kind): kind
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        try c.encode(kind, forKey: .t)
        switch self {
        case .hello(let hello): try hello.encode(to: encoder)
        case .pair(let key): try c.encode(key, forKey: .pub)
        case .ready(let name): try c.encodeIfPresent(name, forKey: .name)
        case .error(let code, let message):
            try c.encode(code, forKey: .code)
            try c.encodeIfPresent(message, forKey: .message)
        case .ping(let at), .pong(let at): try c.encode(at, forKey: .at)
        case .state(let state): try state.encode(to: encoder)
        case .queue(let queue): try queue.encode(to: encoder)
        case .load(let load): try load.encode(to: encoder)
        case .control(let control): try control.encode(to: encoder)
        case .release(let stop): try c.encode(stop, forKey: .stop)
        case .device(let name): try c.encode(name, forKey: .name)
        case .addonsRequest, .unknown: break
        case .addons(let addons): try c.encode(addons, forKey: .addons)
        case .profileRequest(let asked): try c.encode(asked, forKey: .asked)
        case .profile(let answer):
            try c.encode(answer.word, forKey: .answer)
            if case .given(let grant) = answer { try grant.encode(to: encoder) }
        case .favorite(let id, let liked):
            try c.encode(id, forKey: .id)
            try c.encode(liked, forKey: .liked)
        case .lyricsRequest(let request): try request.encode(to: encoder)
        case .lyrics(let lyrics): try lyrics.encode(to: encoder)
        }
    }
}

// MARK: - Lenient decoding

private extension KeyedDecodingContainer {
    /// Nil for a key that is missing, null or of another type: a newer app's field never costs the frame.
    func lenient<Value: Decodable>(_ type: Value.Type, _ key: Key) -> Value? {
        (try? decodeIfPresent(type, forKey: key)) ?? nil
    }

    /// Another device sets these, and the desktop's are doubles: anything out of range is clamped
    /// rather than trapping.
    func milliseconds(_ key: Key) -> Int64? {
        let limit: Int64 = 1_000_000_000_000_000
        if let whole = lenient(Int64.self, key) { return min(max(whole, -limit), limit) }
        guard let value = lenient(Double.self, key), value.isFinite else { return nil }
        return Int64(min(max(value, -Double(limit)), Double(limit)))
    }

    func fraction(_ key: Key) -> Double? {
        guard let value = lenient(Double.self, key), value.isFinite else { return nil }
        return min(max(value, 0), 1)
    }

    func tracks(_ key: Key) -> [ConnectTrack] {
        Array((lenient([ConnectTrack].self, key) ?? []).prefix(1_000))
    }
}

import BitChordCore
import Foundation
import Observation
import PlaybackQueue

/// Another device as the speaker: this one keeps the queue and shows the controls, the other plays
/// and owns the clock. Ports Android's connect/PcSpeaker.kt onto ``PlaybackQueueController``.
///
/// The other device is handed the queue as a window (``ConnectProtocol/queueAhead`` long), so it
/// plays on by itself when this one sleeps or leaves. Whatever moves the queue here is sent as a
/// jump or a new load; whatever moves it there arrives as a state, and the queue follows.
///
/// Reports cross commands on the wire, so for a moment after each command the report that still
/// describes the time before it is not believed.
@MainActor
@Observable
public final class ConnectSpeaker {
    public struct Peer: Equatable, Sendable {
        public var id: String
        public var name: String
        /// It takes queue edits while it plays. One that doesn't is given a new load at the next track.
        public var followsQueue: Bool
        public var isComputer: Bool
        /// iOS gives an app no say over the volume.
        public var takesVolume: Bool

        public init(id: String, name: String, followsQueue: Bool = true, isComputer: Bool = false, takesVolume: Bool = true) {
            self.id = id
            self.name = name
            self.followsQueue = followsQueue
            self.isComputer = isComputer
            self.takesVolume = takesVolume
        }

        public init(_ hello: ConnectHello, name: String? = nil) {
            self.init(id: hello.id, name: name ?? hello.name, followsQueue: hello.followsQueue, isComputer: hello.isComputer,
                      takesVolume: hello.platform != "ios")
        }
    }

    /// Where the other device was when the music came back.
    public struct Handback: Equatable, Sendable {
        public var positionMs: Int64
        public var wasPlaying: Bool
    }

    // MARK: What the player shows

    /// The device playing; nil while the music is here.
    public private(set) var peer: Peer?
    public var isActive: Bool { peer != nil }
    /// What the play button shows: true from the press, before the other device confirms.
    public private(set) var playWhenReady = false
    public private(set) var isPlaying = false
    public private(set) var isBuffering = false
    /// Seconds into the track, moved on by ``tick()``.
    public private(set) var position: TimeInterval = 0
    /// Seconds; 0 until the other device knows.
    public private(set) var duration: TimeInterval = 0
    public private(set) var volume: Double = 1
    /// The connection dropped and is being looked for; the other device may well still be playing.
    public private(set) var isReconnecting = false
    /// Handed the queue and not heard playing it yet.
    var isHandingOver: Bool { pending?.isLoad == true }
    /// It played its last track and stopped.
    public var hasEnded: Bool { pending == nil && status?.ended == true }

    // MARK: Collaborators

    @ObservationIgnored private let queue: PlaybackQueueController
    @ObservationIgnored private let send: @MainActor (String, ConnectMessage) -> Void
    @ObservationIgnored private let now: @MainActor () -> TimeInterval
    /// A track only this device can open (a local file) was reached; it is passed over.
    @ObservationIgnored public var onUnplayable: (@MainActor (Song, Peer) -> Void)?
    /// The other device refused the queue: the owner brings the music back.
    @ObservationIgnored public var onRefused: (@MainActor (Peer) -> Void)?

    // MARK: State

    /// Set while the queue follows the other device, so its change isn't sent back as a command.
    @ObservationIgnored public private(set) var isFollowing = false
    @ObservationIgnored private var status: ConnectState?
    @ObservationIgnored private var statusAt: TimeInterval = 0
    /// The track just asked for: reports naming another are from before the request.
    @ObservationIgnored private var pending: (id: String, until: TimeInterval, isLoad: Bool)?
    @ObservationIgnored private var askedPosition: (ms: Int64, at: TimeInterval)?
    @ObservationIgnored private var playAskedAt = -TimeInterval.infinity
    @ObservationIgnored private var volumeAskedAt = -TimeInterval.infinity
    @ObservationIgnored private var repeatAskedAt = -TimeInterval.infinity
    /// What the other device believes comes next.
    @ObservationIgnored private var sentUpcoming: [String] = []
    /// It was not told of an edit (it wouldn't take it): the next track is loaded from here.
    @ObservationIgnored private var queueIsStale = false
    /// The queue it holds: the one it was given, or its own later report.
    @ObservationIgnored private var peerQueue: ConnectQueue?
    /// Its last report, which one crossing an edit on the wire repeats.
    @ObservationIgnored private var lastReport: ConnectQueue?

    static let loadGrace: TimeInterval = 20
    static let jumpGrace: TimeInterval = 5
    static let commandGrace: TimeInterval = 1.5
    static let repeatGrace: TimeInterval = 3

    public init(queue: PlaybackQueueController, now: @escaping @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
                send: @escaping @MainActor (String, ConnectMessage) -> Void) {
        self.queue = queue
        self.now = now
        self.send = send
    }

    // MARK: - Taking and giving back the music

    /// Hands what is queued here to `peer`; with nothing queued, the next song picked plays there.
    /// False when the current track can only play here.
    public func start(on peer: Peer, positionMs: Int64, play: Bool) -> Bool {
        guard let song = queue.currentSong else {
            reset(to: peer)
            return true
        }
        guard ConnectSongs.isPortable(song) else { return false }
        reset(to: peer)
        load(at: positionMs, play: play)
        return true
    }

    /// The playing entry became another recording in the same slot (song or video): the other device
    /// opens it at `positionMs`.
    public func reload(atMs positionMs: Int64) {
        guard isActive else { return }
        load(at: positionMs, play: playWhenReady)
    }

    /// Hands the queue over once more: what was sent didn't take.
    func handAgain() {
        guard isActive else { return }
        load(at: positionMs(), play: playWhenReady)
    }

    /// Becomes the remote of a device already playing music of its own: its queue takes the place of
    /// this one's, as though it had been handed over from here. Nothing is sent.
    public func attach(to peer: Peer, state: ConnectState, queue theirs: ConnectQueue?) -> Bool {
        guard state.active, let track = state.track, ConnectProtocol.isPortable(track.id) else { return false }
        reset(to: peer)
        let shown = theirs.flatMap { $0.current?.id == track.id ? $0 : nil } ?? ConnectQueue(tracks: [track], index: 0)
        peerQueue = shown
        lastReport = theirs
        adopt(shown, atMs: state.positionMs)
        apply(state)
        return true
    }

    /// Stops being the remote. `telling` it to stop is for bringing the music here; without it the
    /// other device plays on.
    @discardableResult
    public func leave(telling: Bool) -> Handback? {
        guard let peer else { return nil }
        let handback = Handback(positionMs: positionMs(), wasPlaying: playWhenReady)
        if telling {
            send(peer.id, .control(ConnectControl("pause")))
            send(peer.id, .release(stop: true))
        }
        reset(to: nil)
        return handback
    }

    public func connectionLost() {
        guard isActive else { return }
        isReconnecting = true
    }

    public func reconnected(as peer: Peer) {
        guard self.peer?.id == peer.id else { return }
        self.peer = peer
        isReconnecting = false
        // Whatever was asked for before the drop may never have arrived.
        pending = nil
        askedPosition = nil
        send(peer.id, .control(ConnectControl("sync")))
    }

    private func reset(to peer: Peer?) {
        self.peer = peer
        playWhenReady = false
        isPlaying = false
        isBuffering = false
        position = 0
        duration = 0
        volume = 1
        isReconnecting = false
        status = nil
        pending = nil
        askedPosition = nil
        playAskedAt = -.infinity
        volumeAskedAt = -.infinity
        repeatAskedAt = -.infinity
        sentUpcoming = []
        queueIsStale = false
        peerQueue = nil
        lastReport = nil
    }

    // MARK: - Commands

    public func play() {
        guard let peer else { return }
        // A load in flight already says to play: a second "play" reaching a desktop mid-load
        // toggles its pending start off again.
        if pending?.isLoad == true, playWhenReady { return }
        // It let go of the music (another app took its sound, or it was closed and reopened).
        if status?.active == false, pending == nil {
            load(at: positionMs(), play: true)
            return
        }
        playWhenReady = true
        playAskedAt = now()
        send(peer.id, .control(ConnectControl("play")))
        refresh()
    }

    public func pause() {
        guard let peer else { return }
        playWhenReady = false
        playAskedAt = now()
        send(peer.id, .control(ConnectControl("pause")))
        refresh()
    }

    public func seek(toMs ms: Int64) {
        guard let peer else { return }
        let target = max(ms, 0)
        askedPosition = (target, now())
        send(peer.id, .control(ConnectControl("seek", positionMs: target)))
        refresh()
    }

    public func setVolume(_ level: Double) {
        guard let peer else { return }
        volume = min(max(level, 0), 1)
        volumeAskedAt = now()
        send(peer.id, .control(ConnectControl("volume", volume: volume)))
    }

    public func repeatChanged(to mode: RepeatMode) {
        guard let peer, !isFollowing, status.map({ ConnectSongs.mode($0.repeatMode) != mode }) ?? true else { return }
        repeatAskedAt = now()
        send(peer.id, .control(ConnectControl("repeat", repeat: ConnectSongs.wire(mode))))
    }

    /// A computer shows the shuffle button from the flag alone; the order itself follows as a queue.
    /// Anything else would shuffle its own copy a second time.
    public func shuffleChanged(to on: Bool) {
        guard let peer, peer.isComputer, status?.shuffle != on else { return }
        send(peer.id, .control(ConnectControl("shuffle", shuffle: on)))
    }

    // MARK: - This device's queue moved

    /// The queue names another entry: a tap on a song, next, previous, a new album.
    public func itemChanged(_ change: QueueItemChange) {
        guard let peer, !isFollowing else { return }
        guard let song = change.song else {
            playWhenReady = false
            send(peer.id, .control(ConnectControl("stop")))
            refresh()
            return
        }
        let play = switch change.playback {
        case .play: true
        case .keep: playWhenReady
        case .pause: false
        }
        guard ConnectSongs.isPortable(song) else {
            onUnplayable?(song, peer)
            passOver(play: play)
            return
        }
        switch change.reason {
        case .restartCurrent, .repeatCurrent:
            seek(toMs: 0)
            if play { self.play() }
        case .jump, .skipNext, .skipPrevious, .autoAdvance, .queueEdit:
            // A jump only works for a track the other device holds, and always starts it.
            guard play, !queueIsStale, pending?.isLoad != true, let index = placeOnPeer(of: song) else {
                load(at: change.startPositionMs, play: play)
                return
            }
            playWhenReady = true
            pending = (song.videoId, now() + Self.jumpGrace, false)
            askedPosition = (0, now())
            send(peer.id, .control(ConnectControl("jump", id: song.videoId, index: index)))
            sentUpcoming = upcomingIDs()
            refresh()
        case .newQueue, .restored:
            load(at: change.startPositionMs, play: play)
        }
    }

    /// The rows after the playing one changed (an add, a removal, a reorder, AutoPlay's).
    public func upcomingChanged() {
        guard let peer, !isFollowing, pending?.isLoad != true else { return }
        let upcoming = upcomingIDs()
        guard upcoming != sentUpcoming else { return }
        guard peer.followsQueue else {
            // A long queue's far end coming into reach is no edit.
            queueIsStale = !Self.agree(upcoming, sentUpcoming)
            return
        }
        let (tracks, index) = window()
        guard tracks.indices.contains(index) else { return }
        sentUpcoming = upcoming
        let edited = ConnectQueue(tracks: tracks, index: index)
        peerQueue = edited
        send(peer.id, .queue(edited))
    }

    /// The queue sits on a track the other device can't open: on to the next one it can.
    private func passOver(play: Bool) {
        let state = queue.state
        guard let next = state.songs.indices.first(where: { $0 > state.currentIndex && ConnectSongs.isPortable(state.songs[$0]) }) else {
            pause()
            return
        }
        following { queue.seek(toItem: next) }
        load(at: 0, play: play)
    }

    private func load(at positionMs: Int64, play: Bool) {
        guard let peer else { return }
        let (tracks, index) = window()
        guard tracks.indices.contains(index) else { return }
        playWhenReady = play
        playAskedAt = now()
        pending = (tracks[index].id, now() + Self.loadGrace, true)
        askedPosition = (max(positionMs, 0), now())
        sentUpcoming = upcomingIDs()
        queueIsStale = false
        peerQueue = ConnectQueue(tracks: tracks, index: index)
        duration = TimeInterval(queue.currentSong?.durationMillis ?? 0) / 1_000
        send(peer.id, .load(ConnectLoad(tracks: tracks, index: index, positionMs: max(positionMs, 0), playing: play,
                                        repeat: ConnectSongs.wire(queue.state.repeatMode))))
        refresh()
    }

    // MARK: - The other device moved

    public func received(_ state: ConnectState) {
        guard isActive else { return }
        if let asked = pending, state.track?.id != asked.id || !state.active, now() < asked.until { return }
        pending = nil
        guard state.active, let id = state.track?.id, id != queue.currentSong?.videoId else {
            apply(state)
            return
        }
        // It went on to another track.
        if queueIsStale, let wanted = nextPortable(), wanted.song.videoId != id {
            // By a queue it was never told had changed: put right at the first boundary.
            following { queue.seek(toItem: wanted.index) }
            load(at: 0, play: playWhenReady)
            return
        }
        if let index = nearestIndex(of: id) {
            following { queue.seek(toItem: index) }
            if let place = peerQueue.flatMap({ Self.place(of: id, in: $0.tracks.map(\.id), after: $0.index) }) { peerQueue?.index = place }
            if let place = sentUpcoming.firstIndex(of: id) { sentUpcoming.removeFirst(place + 1) }
        } else if let lastReport, lastReport.current?.id == id {
            peerQueue = lastReport
            adopt(lastReport, atMs: state.positionMs)
        } else if let track = state.track {
            // Its queue is on its way; until then the track alone.
            adopt(ConnectQueue(tracks: [track], index: 0), atMs: state.positionMs)
        }
        apply(state)
    }

    public func received(_ theirs: ConnectQueue) {
        guard isActive else { return }
        let before = lastReport
        lastReport = theirs
        guard pending == nil, !queueIsStale, let current = theirs.current, current.id == queue.currentSong?.videoId else { return }
        let upcoming = theirs.upcoming.map(\.id)
        // What was sent and came back, or the same list seen again, is no edit of theirs. A window's
        // far end moves by itself.
        guard !Self.agree(upcoming, sentUpcoming) else {
            peerQueue = theirs
            return
        }
        if let before, before.current?.id == current.id, Self.agree(upcoming, before.upcoming.map(\.id)) { return }
        // Edited there (or its AutoPlay added tracks): what comes next here follows.
        peerQueue = theirs
        following { ConnectSongs.replaceUpcoming(of: queue, with: theirs.upcoming) }
        sentUpcoming = upcomingIDs()
    }

    public func receivedError(_ code: String) {
        guard code == "unplayable", let peer else { return }
        onRefused?(peer)
    }

    private func apply(_ state: ConnectState) {
        var state = state
        // Nothing loaded there any more: this device stays where the music had got to.
        if !state.active { state.positionMs = positionMs() }
        status = state
        statusAt = now()
        if let asked = askedPosition, abs(state.positionMs - asked.ms) < 3_000 { askedPosition = nil }
        if state.playing == playWhenReady || now() - playAskedAt > Self.commandGrace { playWhenReady = state.active && state.playing }
        if now() - volumeAskedAt > Self.commandGrace { volume = state.volume }
        let mode = ConnectSongs.mode(state.repeatMode)
        if now() - repeatAskedAt > Self.repeatGrace, queue.state.repeatMode != mode {
            following { queue.setRepeatMode(mode) }
        }
        refresh()
    }

    /// Moves the playhead on between reports. Four times a second while this device shows it.
    public func tick() {
        guard isActive else { return }
        if let asked = pending, now() >= asked.until { pending = nil }
        refresh()
    }

    private func refresh() {
        let waiting = pending != nil || status == nil
        let buffering = playWhenReady && (waiting || status?.buffering == true)
        let playing = playWhenReady && !waiting && status?.playing == true && status?.buffering != true
        if isBuffering != buffering { isBuffering = buffering }
        if isPlaying != playing { isPlaying = playing }
        let seconds = TimeInterval(positionMs()) / 1_000
        if position != seconds { position = seconds }
        if !waiting, let status, status.durationMs > 0 {
            let length = TimeInterval(status.durationMs) / 1_000
            if duration != length { duration = length }
        }
    }

    private func positionMs() -> Int64 {
        if let asked = askedPosition, status == nil || pending != nil || now() - asked.at < Self.commandGrace { return asked.ms }
        guard let status else { return 0 }
        // Paused from here: the playhead stops at once, not when the other device says so.
        guard playWhenReady else { return status.positionMs(after: max(playAskedAt - statusAt, 0)) }
        return status.positionMs(after: now() - statusAt)
    }

    // MARK: - The two queues

    private func following(_ edit: () -> Void) {
        isFollowing = true
        edit()
        isFollowing = false
    }

    private func adopt(_ theirs: ConnectQueue, atMs positionMs: Int64) {
        guard theirs.tracks.indices.contains(theirs.index) else { return }
        following {
            queue.setItems(theirs.tracks.map(ConnectSongs.song(from:)), startIndex: theirs.index, startPositionMs: positionMs, playback: .keep)
        }
        sentUpcoming = upcomingIDs()
        queueIsStale = false
    }

    private func window() -> (tracks: [ConnectTrack], index: Int) {
        let window = ConnectSongs.window(of: queue.state)
        return (window.queue.tracks, window.queue.index)
    }

    private func upcomingIDs() -> [String] {
        queue.state.upcoming.prefix(ConnectProtocol.queueAhead).filter(ConnectSongs.isPortable).map(\.videoId)
    }

    private func nextPortable() -> (index: Int, song: Song)? {
        let state = queue.state
        guard let index = state.songs.indices.first(where: { $0 > state.currentIndex && ConnectSongs.isPortable(state.songs[$0]) }) else { return nil }
        return (index, state.songs[index])
    }

    /// The row nearest after the playing one, else the nearest before it: a queue can hold a song twice.
    private func nearestIndex(of id: String) -> Int? {
        let state = queue.state
        return state.songs.indices.first { $0 > state.currentIndex && state.songs[$0].videoId == id }
            ?? state.songs.indices.last { $0 < state.currentIndex && state.songs[$0].videoId == id }
    }

    private func placeOnPeer(of song: Song) -> Int? {
        peerQueue.flatMap { Self.place(of: song.videoId, in: $0.tracks.map(\.id), after: $0.index) }
    }

    private static func place(of id: String, in ids: [String], after index: Int) -> Int? {
        ids.indices.first { $0 > index && ids[$0] == id } ?? ids.indices.last { $0 <= index && ids[$0] == id }
    }

    private static func agree(_ one: [String], _ other: [String]) -> Bool {
        if one == other { return true }
        // Two windows of one long queue differ only in how far they reach.
        let shared = min(one.count, other.count)
        return shared >= ConnectProtocol.queueAhead - ConnectProtocol.queueBehind && one.prefix(shared) == other.prefix(shared)
    }
}

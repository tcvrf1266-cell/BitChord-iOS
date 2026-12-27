import BitChordCore
import Foundation
import PlaybackQueue

/// This device's own player, as another device's remote moves it.
@MainActor
public protocol ConnectPlayer: AnyObject {
    /// What it is doing now. The track, repeat and shuffle come from the queue.
    var connectPlayback: ConnectPlayback { get }
    func connectPlay()
    func connectPause()
    func connectSeek(toMs: Int64)
    func connectSetVolume(_ level: Double)
    /// Lets go of the audio, keeping the queue on screen.
    func connectStop()
}

public struct ConnectPlayback: Equatable, Sendable {
    public var isLoaded = false
    /// Playing, or about to: true while it buffers towards playing.
    public var isPlaying = false
    public var isBuffering = false
    public var hasEnded = false
    public var positionMs: Int64 = 0
    public var durationMs: Int64 = 0
    public var volume: Double = 1
    public var rate: Double = 1

    public init(isLoaded: Bool = false, isPlaying: Bool = false, isBuffering: Bool = false, hasEnded: Bool = false,
                positionMs: Int64 = 0, durationMs: Int64 = 0, volume: Double = 1, rate: Double = 1) {
        self.isLoaded = isLoaded
        self.isPlaying = isPlaying
        self.isBuffering = isBuffering
        self.hasEnded = hasEnded
        self.positionMs = positionMs
        self.durationMs = durationMs
        self.volume = volume
        self.rate = rate
    }
}

/// This device as the speaker of another: applies what the other sends to the queue and the player,
/// and says what they are doing. It keeps nothing about who is connected.
@MainActor
public final class ConnectReceiver {
    private let queue: PlaybackQueueController
    private weak var player: (any ConnectPlayer)?

    public init(queue: PlaybackQueueController, player: any ConnectPlayer) {
        self.queue = queue
        self.player = player
    }

    // MARK: What this device is doing

    public var state: ConnectState {
        guard let playback = player?.connectPlayback, playback.isLoaded, let song = queue.currentSong, ConnectSongs.isPortable(song) else {
            return ConnectState(active: false, playing: false, repeat: ConnectSongs.wire(queue.state.repeatMode), shuffle: queue.state.shuffleEnabled)
        }
        return ConnectState(active: true, playing: playback.isPlaying, buffering: playback.isBuffering, ended: playback.hasEnded,
                            track: ConnectSongs.track(from: song), positionMs: playback.positionMs,
                            durationMs: playback.durationMs > 0 ? playback.durationMs : Int64(song.durationMillis),
                            volume: playback.volume, repeat: ConnectSongs.wire(queue.state.repeatMode),
                            shuffle: queue.state.shuffleEnabled, rate: playback.rate)
    }

    /// Nil while the playing song is a file only this device has.
    public var window: ConnectQueue? {
        let window = ConnectSongs.window(of: queue.state).queue
        return window.current == nil ? nil : window
    }

    // MARK: What it is told

    /// "Play this here." False when there is nothing in it this device can play.
    public func load(_ load: ConnectLoad) -> Bool {
        let playable = load.tracks.indices.filter { ConnectProtocol.isPortable(load.tracks[$0].id) }
        guard load.tracks.indices.contains(load.index), let index = playable.firstIndex(of: load.index) else { return false }
        queue.setItems(playable.map { ConnectSongs.song(from: load.tracks[$0]) }, startIndex: index, startPositionMs: load.positionMs,
                       playback: load.playing ? .play : .pause)
        queue.setRepeatMode(ConnectSongs.mode(load.repeatMode))
        return true
    }

    /// The remote's edit of what comes next. The playing track carries on, also where the edit was
    /// made before this device had moved on to it. False when it is about some other queue.
    @discardableResult
    public func apply(_ edit: ConnectQueue) -> Bool {
        guard let current = queue.currentSong?.videoId, edit.current != nil else { return false }
        let wanted = edit.tracks[edit.index...]
        guard let place = wanted.firstIndex(where: { $0.id == current }) else { return false }
        let upcoming = edit.tracks[(place + 1)...].filter { ConnectProtocol.isPortable($0.id) }
        if queue.state.upcoming.map(\.videoId) != upcoming.map(\.id) { ConnectSongs.replaceUpcoming(of: queue, with: upcoming) }
        return true
    }

    /// Autoplay and sync are the owner's to answer; anything unknown is ignored.
    public func apply(_ control: ConnectControl) {
        switch control.action {
        case "play": player?.connectPlay()
        case "pause": player?.connectPause()
        case "stop": player?.connectStop()
        case "seek": control.positionMs.map { player?.connectSeek(toMs: max($0, 0)) }
        case "next": queue.skipToNext()
        case "previous": queue.skipToPrevious(positionMs: player?.connectPlayback.positionMs ?? 0)
        case "volume": control.volume.map { player?.connectSetVolume(min(max($0, 0), 1)) }
        case "repeat": control.repeat.flatMap(ConnectRepeat.init(rawValue:)).map { queue.setRepeatMode(ConnectSongs.mode($0)) }
        case "shuffle":
            if let on = control.shuffle, on != queue.state.shuffleEnabled { queue.toggleShuffle() }
        case "jump": jump(to: control.id, at: control.index)
        default: break
        }
    }

    private func jump(to id: String?, at index: Int?) {
        guard let id else { return }
        let (_, rows) = ConnectSongs.window(of: queue.state)
        let songs = queue.state.songs
        let named = index.flatMap { rows.indices.contains($0) ? rows[$0] : nil }.flatMap { songs[$0].videoId == id ? $0 : nil }
        guard let row = named ?? songs.indices.first(where: { $0 > queue.state.currentIndex && songs[$0].videoId == id })
            ?? songs.indices.last(where: { songs[$0].videoId == id }) else { return }
        queue.seek(toItem: row)
        player?.connectPlay()
    }
}

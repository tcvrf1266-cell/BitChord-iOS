import BitChordCore
import Foundation
import PlaybackQueue

/// The queue as other devices are told about it: which songs can travel, and in what shape.
@MainActor
public enum ConnectSongs {
    /// Something another device can open by itself: not a file on this one. (A download can: the
    /// other device streams it.)
    public static func isPortable(_ song: Song) -> Bool { ConnectProtocol.isPortable(song.videoId) }

    public static func track(from song: Song) -> ConnectTrack {
        ConnectTrack(id: song.videoId, title: song.title, artist: song.artist, artistId: song.artistId, album: song.albumName,
                     albumId: song.albumId, durationMs: song.durationMillis > 0 ? Int64(song.durationMillis) : nil,
                     thumbnail: song.thumbnailUrl, explicit: song.isExplicit == true, video: song.isVideo,
                     tier: song.queueTier == .context ? nil : song.queueTier.rawValue)
    }

    public static func song(from track: ConnectTrack) -> Song {
        Song(videoId: track.id, title: track.title, artist: track.artist, thumbnailUrl: track.thumbnail,
             durationText: track.durationMs.map { DurationText.format(millis: Int(min(max($0, 0), 1_000_000_000))) },
             artistId: track.artistId, albumId: track.albumId, albumName: track.album, isVideo: track.video,
             queueTier: track.tier.flatMap(QueueTier.init(rawValue:)) ?? .context, isExplicit: track.explicit)
    }

    public static func wire(_ mode: RepeatMode) -> ConnectRepeat {
        switch mode {
        case .off: .off
        case .one: .one
        case .all: .all
        }
    }

    public static func mode(_ mode: ConnectRepeat) -> RepeatMode {
        switch mode {
        case .off: .off
        case .one: .one
        case .all: .all
        }
    }

    /// The part of `state` another device is told about, and the row here each of its tracks is.
    /// The index is −1 when the playing song can't travel.
    public static func window(of state: PlaybackQueueState) -> (queue: ConnectQueue, rows: [Int]) {
        guard state.songs.indices.contains(state.currentIndex) else { return (ConnectQueue(tracks: [], index: -1), []) }
        let first = max(state.currentIndex - ConnectProtocol.queueBehind, 0)
        let last = min(state.currentIndex + ConnectProtocol.queueAhead, state.songs.count - 1)
        let rows = (first...last).filter { isPortable(state.songs[$0]) }
        return (ConnectQueue(tracks: rows.map { track(from: state.songs[$0]) }, index: rows.firstIndex(of: state.currentIndex) ?? -1), rows)
    }

    /// Makes `tracks` what comes next, keeping the rows that are already queued (with what only this
    /// device knows about them).
    static func replaceUpcoming(of queue: PlaybackQueueController, with tracks: some Sequence<ConnectTrack>) {
        let range = (queue.state.currentIndex + 1)..<max(queue.state.songs.count, queue.state.currentIndex + 1)
        var own: [String: [Song]] = [:]
        for song in queue.state.songs[range].reversed() { own[song.videoId, default: []].append(song) }
        queue.replaceItems(in: range, with: tracks.map { own[$0.id]?.popLast() ?? song(from: $0) })
    }
}

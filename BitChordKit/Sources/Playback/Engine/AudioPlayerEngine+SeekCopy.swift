import AVFoundation
import AudioCache
import BitChordCore

/// The playing song opened a second time, precisely timed, for the first seek into it.
///
/// A raw FLAC or MP3 plays from the top as it is, and its first mid-song seek has to reopen it
/// precisely timed (``AudioStreamCache/preciselyTimed(_:)``). That reads the whole file first:
/// 5.6 s of silence for a 6-minute FLAC already on disk (log of 2026-12-23). Read once the song is
/// playing and all here, the copy is ready by the time anyone seeks, and the reopening is
/// immediate. A seek that comes sooner joins the reading under way, or opens it as before.
@MainActor
final class SeekCopy {
    let itemID: String
    let url: URL
    /// The reading, from when it starts: not before the song is whole on disk.
    fileprivate(set) var walk: Task<AVURLAsset, any Error>?
    fileprivate(set) var isReady = false
    fileprivate var preparing: Task<Void, Never>?

    fileprivate init(itemID: String, url: URL) {
        self.itemID = itemID
        self.url = url
    }

    func cancel() {
        preparing?.cancel()
        walk?.cancel()
    }
}

extension AudioPlayerEngine {
    /// How often a song still arriving is looked at again.
    private static let seekCopyPoll: Duration = .seconds(3)

    /// Starts preparing `entry`'s ``SeekCopy``, and drops the one of the song before.
    func prepareSeekCopy(for entry: DeckEntry) {
        if let seekCopy, seekCopy.itemID == entry.item.id, seekCopy.url == entry.asset.url, !entry.isPreciselyTimed { return }
        dropSeekCopy()
        guard !entry.isPreciselyTimed, !entry.asset.isStreamingPlaylist else { return }
        let copy = SeekCopy(itemID: entry.item.id, url: entry.asset.url)
        seekCopy = copy
        copy.preparing = Task { [weak self, weak entry, weak copy, delay = seekCopyDelay] in
            // Songs skipped through cost nothing.
            guard (try? await Task.sleep(for: delay)) != nil else { return }
            while true {
                guard let asset = entry?.asset else { return }
                if asset.url.isFileURL { break }
                if await AudioStreamCache.isWhole(asset) { break }
                guard (try? await Task.sleep(for: Self.seekCopyPoll)) != nil else { return }
            }
            guard !Task.isCancelled, let self, let entry, let copy, self.seekCopy === copy, self.active.current === entry,
                  !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
            let started = ContinuousClock.now
            let asset = AudioStreamCache.preciseCopy(of: entry.asset)
            let walk = Task {
                _ = try await asset.loadTracks(withMediaType: .audio)
                _ = try await asset.load(.duration)
                return asset
            }
            copy.walk = walk
            let id = entry.item.id, trackID = entry.item.trackID
            do {
                _ = try await walk.value
                copy.isReady = true
                PlaybackLog.debug("\(id): read through for seeks in \(TrackLog.ms(since: started))ms while it plays", about: trackID)
            } catch {
                copy.walk = nil
            }
        }
    }

    func dropSeekCopy() {
        seekCopy?.cancel()
        seekCopy = nil
    }

    /// `asset` precisely timed, from the ``SeekCopy`` of `item` if its reading has begun; nil when
    /// there is none to use.
    func preparedForSeek(_ item: PlayableItem, asset: AVURLAsset) async -> AVURLAsset? {
        guard let copy = seekCopy, copy.itemID == item.id, copy.url == asset.url, let walk = copy.walk else { return nil }
        let waiting = ContinuousClock.now
        guard let ready = try? await walk.value else { return nil }
        PlaybackLog.debug("\(item.id): opened from the copy read through for seeks, after \(TrackLog.ms(since: waiting))ms", about: item.trackID)
        return ready
    }
}

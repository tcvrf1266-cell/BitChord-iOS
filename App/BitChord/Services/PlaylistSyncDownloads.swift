import BitChordCore
import Downloads
import Foundation
import InnerTube

/// Keeps the playlists downloaded whole in step with their online copies while "Keep playlists
/// updated" is on (Android 1.10's `syncDownloadedPlaylists`, PlaylistSync.kt; K007-K/BitChord has
/// the same, 53fb09e1).
///
/// A check runs when the switch is turned on and at a launch more than 12 hours after the last
/// complete one. It reads every downloaded playlist that has a YouTube copy, all of its pages, and
/// downloads the tracks its record has never named, filed into it in the playlist's own order.
/// Only ever adds: a track deleted on this device is still named by the record, so it does not come
/// back, and a track removed online keeps its file. A playlist that grew by more than
/// ``largeGrowth`` at once is left for the listener (Android asks first; a silent fetch of hundreds
/// of songs is not a sync). Downloads follow the Wi-Fi-only rule like any other.
@MainActor
final class PlaylistSyncDownloads {
    private static let lastCheckKey = "playlist_sync_last_check"
    private static let checkInterval: TimeInterval = 12 * 60 * 60
    static let largeGrowth = 50
    /// Between playlists, so a library of them isn't one burst at YouTube Music.
    private static let pause: Duration = .milliseconds(400)
    /// A launch's check waits this long, so Home's first page and the player go first.
    private static let launchDelay: Duration = .seconds(45)

    private let settings: AppSettings
    private let repository: YTMusicRepository
    private let library: DownloadLibrary
    private let download: ([Song], DownloadTarget) -> Void
    private var tracker: ChangeTracker?
    private var checking = false
    private var started = false

    init(settings: AppSettings, repository: YTMusicRepository, library: DownloadLibrary,
         download: @escaping ([Song], DownloadTarget) -> Void) {
        self.settings = settings
        self.repository = repository
        self.library = library
        self.download = download
    }

    func start() {
        guard !started else { return }
        started = true
        tracker = ChangeTracker.track({ [settings] in settings.syncDownloadedPlaylists }, initial: false) { [weak self] on in
            if on { self?.check() }
        }
        let last = UserDefaults.standard.double(forKey: Self.lastCheckKey)
        if settings.syncDownloadedPlaylists, Date().timeIntervalSince1970 - last > Self.checkInterval {
            Task { [weak self] in
                try? await Task.sleep(for: Self.launchDelay)
                self?.check()
            }
        }
    }

    private func check() {
        guard !checking else { return }
        checking = true
        Task { [weak self] in
            guard let self else { return }
            defer { self.checking = false }
            var stopped = false
            var reads = 0
            var failures = 0
            let records = self.library.collections.values.sorted { $0.title.lowercased() < $1.title.lowercased() }
            for record in records {
                guard self.settings.syncDownloadedPlaylists else {
                    stopped = true
                    break
                }
                guard let browseId = Self.syncableBrowseId(record) else { continue }
                // Liked Music has its own pass while "Download liked songs" is on.
                if self.settings.downloadLikedSongs, Self.isLikedMusic(browseId) { continue }
                let listing: [Song]
                do {
                    listing = try await self.repository.allSongs(browseId: browseId)
                    reads += 1
                } catch {
                    failures += 1
                    continue
                }
                // Read again: the download may have been deleted meanwhile, and filing into it
                // would bring it back.
                if let current = self.library.collections[record.id] {
                    self.update(current, listing: listing)
                }
                try? await Task.sleep(for: Self.pause)
            }
            // A playlist since deleted or made private online fails every time and mustn't bring
            // the whole check back at each launch; one that reached nothing (offline) does come back.
            if !stopped, reads > 0 || failures == 0 {
                UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.lastCheckKey)
            }
        }
    }

    private func update(_ record: SavedCollection, listing: [Song]) {
        let fresh = Self.newTracks(listing, record: record)
        guard !fresh.isEmpty else { return }
        guard fresh.count <= Self.largeGrowth else {
            TrackLog.i("Downloads", "'\(record.title)' gained \(fresh.count) songs online; left for a download by hand", about: nil)
            return
        }
        let target = DownloadTarget(id: record.id, title: record.title, subtitle: record.subtitle,
                                    thumbnailUrl: record.thumbnailUrl, playlist: true)
        download(fresh, target)
        // The batch above files the new tracks first; filed again in the playlist's own order.
        library.rememberCollection(target, songs: Self.unique(listing))
        TrackLog.i("Downloads", "'\(record.title)': \(fresh.count) new songs online, downloading", about: nil)
    }

    /// The id YouTube Music answers to for a record: a playlist is filed under whichever id it was
    /// downloaded from, with or without its `VL`. Nil for an album and for playlists with no YouTube
    /// copy to compare against (Spotify's and this device's own carry a `:` in their id).
    static func syncableBrowseId(_ record: SavedCollection) -> String? {
        let id = record.id
        guard record.playlist, !id.isEmpty, !id.contains(":"), !id.hasPrefix("MP") else { return nil }
        return id.hasPrefix("VL") ? id : "VL" + id
    }

    static func isLikedMusic(_ browseId: String) -> Bool {
        browseId == YTMusicRepository.likedMusicBrowseId || browseId == "VL" + LikedSongsDownloads.likedMusicId
    }

    /// The tracks in `listing` the record has never named.
    static func newTracks(_ listing: [Song], record: SavedCollection) -> [Song] {
        let known = Set(record.videoIds)
        var seen = Set<String>()
        return listing.filter { !known.contains($0.videoId) && seen.insert($0.videoId).inserted }
    }

    static func unique(_ songs: [Song]) -> [Song] {
        var seen = Set<String>()
        return songs.filter { seen.insert($0.videoId).inserted }
    }
}

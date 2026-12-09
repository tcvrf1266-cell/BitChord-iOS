import BitChordCore
import Downloads
import Foundation
import InnerTube

/// Keeps every liked song downloaded (Android 1.10's "Download liked songs", PlaylistSync.kt's
/// liked pass). Turning the switch on downloads the account's whole Liked Music, filed as a
/// downloaded playlist; after that a like made in the app brings a look at the newest page 20 s
/// later (each like restarts the wait), and a launch more than 12 hours after the last whole
/// check reads the whole list again. Downloads follow the Wi-Fi-only rule like any other.
@MainActor
final class LikedSongsDownloads {
    /// The downloaded playlist's record id (Android's). Not a browse id: YouTube Music answers a
    /// browse of a bare "LM" with HTTP 400; the list itself is `YTMusicRepository.likedMusicBrowseId`.
    static let likedMusicId = "LM"
    private static let lastCheckKey = "liked_songs_downloads_last_check"
    private static let checkInterval: TimeInterval = 12 * 60 * 60

    private let settings: AppSettings
    private let likeState: LikeState
    private let repository: YTMusicRepository
    private let isSignedIn: () async -> Bool
    private let download: ([Song], DownloadTarget) -> Void
    private var trackers: [ChangeTracker] = []
    private var quickLook: Task<Void, Never>?
    private var checking = false
    private var liked: Set<String> = []
    private var started = false

    init(settings: AppSettings, likeState: LikeState, repository: YTMusicRepository,
         isSignedIn: @escaping () async -> Bool, download: @escaping ([Song], DownloadTarget) -> Void) {
        self.settings = settings
        self.likeState = likeState
        self.repository = repository
        self.isSignedIn = isSignedIn
        self.download = download
    }

    func start() {
        guard !started else { return }
        started = true
        liked = Self.likedIds(likeState.overrides)
        trackers.append(ChangeTracker.track({ [settings] in settings.downloadLikedSongs }, initial: false) { [weak self] on in
            if on { self?.check(whole: true) } else { self?.quickLook?.cancel() }
        })
        trackers.append(ChangeTracker.track({ [likeState] in likeState.overrides }, initial: false) { [weak self] overrides in
            self?.ratingsChanged(overrides)
        })
        let last = UserDefaults.standard.double(forKey: Self.lastCheckKey)
        if settings.downloadLikedSongs, Date().timeIntervalSince1970 - last > Self.checkInterval {
            check(whole: true)
        }
    }

    private static func likedIds(_ overrides: [String: LikeStatus]) -> Set<String> {
        Set(overrides.filter { $0.value == .like }.map(\.key))
    }

    private func ratingsChanged(_ overrides: [String: LikeStatus]) {
        let now = Self.likedIds(overrides)
        let newlyLiked = !now.subtracting(liked).isEmpty
        liked = now
        guard newlyLiked, settings.downloadLikedSongs else { return }
        quickLook?.cancel()
        quickLook = Task { [weak self] in
            try? await Task.sleep(for: .seconds(20))
            guard !Task.isCancelled else { return }
            self?.check(whole: false)
        }
    }

    /// Reads Liked Music (all of it, or its newest page) and downloads what isn't on the device.
    private func check(whole: Bool) {
        guard !checking else { return }
        checking = true
        Task { [weak self] in
            guard let self else { return }
            defer { self.checking = false }
            guard self.settings.downloadLikedSongs, await self.isSignedIn() else { return }
            let songs: [Song]
            do {
                songs = whole
                    ? try await self.repository.allSongs(browseId: YTMusicRepository.likedMusicBrowseId)
                    : try await self.repository.browseSongs(browseId: YTMusicRepository.likedMusicBrowseId).songs
            } catch {
                return
            }
            guard self.settings.downloadLikedSongs, !songs.isEmpty else { return }
            let target = DownloadTarget(id: Self.likedMusicId, title: L10n.autoLiked,
                                        thumbnailUrl: songs.first?.thumbnailUrl, playlist: true)
            self.download(songs, target)
            if whole { UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.lastCheckKey) }
        }
    }
}

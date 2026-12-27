import BitChordCore
import Foundation
import Observation

/// The signed-in Spotify library's playlists, listed in the Library's Playlists shelf beside the
/// YouTube Music ones (and in its Show all grid) rather than behind a "Spotify" folder card.
///
/// Fetched when the Library appears, at most every ``freshFor``, and kept for the session; a token
/// change (signing in or out of Spotify) empties it.
@MainActor
@Observable
final class SpotifyPlaylistsFeed {
    static let shared = SpotifyPlaylistsFeed()

    /// A card's browse id for a Spotify playlist; never a YouTube Music id.
    static let browsePrefix = "spotify:playlist:"
    static let freshFor: Duration = .seconds(600)

    private(set) var playlists: [SpotifyPlaylist] = []
    @ObservationIgnored private var loadedFor = ""
    @ObservationIgnored private var loadedAt: ContinuousClock.Instant?
    @ObservationIgnored private var loading = false

    /// Fetches the playlists for `token` unless a fresh list is in hand.
    func refreshIfNeeded(token: String, library: SpotifyLibrary, force: Bool = false) async {
        guard !token.isEmpty else {
            playlists = []
            loadedFor = ""
            loadedAt = nil
            return
        }
        if token != loadedFor { playlists = [] }
        if !force, token == loadedFor, let loadedAt, loadedAt.duration(to: .now) < Self.freshFor { return }
        guard !loading else { return }
        loading = true
        defer { loading = false }
        do {
            let fetched = try await library.playlists()
            playlists = fetched
            loadedFor = token
            loadedAt = .now
        } catch {
            if !(error is CancellationError) {
                TrackLog.w("Spotify", "library playlists failed", error: error, about: nil)
            }
        }
    }

    /// The playlists as Library cards ("Spotify · owner").
    var shelfItems: [ShelfItem] {
        playlists.map { playlist in
            let owner = playlist.owner.flatMap { $0.isEmpty ? nil : $0 }
            return ShelfItem(title: playlist.id == SpotifyLibrary.likedId ? L10n.spotifyLikedSongs : playlist.name,
                             subtitle: owner.map { "Spotify · \($0)" } ?? "Spotify",
                             thumbnailUrl: playlist.imageUrl, videoId: nil, browseId: Self.browsePrefix + playlist.id)
        }
    }

    static func isSpotify(_ browseId: String?) -> Bool {
        browseId?.hasPrefix(browsePrefix) ?? false
    }

    /// The page a Spotify card opens.
    func route(for browseId: String) -> SpotifyPlaylistRoute? {
        guard Self.isSpotify(browseId) else { return nil }
        let id = String(browseId.dropFirst(Self.browsePrefix.count))
        return playlists.first { $0.id == id }.map(SpotifyPlaylistRoute.init)
    }
}

/// The playlists the AI made on this device, so their cards can say so (a sparkles badge) and the
/// sheet can find the one it just saved.
enum AIPlaylistRegistry {
    private static let key = "ai_playlist_ids"

    /// `playlistId` with or without YouTube Music's "VL" browse prefix.
    static func contains(_ browseId: String?) -> Bool {
        guard let browseId, !browseId.isEmpty else { return false }
        let ids = Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
        return ids.contains(bare(browseId))
    }

    static func add(_ playlistId: String) {
        var ids = UserDefaults.standard.stringArray(forKey: key) ?? []
        let id = bare(playlistId)
        guard !ids.contains(id) else { return }
        ids.append(id)
        UserDefaults.standard.set(Array(ids.suffix(500)), forKey: key)
    }

    private static func bare(_ id: String) -> String {
        id.hasPrefix("VL") ? String(id.dropFirst(2)) : id
    }
}

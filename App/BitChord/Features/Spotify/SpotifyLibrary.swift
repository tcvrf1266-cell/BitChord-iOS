import BitChordCore
import Canvas
import Foundation
import InnerTube
import Sources

// Ports Android 1.10's Spotify library (shared/.../data/spotify/SpotifyLibrary.kt) and playlist
// import (SpotifyImporter.kt): the signed-in account's playlists and Liked Songs through the web
// player's own GraphQL, and a public playlist's tracks from its embed page. Spotify only lists
// the songs: every track plays from YouTube Music, matched by title, artist, length and album.

/// A Spotify playlist in the signed-in account's library.
struct SpotifyPlaylist: Hashable, Identifiable, Sendable {
    let id: String
    let name: String
    let owner: String?
    let imageUrl: String?
}

/// A Spotify track, before it is matched to a YouTube Music song.
struct SpotifyTrack: Hashable, Identifiable, Sendable {
    let id: String
    let title: String
    let artist: String
    let album: String?
    let durationMs: Int
    let imageUrl: String?

    /// The row shown while its YouTube Music match is looked for.
    var pendingSong: Song {
        Song(videoId: SpotifyLibrary.pendingPrefix + id, title: title, artist: artist, thumbnailUrl: imageUrl,
             durationText: durationMs > 0 ? String(format: "%d:%02d", durationMs / 60_000, durationMs / 1_000 % 60) : nil,
             albumName: album)
    }
}

enum SpotifyError: LocalizedError {
    case signedOut
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .signedOut: return "Spotify sign-in expired"
        case let .failed(message): return message
        }
    }
}

struct SpotifyLibrary: Sendable {
    /// The pseudo-playlist id of Liked Songs, which has no playlist uri.
    static let likedId = "liked"
    static let pendingPrefix = "spotify:pending:"
    static let missingPrefix = "spotify:missing:"
    private static let likedCover = "https://misc.scdn.co/liked-songs/liked-songs-640.png"
    private static let gqlURL = URL(string: "https://api-partner.spotify.com/pathfinder/v2/query")!
    private static let libraryHash = "973e511ca44261fda7eebac8b653155e7caee3675abb4fb110cc1b8c78b091c3"
    private static let playlistHash = "346811f856fb0b7e4f6c59f8ebea78dd081c6e2fb01b77c954b26259d5fc6763"
    private static let likedHash = "087278b20b743578a6262c2b0b4bcd20d879c503cc359a2285baf083ef944240"
    static let userAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36"

    let tokens: CanvasSpotifyTokenStore
    var session: URLSession = BitChordHTTP.session

    /// Every playlist in the library, Liked Songs first.
    func playlists() async throws -> [SpotifyPlaylist] {
        let headers = try await authHeaders()
        var collected: [SpotifyPlaylist] = []
        var offset = 0
        while true {
            let variables: [String: Any] = [
                "filters": ["Playlists"], "order": NSNull(), "textFilter": "",
                "features": ["LIKED_SONGS", "YOUR_EPISODES_V2", "PRERELEASES", "EVENTS"],
                "limit": 50, "offset": offset, "flatten": true, "expandedFolders": [],
                "folderUri": NSNull(), "includeFoldersWhenFlattening": false,
            ]
            let root = try await gql("libraryV3", Self.libraryHash, variables, headers)
            let page = try Self.parsePlaylistPage(root)
            collected += page.items
            offset += page.raw
            if page.raw == 0 || offset >= page.total { break }
        }
        let liked = SpotifyPlaylist(id: Self.likedId, name: "Liked Songs", owner: nil, imageUrl: Self.likedCover)
        return [liked] + collected
    }

    /// Every track of a playlist, handing the running list to `onPage` after each page.
    func tracks(_ playlistId: String, onPage: @Sendable ([SpotifyTrack]) async -> Void = { _ in }) async throws -> [SpotifyTrack] {
        let headers = try await authHeaders()
        var collected: [SpotifyTrack] = []
        var offset = 0
        while true {
            try Task.checkCancellation()
            let page: (items: [SpotifyTrack], total: Int, raw: Int)
            if playlistId == Self.likedId {
                let root = try await gql("fetchLibraryTracks", Self.likedHash, ["offset": offset, "limit": 100], headers)
                page = try Self.parseLikedPage(root)
            } else {
                let variables: [String: Any] = ["uri": "spotify:playlist:\(playlistId)", "offset": offset, "limit": 100,
                                                "enableWatchFeedEntrypoint": false]
                let root = try await gql("fetchPlaylist", Self.playlistHash, variables, headers)
                page = try Self.parseTrackPage(root)
            }
            collected += page.items
            offset += page.raw
            await onPage(collected)
            if page.raw == 0 || offset >= page.total { break }
        }
        return collected
    }

    /// The playlist's cover at its largest (the library list only has a thumbnail).
    func cover(_ playlistId: String) async -> String? {
        if playlistId == Self.likedId { return Self.likedCover }
        guard let headers = try? await authHeaders() else { return nil }
        let variables: [String: Any] = ["uri": "spotify:playlist:\(playlistId)", "offset": 0, "limit": 1,
                                        "enableWatchFeedEntrypoint": false]
        guard let root = try? await gql("fetchPlaylist", Self.playlistHash, variables, headers) else { return nil }
        return Self.largestSource(root.obj("data")?.obj("playlistV2")?.obj("images"))
    }

    private func authHeaders() async throws -> [String: String] {
        guard let bearer = await tokens.accessToken() else { throw SpotifyError.signedOut }
        var headers = [
            "Authorization": "Bearer \(bearer)",
            "Accept": "application/json",
            "app-platform": "WebPlayer",
            "Origin": "https://open.spotify.com",
            "Referer": "https://open.spotify.com/",
            "User-Agent": Self.userAgent,
        ]
        if let client = await tokens.clientToken() { headers["Client-Token"] = client }
        return headers
    }

    private func gql(_ operation: String, _ hash: String, _ variables: [String: Any], _ headers: [String: String]) async throws -> [String: Any] {
        let body: [String: Any] = [
            "variables": variables,
            "operationName": operation,
            "extensions": ["persistedQuery": ["version": 1, "sha256Hash": hash]],
        ]
        var request = URLRequest(url: Self.gqlURL)
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 { throw SpotifyError.signedOut }
        guard (200..<300).contains(status) else { throw SpotifyError.failed("Spotify \(operation) failed (\(status))") }
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SpotifyError.failed("Spotify \(operation) returned nothing")
        }
        if let message = (root["errors"] as? [[String: Any]])?.first?["message"] as? String, !message.isEmpty {
            throw SpotifyError.failed(message)
        }
        return root
    }

    // MARK: Parsing

    static func parsePlaylistPage(_ root: [String: Any]) throws -> (items: [SpotifyPlaylist], total: Int, raw: Int) {
        guard let library = root.obj("data")?.obj("me")?.obj("libraryV3") else {
            throw SpotifyError.failed("Spotify library response was empty")
        }
        let rawItems = library.arr("items") ?? []
        let items: [SpotifyPlaylist] = rawItems.compactMap { element in
            guard let wrapper = (element as? [String: Any])?.obj("item"),
                  (wrapper.str("__typename") ?? "").localizedCaseInsensitiveContains("Playlist"),
                  let data = wrapper.obj("data"), data.str("__typename") == "Playlist",
                  let uri = wrapper.str("_uri"), let name = data.str("name"), !name.isEmpty else { return nil }
            return SpotifyPlaylist(id: String(uri.split(separator: ":").last ?? ""), name: name,
                                   owner: data.obj("ownerV2")?.obj("data")?.str("name"),
                                   imageUrl: largestSource(data.obj("images")))
        }
        return (items, library.int("totalCount") ?? rawItems.count, rawItems.count)
    }

    static func parseTrackPage(_ root: [String: Any]) throws -> (items: [SpotifyTrack], total: Int, raw: Int) {
        guard let content = root.obj("data")?.obj("playlistV2")?.obj("content") else {
            throw SpotifyError.failed("Spotify playlist response was empty")
        }
        let rawItems = content.arr("items") ?? []
        let items: [SpotifyTrack] = rawItems.compactMap { element in
            guard let data = (element as? [String: Any])?.obj("itemV2")?.obj("data"),
                  let title = data.str("name"), !title.isEmpty,
                  let uri = data.str("uri") ?? data.str("_uri") else { return nil }
            return track(uri: uri, title: title, data: data, durationKey: "duration")
        }
        return (items, content.int("totalCount") ?? rawItems.count, rawItems.count)
    }

    static func parseLikedPage(_ root: [String: Any]) throws -> (items: [SpotifyTrack], total: Int, raw: Int) {
        guard let tracks = root.obj("data")?.obj("me")?.obj("library")?.obj("tracks") else {
            throw SpotifyError.failed("Spotify liked songs response was empty")
        }
        let rawItems = tracks.arr("items") ?? []
        let items: [SpotifyTrack] = rawItems.compactMap { element in
            guard let wrapper = (element as? [String: Any])?.obj("track"), let data = wrapper.obj("data"),
                  let title = data.str("name"), !title.isEmpty,
                  let uri = wrapper.str("_uri") ?? data.str("uri") else { return nil }
            return track(uri: uri, title: title, data: data, durationKey: data.obj("trackDuration") != nil ? "trackDuration" : "duration")
        }
        return (items, tracks.int("totalCount") ?? rawItems.count, rawItems.count)
    }

    private static func track(uri: String, title: String, data: [String: Any], durationKey: String) -> SpotifyTrack {
        let artists = (data.obj("artists")?.arr("items") ?? []).compactMap {
            ($0 as? [String: Any])?.obj("profile")?.str("name")
        }.filter { !$0.isEmpty }
        let album = data.obj("albumOfTrack")
        let sources = album?.obj("coverArt")?.arr("sources")?.compactMap { ($0 as? [String: Any])?.str("url") }
        return SpotifyTrack(id: String(uri.split(separator: ":").last ?? ""), title: title,
                            artist: artists.joined(separator: ", "), album: album?.str("name"),
                            durationMs: data.obj(durationKey)?.int("totalMilliseconds") ?? 0,
                            imageUrl: sources?.last)
    }

    /// The widest source of an image's first entry: Spotify lists sizes in no fixed order.
    static func largestSource(_ images: [String: Any]?) -> String? {
        let sources = (images?.arr("items")?.first as? [String: Any])?.arr("sources") ?? []
        return sources.compactMap { source -> (String, Int)? in
            guard let source = source as? [String: Any], let url = source.str("url") else { return nil }
            return (url, source.int("width") ?? 0)
        }.max { $0.1 < $1.1 }?.0
    }
}

// MARK: - Matching and import

enum SpotifyImporter {
    /// A Spotify playlist id is 22 base-62 characters.
    private static var idPattern: Regex<Substring> { #/^[A-Za-z0-9]{22}$/# }

    /// The playlist id in a link (`open.spotify.com/playlist/…`) or uri (`spotify:playlist:…`).
    static func extractPlaylistId(_ input: String) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("spotify:playlist:") {
            let rest = trimmed.dropFirst("spotify:playlist:".count)
            let id = String(rest.split(whereSeparator: { $0 == "?" || $0 == "/" }).first ?? "")
            return id.wholeMatch(of: idPattern) != nil ? id : nil
        }
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host?.lowercased(), host == "spotify.com" || host.hasSuffix(".spotify.com") else { return nil }
        let segments = url.pathComponents.filter { $0 != "/" }
        guard let index = segments.firstIndex(of: "playlist"), index + 1 < segments.count else { return nil }
        let id = segments[index + 1]
        return id.wholeMatch(of: idPattern) != nil ? id : nil
    }

    /// A public playlist's name and tracks, read from its embed page (no sign-in needed). The embed
    /// stops at 100 tracks; the rest come from the web player's query with the embed's own token.
    static func fetchPlaylist(_ playlistId: String, session: URLSession = BitChordHTTP.session) async throws -> (name: String, tracks: [SpotifyTrack]) {
        var request = URLRequest(url: URL(string: "https://open.spotify.com/embed/playlist/\(playlistId)")!)
        request.setValue(SpotifyLibrary.userAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status), let html = String(data: data, encoding: .utf8), !html.isEmpty else {
            throw SpotifyError.failed("Failed to load Spotify playlist (HTTP \(status))")
        }
        guard let start = html.range(of: #"<script id="__NEXT_DATA__" type="application/json">"#),
              let end = html.range(of: "</script>", range: start.upperBound..<html.endIndex),
              let root = try JSONSerialization.jsonObject(with: Data(html[start.upperBound..<end.lowerBound].utf8)) as? [String: Any]
        else { throw SpotifyError.failed("Could not read the Spotify playlist. Make sure it is public.") }
        let props = root.obj("props")?.obj("pageProps")
        guard let entity = props?.obj("state")?.obj("data")?.obj("entity") ?? props?.obj("entity") else {
            throw SpotifyError.failed("Spotify playlist missing or private")
        }
        let name = entity.str("name") ?? entity.str("title") ?? "Spotify playlist"
        let list = entity.arr("trackList") ?? entity.arr("tracks") ?? []
        var tracks: [SpotifyTrack] = list.enumerated().compactMap { index, element in
            guard let item = element as? [String: Any],
                  let title = (item.str("title") ?? item.str("name"))?.trimmingCharacters(in: .whitespaces), !title.isEmpty
            else { return nil }
            let artist = item.str("subtitle")
                ?? (item.arr("artists") ?? []).compactMap { ($0 as? [String: Any])?.str("name") }.joined(separator: ", ")
            let uri = item.str("uri") ?? "embed:\(index)"
            return SpotifyTrack(id: String(uri.split(separator: ":").last ?? ""), title: title,
                                artist: artist.trimmingCharacters(in: .whitespaces), album: nil,
                                durationMs: item.int("duration") ?? 0, imageUrl: nil)
        }
        guard !tracks.isEmpty else { throw SpotifyError.failed("No tracks found in this Spotify playlist.") }
        if tracks.count >= 100,
           let token = props?.obj("state")?.obj("settings")?.obj("session")?.str("accessToken") {
            tracks += (try? await remainingTracks(playlistId, token: token, start: tracks.count, session: session)) ?? []
        }
        return (name, tracks)
    }

    private static func remainingTracks(_ playlistId: String, token: String, start: Int, session: URLSession) async throws -> [SpotifyTrack] {
        var out: [SpotifyTrack] = []
        var offset = start
        while true {
            var components = URLComponents(string: "https://api-partner.spotify.com/pathfinder/v1/query")!
            components.queryItems = [
                URLQueryItem(name: "operationName", value: "fetchPlaylist"),
                URLQueryItem(name: "variables", value: #"{"uri":"spotify:playlist:\#(playlistId)","offset":\#(offset),"limit":100,"enableWatchFeedEntrypoint":false}"#),
                URLQueryItem(name: "extensions", value: #"{"persistedQuery":{"version":1,"sha256Hash":"19ff1327c29e99c208c86d7a9d8f1929cfdf3d3202a0ff4253c821f1901aa94d"}}"#),
            ]
            var request = URLRequest(url: components.url!)
            request.setValue(SpotifyLibrary.userAgent, forHTTPHeaderField: "User-Agent")
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue("WebPlayer", forHTTPHeaderField: "App-platform")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            let (data, response) = try await session.data(for: request)
            guard ((response as? HTTPURLResponse)?.statusCode ?? 0) < 300,
                  let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { break }
            let page = try SpotifyLibrary.parseTrackPage(root)
            out += page.items
            offset += page.raw
            if page.raw == 0 || offset >= page.total { break }
        }
        return out
    }

    /// The YouTube Music song that is `track`: the best candidate by title, artist, length and
    /// album over the matcher's queries (title and artist, then the title alone). Failing that,
    /// a search's first song only when it credits the same artist and runs within
    /// ``looseDurationSec`` of the Spotify track: taking whatever came first turned "Murder in My
    /// Mind" into another artist's "Booty in My Mind". A miss stays a greyed-out row, which is
    /// better than the wrong song. A search that failed (the network, not the catalogue) is tried
    /// once more. Matches are remembered (``SpotifyMatchCache``), so a playlist opens at once the
    /// second time.
    static func match(_ track: SpotifyTrack, repository: YTMusicRepository) async -> Song? {
        if let known = await SpotifyMatchCache.shared.song(for: track) { return known }
        let target = TrackMatcher.Target(track.title, track.artist,
                                         durationSec: track.durationMs > 0 ? track.durationMs / 1_000 : nil,
                                         album: track.album)
        var queries = TrackMatcher.queries(target)
        if queries.isEmpty { queries = [[track.title, track.artist].filter { !$0.isEmpty }.joined(separator: " ")] }
        var fallback: Song?
        for query in queries {
            if Task.isCancelled { return nil }
            guard let results = await search(query, repository: repository) else { continue }
            let candidates: [Song] = results.compactMap { result in
                if case let .track(song) = result { return song }
                return nil
            }
            if var found = TrackMatcher.best(candidates, target) {
                if found.thumbnailUrl == nil { found.thumbnailUrl = track.imageUrl }
                await SpotifyMatchCache.shared.remember(found, for: track)
                return found
            }
            if fallback == nil {
                fallback = candidates.first { candidate in
                    guard !track.artist.isEmpty, TrackMatcher.sharesArtist(track.artist, candidate.artist) else { return false }
                    guard let wanted = target.durationSec else { return true }
                    return TrackMatcher.withinSeconds(candidate, target, looseDurationSec)
                        || TrackMatcher.secondsOf(candidate.durationText) == nil && wanted > 0
                }
            }
        }
        guard var found = fallback else { return nil }
        if found.thumbnailUrl == nil { found.thumbnailUrl = track.imageUrl }
        await SpotifyMatchCache.shared.remember(found, for: track)
        return found
    }

    /// How far a same-artist fallback's runtime may stray from the Spotify track's.
    static let looseDurationSec = 15

    /// One search, tried a second time if the first failed for any reason other than leaving.
    private static func search(_ query: String, repository: YTMusicRepository) async -> [SearchResult]? {
        for attempt in 0..<2 {
            if Task.isCancelled { return nil }
            do {
                return try await repository.search(query: query, filter: .songs)
            } catch {
                if attempt == 0 { try? await Task.sleep(for: .milliseconds(600)) }
            }
        }
        return nil
    }
}

/// Spotify track id → its YouTube Music match, kept across launches in Caches so a playlist that
/// was opened before shows its songs at once instead of searching for every row again.
actor SpotifyMatchCache {
    static let shared = SpotifyMatchCache()

    private struct Entry: Codable {
        var song: Song
        /// The Spotify title and artist it was matched for: a stale entry (the id reused or the
        /// matcher changed its mind) is dropped rather than trusted.
        var title: String
        var artist: String
    }

    private var entries: [String: Entry]?
    private var saveTask: Task<Void, Never>?
    private static let limit = 20_000

    private static var fileURL: URL {
        URL.cachesDirectory.appending(path: "spotify-matches-v2.json")
    }

    func song(for track: SpotifyTrack) -> Song? {
        guard let entry = load()[track.id], entry.title == track.title, entry.artist == track.artist else { return nil }
        return entry.song
    }

    func remember(_ song: Song, for track: SpotifyTrack) {
        var all = load()
        all[track.id] = Entry(song: song, title: track.title, artist: track.artist)
        if all.count > Self.limit { all.removeAll() }
        entries = all
        scheduleSave()
    }

    private func load() -> [String: Entry] {
        if let entries { return entries }
        let loaded = (try? Data(contentsOf: Self.fileURL)).flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
        entries = loaded
        return loaded
    }

    /// Written a moment after the last change, not once per matched row.
    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self.save()
        }
    }

    private func save() {
        guard let entries, let data = try? JSONEncoder().encode(entries) else { return }
        try? data.write(to: Self.fileURL, options: .atomic)
    }
}

// MARK: - JSON helpers

private extension Dictionary where Key == String, Value == Any {
    func obj(_ key: String) -> [String: Any]? { self[key] as? [String: Any] }
    func arr(_ key: String) -> [Any]? { self[key] as? [Any] }
    func str(_ key: String) -> String? { self[key] as? String }
    func int(_ key: String) -> Int? {
        if let value = self[key] as? Int { return value }
        if let value = self[key] as? Double { return Int(value) }
        if let value = self[key] as? String { return Int(value) }
        return nil
    }
}

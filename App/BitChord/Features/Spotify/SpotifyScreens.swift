import BitChordCore
import PlaybackQueue
import SwiftUI
import Theming
import WebKit

// Ports Android 1.10's Spotify screens: the in-app sign-in (auth/SpotifyLoginScreen.kt), the
// library of the signed-in account (ui/screens/SpotifyLibraryScreen.kt), a Spotify playlist as a
// page whose songs play from YouTube Music (MainViewModel's spotify: pages) and the playlist import
// from a link (ui/components/SpotifyImportAlert.kt).

// MARK: - Sign-in

/// The real accounts.spotify.com page in a web view; once it lands on open.spotify.com the `sp_dc`
/// cookie is handed over. Only Spotify's pages and the identity providers it hands off to load.
struct SpotifyLoginView: View {
    let onConnected: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            SpotifyLoginWebView { cookie in
                onConnected(cookie)
                dismiss()
            }
            .ignoresSafeArea(edges: .bottom)
            .background(Color(red: 0.07, green: 0.07, blue: 0.07))
            .navigationTitle(L10n.spotifySignIn)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.cancel) { dismiss() }
                }
            }
        }
    }

    /// Signs the web views out of Spotify: forgetting the stored cookie alone would let the next
    /// "Sign in" walk straight back in on the jar's own copy.
    @MainActor
    static func clearWebSession() async {
        let store = WKWebsiteDataStore.default()
        let records = await store.dataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes())
        let spotify = records.filter { $0.displayName.localizedCaseInsensitiveContains("spotify") }
        await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), for: spotify)
    }
}

private struct SpotifyLoginWebView: UIViewRepresentable {
    let onConnected: (String) -> Void

    private static let loginURL = URL(string: "https://accounts.spotify.com/login?continue=https%3A%2F%2Fopen.spotify.com%2F")!

    func makeCoordinator() -> Coordinator { Coordinator(onConnected: onConnected) }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.allowsBackForwardNavigationGestures = true
        view.isOpaque = false
        view.backgroundColor = UIColor(red: 0.07, green: 0.07, blue: 0.07, alpha: 1)
        view.load(URLRequest(url: Self.loginURL))
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {}

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        private let onConnected: (String) -> Void
        private var sent = false
        private static let loginHosts = ["spotify.com", "scdn.co", "google.com", "gstatic.com", "facebook.com", "apple.com"]

        init(onConnected: @escaping (String) -> Void) {
            self.onConnected = onConnected
        }

        // Spotify's own pages and the identity providers its sign-in hands off to; anything else
        // is not part of logging in.
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let url = action.request.url else { return .cancel }
            if url.scheme == "about" { return .allow }
            guard url.scheme == "https", let host = url.host?.lowercased() else { return .cancel }
            return Self.loginHosts.contains { host == $0 || host.hasSuffix("." + $0) } ? .allow : .cancel
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard !sent, webView.url?.host?.lowercased() == "open.spotify.com" else { return }
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
                guard let self, !self.sent,
                      let cookie = cookies.first(where: { $0.name == "sp_dc" && $0.domain.hasSuffix("spotify.com") }),
                      !cookie.value.isEmpty else { return }
                self.sent = true
                // Hidden before handing over, so the web player it landed on doesn't flash up.
                webView.isHidden = true
                self.onConnected(cookie.value)
            }
        }
    }
}

// MARK: - Library

/// The signed-in Spotify account's playlists; a tap opens one as a playlist page.
struct SpotifyLibraryScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(AppSettings.self) private var settings
    @State private var playlists: [SpotifyPlaylist] = []
    @State private var loading = false
    @State private var error: String?
    @State private var signingIn = false
    @State private var enteringToken = false

    var body: some View {
        List {
            if settings.spotifySpdcToken.isEmpty {
                Section {
                    Text(L10n.spotifyConnectSubtitle).foregroundStyle(.secondary)
                    Button(L10n.spotifySignIn) { signingIn = true }
                        .fontWeight(.semibold)
                    Button(L10n.spotifyUseSpdcToken) { enteringToken = true }
                }
            } else {
                if loading && playlists.isEmpty {
                    HStack { Spacer(); ProgressView(); Spacer() }.listRowSeparator(.hidden)
                }
                if let error {
                    Text(error).foregroundStyle(.red).font(.subheadline)
                }
                if !loading && error == nil && playlists.isEmpty {
                    Text(L10n.spotifyEmptyPlaylists).foregroundStyle(.secondary)
                }
                ForEach(playlists) { playlist in
                    Button {
                        app.router.open(.spotifyPlaylist(SpotifyPlaylistRoute(playlist)))
                    } label: {
                        HStack(spacing: 14) {
                            ArtworkImage(playlist.imageUrl, pixels: ArtworkSize.row, cornerRadius: 8)
                                .frame(width: 52, height: 52)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(playlist.name).lineLimit(1)
                                if let owner = playlist.owner, !owner.isEmpty {
                                    Text(owner).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                            Spacer(minLength: 8)
                            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .listStyle(.plain)
        // The last row scrolls clear of the mini player and the tab bar (on iPad too).
        .collectionsListBottomInset()
        .navigationTitle(L10n.spotify)
        .boundedRefreshable { await load() }
        .task(id: settings.spotifySpdcToken) { await load() }
        .sheet(isPresented: $signingIn) {
            SpotifyLoginView { cookie in settings.spotifySpdcToken = cookie }
        }
        .sheet(isPresented: $enteringToken) {
            NavigationStack { SpotifyCanvasSetupScreen() }
        }
    }

    private func load() async {
        guard !settings.spotifySpdcToken.isEmpty else {
            playlists = []
            error = nil
            return
        }
        loading = true
        error = nil
        do {
            playlists = try await app.spotifyLibrary.playlists()
        } catch {
            self.error = error.localizedDescription
        }
        loading = false
    }
}

/// What a Spotify playlist page is opened with.
struct SpotifyPlaylistRoute: Hashable {
    let id: String
    let name: String
    let owner: String?
    let imageUrl: String?

    init(id: String, name: String, owner: String?, imageUrl: String?) {
        self.id = id
        self.name = name
        self.owner = owner
        self.imageUrl = imageUrl
    }

    init(_ playlist: SpotifyPlaylist) {
        id = playlist.id
        name = playlist.name
        owner = playlist.owner
        imageUrl = playlist.imageUrl
    }
}

// MARK: - Playlist page

/// A Spotify playlist whose rows turn into YouTube Music songs as they are matched; a row with no
/// match stays greyed out and is skipped when playing.
struct SpotifyPlaylistScreen: View {
    let route: SpotifyPlaylistRoute

    @Environment(AppModel.self) private var app
    @Environment(\.bottomAccessoryClearance) private var accessoryClearance
    @State private var rows: [Song] = []
    @State private var cover: String?
    @State private var error: String?
    @State private var loading = true
    @State private var showingMenu = false

    private static let parallelism = 4
    /// Matches are shown in batches: one list update per match re-lays out every row of a long
    /// playlist several times a second, on the main thread, while music plays.
    private static let batchSize = 8
    private static let batchInterval: Duration = .milliseconds(400)

    var body: some View {
        let artwork = cover ?? route.imageUrl
        // The same page as an album or a YouTube Music playlist (AlbumPlaylistScreen): the sleeve
        // across the top washed into the page, the title over it, the round buttons, the rows.
        ArtworkPaletteReader(artwork: artwork) { palette in
            GeometryReader { proxy in
                let artHeight = detailArtHeight(size: proxy.size, isArtist: false)
                ScrollView {
                    VStack(spacing: 0) {
                        header(artwork: artwork, palette: palette, artHeight: artHeight)
                        LazyVStack(spacing: 0) {
                            if let error {
                                MessageState(message: error, textColor: palette.onBackgroundVariantColor)
                            } else if loading && rows.isEmpty {
                                ForEach(0..<8, id: \.self) { _ in SongRowSkeleton() }
                            }
                            ForEach(Array(rows.enumerated()), id: \.offset) { index, song in
                                let pending = song.videoId.hasPrefix(SpotifyLibrary.pendingPrefix)
                                let missing = song.videoId.hasPrefix(SpotifyLibrary.missingPrefix)
                                CollectionsSongRow(
                                    song: song,
                                    subtitleColor: palette.onBackgroundVariantColor,
                                    titleColor: palette.onBackgroundColor,
                                    activeTint: palette.accentColor,
                                    swipeToQueue: !pending && !missing
                                ) {
                                    play(from: index)
                                } onMore: {
                                    guard !pending && !missing else { return }
                                    app.router.present(.songActions(song))
                                }
                                .opacity(pending ? 0.55 : missing ? 0.35 : 1)
                                .disabled(pending || missing)
                                .overlay(alignment: .bottomTrailing) {
                                    if missing {
                                        Text(L10n.spotifyTrackUnavailable)
                                            .font(.caption2)
                                            .foregroundStyle(palette.onBackgroundVariantColor)
                                            .padding(.trailing, 56)
                                            .padding(.bottom, 6)
                                    }
                                }
                                if index < rows.count - 1 { RowDivider(color: palette.dividerColor) }
                            }
                        }
                    }
                    .padding(.bottom, detailBottomInset(bottomInset: proxy.safeAreaInsets.bottom, isPlaying: app.player.currentSong != nil,
                                                        clearance: accessoryClearance))
                }
                .ignoresSafeArea(edges: .top)
            }
            .background(ArtworkWash(palette: palette))
            .environment(\.colorScheme, palette.background.luminance < 0.5 ? .dark : .light)
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .confirmationDialog(route.name, isPresented: $showingMenu, titleVisibility: .visible) {
            let onHome = HomePins.shared.contains(SpotifyPlaylistsFeed.browsePrefix + route.id)
            Button(onHome ? L10n.unpinFromHome : L10n.pinToHome) { togglePin() }
            Button(L10n.shuffle) { play(from: 0, shuffled: true) }
            Button(L10n.cancel, role: .cancel) {}
        }
    }

    private func header(artwork: String?, palette: ArtworkPalette, artHeight: CGFloat) -> some View {
        let ready = rows.contains(where: Self.playable)
        let size: CGFloat = 50
        return ZStack(alignment: .bottom) {
            DetailArtworkHeaderBackground(artwork: artwork, palette: palette, artHeight: artHeight,
                                          reduceBlur: app.settings.reduceDynamicBlur)
            VStack(spacing: 0) {
                Text(route.name)
                    .font(CollectionsType.headline)
                    .foregroundStyle(palette.onBackgroundColor)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .accessibilityAddTraits(.isHeader)
                Text(route.owner.flatMap { $0.isEmpty ? nil : "Spotify · \($0)" } ?? "Spotify")
                    .font(CollectionsType.title)
                    .foregroundStyle(palette.accentColor)
                    .lineLimit(1)
                    .padding(.top, 2)
                // "PLAYLIST • 24 TRACKS • 1H 32M", as every other playlist page shows it.
                let found = rows.filter(Self.playable)
                let meta = DetailText.headerLines(subtitle: "", type: .playlist, trackCount: rows.count,
                                                  playtime: found.playtime).meta
                if !meta.isEmpty {
                    Text(meta)
                        .font(CollectionsType.labelSmall)
                        .tracking(0.7)
                        .foregroundStyle(palette.onBackgroundVariantColor)
                        .lineLimit(1)
                        .padding(.top, 5)
                }
                HStack(spacing: 10) {
                    CircleIconButton(symbol: AppSymbol.shuffle, label: L10n.shuffle, size: size, haptic: .resume) {
                        play(from: 0, shuffled: true)
                    }
                    PlayPill(iconOnly: true, size: size) { play(from: 0) }
                    CircleIconButton(symbol: AppSymbol.more, label: L10n.more, size: size) {
                        showingMenu = true
                    }
                }
                .disabled(!ready)
                .opacity(ready ? 1 : 0.5)
                .padding(.top, 14)
            }
            .padding(.horizontal, CollectionsMetrics.headerGutter)
            .padding(.bottom, 14)
        }
    }

    /// Pins the playlist to Home or takes it off: the "…" button's menu, and the same as holding
    /// its card in the Library.
    private func togglePin() {
        let browseId = SpotifyPlaylistsFeed.browsePrefix + route.id
        let onHome = HomePins.shared.contains(browseId)
        let item = BrowseItem(browseId: browseId, title: route.name, subtitle: "Spotify",
                              thumbnailUrl: route.imageUrl, type: .playlist)
        if HomePins.shared.toggle(item) {
            app.player.notice = QueueNotice(message: onHome ? L10n.removedFromHome : L10n.pinnedToHome, symbol: "house")
        } else {
            app.player.notice = QueueNotice(message: L10n.homePinLimit(HomePins.limit), symbol: "house")
        }
    }

    private static func playable(_ song: Song) -> Bool {
        !song.videoId.hasPrefix(SpotifyLibrary.pendingPrefix) && !song.videoId.hasPrefix(SpotifyLibrary.missingPrefix)
    }

    private func play(from index: Int, shuffled: Bool = false) {
        let ready = rows.enumerated().filter { Self.playable($0.element) }
        guard !ready.isEmpty else { return }
        var songs = ready.map(\.element)
        var start = ready.firstIndex { $0.offset >= index } ?? 0
        if shuffled {
            songs.shuffle()
            start = 0
        }
        _ = app.player.play(songs, startAt: start, source: QueueSource(title: route.name, type: .browse, id: "spotify:playlist:" + route.id))
    }

    private func load() async {
        let library = app.spotifyLibrary
        let repository = app.repository
        let id = route.id
        Task { if let big = await library.cover(id) { cover = big } }
        let tracks: [SpotifyTrack]
        do {
            tracks = try await library.tracks(id) { soFar in
                await MainActor.run {
                    // New rows arrive pending; rows already matched keep their match.
                    let known = rows.count
                    rows += soFar.dropFirst(known).map(\.pendingSong)
                }
            }
        } catch {
            self.error = error.localizedDescription
            loading = false
            return
        }
        loading = false
        guard !tracks.isEmpty else {
            error = L10n.spotifyEmptyTracks
            return
        }
        await withTaskGroup(of: (Int, Song?).self) { group in
            var next = 0
            func enqueue() {
                // Leaving the page cancels the load; nothing more is searched for it.
                guard next < tracks.count, !Task.isCancelled else { return }
                let index = next
                let track = tracks[index]
                next += 1
                group.addTask {
                    // A search cut short by leaving the page is not a song that isn't there.
                    let match = await SpotifyImporter.match(track, repository: repository)
                    if match == nil && Task.isCancelled { return (index, nil) }
                    var missing = track.pendingSong
                    missing.videoId = SpotifyLibrary.missingPrefix + track.id
                    return (index, match ?? missing)
                }
            }
            for _ in 0..<Self.parallelism { enqueue() }
            var matched: [(Int, Song)] = []
            var shown = ContinuousClock.now
            for await (index, song) in group {
                if let song { matched.append((index, song)) }
                enqueue()
                if matched.count >= Self.batchSize || ContinuousClock.now - shown >= Self.batchInterval {
                    show(matched)
                    matched.removeAll()
                    shown = .now
                }
            }
            show(matched)
        }
    }

    /// Puts matched songs into their rows with one update.
    private func show(_ matched: [(Int, Song)]) {
        guard !matched.isEmpty else { return }
        var updated = rows
        for (index, song) in matched where index < updated.count { updated[index] = song }
        rows = updated
    }
}

// MARK: - Import from a link

/// Paste a Spotify playlist link, match its songs on YouTube Music and keep them as a playlist on
/// the YouTube Music account. Songs that matched nothing are listed rather than dropped silently.
struct SpotifyImportSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var link = ""
    @State private var privacy: PlaylistPrivacy = .private
    @State private var working = false
    @State private var status: String?
    @State private var failed = false
    @State private var unmatched: [SpotifyTrack]?

    var body: some View {
        NavigationStack {
            Form {
                if let unmatched {
                    Section {
                        Text(L10n.spotifyImportUnmatched(unmatched.count))
                        ForEach(unmatched) { track in
                            Text(track.artist.isEmpty ? track.title : "\(track.title) · \(track.artist)")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                } else {
                    Section {
                        TextField(L10n.spotifyImportHint, text: $link)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                            .disabled(working)
                        if app.accounts.isSignedIn {
                            Picker(L10n.whoCanSeeIt, selection: $privacy) {
                                ForEach(PlaylistPrivacy.allCases, id: \.self) { option in
                                    Text(option.label).tag(option)
                                }
                            }
                            .disabled(working)
                        }
                    } footer: {
                        Text(status ?? L10n.spotifyImportDescription)
                            .foregroundStyle(failed ? .red : .secondary)
                    }
                }
            }
            .navigationTitle(L10n.spotifyImportTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(unmatched == nil ? L10n.cancel : L10n.done) { dismiss() }.disabled(working)
                }
                if unmatched == nil {
                    ToolbarItem(placement: .confirmationAction) {
                        if working {
                            ProgressView()
                        } else {
                            Button(L10n.spotifyImportButton) { start() }
                                .disabled(link.trimmingCharacters(in: .whitespaces).isEmpty || !app.accounts.isSignedIn)
                        }
                    }
                }
            }
            .onAppear {
                if !app.accounts.isSignedIn {
                    status = L10n.signInYoutubeMusic
                    failed = true
                }
            }
        }
        .interactiveDismissDisabled(working)
    }

    private func start() {
        guard let id = SpotifyImporter.extractPlaylistId(link) else {
            status = L10n.spotifyImportInvalid
            failed = true
            return
        }
        working = true
        failed = false
        status = L10n.spotifyImportFetching
        let repository = app.repository
        let privacy = privacy
        Task {
            do {
                let (name, tracks) = try await SpotifyImporter.fetchPlaylist(id)
                var matched = [Song?](repeating: nil, count: tracks.count)
                var done = 0
                await withTaskGroup(of: (Int, Song?).self) { group in
                    var next = 0
                    func enqueue() {
                        guard next < tracks.count else { return }
                        let index = next
                        let track = tracks[index]
                        next += 1
                        group.addTask { (index, await SpotifyImporter.match(track, repository: repository)) }
                    }
                    for _ in 0..<4 { enqueue() }
                    for await (index, song) in group {
                        matched[index] = song
                        done += 1
                        status = L10n.spotifyImportMatching(done, tracks.count)
                        enqueue()
                    }
                }
                let songs = matched.compactMap { $0 }
                guard !songs.isEmpty else { throw SpotifyError.failed(L10n.spotifyImportNone) }
                var seen = Set<String>()
                let ids = songs.map(\.videoId).filter { seen.insert($0).inserted }
                _ = try await repository.createPlaylist(title: name, privacy: privacy, videoIds: ids)
                let missed = tracks.indices.filter { matched[$0] == nil }.map { tracks[$0] }
                working = false
                status = L10n.spotifyImportDone(name)
                if missed.isEmpty { dismiss() } else { unmatched = missed }
            } catch {
                status = L10n.spotifyImportFailed(error.localizedDescription)
                failed = true
                working = false
            }
        }
    }
}

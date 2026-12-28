import BitChordCore
import InnerTube
import SwiftUI
import UIKit

/// The playlists beside every page on an iPad: the ones the Library shows, in the same order and
/// with the same menu when held. Settings → Theme & colours puts it away.
struct PlaylistSidebar: View {
    static let settingKey = "playlist_sidebar"
    private static let width: CGFloat = 264
    /// Below this the page beside it would be a phone's.
    private static let smallestWindow: CGFloat = 800

    /// Whether a window this wide has room for it.
    static func fits(_ width: CGFloat) -> Bool { width >= smallestWindow }

    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(\.colorScheme) private var scheme

    private var store: CollectionsStore { CollectionsStore.shared(for: model) }

    var body: some View {
        let store = store
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                header(store)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        account(store)
                        downloaded(store)
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 16)
                }
            }
            .frame(width: Self.width)
            Divider().ignoresSafeArea()
        }
        .background {
            (settings.oledBlack(in: scheme) ? Color.black : Color(.secondarySystemBackground)).ignoresSafeArea()
        }
        .task(id: store.service.listenerKey) { await store.loadLibraryIfNeeded() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sidebar")
    }

    private func header(_ store: CollectionsStore) -> some View {
        HStack {
            Text(L10n.playlists)
                .font(AppTheme.Typeface.headline)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            if store.service.isSignedIn {
                Button {
                    Haptics.shared.play(.tap)
                    model.router.present(.playlistPicker([]))
                } label: {
                    Image(systemName: "plus")
                        .font(.headline)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(L10n.newPlaylist)
                .accessibilityIdentifier("sidebar.new")
            }
        }
        .frame(minHeight: 44)
        .padding(.leading, 16)
        .padding(.trailing, 4)
        .padding(.vertical, 6)
    }

    @ViewBuilder
    private func account(_ store: CollectionsStore) -> some View {
        if !store.service.isSignedIn {
            MessageState(message: L10n.librarySignInDescription, actionLabel: L10n.signIn) {
                model.router.present(.googleSignIn)
            }
        } else {
            switch store.library {
            case .loading:
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .padding(.top, 24)
            case .error(let message):
                MessageState(message: message, actionLabel: L10n.retry) {
                    Task { await store.loadLibrary() }
                }
            case .success(let page):
                rows(LibraryShelves.playlists(page, pinned: settings.pinnedPlaylists).items)
            }
        }
    }

    /// The playlists downloaded whole, which open without the network.
    @ViewBuilder
    private func downloaded(_ store: CollectionsStore) -> some View {
        let items = LibraryShelves.downloadedPlaylists(store.service.downloadedPlaylists)
        if !items.isEmpty {
            Text(L10n.onDevice)
                .font(AppTheme.Typeface.label)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.top, 18)
                .padding(.bottom, 4)
                .accessibilityAddTraits(.isHeader)
            rows(items)
        }
    }

    private func rows(_ items: [ShelfItem]) -> some View {
        let shown = model.router.path(for: model.router.selectedTab).last?.page
        let pinned = settings.pinnedPlaylists
        return ForEach(Array(items.enumerated()), id: \.offset) { _, item in
            let route = LibraryShelves.route(for: item)
            LibraryShelfRow(item: item, isPinned: item.browseId.map(pinned.contains) ?? false, artSize: 40)
                .padding(.horizontal, 8)
                .background {
                    if let route, route.page == shown {
                        RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.1))
                    }
                }
                .onTapGesture {
                    guard let route else { return }
                    Haptics.shared.play(.select)
                    model.router.showPlaylist(route)
                }
                .onLongPressGesture(minimumDuration: 0.4) { hold(item) }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(route != nil && route?.page == shown ? [.isButton, .isSelected] : .isButton)
                .accessibilityIdentifier("sidebar.playlist")
        }
    }

    /// The menu of the Library's card. A Spotify playlist's own is the Library's alone.
    private func hold(_ item: ShelfItem) {
        guard !SpotifyPlaylistsFeed.isSpotify(item.browseId), let browse = item.asBrowseItem() else { return }
        Haptics.shared.play(.tap)
        model.router.present(.browseActions(browse))
    }
}

/// Moves the large titles of a navigation stack in from the sidebar's edge. The system gives a bar
/// its side margins only where it touches the window's, so beside the sidebar a title sat against
/// the line between the two.
struct LargeTitleInset: UIViewControllerRepresentable {
    let inset: CGFloat

    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) { controller.inset = inset }

    final class Controller: UIViewController {
        var inset: CGFloat = 0 {
            didSet { if inset != oldValue { apply() } }
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            apply()
        }

        private func apply() {
            guard let bar = navigationController?.navigationBar else { return }
            guard inset > 0 else {
                if bar.largeTitleTextAttributes != nil { bar.largeTitleTextAttributes = nil }
                return
            }
            let style = NSMutableParagraphStyle()
            style.firstLineHeadIndent = inset
            style.lineBreakMode = .byTruncatingTail
            bar.largeTitleTextAttributes = [.paragraphStyle: style]
        }
    }
}

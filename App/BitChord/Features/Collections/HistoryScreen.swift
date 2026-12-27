import BitChordCore
import PlaybackQueue
import SwiftUI

/// What the account has been listening to, most recent first (ports ui/screens/HistoryScreen.kt).
///
/// A plain list rather than a page with a header: no single cover stands for a history. It is
/// divided into the days YouTube Music gives it, with a search over titles and artists. Tapping a
/// row plays it with the rest of the history behind it — the list doubles as a queue already
/// approved once. Loaded on every visit; signed out, it says so.
struct HistoryScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(PlayerController.self) private var player
    @State private var query = ""

    private var store: CollectionsStore { CollectionsStore.shared(for: model) }

    var body: some View {
        let store = store
        ScrollView {
            LazyVStack(spacing: 0) {
                switch store.history {
                case .loading:
                    ForEach(0..<10, id: \.self) { _ in SongRowSkeleton() }
                case .error(let message) where !store.service.isSignedIn:
                    MessageState(message: message, actionLabel: L10n.signIn) {
                        model.router.present(.googleSignIn)
                    }
                case .error(let message):
                    MessageState(message: message, actionLabel: L10n.tryAgain) {
                        Task { await store.loadHistory() }
                    }
                case .success(let days):
                    list(days)
                }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .collectionsListBottomInset()
        .navigationTitle(L10n.history)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: store.service.listenerKey) { await store.loadHistory() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.history")
    }

    @ViewBuilder
    private func list(_ days: [HistoryDay]) -> some View {
        ListSearchField(prompt: L10n.findInHistory, query: $query, gutter: CollectionsMetrics.gutter, identifier: "history.search")
        let found = Self.matching(days, query: query)
        if found.isEmpty {
            MessageState(message: L10n.noResults)
        }
        // Keyed by position as well: a list keyed on something that could repeat (a song is there
        // once for each day it was played) is one bad response from a crash.
        ForEach(Array(found.enumerated()), id: \.offset) { _, day in
            if !day.title.isEmpty { CollectionsSectionHeader(title: day.title) }
            ForEach(Array(day.songs.enumerated()), id: \.offset) { index, song in
                CollectionsSongRow(song: song) {
                    play(song, of: day, in: days)
                } onMore: {
                    model.router.present(.songActions(song))
                }
                .prefetchingCovers(after: index, in: day.songs) { [$0.thumbnailUrl] }
                if index < day.songs.count - 1 { RowDivider(color: Color(.separator).opacity(0.5)) }
            }
        }
    }

    /// The songs whose title or artist hold every word typed, under their days.
    static func matching(_ days: [HistoryDay], query: String) -> [HistoryDay] {
        days.compactMap { day in
            let songs = PlaylistFilter.filter(day.songs, query: query) { "\($0.title) \($0.artist)" }
            return songs.isEmpty ? nil : HistoryDay(title: day.title, songs: songs)
        }
    }

    /// A search narrows what is shown, not what plays after it: the queue is the whole history.
    private func play(_ song: Song, of day: HistoryDay, in days: [HistoryDay]) {
        let position = days.firstIndex { $0.title == day.title && $0.songs.contains(song) } ?? 0
        let queue = days.queue(startingAt: song, inDay: position)
        // The queue doesn't carry the history rows' removal tokens.
        let songs = queue.songs.map { song -> Song in
            var copy = song
            copy.feedbackToken = nil
            return copy
        }
        player.play(songs, startAt: queue.index, source: QueueSource(title: L10n.history, type: .history))
    }
}

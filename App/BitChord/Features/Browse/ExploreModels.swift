import BitChordCore
import Foundation
import os

private let exploreLog = Logger(subsystem: "com.music.bitchord", category: "Explore")

/// Explore's categories (ports `loadExplore` / `fetchExplore` / `loadMoodGenreArtwork` from
/// ui/MainViewModel.kt).
@MainActor
@Observable
final class ExploreModel {
    private(set) var state: LoadState<[MoodGenreSection]> = .loading
    private(set) var hasLoaded = false
    private var generation = 0
    private var artworkTask: Task<Void, Never>?

    /// How many category covers are looked up at once — enough to fill the grid quickly without
    /// saturating the browse client or holding up the category list.
    static let artworkConcurrency = 4

    func load(_ catalog: BrowseCatalog) async {
        hasLoaded = true
        state = .loading
        await fetch(catalog, preserveExisting: false)
    }

    /// Pull to refresh: runs outside SwiftUI's cancellable refreshable task and keeps the grid up if offline.
    func refresh(_ catalog: BrowseCatalog) async {
        let hadContent = state.value != nil
        await Task { await self.fetch(catalog, preserveExisting: hadContent) }.value
    }

    private func fetch(_ catalog: BrowseCatalog, preserveExisting: Bool) async {
        generation += 1
        let mine = generation
        artworkTask?.cancel()
        let next: LoadState<[MoodGenreSection]>
        do {
            let sections = try await catalog.moodAndGenres()
            next = sections.isEmpty ? .error(L10n.nothingToExplore) : .success(sections)
        } catch is CancellationError {
            return
        } catch {
            exploreLog.error("Explore fetch failed: \(error.localizedDescription, privacy: .public)")
            if preserveExisting, state.value != nil { return }
            next = .error(BrowseErrorText.friendly(error))
        }
        guard mine == generation else { return }
        if preserveExisting, next.value == nil, state.value != nil { return }
        state = next
        if let sections = next.value { loadArtwork(for: sections, catalog: catalog) }
    }

    /// Category buttons carry no picture of their own: each borrows the first cover from the
    /// playlists it opens, a few at a time, filled in as they arrive.
    private func loadArtwork(for sections: [MoodGenreSection], catalog: BrowseCatalog) {
        artworkTask?.cancel()
        let items = sections.flatMap(\.items)
        let mine = generation
        artworkTask = Task { [weak self] in
            await withTaskGroup(of: (MoodGenre, String?).self) { group in
                var next = 0
                func enqueue() {
                    guard next < items.count else { return }
                    let item = items[next]
                    next += 1
                    group.addTask { (item, try? await catalog.moodGenreArtwork(browseId: item.browseId, params: item.params)) }
                }
                for _ in 0..<Self.artworkConcurrency { enqueue() }
                // Shown a handful at a time: each update rebuilds every category button.
                var arrived: [(MoodGenre, String)] = []
                while let (item, artwork) = await group.next() {
                    if Task.isCancelled { break }
                    if let artwork { arrived.append((item, artwork)) }
                    enqueue()
                    if arrived.count >= Self.artworkBatch {
                        self?.apply(arrived, generation: mine)
                        arrived.removeAll()
                    }
                }
                if !Task.isCancelled { self?.apply(arrived, generation: mine) }
            }
        }
    }

    private static let artworkBatch = 8

    private func apply(_ arrived: [(MoodGenre, String)], generation mine: Int) {
        guard !arrived.isEmpty, mine == generation, let sections = state.value else { return }
        var artwork: [String: String] = [:]
        for (item, url) in arrived { artwork["\(item.browseId)|\(item.params ?? "")"] = url }
        state = .success(sections.map { section in
            var section = section
            section.items = section.items.map { current in
                guard let url = artwork["\(current.browseId)|\(current.params ?? "")"] else { return current }
                var updated = current
                updated.thumbnailUrl = url
                return updated
            }
            return section
        })
    }
}

/// One category's playlists (ports `openMoodGenre` from ui/MainViewModel.kt).
@MainActor
@Observable
final class MoodGenreModel {
    private(set) var state: LoadState<[HomeShelf]> = .loading
    private(set) var hasLoaded = false
    private var generation = 0

    func load(_ category: MoodGenre, catalog: BrowseCatalog) async {
        generation += 1
        let mine = generation
        hasLoaded = true
        state = .loading
        let next: LoadState<[HomeShelf]>
        do {
            let shelves = try await catalog.moodGenreShelves(browseId: category.browseId, params: category.params)
            next = shelves.isEmpty ? .error(L10n.nothingToExplore) : .success(shelves)
        } catch is CancellationError {
            return
        } catch {
            exploreLog.error("MoodGenre load failed: \(error.localizedDescription, privacy: .public)")
            next = .error(BrowseErrorText.friendly(error))
        }
        guard mine == generation else { return }
        state = next
    }
}

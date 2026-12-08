import BitChordCore
import Foundation
import os

private let homeFeedLog = Logger(subsystem: "com.music.bitchord", category: "HomeFeed")

/// Home's feed (ports the home half of ui/MainViewModel.kt: `loadHome`, `refreshHome`,
/// `loadMoreHome`, `publishHomeShelves`).
///
/// The first page is a fan-out, each part published as it lands: YouTube Music's core feed, one
/// browse per supplement (New releases, Explore), and — signed in — "Recently played", which owns
/// the head of the page and has its own skeleton there. Shelves are de-duplicated by title across
/// all of them, and a newer load (or a different listener) makes every older answer harmless.
@MainActor
@Observable
final class HomeFeedModel {
    private(set) var state: LoadState<[HomeShelf]> = .loading
    /// Signed in and the history request is still out: Recents' skeleton leads the page.
    private(set) var recentlyPlayedLoading = false
    /// Pull to refresh in flight (the content stays up).
    private(set) var refreshing = false
    /// Whether the tail should show a loading shelf: a continuation page, or a first-page request
    /// still on its way (Android's `homeLoadingMore`).
    var loadingMore: Bool { pagingMore || pendingShelves > 0 }
    /// The listener the current feed belongs to; a change reloads.
    private(set) var loadedFor: String??
    /// The page each listener had when we left them, keyed by `listenerKey`, so switching back
    /// paints at once while the first page is fetched behind it (beyond Android, whose
    /// `ListenerSnapshot` has no home). The key is `loadedFor`, whose page is on screen, so one
    /// listener's shelves are never filed under another's. Signing out drops them all.
    private var snapshots: [String: [HomeShelf]] = [:]

    private(set) var continuation: String?
    private var pagingMore = false
    private var pendingShelves = 0
    private var seenTitles: Set<String> = []
    private var generation = 0
    private let supplementIds: [String]
    private static let recentsFeedKey = "recents"

    init(supplementIds: [String] = BrowseCatalogDefaults.homeSupplementBrowseIds) {
        self.supplementIds = supplementIds
    }

    /// Whether the feed was loaded for `listener` (nil = signed out).
    func isLoaded(for listener: String?) -> Bool { loadedFor == .some(listener) }

    /// The first page, from scratch: the page drops back to its skeleton, or, for a listener we
    /// switched away from, to the shelves they had then.
    func load(_ catalog: BrowseCatalog, listener: String?, signedIn: Bool) async {
        if listener == nil {
            snapshots.removeAll()
        } else if case .some(.some(let leaving)) = loadedFor, leaving != listener, let shelves = state.value {
            snapshots[leaving] = shelves
        }
        generation += 1
        let mine = generation
        loadedFor = .some(listener)
        // A cold launch has no snapshot in memory: the page the listener had last time, off the
        // disk, paints at once instead of a skeleton for the seconds the first requests take.
        let snapshot = listener.flatMap { snapshots.removeValue(forKey: $0) }
            ?? (state.value == nil ? HomeFeedDiskCache.read(listener: listener) : nil)
        state = snapshot.map { LoadState.success($0) } ?? .loading
        continuation = nil
        // Only what this load has published: a snapshot's shelves are stand-ins, each replaced in
        // place by its fresh copy as it lands, never a reason to drop that copy.
        seenTitles.removeAll()
        pagingMore = false
        // The snapshot's own Recents (or its lack of one) stands in for the skeleton.
        recentlyPlayedLoading = signedIn && snapshot == nil
        pendingShelves = 1 + supplementIds.count

        await withTaskGroup(of: Void.self) { group in
            group.addTask { @MainActor in
                defer { self.shelfRequestSettled(mine) }
                do {
                    let feed = try await catalog.home()
                    guard self.generation == mine else { return }
                    self.continuation = feed.continuation
                    self.publish(feed.shelves)
                } catch {
                    guard self.generation == mine, self.state.value == nil else { return }
                    if error is CancellationError { return }
                    self.state = .error(BrowseErrorText.friendly(error))
                }
            }
            if signedIn {
                group.addTask { @MainActor in
                    let recent = try? await catalog.homeRecentlyPlayed()
                    guard self.generation == mine else { return }
                    self.recentlyPlayedLoading = false
                    if let recent { self.publish([recent], prepend: true) }
                }
            }
            for browseId in supplementIds {
                group.addTask { @MainActor in
                    defer { self.shelfRequestSettled(mine) }
                    guard let shelves = try? await catalog.homeSupplement(browseId: browseId),
                          self.generation == mine else { return }
                    self.publish(shelves)
                }
            }
        }
        // Every request has answered: a snapshot shelf the fresh page didn't carry goes, so the
        // page ends as a load from scratch would have. If nothing was published (every request
        // failed or came back empty, which leaves a load from scratch on its skeleton or an error),
        // the listener's own shelves stay up instead.
        if snapshot != nil, generation == mine, !seenTitles.isEmpty, let shelves = state.value {
            state = .success(shelves.filter { seenTitles.contains($0.feedKey) })
        }
        if generation == mine, !seenTitles.isEmpty, let shelves = state.value, !shelves.isEmpty {
            HomeFeedDiskCache.write(shelves, listener: listener)
        }
    }

    /// Pull to refresh: re-fetches the core feed, Recents, and supplements without blanking the page.
    ///
    /// The fetch runs in a task of its own, as Android's runs in `viewModelScope`. SwiftUI cancels
    /// the task `refreshable` hands us while the pull is still in flight, so fetching on that one
    /// failed every time ("home failed: cancelled") and the spinner dropped with nothing refreshed.
    func refresh(_ catalog: BrowseCatalog, listener: String?, signedIn: Bool) async {
        await Task { await fetchRefresh(catalog, listener: listener, signedIn: signedIn) }.value
    }

    private enum RefreshOutcome: Sendable {
        case core(Result<HomeFeed, Error>)
        case recents(HomeShelf?)
        case supplement(String, [HomeShelf])
    }

    private func fetchRefresh(_ catalog: BrowseCatalog, listener: String?, signedIn: Bool) async {
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        generation += 1
        let mine = generation
        loadedFor = .some(listener)
        pagingMore = false
        pendingShelves = 0

        let preservedRecents = signedIn
            ? state.value?.first(where: { $0.feedKey == Self.recentsFeedKey })
            : nil

        var coreLanded = false
        var coreFailure: Error?
        var freshRecents: HomeShelf?
        var recentsFinished = !signedIn
        var landedSupplements: [String: [HomeShelf]] = [:]

        await withTaskGroup(of: RefreshOutcome.self) { group in
            group.addTask {
                do {
                    return .core(.success(try await catalog.home()))
                } catch {
                    if !(error is CancellationError) {
                        homeFeedLog.error("Home refresh core fetch failed: \(error.localizedDescription, privacy: .public)")
                    }
                    return .core(.failure(error))
                }
            }
            if signedIn {
                group.addTask {
                    do {
                        return .recents(try await catalog.homeRecentlyPlayed())
                    } catch {
                        if !(error is CancellationError) {
                            homeFeedLog.error("Home refresh recents fetch failed: \(error.localizedDescription, privacy: .public)")
                        }
                        return .recents(nil)
                    }
                }
            }
            for browseId in supplementIds {
                group.addTask {
                    do {
                        return .supplement(browseId, try await catalog.homeSupplement(browseId: browseId))
                    } catch {
                        if !(error is CancellationError) {
                            homeFeedLog.error("Home refresh supplement \(browseId, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
                        }
                        return .supplement(browseId, [])
                    }
                }
            }

            for await outcome in group {
                guard generation == mine, loadedFor == .some(listener) else { continue }
                switch outcome {
                case .core(.success(let feed)):
                    coreLanded = true
                    continuation = feed.continuation
                    seenTitles.removeAll()
                    var rebuilt: [HomeShelf] = []
                    // Keep Recents anchored at index 0 while homeRecentlyPlayed finishes to avoid layout jump.
                    if signedIn, let recents = freshRecents ?? (recentsFinished ? nil : preservedRecents) {
                        seenTitles.insert(recents.feedKey)
                        rebuilt.append(recents)
                    }
                    for shelf in feed.shelves {
                        appendUniqueShelf(shelf, to: &rebuilt)
                    }
                    for browseId in supplementIds {
                        if let extra = landedSupplements[browseId] {
                            for shelf in extra {
                                appendUniqueShelf(shelf, to: &rebuilt)
                            }
                        }
                    }
                    if !rebuilt.isEmpty {
                        state = .success(rebuilt)
                    }
                case .core(.failure(let error)):
                    if !(error is CancellationError) {
                        coreFailure = error
                    }
                case .recents(let recent):
                    recentsFinished = true
                    if let recent {
                        freshRecents = recent
                        if coreLanded {
                            publish([recent], prepend: true)
                        } else if var existing = state.value {
                            existing.removeAll { $0.feedKey == recent.feedKey }
                            state = .success([recent] + existing)
                        }
                    } else if coreLanded, let existing = state.value {
                        // Drop stale Recents only after a successful empty history fetch if previously preserved.
                        state = .success(existing.filter { $0.feedKey != Self.recentsFeedKey })
                    }
                case .supplement(let browseId, let shelves):
                    landedSupplements[browseId] = shelves
                    if coreLanded {
                        publish(shelves)
                    }
                }
            }
        }

        guard generation == mine, loadedFor == .some(listener) else { return }
        if !coreLanded, state.value == nil, let coreFailure {
            state = .error(BrowseErrorText.friendly(coreFailure))
        }
        if coreLanded, let shelves = state.value, !shelves.isEmpty {
            HomeFeedDiskCache.write(shelves, listener: listener)
        }
    }

    /// The next page, as the list nears its end. A no-op while a page is in flight, once the feed
    /// is exhausted, or before the first page landed — `continuation` covers all three.
    func loadMore(_ catalog: BrowseCatalog) async {
        guard let token = continuation, !pagingMore else { return }
        let mine = generation
        pagingMore = true
        defer { if generation == mine { pagingMore = false } }
        guard let feed = try? await catalog.moreHome(token: token), generation == mine else { return }
        let existing = (state.value ?? []).filter { seenTitles.contains($0.feedKey) }
        var published = existing
        var added: [HomeShelf] = []
        for shelf in feed.shelves {
            guard let accepted = acceptShelf(shelf, against: published) else { continue }
            published.append(accepted)
            added.append(accepted)
        }
        // A page with nothing new means the feed has looped back on itself rather than run dry
        // with a token still attached: treat it as exhausted so scrolling can't spin here.
        continuation = added.isEmpty ? nil : feed.continuation
        if !added.isEmpty { state = .success((state.value ?? []) + added) }
    }

    private func shelfRequestSettled(_ mine: Int) {
        guard generation == mine else { return }
        pendingShelves = max(0, pendingShelves - 1)
    }

    /// `publishHomeShelves`: appends unseen shelves; a prepended shelf (Recents) replaces any shelf
    /// of the same title, since YouTube's core home can carry a stale "Recently played" of its own.
    /// An unseen shelf whose title is already on the page is a snapshot's stand-in: it is replaced
    /// where it stands, so the core feed, the supplements and Recents can land in any order over a
    /// snapshot without one of them dropping or doubling another's shelves.
    private func publish(_ shelves: [HomeShelf], prepend: Bool = false) {
        var page = state.value ?? []
        if prepend {
            let clean = shelves.map(Self.dedupedItems)
            let replacing = Set(clean.map(\.feedKey))
            seenTitles.formUnion(replacing)
            state = .success(clean + page.filter { !replacing.contains($0.feedKey) })
            return
        }
        var published = page.filter { seenTitles.contains($0.feedKey) }
        var added: [HomeShelf] = []
        for shelf in shelves {
            guard let accepted = acceptShelf(shelf, against: published) else { continue }
            published.append(accepted)
            added.append(accepted)
        }
        guard !added.isEmpty else { return }
        for shelf in added {
            if let index = page.firstIndex(where: { $0.feedKey == shelf.feedKey }) {
                page[index] = shelf
            } else {
                page.append(shelf)
            }
        }
        state = .success(page)
    }

    private func appendUniqueShelf(_ shelf: HomeShelf, to target: inout [HomeShelf]) {
        guard let accepted = acceptShelf(shelf, against: target) else { return }
        target.append(accepted)
    }

    /// Drops duplicate items inside a shelf and skips shelves whose title or item set substantially
    /// overlaps one already accepted (e.g. `Albums & singles` vs `New albums & singles`), while
    /// never letting `Recents` suppress regular shelves.
    private func acceptShelf(_ shelf: HomeShelf, against existing: [HomeShelf]) -> HomeShelf? {
        let cleaned = Self.dedupedItems(shelf)
        guard !cleaned.items.isEmpty else { return nil }
        guard !seenTitles.contains(cleaned.feedKey) else { return nil }
        if cleaned.feedKey != Self.recentsFeedKey {
            let candidateKeys = Set(cleaned.items.map(Self.itemKey))
            let candidateTopic = Self.canonicalShelfTopic(cleaned.title)
            let overlapsExisting = existing.contains { prior in
                guard prior.feedKey != Self.recentsFeedKey else { return false }
                let priorKeys = Set(prior.items.map(Self.itemKey))
                let overlap = candidateKeys.intersection(priorKeys).count
                guard overlap > 0 else { return false }
                let smaller = min(candidateKeys.count, priorKeys.count)
                if candidateTopic == Self.canonicalShelfTopic(prior.title), candidateTopic == "albums & singles" {
                    return true
                }
                return overlap * 2 >= smaller
            }
            if overlapsExisting {
                seenTitles.insert(cleaned.feedKey)
                return nil
            }
        }
        seenTitles.insert(cleaned.feedKey)
        return cleaned
    }

    private static func canonicalShelfTopic(_ title: String) -> String {
        let lower = title.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: " and ", with: " & ")
        return lower.hasPrefix("new ") ? String(lower.dropFirst(4)) : lower
    }

    private static func dedupedItems(_ shelf: HomeShelf) -> HomeShelf {
        var seen = Set<String>()
        var updated = shelf
        updated.items = shelf.items.filter { seen.insert(itemKey($0)).inserted }
        return updated
    }

    private static func itemKey(_ item: ShelfItem) -> String {
        if let videoId = item.videoId, !videoId.isEmpty { return "v:\(videoId)" }
        if let browseId = item.browseId, !browseId.isEmpty { return "b:\(browseId)" }
        return "t:\(item.title.lowercased())|\(item.subtitle.lowercased())"
    }
}

/// The last Home feed on disk, so a cold launch paints the page the listener had at once while the
/// first page is fetched behind it (it is replaced shelf by shelf as the fresh one lands), instead
/// of a skeleton for the two seconds the requests take and a layout that jumps when they land.
enum HomeFeedDiskCache {
    struct Saved: Codable, Sendable {
        var listener: String?
        var savedAt: Date
        var shelves: [HomeShelf]
    }

    /// Older than this, the page is a skeleton again rather than yesterday's shelves.
    static let maxAge: TimeInterval = 24 * 3_600

    static var url: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "HomeFeed.json")
    }

    static func read(listener: String?) -> [HomeShelf]? {
        guard let data = try? Data(contentsOf: url),
              let saved = try? JSONDecoder().decode(Saved.self, from: data),
              saved.listener == listener, Date().timeIntervalSince(saved.savedAt) < maxAge,
              !saved.shelves.isEmpty else { return nil }
        return saved.shelves
    }

    static func write(_ shelves: [HomeShelf], listener: String?) {
        let saved = Saved(listener: listener, savedAt: Date(), shelves: shelves)
        Task.detached(priority: .utility) {
            guard let data = try? JSONEncoder().encode(saved) else { return }
            try? data.write(to: url, options: .atomic)
        }
    }

    static func clear() {
        try? FileManager.default.removeItem(at: url)
    }
}

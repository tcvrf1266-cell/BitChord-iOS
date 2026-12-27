import BitChordCore
import Foundation
import InnerTube

/// Search's state (ports the search half of ui/MainViewModel.kt: `onQueryChange`, `submitSearch`,
/// `searchFor`, `onFilterChange`, the search / suggestion / typeahead pipelines and
/// `loadMoreSearchResults`).
///
/// Typing never runs a search: it asks for text completions (after 180 ms) and a handful of live
/// results (after 350 ms), shown while the field is mid-edit. A search runs only on a deliberate
/// act — the keyboard's Search key, a suggestion, a filter pill — and shows at once whatever an
/// earlier search already knows (the exact query, or the longest earlier query it extends), so the
/// spinner is only for something genuinely new. Every request carries an id; an answer to anything
/// but the newest is dropped, whether it succeeded or failed.
@MainActor
@Observable
final class SearchModel {
    /// What is in the field.
    private(set) var query = ""
    private(set) var filter: SearchFilter = .all
    /// Nil until something has been searched (the page then shows recent searches).
    private(set) var results: LoadState<[SearchResult]>?
    /// Whether `results` answer the query in the field. False while an earlier, shorter query's
    /// rows stand in for it until the real answer lands.
    private(set) var resultsAreFinal = false
    private(set) var loadingMore = false
    /// The typed text first, then YouTube's completions; non-empty only while the field is mid-edit.
    private(set) var suggestions: [String] = []
    /// Media rows under the completions while typing: the ones YouTube Music suggests for the
    /// half-typed text, then what searching for it finds.
    private(set) var typeahead: [SearchResult] = []
    /// Bumped for every new request, so the list returns to the top.
    private(set) var scrollResetTrigger = 0

    /// Whether what is on screen is a search that failed to get an answer, so asking again can help
    /// (unlike "no results", which is an answer).
    private(set) var canRetry = false

    @ObservationIgnored var catalog: BrowseCatalog?
    /// Whether a YouTube Music account is signed in, for the Library filter, which has nothing to
    /// search without one.
    @ObservationIgnored var isSignedIn: @MainActor () -> Bool = { true }
    /// The songs on the device (downloads and imports): searched first in the Library filter, and
    /// what a track search falls back to when YouTube Music can't be reached (K007-K/BitChord's
    /// "In Your Library", 7cf0afc7). Nil leaves the device out.
    @ObservationIgnored var localSongs: (@MainActor () async -> [Song])?
    @ObservationIgnored private var searchSubmitted = false
    @ObservationIgnored private var newestRequestId = 0
    @ObservationIgnored private var session: Session?
    @ObservationIgnored private var cache = SearchCache(capacity: SearchModel.cacheEntries)
    @ObservationIgnored private var suggestTask: Task<[SearchResult], Never>?
    @ObservationIgnored private var typeaheadTask: Task<Void, Never>?
    @ObservationIgnored private let suggestDelay: Duration
    @ObservationIgnored private let typeaheadDelay: Duration

    /// `SUGGEST_DEBOUNCE_MS`: long enough that "cold" isn't four lookups, short enough that the
    /// list is up before the next letter.
    nonisolated static let suggestDebounce: Duration = .milliseconds(180)
    /// `TYPEAHEAD_MEDIA_DEBOUNCE_MS`: a media lookup is heavier than a completion.
    nonisolated static let typeaheadDebounce: Duration = .milliseconds(350)
    /// `TYPEAHEAD_MAX_RESULTS`.
    static let typeaheadMaxResults = 8
    /// `SEARCH_CACHE_ENTRIES`.
    static let cacheEntries = 100
    /// How many completions show under the field (the typed text itself is left out; it's in the field).
    static let visibleSuggestions = 3

    private struct Session: Equatable {
        let key: String
        let requestId: Int
        let filter: SearchFilter
        var continuation: String?
    }

    init(catalog: BrowseCatalog? = nil, suggestDelay: Duration = SearchModel.suggestDebounce,
         typeaheadDelay: Duration = SearchModel.typeaheadDebounce) {
        self.catalog = catalog
        self.suggestDelay = suggestDelay
        self.typeaheadDelay = typeaheadDelay
    }

    /// The field is mid-edit: completions replace the results, and the filter pills hide.
    var isSuggesting: Bool { !suggestions.isEmpty }
    /// The completions to draw (the echo of the typed text dropped, at most three).
    var visibleSuggestions: [String] { Array(suggestions.dropFirst().prefix(Self.visibleSuggestions)) }
    /// Live rows show only alongside completions, never under committed results.
    var showsTypeahead: Bool { isSuggesting && !typeahead.isEmpty }
    /// The filter pills: once there's a result set to narrow (an empty or failed one included, so
    /// the control to leave it stays), and not while typing.
    var showsFilters: Bool { results != nil && !isSuggesting }

    // MARK: - Input

    func onQueryChange(_ newValue: String) {
        guard newValue != query else { return }
        query = newValue
        if newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            searchSubmitted = false
            suggestions = []
            typeahead = []
            results = nil
            resultsAreFinal = false
            newestRequestId += 1
            session = nil
            loadingMore = false
            scrollResetTrigger += 1
            suggestTask?.cancel()
            typeaheadTask?.cancel()
            return
        }
        searchSubmitted = false
        requestCompletions(for: newValue)
    }

    /// The Search key: runs what's in the field.
    func submit() {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        searchSubmitted = true
        suggestions = []
        typeahead = []
        runSearch()
    }

    /// A term picked from a list (a suggestion): as deliberate as submitting, so it searches now.
    func searchFor(_ term: String) {
        query = term
        searchSubmitted = true
        suggestions = []
        typeahead = []
        runSearch()
    }

    /// A search handed over from outside the screen (a link, Siri): whatever pill was up before
    /// doesn't narrow it. One request, for the unfiltered query.
    func searchFromOutside(_ term: String) {
        filter = .all
        searchFor(term)
    }

    /// Runs the search that failed once more.
    func retry() {
        guard canRetry else { return }
        searchSubmitted = true
        runSearch()
    }

    func onFilterChange(_ value: SearchFilter) {
        guard value != filter else { return }
        filter = value
        searchSubmitted = true
        runSearch()
    }

    // MARK: - Searching

    private func runSearch() {
        let query = self.query
        canRetry = false
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            newestRequestId += 1
            session = nil
            loadingMore = false
            results = nil
            resultsAreFinal = false
            return
        }
        newestRequestId += 1
        let id = newestRequestId
        scrollResetTrigger += 1
        session = nil
        loadingMore = false
        let filter = self.filter
        let localSongs = Self.searchesDevice(filter) ? self.localSongs : nil
        if filter.requiresAuth && !isSignedIn() {
            // No account: the library is what is on the device.
            guard let localSongs else {
                results = .error(L10n.librarySignInDescription)
                resultsAreFinal = true
                return
            }
            results = .loading
            resultsAreFinal = false
            Task {
                let local = Self.localMatches(query, in: await localSongs())
                guard id == newestRequestId else { return }
                results = local.isEmpty ? .error(L10n.librarySignInDescription) : .success(local)
                resultsAreFinal = true
            }
            return
        }
        let key = Self.cacheKey(query, filter)
        // Something to look at immediately: the exact answer if this query ran before, else the
        // closest earlier one. Only fall back to the skeleton with neither.
        let exact = cache.get(key)
        let shown = exact?.rows ?? cache.prefixMatch(query, filter: filter)
        results = shown.map { .success($0) } ?? .loading
        resultsAreFinal = exact != nil
        if let exact {
            session = Session(key: key, requestId: id, filter: filter, continuation: exact.continuation)
            return
        }
        guard let catalog else { return }
        Task {
            let outcome: Result<InnerTubeParser.SearchPage, Error>
            do {
                outcome = .success(try await catalog.searchScreenPage(query: query, filter: filter))
            } catch {
                outcome = .failure(error)
            }
            // A search that has been superseded doesn't land, whatever its outcome.
            guard id == newestRequestId else { return }
            // The device's matches: ahead of the account's in the Library filter; on their own when
            // the catalogue failed (offline, most likely), so a downloaded song is still found.
            var local: [SearchResult] = []
            let wantsLocal: Bool
            switch outcome {
            case .success: wantsLocal = filter == .library
            case .failure: wantsLocal = true
            }
            if wantsLocal, let localSongs {
                local = Self.localMatches(query, in: await localSongs())
                guard id == newestRequestId else { return }
            }
            switch outcome {
            case .success(let page):
                let rows = Self.merged(local, page.rows)
                if rows.isEmpty {
                    results = .error(L10n.noResults)
                } else {
                    cache.put(key, SearchCache.Entry(rows: rows, continuation: page.continuation))
                    session = Session(key: key, requestId: id, filter: filter, continuation: page.continuation)
                    results = .success(rows)
                    resultsAreFinal = true
                }
            case .failure(let error):
                if local.isEmpty {
                    results = .error(BrowseErrorText.friendly(error))
                    canRetry = true
                } else {
                    results = .success(local)
                    resultsAreFinal = true
                }
            }
        }
    }

    /// The next page, only once the list reaches its end.
    func loadMore() async {
        guard let session, let token = session.continuation, !loadingMore, let catalog else { return }
        loadingMore = true
        let next = try? await catalog.searchScreenContinuation(token: token, filter: session.filter)
        guard self.session == session, session.requestId == newestRequestId else { return }
        if let next {
            let current = results?.value ?? []
            var seen = Set<String>()
            let merged = (current + next.rows).filter { seen.insert(Self.identity($0)).inserted }
            cache.put(session.key, SearchCache.Entry(rows: merged, continuation: next.continuation))
            self.session?.continuation = next.continuation
            results = .success(merged)
        }
        loadingMore = false
    }

    /// Whether another page can be asked for.
    var canLoadMore: Bool { session?.continuation != nil && !loadingMore }

    /// How many rows from the end a row coming into view asks for the next page: half of a page of
    /// about 20, so it lands before the reader gets there. Android waits until the last visible row
    /// is within four of the end, and a quick scroll then reaches the bottom with the page in flight.
    static let pagingLead = 10

    /// The row at `index` of `total` came into view.
    func rowAppeared(at index: Int, of total: Int) {
        guard index >= total - Self.pagingLead, canLoadMore else { return }
        Task { await loadMore() }
    }

    // MARK: - Completions and typeahead

    /// Whether a list for `input` is still wanted: not once the field moved on or searched.
    private func stillWanted(_ input: String) -> Bool { query == input && !searchSubmitted }

    private func requestCompletions(for input: String) {
        suggestTask?.cancel()
        typeaheadTask?.cancel()
        guard let catalog else { return }
        let suggestDelay = self.suggestDelay
        let typeaheadDelay = self.typeaheadDelay
        let suggesting = Task { () -> [SearchResult] in
            try? await Task.sleep(for: suggestDelay)
            guard !Task.isCancelled, stillWanted(input) else { return [] }
            // A failure is left on the floor: the typed text is a working first row regardless.
            guard let fetched = try? await catalog.searchSuggestions(input: input),
                  !Task.isCancelled, stillWanted(input) else { return [] }
            suggestions = [input] + fetched.queries.filter { $0.caseInsensitiveCompare(input) != .orderedSame }
            if !fetched.rows.isEmpty { typeahead = Self.quickRows(suggested: fetched.rows, found: []) }
            return fetched.rows
        }
        suggestTask = suggesting
        typeaheadTask = Task {
            try? await Task.sleep(for: typeaheadDelay)
            guard !Task.isCancelled else { return }
            if searchSubmitted {
                typeahead = []
                return
            }
            let page = try? await catalog.searchTypeahead(input: input)
            // The suggested rows go first, so these wait for them rather than being pushed down
            // under a finger. Nothing shows before the completions do anyway.
            let suggested = await suggesting.value
            guard !Task.isCancelled else { return }
            guard stillWanted(input) else {
                typeahead = []
                return
            }
            typeahead = Self.quickRows(suggested: suggested, found: page?.rows ?? [])
        }
    }

    // MARK: - Helpers

    static func cacheKey(_ query: String, _ filter: SearchFilter) -> String { "\(filter.rawValue):\(query)" }

    static func identity(_ row: SearchResult) -> String {
        switch row {
        case .topTrack(let song), .track(let song): return "v:\(song.videoId)"
        case .browse(let item): return "b:\(item.browseId)"
        }
    }

    /// `first`, then whatever of `second` it doesn't already hold.
    static func merged(_ first: [SearchResult], _ second: [SearchResult]) -> [SearchResult] {
        guard !first.isEmpty else { return second }
        var seen = Set<String>()
        return (first + second).filter { seen.insert(identity($0)).inserted }
    }

    /// The rows shown while typing: YouTube Music's suggested ones, then the search's, each once and
    /// a video only when its song isn't there too.
    static func quickRows(suggested: [SearchResult], found: [SearchResult]) -> [SearchResult] {
        func name(_ song: Song) -> String {
            "\(song.title)\n\(song.artist)".folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        }
        let rows = merged(suggested, found)
        let songs = Set(rows.compactMap(\.song).filter { !$0.isVideo }.map(name))
        let kept = rows.filter { row in
            guard let song = row.song, song.isVideo else { return true }
            return !songs.contains(name(song))
        }
        return Array(kept.prefix(typeaheadMaxResults))
    }

    /// The filters whose rows a song on the device can answer.
    static func searchesDevice(_ filter: SearchFilter) -> Bool {
        switch filter {
        case .all, .songs, .videos, .library: return true
        case .albums, .artists, .playlists: return false
        }
    }

    /// The songs whose title, artist or album hold every word of `query`; titles that start with
    /// the first word first, then by title.
    static func localMatches(_ query: String, in songs: [Song], limit: Int = 40) -> [SearchResult] {
        let words = query.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: \.isWhitespace).map(String.init)
        guard let first = words.first?.lowercased() else { return [] }
        let hits = songs.filter { song in
            let fields = [song.title, song.artist, song.albumName ?? ""]
            return words.allSatisfy { word in fields.contains { $0.localizedStandardContains(word) } }
        }
        func leads(_ song: Song) -> Bool { song.title.lowercased().hasPrefix(first) }
        let sorted = hits.sorted { lhs, rhs in
            let (left, right) = (leads(lhs), leads(rhs))
            if left != right { return left }
            return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
        }
        return sorted.prefix(limit).map { SearchResult.track($0) }
    }
}

/// An LRU of search answers (Android's `LruCache<String, SearchCacheEntry>`).
struct SearchCache {
    struct Entry: Equatable {
        var rows: [SearchResult]
        var continuation: String?
    }

    let capacity: Int
    private var entries: [String: Entry] = [:]
    private var order: [String] = []

    init(capacity: Int) { self.capacity = capacity }

    mutating func get(_ key: String) -> Entry? {
        guard let entry = entries[key] else { return nil }
        touch(key)
        return entry
    }

    mutating func put(_ key: String, _ entry: Entry) {
        entries[key] = entry
        touch(key)
        while order.count > capacity {
            entries.removeValue(forKey: order.removeFirst())
        }
    }

    /// The rows of the longest earlier query (same filter) that `query` starts with.
    func prefixMatch(_ query: String, filter: SearchFilter) -> [SearchResult]? {
        let prefix = "\(filter.rawValue):"
        return entries
            .filter { key, _ in
                guard key.hasPrefix(prefix) else { return false }
                let earlier = String(key.dropFirst(prefix.count))
                return query.lowercased().hasPrefix(earlier.lowercased())
            }
            .max { $0.key.count < $1.key.count }?
            .value.rows
    }

    private mutating func touch(_ key: String) {
        order.removeAll { $0 == key }
        order.append(key)
    }
}

/// Ports `searchSections`: the unfiltered page split by kind so its mix reads at a glance; any
/// other filter is one untitled run. Unlike Android, the All page has a Videos section, as YouTube
/// Music's own does: an upload with no catalogue release is findable without the Videos filter.
struct SearchSection: Identifiable {
    let title: String?
    let rows: [SearchResult]
    var id: String { title ?? "all" }

    static func sections(_ rows: [SearchResult], filter: SearchFilter) -> [SearchSection] {
        guard filter == .all else { return [SearchSection(title: nil, rows: rows)] }
        func browse(_ type: BrowseType) -> [SearchResult] {
            rows.filter { if case .browse(let item) = $0 { return item.type == type } else { return false } }
        }
        func tracks(videos: Bool) -> [SearchResult] {
            rows.filter { if case .track(let song) = $0 { return song.isVideo == videos } else { return false } }
        }
        return [
            SearchSection(title: L10n.songs, rows: tracks(videos: false)),
            SearchSection(title: L10n.searchSectionVideos, rows: tracks(videos: true)),
            SearchSection(title: L10n.artists, rows: browse(.artist)),
            SearchSection(title: L10n.albums, rows: browse(.album)),
            SearchSection(title: L10n.playlists, rows: browse(.playlist)),
            SearchSection(title: BrowseStrings.sectionMore, rows: browse(.other)),
        ].filter { !$0.rows.isEmpty }
    }
}

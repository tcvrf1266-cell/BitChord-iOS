import BitChordCore
import InnerTube
import XCTest
@testable import BitChord

/// "Try again" is offered where a request failed, and only there.
@MainActor
final class RetryTests: XCTestCase {
    func testAFailedSearchCanBeTriedAgainAndAnEmptyOneCannot() async {
        let catalog = ScriptedCatalog()
        let search = SearchModel(catalog: catalog, suggestDelay: .milliseconds(5), typeaheadDelay: .milliseconds(10))
        search.searchFor("nothing like this")
        await waitUntil("no results") { search.results?.errorMessage == L10n.noResults }
        XCTAssertFalse(search.canRetry, "no results is an answer")

        catalog.searchAnswer = { _, _ in throw URLError(.notConnectedToInternet) }
        search.searchFor("daft punk")
        await waitUntil("failure") { search.results?.errorMessage == L10n.noInternetConnection }
        XCTAssertTrue(search.canRetry)

        let song = Song(videoId: "a", title: "One More Time", artist: "Daft Punk")
        catalog.searchAnswer = { _, _ in .init(rows: [.track(song)], continuation: nil) }
        search.retry()
        XCTAssertFalse(search.canRetry)
        await waitUntil("results") { search.results?.value?.first?.song?.videoId == "a" }
    }

    func testAFailedPageOffersToTryAgainUntilItLoads() async {
        let (store, service) = makeCollectionsStore()
        service.songPages["VLPLempty"] = .init(songs: [], continuation: nil)
        await store.openPage("VLPLempty", seed: nil, type: .playlist)
        XCTAssertFalse(store.pageFailed("VLPLempty"), "an empty playlist has nothing to try again")

        await store.openPage(CollectionsFixtures.albumId, seed: nil, type: .album)
        XCTAssertTrue(store.pageFailed(CollectionsFixtures.albumId))
        service.songPages[CollectionsFixtures.albumId] = CollectionsFixtures.albumPage
        await store.openPage(CollectionsFixtures.albumId, seed: nil, type: .album)
        XCTAssertFalse(store.pageFailed(CollectionsFixtures.albumId))
        XCTAssertNotNil(store.page(CollectionsFixtures.albumId)?.songs.value)
    }
}

import BitChordCore
import SwiftUI
import XCTest
@testable import BitChord

/// "Don't recommend this artist", as the app keeps it and lists it.
@MainActor
final class MutedArtistsStoreTests: XCTestCase {
    func testTheChoiceOutlivesTheAppAndCanBeUndone() throws {
        let name = "muted-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        MutedArtistsStore(defaults: defaults).mute(.init(name: "Drake", artistId: "UCdrake"))

        let again = MutedArtistsStore(defaults: defaults)
        XCTAssertTrue(again.artists.contains(name: "drake"))
        again.unmute(name: "Drake", artistId: "UCdrake")
        XCTAssertTrue(MutedArtistsStore(defaults: defaults).artists.isEmpty)
    }

    /// It follows the listener to their other devices.
    func testTheChoiceTravelsWithTheProfile() {
        XCTAssertTrue(ProfileValues.defaultNames.contains("muted_artists_v1"))
    }

    /// Both places the choice shows, in Italian (the longer words); the pictures are kept.
    func testTheListAndTheArtistPageShowTheChoice() async throws {
        await enableAccessibilityTree()
        LanguageBundle.override = "it"
        let before = MutedArtistsStore.shared.artists
        addTeardownBlock { @MainActor in
            LanguageBundle.override = nil
            MutedArtistsStore.shared.unmuteAll()
            for entry in before.entries.reversed() { MutedArtistsStore.shared.mute(entry) }
        }
        MutedArtistsStore.shared.unmuteAll()
        MutedArtistsStore.shared.mute(.init(name: "Drake", artistId: "UCdrake"))

        let service = FakeCollectionsService()
        service.artistPages[CollectionsFixtures.artistId] = CollectionsFixtures.artistPage
        let (model, _, _) = makeCollectionsTestModel(self, service: service)
        let list = await host(HiddenSongsSheet(), model: model, inNavigation: false, inScene: true, settle: 0.8)
        XCTAssertTrue(list.view.renderedLabels.contains { $0.contains("Drake") }, "\(list.view.renderedLabels)")
        attachPicture(of: list.view, named: "muted-artists-list")

        let page = await host(ArtistScreen(browseId: CollectionsFixtures.artistId, seed: nil), model: model, inScene: true, settle: 0.8)
        let scroll = try XCTUnwrap(page.view.lyricsDescendants(of: UIScrollView.self).max { $0.contentSize.height < $1.contentSize.height })
        scroll.contentOffset.y = max(0, scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
        try? await Task.sleep(for: .milliseconds(500))
        attachPicture(of: page.view, named: "artist-page-foot")
        XCTAssertTrue(page.view.renderedLabels.contains { $0.contains(L10n.muteArtist) }, "\(page.view.renderedLabels)")
    }
}

import XCTest
@testable import BitChordCore

final class MutedArtistsTests: XCTestCase {
    private let drake = MutedArtists([.init(name: "Drake", artistId: "UCdrake")])

    private func song(_ artist: String, id: String? = nil) -> Song {
        var song = Song(videoId: artist, title: "t", artist: artist)
        song.artistId = id
        return song
    }

    func testNobodyIsMutedUntilTheListenerSaysSo() {
        let none = MutedArtists()
        XCTAssertFalse(none.mutes(song("Drake")))
        XCTAssertEqual(none.withoutMuted([song("Drake")]).count, 1)
    }

    func testEverySongTheyAreCreditedOnGoes() {
        for credit in ["Drake", "drake", "Future, Drake & Tems", "Future & Drake", "Drake - Topic", "DrakeVEVO"] {
            XCTAssertTrue(drake.mutes(song(credit)), credit)
        }
        XCTAssertTrue(drake.mutes(song("Aubrey Graham", id: "UCdrake")), "the same page under another name")
        for credit in ["Nick Drake", "Drake Bell", "Future", ""] { XCTAssertFalse(drake.mutes(song(credit)), credit) }
    }

    func testAPairIsFoundAsItStands() {
        let pair = MutedArtists([.init(name: "Simon & Garfunkel")])
        XCTAssertTrue(pair.mutes(song("Simon & Garfunkel")))
        XCTAssertFalse(pair.mutes(song("Paul Simon")))
        XCTAssertTrue(MutedArtists([.init(name: "Beyoncé")]).mutes(song("Beyonce")))
    }

    func testHomeLosesTheirCardsAndKeepsPlaylists() {
        func card(_ title: String, _ subtitle: String, video: String? = nil, page: String? = nil) -> ShelfItem {
            ShelfItem(title: title, subtitle: subtitle, thumbnailUrl: nil, videoId: video, browseId: page)
        }
        let mixed = HomeShelf(title: "For you", items: [
            card("One Dance", "Drake • 3 Mrd riproduzioni", video: "v1"),
            card("Drake", "Artista", page: "UCsomethingelse"),
            card("Views", "Album • Drake", page: "MPREb_1"),
            card("Rap mix", "Playlist • Drake, Future", page: "VLRDTMAK1"),
            card("Drake", "Album • Nick Drake", page: "MPREb_2"),
        ])
        let theirs = HomeShelf(title: "Drake", items: [card("Views", "Album • Drake", page: "MPREb_1")])
        let left = drake.withoutMuted([mixed, theirs])
        XCTAssertEqual(left.count, 1)
        XCTAssertEqual(left[0].items.map(\.browseId), ["VLRDTMAK1", "MPREb_2"])
    }

    func testAStationOfTheirsAloneStillPlays() {
        XCTAssertEqual(drake.withoutMuted([song("Drake"), song("Future")]).map(\.artist), ["Future"])
        XCTAssertEqual(drake.withoutMuted([song("Drake")]).count, 1)
    }

    func testMutingTwiceKeepsOneAndUnmutingTakesItOff() {
        var artists = drake
        artists.mute(.init(name: "DRAKE", thumbnailUrl: "x"))
        artists.mute(.init(name: "  "))
        XCTAssertEqual(artists.entries.map(\.name), ["DRAKE"])
        XCTAssertTrue(artists.contains(name: "Drake"))
        artists.unmute(name: "Drake")
        XCTAssertTrue(artists.isEmpty)
    }
}

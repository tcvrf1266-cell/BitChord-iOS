import XCTest
import BitChordCore
@testable import InnerTube

/// Which recording "Hey Siri, play …" starts, among the songs YouTube Music finds.
final class SongMatchTests: XCTestCase {
    private func match(_ id: String, _ title: String, _ artist: String = "Black Sabbath", _ artistId: String? = "UC_BS", plays: Int?) -> SongMatch {
        SongMatch(song: Song(videoId: id, title: title, artist: artist, artistId: artistId), plays: plays)
    }

    private func choice(_ request: String, _ matches: [SongMatch]) -> String? {
        SongMatch.spokenChoice(for: request, in: matches).map { matches[$0].song.videoId }
    }

    /// Edoardo's request of 25 December 2026, which started an unofficial concert recording.
    func testAnObscureRecordingGivesWayToTheWellKnownOne() {
        for plays in [nil, 1_000] {
            let found = [match("bootleg", "Iron Man", plays: plays), match("cover", "Iron Man", "Band", "UC_B", plays: 900_000_000),
                         match("live", "Iron Man (Live)", plays: 14_000_000), match("original", "Iron Man", plays: 267_000_000),
                         match("again", "Iron Man", plays: 267_000_000)]
            XCTAssertEqual(choice("Iron Man Black Sabbath", found), "original", "of two that share a count, YouTube's earlier one")
            XCTAssertEqual(choice("Iron Man", found), "original")
            XCTAssertEqual(choice("iron man dei Black Sabbath", found), "original")
        }
    }

    func testYouTubesFirstStaysOtherwise() {
        let original = match("original", "Iron Man", plays: 267_000_000)
        // The request asks for a recording of its own.
        let bootleg = match("bootleg", "Iron Man", plays: 1_000)
        XCTAssertEqual(choice("Iron Man live Black Sabbath", [bootleg, original]), "bootleg")
        XCTAssertEqual(choice("Iron Man Heaven in Hartford", [bootleg, original]), "bootleg")
        // Another title or another artist is another song, however popular.
        XCTAssertEqual(choice("Iron Man", [match("a", "Iron Man", "YOOKIE", "UC_Y", plays: 10), original]), "a")
        // Not far enough apart, or nothing to go by.
        XCTAssertEqual(choice("Iron Man", [match("a", "Iron Man", plays: 100_000_000), original]), "a")
        XCTAssertEqual(choice("Iron Man", [match("a", "Iron Man", plays: nil), match("b", "Iron Man", plays: nil)]), "a")
        // A misheard request is YouTube's to correct.
        XCTAssertEqual(choice("airon men", [bootleg, original]), "bootleg")
        XCTAssertNil(choice("Iron Man", []))
    }

    /// Edoardo's two requests of 27 December 2026: signed in, YouTube Music put the song asked for third
    /// and fourth in its answer.
    func testTheSongAskedForIsTakenWhereverItIsInTheAnswer() {
        let ironMan = [match("live", "Iron Man - Live, April 1971", plays: 52_000), match("fear", "Fear of the Dark", "Iron Maiden", "UC_IM", plays: 400_000_000),
                       match("original", "Iron Man", plays: 267_000_000), match("children", "Children of the Sea", plays: 40_000_000)]
        XCTAssertEqual(choice("Iron Man Black Sabbath", ironMan), "original")
        XCTAssertEqual(choice("Black Sabbath Iron Man", ironMan), "original")
        XCTAssertEqual(choice("Iron Man", ironMan), "original", "by the artist YouTube put first")

        func jackson(_ id: String, _ title: String, plays: Int?) -> SongMatch { match(id, title, "Michael Jackson", "UC_MJ", plays: plays) }
        let billieJean = [jackson("thriller", "Thriller (2003 Edit)", plays: 425_000_000), jackson("rock", "You Rock My World", plays: 476_000_000),
                          match("cover", "Billie Jean", "Hechizeros Band", "UC_H", plays: 116_000), jackson("original", "Billie Jean", plays: nil)]
        XCTAssertEqual(choice("Billie Jean Michael", billieJean), "original", "Siri had shortened the artist")
        XCTAssertEqual(choice("Billie Jean di Michael Jackson", billieJean), "original")
        // Without an artist there is no telling whose is meant.
        XCTAssertEqual(choice("Billie Jean", billieJean), "original")
        XCTAssertEqual(choice("Billie Jean", [billieJean[2], billieJean[3]]), "cover")
    }

    func testARemasterOrAGuestIsStillTheSongAndALiveRecordingIsNot() {
        let live = match("live", "Paranoid (Live)", plays: 5_000_000)
        for title in ["Paranoid (2012 - Remaster)", "Paranoid - 2009 Remastered Version", "Paranoid [feat. Someone]", "Paranoid (con Qualcuno)"] {
            XCTAssertEqual(choice("Paranoid Black Sabbath", [live, match("song", title, plays: nil)]), "song", title)
        }
        for title in ["Paranoid (2003 Edit)", "Paranoid (Live / 2012 Remaster)", "Paranoid - Karaoke"] {
            XCTAssertEqual(choice("Paranoid Black Sabbath", [live, match("other", title, plays: nil)]), "live", title)
        }
        XCTAssertEqual(choice("Paranoid live Black Sabbath", [match("song", "Paranoid", plays: 900_000_000), live]), "live", "asked for")
        XCTAssertEqual(choice("Paranoid with me Black Sabbath", [live, match("song", "Paranoid (With Me)", plays: nil)]), "song")
        XCTAssertEqual(choice("1979 Smashing Pumpkins", [match("song", "1979 (Remastered 2012)", "The Smashing Pumpkins", plays: nil)]), "song")
    }

    func testAnArtistAloneIsNotTakenForATitle() {
        let found = [match("top", "Paranoid", plays: 900), match("song", "Black Sabbath", plays: 90_000_000)]
        XCTAssertEqual(choice("Black Sabbath", found), "top")
        // The longer title is the one asked for, though "Man" by Iron Someone holds the same words.
        XCTAssertEqual(choice("Iron Man", [match("a", "Iron Man", "Iron", "UC_I", plays: 10), match("b", "Man", "Iron", "UC_I", plays: 9_000_000)]), "a")
    }

    func testArtistsWithoutAPageAreComparedByName() {
        let found = [match("a", "Azzurro", "Celentano", nil, plays: 10), match("b", "Azzurro", "celentano", "UC_C", plays: 5_000)]
        XCTAssertEqual(choice("Azzurro", found), "b")
    }

    func testPlayCountsAreReadInTheirLanguages() {
        for (text, count) in [
            ("267\u{a0}Mln riproduzioni", 267_000_000), ("1,7\u{a0}Mld riproduzioni", 1_700_000_000), ("401K riproduzioni", 401_000),
            ("6,7K riproduzioni", 6_700), ("158 riproduzioni", 158), ("1 riproduzione", 1),
            ("1.2B plays", 1_200_000_000), ("95M plays", 95_000_000), ("5.7K plays", 5_700),
            ("19\u{a0}Mio.\u{a0}Wiedergaben", 19_000_000), ("52.055\u{a0}Wiedergaben", 52_055),
            ("2,3\u{a0}K reproducciones", 2_300), ("311\u{a0}M\u{a0}lectures", 311_000_000), ("2,3\u{a0}k\u{a0}lectures", 2_300),
        ] {
            XCTAssertEqual(InnerTubeParser.playCount(text), count, text)
        }
        for text in ["", "Black Sabbath", "5:55", "51\u{a0}Mn dinlenme", "7 XX plays", "再生回数 5167万 回"] {
            XCTAssertNil(InnerTubeParser.playCount(text), text)
        }
    }

    func testTheRecordedSearchCarriesItsCounts() throws {
        let response = try Fixtures.json("search_songs.json")
        let matches = InnerTubeParser.parseSongMatches(response)
        XCTAssertEqual(matches.map(\.song), InnerTubeParser.parseSearchSongs(response), "the same songs in the same order")
        XCTAssertEqual(matches.first?.plays, 1_200_000_000)
        XCTAssertTrue(matches.allSatisfy { $0.plays != nil })
    }
}

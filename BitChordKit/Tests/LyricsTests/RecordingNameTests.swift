import XCTest
@testable import Lyrics

/// Telling one song from another by the names two databases give it.
final class RecordingNameTests: XCTestCase {
    private func same(_ title: String, _ artist: String, _ otherTitle: String, _ otherArtist: String) -> Bool {
        RecordingName(title: title, artist: artist).isSameSong(as: RecordingName(title: otherTitle, artist: otherArtist))
    }

    func testTheSameSongUnderItsManyNames() {
        XCTAssertTrue(same("Per un'ora d'amore", "Matia Bazar", "Per Un’Ora D’Amore", "Matia Bazar"))
        XCTAssertTrue(same("Con te partirò", "Andrea Bocelli", "Con Te Partiro", "Andrea Bocelli"))
        XCTAssertTrue(same("Bohemian Rhapsody - Remastered 2011", "Queen", "Bohemian Rhapsody (Remastered 2011)", "Queen"))
        XCTAssertTrue(same("Queen – Bohemian Rhapsody", "Queen Official", "Bohemian Rhapsody", "Queen"))
        XCTAssertTrue(same("Vasco Rossi - Sally", "UltraSuoniRecords", "Sally", "Vasco Rossi"))
        XCTAssertTrue(same("Zitti e buoni", "ManeskinOfficial", "ZITTI E BUONI", "Måneskin"))
        XCTAssertTrue(same("Volare", "Il Volo", "Nel blu, dipinto di blu (Volare)", "Il Volo"))
        XCTAssertTrue(same("Musica leggerissima", "Colapesce e Dimartino", "Musica leggerissima", "Colapesce, Dimartino"))
        XCTAssertTrue(same("Sally", "Vasco Rossi", "Sally", ""), "an unnamed artist says nothing against it")
    }

    func testOtherSongsStayOut() {
        XCTAssertFalse(same("Sally", "Vasco Rossi", "Albachiara", "Vasco Rossi"))
        XCTAssertFalse(same("Sally", "Vasco Rossi", "Sally", "Qualcun Altro"))
        XCTAssertFalse(same("Sally (Live)", "Vasco Rossi", "Albachiara (Live)", "Vasco Rossi"))
        XCTAssertFalse(same("Song A - 2011 Remaster", "Blur", "Song B - 2011 Remaster", "Blur"))
        XCTAssertFalse(same("Home", "Michael Bublé", "Coming Home", "Michael Bublé"))
    }

    func testOnlyWhatIsSungDifferentlyIsAnotherTake() {
        let song = RecordingName(title: "Get Lucky", artist: "Daft Punk")
        XCTAssertFalse(song.isOtherTake(than: RecordingName(title: "Get Lucky (Radio Edit)", artist: "Daft Punk")))
        XCTAssertTrue(song.isOtherTake(than: RecordingName(title: "Get Lucky (Live)", artist: "Daft Punk")))
        XCTAssertFalse(song.isSame(as: RecordingName(title: "Get Lucky (Radio Edit)", artist: "Daft Punk")))
    }

    func testWordsWithoutTimesKeepOneBreakBetweenVerses() {
        let lines = [LyricLine(timeMs: 0, text: ""), LyricLine(timeMs: 9_000, text: "one"), LyricLine(timeMs: 12_000, text: ""),
                     LyricLine(timeMs: 13_000, text: ""), LyricLine(timeMs: 20_000, text: "two"), LyricLine(timeMs: 30_000, text: "")]
        XCTAssertEqual(lines.withoutTimes.map(\.text), ["one", "", "two"])
        XCTAssertTrue(lines.withoutTimes.allSatisfy { $0.timeMs == 0 })
    }
}

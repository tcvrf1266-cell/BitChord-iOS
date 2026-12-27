import XCTest
@testable import Lyrics

final class SongLyricDelaysTests: XCTestCase {
    private func set(_ ms: Int, on copy: SongLyricDelays.Copy?, shift: Int? = nil) -> SongLyricDelays {
        var delays = SongLyricDelays()
        delays.set(ms, videoId: "a", source: "LRCLIB", playing: copy, shift: shift, at: 1)
        return delays
    }

    func testASongHasNoDelayUntilItIsGivenOne() {
        XCTAssertEqual(SongLyricDelays().delayMs(videoId: "a", source: "LRCLIB", playing: .youtube), 0)
        XCTAssertEqual(SongLyricDelays().json, "")
        XCTAssertEqual(set(0, on: .youtube).json, "", "zero is no delay")
    }

    /// Another database's words have other times: the delay is not theirs.
    func testADelayStaysWithItsSongAndItsLyrics() {
        let delays = set(-250, on: .youtube)
        XCTAssertEqual(delays.delayMs(videoId: "a", source: "LRCLIB", playing: .youtube), -250)
        XCTAssertEqual(delays.delayMs(videoId: "a", source: "BINI_LYRICS", playing: .youtube), 0)
        XCTAssertEqual(delays.delayMs(videoId: "b", source: "LRCLIB", playing: .youtube), 0)
    }

    func testADelayMovesWithTheCopyThatPlays() {
        let onYouTube = set(200, on: .youtube, shift: 320)
        XCTAssertEqual(onYouTube.delayMs(videoId: "a", source: "LRCLIB", playing: .youtube), 200)
        XCTAssertEqual(onYouTube.delayMs(videoId: "a", source: "LRCLIB", playing: .addon), 520)
        let onAddon = set(200, on: .addon, shift: 320)
        XCTAssertEqual(onAddon.delayMs(videoId: "a", source: "LRCLIB", playing: .youtube), -120)
    }

    func testAnUnknownCopyOrDistanceLeavesTheDelayAsItWasSet() {
        XCTAssertEqual(set(200, on: .youtube).delayMs(videoId: "a", source: "LRCLIB", playing: .addon), 200)
        XCTAssertEqual(set(200, on: .youtube, shift: 320).delayMs(videoId: "a", source: "LRCLIB", playing: nil), 200)
        XCTAssertEqual(set(200, on: nil, shift: 320).delayMs(videoId: "a", source: "LRCLIB", playing: .addon), 200)
    }

    func testTheDistanceIsAddedWhenItIsMeasuredAndKept() {
        var delays = set(200, on: .youtube)
        delays.setShift(-40, videoId: "a")
        delays.setShift(999, videoId: "b")
        XCTAssertEqual(delays.delayMs(videoId: "a", source: "LRCLIB", playing: .addon), 160)
        delays.set(300, videoId: "a", source: "LRCLIB", playing: .addon, at: 2)
        XCTAssertEqual(delays.delayMs(videoId: "a", source: "LRCLIB", playing: .youtube), 340)
        XCTAssertEqual(delays.entries.count, 1)
    }

    /// The add-on can serve another file of the song another day, cut elsewhere: the delay heard on
    /// the first one moves by the difference, and YouTube's stays where it was.
    func testAnotherFileOfTheAddonsMovesTheDelaySetOnTheFirst() {
        var onAddon = set(200, on: .addon, shift: -114)
        onAddon.setShift(0, videoId: "a")
        XCTAssertEqual(onAddon.delayMs(videoId: "a", source: "LRCLIB", playing: .addon), 314)
        XCTAssertEqual(onAddon.delayMs(videoId: "a", source: "LRCLIB", playing: .youtube), 314)
        onAddon.setShift(0, videoId: "a")
        XCTAssertEqual(onAddon.delayMs(videoId: "a", source: "LRCLIB", playing: .addon), 314, "the same file again changes nothing")

        var onYouTube = set(200, on: .youtube, shift: -114)
        onYouTube.setShift(48, videoId: "a")
        XCTAssertEqual(onYouTube.delayMs(videoId: "a", source: "LRCLIB", playing: .youtube), 200)
        XCTAssertEqual(onYouTube.delayMs(videoId: "a", source: "LRCLIB", playing: .addon), 248)
    }

    /// The text the PC and the TV read and write too.
    func testTheStoredTextIsTheAgreedOne() {
        var delays = SongLyricDelays()
        delays.set(-250, videoId: "dQw4w9WgXcQ", source: "LRCLIB", playing: .youtube, shift: 320, at: 1_766_850_000)
        let json = #"{"dQw4w9WgXcQ|LRCLIB":{"at":1766850000,"copy":"youtube","ms":-250,"shift":320}}"#
        XCTAssertEqual(delays.json, json)
        XCTAssertEqual(SongLyricDelays(json: json), delays)
    }

    func testWhatCannotBeReadIsLeftOut() {
        for text in ["", "[]", "nonsense", "null"] { XCTAssertTrue(SongLyricDelays(json: text).entries.isEmpty, text) }
        let mixed = SongLyricDelays(json: #"{"a|X":{"ms":100,"copy":"tape","new":true},"b|X":5,"c|X":{"ms":"9"},"d|X":{"ms":90000}}"#)
        XCTAssertEqual(mixed.entries, ["a|X": .init(ms: 100)])
    }

    func testTheOldestGoesWhenThereAreTooMany() {
        var delays = SongLyricDelays()
        for index in 0...SongLyricDelays.maxEntries {
            delays.set(100, videoId: "v\(index)", source: "X", playing: nil, at: 1_000 + index)
        }
        XCTAssertEqual(delays.entries.count, SongLyricDelays.maxEntries)
        XCTAssertNil(delays.entry(videoId: "v0", source: "X"))
        XCTAssertNotNil(delays.entry(videoId: "v1", source: "X"))
    }

    func testStepsLandOnTheGrid() {
        XCTAssertEqual(LyricsOffset.stepped(0, by: 50, later: true), 50)
        XCTAssertEqual(LyricsOffset.stepped(132, by: 50, later: true), 150)
        XCTAssertEqual(LyricsOffset.stepped(132, by: 50, later: false), 100)
        XCTAssertEqual(LyricsOffset.stepped(-132, by: 50, later: false), -150)
        XCTAssertEqual(LyricsOffset.stepped(5_000, by: 50, later: true), 5_000)
        XCTAssertEqual(LyricsOffset.offset(forFraction: 0.5051, step: 50), 50)
        XCTAssertEqual(LyricsOffset.formatted(-250, decimals: 2, locale: Locale(identifier: "en")), "-0.25 s")
    }
}

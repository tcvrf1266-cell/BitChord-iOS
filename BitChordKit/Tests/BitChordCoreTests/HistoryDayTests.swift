import XCTest
@testable import BitChordCore

final class HistoryDayTests: XCTestCase {
    private func song(_ id: String) -> Song { Song(videoId: id, title: id, artist: "artist") }

    private func days() -> [HistoryDay] {
        [HistoryDay(title: "Today", songs: [song("a"), song("b")]),
         HistoryDay(title: "Yesterday", songs: [song("c"), song("a"), song("d")])]
    }

    func testTheQueueHoldsEachSongOnce() {
        let queue = days().queue(startingAt: song("b"), inDay: 0)
        XCTAssertEqual(queue.songs.map(\.videoId), ["a", "b", "c", "d"])
        XCTAssertEqual(queue.index, 1)
    }

    /// Tapped under Yesterday, a song also played today carries on with what followed it yesterday.
    func testTheTappedListenIsTheOneKept() {
        let queue = days().queue(startingAt: song("a"), inDay: 1)
        XCTAssertEqual(queue.songs.map(\.videoId), ["b", "c", "a", "d"])
        XCTAssertEqual(queue.index, 2)
    }

    func testADayLeftEmptyIsDropped() {
        XCTAssertEqual(days().keeping { $0.videoId == "c" }, [HistoryDay(title: "Yesterday", songs: [song("c")])])
    }
}

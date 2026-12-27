import XCTest
@testable import Lyrics

/// LRCLIB's YAML `lyricsfile` (ported from K007-K/BitChord d94c1f5): word timings when they are
/// published, whole lines otherwise, and nothing at all for a document with no timed line.
final class LyricsfileFormatTests: XCTestCase {
    func testWordTimingsBecomeWordSyncedLines() throws {
        let yaml = """
        version: '1.0'
        lines:
        - text: Hello there
          start_ms: 1000
          end_ms: 2500
          words:
          - text: Hello
            start_ms: 1000
            end_ms: 1600
          - text: there
            start_ms: 1700
        - text: ''
          start_ms: 4000
        - text: "Second \"line\""
          start_ms: 5000
        plain: |-
          Hello there
        """
        let lines = try XCTUnwrap(LyricsfileFormat.parse(yaml))
        let sung = lines.filter { !$0.text.isEmpty }
        XCTAssertEqual(sung.map(\.text), ["Hello there", "Second \"line\""])
        XCTAssertEqual(sung[0].timeMs, 1000)
        XCTAssertEqual(sung[0].words.map(\.text), ["Hello", "there"])
        XCTAssertEqual(sung[0].words.map(\.startMs), [1000, 1700])
        XCTAssertEqual(sung[0].words[1].endMs, 2500, "a word with no end runs to the line's end")
        XCTAssertTrue(sung[0].isWordSynced)
        XCTAssertFalse(sung[1].isWordSynced)
    }

    func testADocumentWithoutTimedLinesIsNil() {
        XCTAssertNil(LyricsfileFormat.parse("version: '1.0'\nplain: hello\n"))
        XCTAssertNil(LyricsfileFormat.parse("lines:\n- text: no time\n"))
        XCTAssertNil(LyricsfileFormat.parse(""))
    }

    /// A provider's times are its own (or whoever wrote the lyrics'): one past any song is cut
    /// short, where the conversion and every sum made with it afterwards used to trap.
    func testTimesNoSongHasAreCutShort() throws {
        let yaml = """
        version: '1.0'
        lines:
          - text: hi there
            start_ms: 1000
            end_ms: 2.0e+300
            words:
              - text: hi
                start_ms: 9223372036854775807
        """
        XCTAssertEqual(LyricsfileFormat.parse(yaml)?.first?.timeMs, 1_000)
        XCTAssertEqual(LyricsJSON.parse(#"{"time":9223372036854775807}"#)?["time"]?.long, providerNumberLimit)
        XCTAssertEqual(LyricsJSON.parse(#"{"id":"73125374"}"#)?["id"]?.long, 73_125_374)
        XCTAssertEqual(TTMLLyrics.time("1e300"), providerNumberLimit)
        XCTAssertEqual(BiniLyricsProvider.hits(#"{"results":[{"duration":"1e300"}]}"#).first?.duration, providerNumberLimit)
    }
}

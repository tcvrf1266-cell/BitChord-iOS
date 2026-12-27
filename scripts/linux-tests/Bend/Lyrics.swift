import XCTest
@testable import Lyrics

final class BentInputTests: XCTestCase {
    private func read(_ text: String) {
        _ = GeniusProvider.parseHTML(text)
        _ = SimpMusicProvider.parse(text, durationMs: 200_000)
        _ = MegalobizProvider.parsePage(text)
        _ = MusixmatchProvider.parseRichSyncBody(text)
        _ = PaxSenixProvider.parseLrcGet(text, title: "a", artist: "b", durationMs: 200_000)
        _ = PaxSenixProvider.parseResponse(text)
        _ = BiniLyricsProvider.hits(text)
        _ = KuGouProvider.decodeDownload(text)
        _ = LyricsfileFormat.parse(text)
        _ = LRCFormat.parse(text)
        _ = EnhancedLRC.parse(text)
        _ = KaraokeLRC.parse(text)
        _ = ProviderLyrics.parse(text)
        _ = TTMLLyrics.parse(text)
        _ = LyricsHTMLNode.parse(text)
        _ = LyricsHTMLEntities.decode(text)
    }

    func testAnswers() throws {
        try bend("lyrics-json", bendable(".json"), as: .json) { _, text in read(text) }
    }

    func testPages() throws {
        try bend("lyrics-pages", bendable(".html", ".ttml"), as: .text) { _, text in read(text) }
    }

    func testLyricsFiles() throws {
        let files = [
            "[00:01.50]Hello [00:02.00]world\n[00:03.00]<00:03.10>And <00:03.50>more\n[offset:+500]\n[ti:x]",
            "[1000,2000](1000,300,0)One (1300,200,0)two\n[3000,100]x", "[1000,2000]One (1000,300) two(1300,200)",
            "version: '1.0'\nlines:\n  - text: hi\n    start_ms: 1000\n    end_ms: 2000\n    words:\n      - text: hi\n        start_ms: 1000\n",
            "[00:01.00]v1: a\n[00:01.00]v2: b\n[bg: <00:01.00>x <00:02.00>y]",
        ]
        try bend("lyrics-files", files.map { Data($0.utf8) }, as: .text) { _, text in read(text) }
    }

    func testTags() throws {
        let lyrics = "[00:01.00]first line\n[00:05.00]second line"
        let files = [
            TestTagger.mp4(lyrics: lyrics, cover: Data(repeating: 1, count: 64)), TestTagger.flac(lyrics: lyrics), TestTagger.webm(lyrics: lyrics),
        ]
        try bend("lyrics-tags", files, as: .bytes) { data, _ in _ = EmbeddedLyrics.fromBytes(data) }
    }
}

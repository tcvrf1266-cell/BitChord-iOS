import XCTest
@testable import InnerTube

final class BentInputTests: XCTestCase {
    func testAnswers() throws {
        try bend("innertube", bendable(".json"), as: .json) { data, _ in
            guard let page = try? InnerTubeJSON.parse(data) else { return }
            _ = InnerTubeParser.parseSearchSongs(page)
            _ = InnerTubeParser.parseSearch(page)
            _ = InnerTubeParser.parseSearchPage(page, includeVideos: true)
            _ = InnerTubeParser.parseYouTubeVideoSearch(page)
            _ = InnerTubeParser.parseSearchSuggestionPage(page)
            _ = InnerTubeParser.parseHome(page)
            _ = InnerTubeParser.parseMoodAndGenres(page)
            _ = InnerTubeParser.parseHomeContinuation(page)
            _ = InnerTubeParser.parseArtistPage(page)
            _ = InnerTubeParser.parsePlaylistShelf(page)
            _ = InnerTubeParser.parseLibraryItemPage(page)
            _ = InnerTubeParser.parseBrowseHeader(page)
            _ = InnerTubeParser.parseAlbumPlaylistId(page)
            _ = InnerTubeParser.parseDescription(page)
            _ = InnerTubeParser.parseAccount(page)
            _ = InnerTubeParser.parseAccountChannels(page)
            _ = InnerTubeParser.parseWatchQueue(page).map(\.durationMillis)
            _ = InnerTubeParser.parseArtistLinks(page, videoId: "x")
            _ = InnerTubeParser.parseSongMenu(page, videoId: "x")
            _ = InnerTubeParser.parseLibraryState(page)
            _ = InnerTubeParser.parsePlaylistOwned(page)
            _ = InnerTubeParser.parseUserPlaylists(page)
            _ = InnerTubeParser.parseLyrics(page)
            _ = InnerTubeParser.parseLyricsSource(page)
            _ = InnerTubeParser.parseTranscript(page)
        }
    }

    func testSharedLinks() throws {
        let links = [
            "https://music.youtube.com/watch?v=dQw4w9WgXcQ&list=PL1&t=90s", "https://youtu.be/dQw4w9WgXcQ?t=1h2m3s",
            "look https://music.youtube.com/playlist?list=OLAK5uy_x now", "bitchord://player",
        ]
        try bend("links", links.map { Data($0.utf8) }, as: .text) { _, text in _ = MusicLink.parse(sharedText: text) }
    }
}

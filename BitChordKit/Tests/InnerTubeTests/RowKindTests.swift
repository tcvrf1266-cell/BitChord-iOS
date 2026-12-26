import XCTest
import BitChordCore
@testable import InnerTube

/// YouTube Music names its rows in the language it is asked in. The Italian texts here are the ones
/// it sent in December 2026; each is read beside its English twin, which must give the same answer.
final class RowKindTests: XCTestCase {

    private func runs(_ text: String) -> String {
        let parts = text.components(separatedBy: " • ").map { #"{"text":"\#($0)"}"# }
        return #"{"runs":[\#(parts.joined(separator: #",{"text":" • "},"#))]}"#
    }

    private func column(_ text: String) -> String {
        #"{"musicResponsiveListItemFlexColumnRenderer":{"text":\#(text.isEmpty ? "{}" : runs(text))}}"#
    }

    private func row(_ title: String, _ subtitle: String, _ count: String? = nil, thumbnail: (Int, Int) = (120, 120)) -> String {
        let columns = [column(title), column(subtitle)] + (count.map { [column($0)] } ?? [])
        return #"""
        {"musicResponsiveListItemRenderer":{"playlistItemData":{"videoId":"abc"},"flexColumns":[\#(columns.joined(separator: ","))],
          "thumbnail":{"musicThumbnailRenderer":{"thumbnail":{"thumbnails":[
            {"url":"https://example.test/a.jpg","width":\#(thumbnail.0),"height":\#(thumbnail.1)}]}}}}}
        """#
    }

    private func song(_ subtitle: String, title: String = "Karma", thumbnail: (Int, Int) = (120, 120)) -> Song? {
        InnerTubeParser.collectSongsDeep(json(#"{"contents":[\#(row(title, subtitle, thumbnail: thumbnail))]}"#)).first
    }

    private func release(strapline: String, subtitle: String, count: String) -> Song? {
        InnerTubeParser.collectSongsDeep(json(#"""
        {"header":{"musicResponsiveHeaderRenderer":{"title":{"runs":[{"text":"ITALODISCO"}]},
          "straplineTextOne":\#(strapline.isEmpty ? "{}" : runs(strapline)),"subtitle":\#(runs(subtitle))}},
         "contents":[\#(row("ITALODISCO", "", count))]}
        """#)).first
    }

    func testAReleasesTracksTakeTheArtistFromItsHeader() {
        for (subtitle, count) in [
            ("Single • 2023", "311M plays"), ("Album • 2023", "311M plays"), ("EP • 2023", "311M plays"),
            ("Singolo • 2023", "311\u{a0}Mln riproduzioni"), ("Album • 2023", "311\u{a0}Mln riproduzioni"),
            ("EP • 2023", "60K riproduzioni"),
        ] {
            XCTAssertEqual(release(strapline: "The Kolors", subtitle: subtitle, count: count)?.artist, "The Kolors", subtitle)
        }
        // The older header keeps everything in one line.
        for subtitle in ["Single • The Kolors • 2023", "Singolo • The Kolors • 2023"] {
            XCTAssertEqual(release(strapline: "", subtitle: subtitle, count: "1")?.artist, "The Kolors", subtitle)
        }
        // A playlist's header names whoever put it together.
        XCTAssertEqual(release(strapline: "Ada", subtitle: "Playlist • 2023", count: "1")?.artist, "Unknown artist")
    }

    func testTheTypeWordIsNeverTheArtist() {
        for subtitle in ["Song • The Kolors • 3:20", "Brano • The Kolors • 3:20", "Titel • The Kolors • 3:20",
                         "曲 • The Kolors • 3:20", "The Kolors • 3:20"] {
            XCTAssertEqual(song(subtitle)?.artist, "The Kolors", subtitle)
            XCTAssertEqual(song(subtitle)?.durationText, "3:20", subtitle)
            XCTAssertEqual(InnerTubeParser.artistFromSubtitle(subtitle), "The Kolors", subtitle)
        }
        // Under an artist's card a row says only this much: no name is better than a wrong one.
        XCTAssertEqual(song("Song • 3:20")?.artist, "Unknown artist")
        XCTAssertEqual(song("Brano • 3:20")?.artist, "Unknown artist")
    }

    func testACountIsNeverTheArtist() {
        for count in ["311M plays", "1.4M views", "521K subscribers", "13 songs", "1 hour, 4 minutes",
                      "311\u{a0}Mln riproduzioni", "1,4\u{a0}Mln di visualizzazioni", "191K visualizzazioni", "2,1\u{a0}Mln Mi piace",
                      "521K iscritti", "1,88\u{a0}Mln ascoltatori mensili", "1 brano", "13 brani", "3 minuti e 20 secondi",
                      "701.099 Aufrufe", "60\u{a0}M de vues", "3047万回視聴"] {
            XCTAssertEqual(song("\(count) • The Kolors")?.artist, "The Kolors", count)
        }
        for name in ["21 Savage", "50 Cent", "883", "99 Posse", "2 Chainz", "3 Doors Down", "10 Orecchiette"] {
            XCTAssertEqual(song("Brano • \(name) • 3:20")?.artist, name)
            XCTAssertEqual(song("Song • \(name) • 3:20")?.artist, name)
        }
    }

    func testANameContainingATypeWordStaysAsItIs() {
        for name in ["Video Kids", "The Singles", "Artista Sconosciuto", "Brano Rossi", "Singolo Uomo", "Single", "Film", "Artista"] {
            for word in ["Song", "Brano"] {
                let found = song("\(word) • \(name) • 3:20", title: "Video Games")
                XCTAssertEqual(found?.artist, name)
                XCTAssertEqual(found?.title, "Video Games")
                XCTAssertEqual(found?.isVideo, false, "only the leading word says what a row is")
            }
        }
        XCTAssertNil(RowKind(word: "Video Games"))
        XCTAssertNil(RowKind(word: "Brano Rossi"))
    }

    func testAVideoRowAndAnEpisodeRowAreToldApart() {
        for subtitle in ["Video • Polsat • 191K views", "Video • Polsat • 191K visualizzazioni", "Vídeo • Polsat • 3:18"] {
            XCTAssertEqual(song(subtitle)?.isVideo, true, subtitle)
            XCTAssertEqual(song(subtitle)?.artist, "Polsat", subtitle)
        }
        // An episode's art is a widescreen still, and it is not a video.
        for subtitle in ["Episode • Oct 25 • The MTB Show", "Puntata • 25 ott • The MTB Show"] {
            XCTAssertEqual(song(subtitle, thumbnail: (320, 180))?.isVideo, false, subtitle)
        }
    }

    func testAQueuesMusicVideosAreRecognised() {
        let album = #"{"text":"ITALODISCO","navigationEndpoint":{"browseEndpoint":{"browseId":"MPREb_1","browseEndpointContextSupportedConfigs":{"browseEndpointContextMusicConfig":{"pageType":"MUSIC_PAGE_TYPE_ALBUM"}}}}}"#
        func isVideo(_ byline: String, type: String? = nil) -> Bool? {
            let endpoint = type.map {
                #","navigationEndpoint":{"watchEndpoint":{"watchEndpointMusicSupportedConfigs":{"watchEndpointMusicConfig":{"musicVideoType":"MUSIC_VIDEO_TYPE_\#($0)"}}}}"#
            } ?? ""
            let song = InnerTubeParser.parseWatchQueue(json(#"""
            {"contents":[{"playlistPanelVideoRenderer":{"videoId":"abc","title":{"runs":[{"text":"Un ragazzo una ragazza"}]},
              "longBylineText":{"runs":[{"text":"The Kolors"},{"text":" • "},\#(byline)]}\#(endpoint)}}]}
            """#)).first
            XCTAssertEqual(song?.artist, "The Kolors")
            return song?.isVideo
        }
        XCTAssertEqual(isVideo(#"{"text":"43M views"}"#), true)
        XCTAssertEqual(isVideo(#"{"text":"43\u00a0Mln di visualizzazioni"}"#), true)
        XCTAssertEqual(isVideo(#"{"text":"80K visualizzazioni"}"#), true)
        // In a language whose word isn't listed, the row's own type says it.
        XCTAssertEqual(isVideo(#"{"text":"3047万回視聴"}"#, type: "OMV"), true)
        XCTAssertEqual(isVideo(#"{"text":"3047万回視聴"}"#, type: "UGC"), true)
        XCTAssertEqual(isVideo(album, type: "ATV"), false)
        XCTAssertEqual(isVideo(album, type: "OMV"), false, "a row that names its album is the track")
        XCTAssertEqual(isVideo(album), false)
        XCTAssertEqual(isVideo(#"{"text":"Interviews"},{"text":" • "},{"text":"2023"}"#), false, "an album's name is not a count")
    }

    func testAnEpisodesRuntimeIsReadInBothLanguages() {
        XCTAssertEqual(InnerTubeParser.episodeRuntime("2 hr 43 min"), "2:43:00")
        XCTAssertEqual(InnerTubeParser.episodeRuntime(" • 6 min 23 sec"), "6:23")
        XCTAssertEqual(InnerTubeParser.episodeRuntime(" • 6 min 23 s"), "6:23")
        XCTAssertEqual(InnerTubeParser.episodeRuntime("1 h 20 min"), "1:20:00")
        XCTAssertNil(InnerTubeParser.episodeRuntime("5 Std. 3 Min."), "half a runtime would be a wrong one")
        XCTAssertNil(InnerTubeParser.episodeRuntime(""))
    }
}

import XCTest
@testable import Canvas

/// `CanvasArtwork.matches` and the text folding behind it (ported from
/// `data/canvas/CanvasArtwork.kt`): a near miss is a different song by the same artist, which
/// is the one failure mode users notice.
final class CanvasMatchingTests: XCTestCase {
    func testExactMetadataMatches() {
        let artwork = CanvasArtwork(
            url: "https://example.com/a.mp4",
            title: "Blinding Lights", artist: "The Weeknd", album: "After Hours")
        XCTAssertTrue(artwork.matches(title: "Blinding Lights", artist: "The Weeknd", album: "After Hours"))
    }

    func testAccentsCaseAndPunctuationAreFoldedAway() {
        let artwork = CanvasArtwork(
            url: "https://example.com/a.mp4",
            title: "Beyonce Crazy in Love feat Jay Z", artist: "Beyonce", album: nil)
        XCTAssertTrue(artwork.matches(
            title: "Beyoncé - CRAZY IN LOVE (feat. JAY-Z)", artist: "Beyoncé", album: nil))
    }

    func testADifferentSongByTheSameArtistDoesNotMatch() {
        let artwork = CanvasArtwork(
            url: "https://example.com/a.mp4",
            title: "Save Your Tears", artist: "The Weeknd", album: "After Hours")
        XCTAssertFalse(artwork.matches(
            title: "Blinding Lights", artist: "The Weeknd", album: "After Hours"))
    }

    func testAClipCreditedToSomeoneElseDoesNotMatch() {
        let artwork = CanvasArtwork(
            url: "https://example.com/a.mp4",
            title: "Blinding Lights", artist: "Tribute Act", album: nil)
        XCTAssertFalse(artwork.matches(title: "Blinding Lights", artist: "The Weeknd", album: nil))
    }

    func testEveryWantedArtistMustBeCredited() {
        let artwork = CanvasArtwork(
            url: "https://example.com/a.mp4",
            title: "Song", artist: "A, B", album: nil)
        // Only one of the two collaborators is credited — a different recording.
        XCTAssertFalse(artwork.matches(title: "Song", artist: "A, C", album: nil))
        XCTAssertTrue(artwork.matches(title: "Song", artist: "A", album: nil))
    }

    func testMissingMetadataNeverVetoes() {
        let artwork = CanvasArtwork(url: "https://example.com/a.mp4")
        XCTAssertTrue(artwork.matches(title: "Anything", artist: "Anyone", album: "Any Album"))
    }

    func testAlbumIsOnlyCheckedWhenBothSidesKnowIt() {
        let artwork = CanvasArtwork(
            url: "https://example.com/a.mp4",
            title: "Blinding Lights", artist: "The Weeknd", album: "After Hours")
        // The player resolves the album a beat after the track starts; a track queued from
        // search may never get one.
        XCTAssertTrue(artwork.matches(title: "Blinding Lights", artist: "The Weeknd", album: nil))
        XCTAssertFalse(artwork.matches(
            title: "Blinding Lights", artist: "The Weeknd", album: "Starboy"))
    }

    func testALabelsWordingIsNotAnotherSong() {
        let same = [
            ("Dreams", "Dreams (2004 Remaster)"), ("Bad (2012 Remaster)", "Bad"), ("Dreams", "Dreams - 2004 Remaster"),
            ("Take the A Train (2001 - Remaster)", "Take the A Train"), ("Song [Digitally Remastered 2009]", "Song"),
            ("Boogie Wonderland (feat. The Emotions)", "Boogie Wonderland"),
            ("The End Of The World (From “Avengers: Doomsday”)", "The End Of The World"),
        ]
        for (one, other) in same {
            XCTAssertTrue(CanvasText.sameTitle(one, other), "\(one) / \(other)")
            XCTAssertTrue(CanvasText.sameTitle(other, one), "\(other) / \(one)")
        }
        let different = [
            ("Bohemian Rhapsody (Live in Budapest)", "Bohemian Rhapsody"), ("Song (Live / 2012 Remaster)", "Song (2012 Remaster)"),
            ("Song (Remix)", "Song"), ("Here Comes the Sun (2019 Mix)", "Here Comes the Sun"), ("Song - Acoustic", "Song"),
            ("1999", "2000"), ("(Remastered)", "Dreams"),
        ]
        for (one, other) in different { XCTAssertFalse(CanvasText.sameTitle(one, other), "\(one) / \(other)") }
    }

    func testEditionsOfAnAlbumShareItsClip() {
        for (one, other) in [
            ("30", "30 (Deluxe Edition)"), ("Bad", "Bad (25th Anniversary)"), ("÷", "÷ (Deluxe)"),
            ("Master of Puppets", "Master of Puppets (Deluxe Box Set)"), ("Rumours", "Rumours (2004 Remaster)"),
            ("Easy On Me", "Easy On Me - Single"),
        ] { XCTAssertTrue(CanvasText.sameAlbum(one, other), "\(one) / \(other)") }
        for (one, other) in [
            ("Random Access Memories", "Random Access Memories (Drumless Edition)"), ("Rumours", "Rumours (Live)"),
            ("Bad", "Michael: Songs From The Motion Picture"), ("÷", "x (Deluxe)"),
        ] { XCTAssertFalse(CanvasText.sameAlbum(one, other), "\(one) / \(other)") }
    }

    func testAnotherAlbumStandsInOnlyForTheSongsOwnSingle() {
        var clip = CanvasArtwork(url: "https://example.com/a.mp4", title: "Easy On Me", artist: "Adele", album: "30")
        XCTAssertFalse(clip.matches(title: "Easy On Me", artist: "Adele", album: "Easy On Me"))
        clip.standsForSingle = true
        XCTAssertTrue(clip.matches(title: "Easy On Me", artist: "Adele", album: "Easy On Me"))
        XCTAssertFalse(clip.matches(title: "Easy On Me", artist: "Adele", album: "25"))
    }

    func testApplesHitsTellASingleFromATitleTrack() {
        func hits(_ albums: String...) -> [[String: CanvasJSON]] {
            albums.map { ["attributes": .object(["albumName": .string($0)])] }
        }
        XCTAssertTrue(AppleMusicCanvas.isSingle("Easy On Me", title: "Easy On Me", among: hits("30", "Easy On Me - Single")))
        XCTAssertFalse(AppleMusicCanvas.isSingle(
            "Master of Puppets", title: "Master of Puppets",
            among: hits("Stranger Things: Soundtrack from the Netflix Series, Season 4", "Master of Puppets (Remastered)")))
        XCTAssertFalse(AppleMusicCanvas.isSingle("30", title: "Easy On Me", among: hits("30")))
        XCTAssertFalse(AppleMusicCanvas.isSingle(nil, title: "Easy On Me", among: hits("30")))
    }

    func testArtistSeparators() {
        XCTAssertEqual("A, B & C".canvasArtists, ["a", "b", "c"])
        XCTAssertEqual("A feat. B".canvasArtists, ["a", "b"])
        XCTAssertEqual("A ft B".canvasArtists, ["a", "b"])
        XCTAssertEqual("A x B".canvasArtists, ["a", "b"])
        XCTAssertEqual("A with B".canvasArtists, ["a", "b"])
        XCTAssertEqual("Beyoncé".canvasArtists, ["beyonce"])
    }

    func testYouTubePackagingIsCleanedBeforeSearching() {
        XCTAssertEqual(
            CanvasText.cleanedTrackText("Blinding Lights | Official Video"),
            "Blinding Lights")
        XCTAssertEqual(
            CanvasText.cleanedTrackText("Blinding Lights (Official Video) [HD]"),
            "Blinding Lights")
        XCTAssertEqual(
            CanvasText.cleanedTrackText("Raees (Lyrical) Full Song"),
            "Raees")
    }

    func testPlaybackURLsFallBackInOrder() {
        let artwork = CanvasArtwork(
            url: "https://example.com/primary.m3u8",
            fallbackUrl: "https://example.com/fallback.m3u8")
        XCTAssertTrue(artwork.isHLS)
        XCTAssertEqual(
            artwork.playbackURLs.map(\.absoluteString),
            ["https://example.com/primary.m3u8", "https://example.com/fallback.m3u8"])
        XCTAssertFalse(CanvasArtwork(url: "https://example.com/a.mp4").isHLS)
    }
}

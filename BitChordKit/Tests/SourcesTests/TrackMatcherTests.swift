import BitChordTestSupport
import XCTest
import BitChordCore
@testable import Sources

/// The cross-source matcher: the one piece of the source layer whose failure isn't visible — a bad
/// match doesn't crash, it plays a different recording under the right title. Ported from the
/// matching half of Android's SourcesTest and from TrackIdentityMismatchTest.
final class TrackMatcherTests: XCTestCase {

    private func song(_ title: String, _ artist: String, _ duration: String? = nil) -> Song {
        Song(videoId: "x", title: title, artist: artist, durationText: duration)
    }

    private func matches(_ candidate: Song, _ title: String, _ artist: String, _ durationSec: Int? = nil) -> Bool {
        TrackMatcher.matches(candidate, title: title, artist: artist, durationSec: durationSec)
    }

    func testMatchesTheSameRecordingAcrossDifferingCatalogueTitles() {
        XCTAssertTrue(matches(song("Bohemian Rhapsody (Remastered 2011)", "Queen"), "Bohemian Rhapsody", "Queen"))
        XCTAssertTrue(matches(song("Sunflower", "Post Malone, Swae Lee"), "Sunflower (feat. Swae Lee)", "Post Malone"))
        // Punctuation and case are not identity.
        XCTAssertTrue(matches(song("Don't Stop Me Now", "QUEEN"), "Dont Stop Me Now", "Queen"))
    }

    /// YouTube files the track under its film and credits the lead singer; the catalogue holds the
    /// bare title credited to the duet.
    func testMatchesAFilmCreditAgainstABareCatalogueListing() {
        XCTAssertTrue(matches(song("Paniyon Sa", "Atif Aslam, Tulsi Kumar", "4:07"), "Paniyon Sa (From \"Satyameva Jayate\")", "Atif Aslam", 247))
        XCTAssertTrue(matches(song("Paniyon Sa (From \"Satyameva Jayate\")", "Atif Aslam"), "Paniyon Sa", "Atif Aslam, Tulsi Kumar"))
    }

    func testStripsUploadLabellingFromEitherSide() {
        XCTAssertTrue(matches(song("Tum Hi Ho", "Arijit Singh"), "Tum Hi Ho Full Song", "Arijit Singh"))
        XCTAssertTrue(matches(song("Kesariya", "Arijit Singh"), "Kesariya - Brahmastra | Official Video", "Arijit Singh"))
        // "Artist - Title" uploads: the head is the credit, not the song.
        XCTAssertTrue(matches(song("Believer", "Imagine Dragons"), "Imagine Dragons - Believer", "Imagine Dragons"))
    }

    /// Rows of the jazz playlist of 28 December 2026: 92 of its 100 are listeners' uploads, credited
    /// to the listener.
    func testAListenersUploadIsFoundByTheArtistInItsTitle() {
        func found(_ title: String, _ uploader: String, _ length: String, _ candidates: [Song]) -> Song? {
            var upload = song(title, uploader, length)
            upload.isVideo = true
            let target = TrackMatcher.targetOf(upload)
            XCTAssertNil(TrackMatcher.best(candidates, target), "the uploader is no artist")
            return TrackMatcher.readingsOfTitle(target).lazy.compactMap { TrackMatcher.sameRecording(candidates, $0) }.first
        }
        let blueTrain = [song("Blue Train (Live In Stockholm, Sweden / 1961)", "John Coltrane", "10:45"),
                         song("Blue Train (Remastered 2003/Rudy Van Gelder Edition)", "John Coltrane", "10:45")]
        XCTAssertEqual(found("John Coltrane - Blue Train", "jazzhole13", "10:45", blueTrain), blueTrain[1])
        // Title first, and with no dash at all.
        let soWhat = [song("So What (feat. John Coltrane & Bill Evans)", "Miles Davis", "9:23")]
        XCTAssertEqual(found("So What - Miles Davis (1959)", "djbuddylovecooljazz", "9:23", soWhat), soWhat[0])
        let nefertiti = [song("Nefertiti", "Miles Davis", "7:55")]
        XCTAssertEqual(found("Nefertiti by Miles Davis", "Hafiz Latif", "7:56", nefertiti), nefertiti[0])
        // What is left of a dash in a file name, a guest in brackets, a nickname, a list number.
        let unit7 = [song("Unit 7", "Wes Montgomery & Wynton Kelly Trio", "6:47")]
        XCTAssertEqual(found("Wynton Kelly Trio (Wes Montgomery)_ Unit 7", "rapitroy", "6:44", unit7), unit7[0])
        let yardbird = [song("Yardbird Suite", "Charlie Parker Septet", "2:58")]
        XCTAssertEqual(found("Charlie \"Bird\" Parker - Yardbird Suite", "ConvertToMetal", "3:01", yardbird), yardbird[0])
        let cherryBomb = [song("Cherry Bomb", "The Runaways", "2:18")]
        XCTAssertEqual(found("9. The Runaways - Cherry Bomb", "Joel Gustafsson", "2:18", cherryBomb), cherryBomb[0])
    }

    /// What the Windows app played on 1 January 2027 when the real song wasn't among the results.
    func testAKaraokeBandNamedAfterTheArtistNeverReplacesAVideo() {
        var video = song("Smooth Criminal (Official Video)", "Michael Jackson", "9:27")
        video.isVideo = true
        let target = TrackMatcher.targetOf(video)
        let karaoke = song("Smooth Criminal (In The Style Of Michael Jackson)", "Michael Jackson Karaoke's band", "3:31")
        XCTAssertNil(TrackMatcher.best([karaoke], target))
        XCTAssertNil(TrackMatcher.bestOfficialAudioForVideo([karaoke], target))
        let real = song("Smooth Criminal", "Michael Jackson", "4:18")
        XCTAssertEqual(TrackMatcher.bestOfficialAudioForVideo([karaoke, real], target), real)
    }

    func testAnUploadsTitleIsOnlyTakenAtItsWordWhenEverythingAgrees() {
        func found(_ title: String, _ length: String?, _ candidate: Song) -> Song? {
            var upload = song(title, "jazzhole13", length)
            upload.isVideo = true
            return TrackMatcher.readingsOfTitle(TrackMatcher.targetOf(upload)).lazy
                .compactMap { TrackMatcher.sameRecording([candidate], $0) }.first
        }
        let studio = song("Waltz for Debby", "Bill Evans", "7:00")
        XCTAssertNotNil(found("Bill Evans - Waltz For Debby", "7:02", studio))
        XCTAssertNil(found("Bill Evans - Waltz For Debby", "4:30", studio), "another take")
        XCTAssertNil(found("Bill Evans - Waltz For Debby", nil, studio), "no length to check")
        XCTAssertNil(found("Bill Evans - Waltz For Debby (Live)", "7:00", studio))
        XCTAssertNil(found("Bill Evans - Waltz For Debby (Cover)", "7:00", studio))
        XCTAssertNil(found("Bill Evans - Waltz For Debby", "7:00", song("Waltz for Debby", "Monica Zetterlund", "7:00")))
        XCTAssertNil(found("Bill Evans - Waltz For Debby", "7:00", song("Waltz for Debby", "", "7:00")), "nobody credited")
        // Nothing read out of a title that names nobody, or one already credited to its artist.
        XCTAssertTrue(TrackMatcher.readingsOfTitle(TrackMatcher.Target("bitch lasagna", "PewDiePie")).isEmpty)
        XCTAssertTrue(TrackMatcher.readingsOfTitle(TrackMatcher.Target("Hi-Fly", "Somebody")).isEmpty)
        XCTAssertEqual(TrackMatcher.readingsOfTitle(TrackMatcher.Target("Queen - Bohemian Rhapsody", "Queen")).map(\.artist), ["Bohemian Rhapsody"])
    }

    func testRefusesADifferentSongBySameArtist() {
        XCTAssertFalse(matches(song("The Show Must Go On", "Queen"), "Bohemian Rhapsody", "Queen"))
    }

    func testRefusesACoverByADifferentArtist() {
        XCTAssertFalse(matches(song("Hurt", "Johnny Cash"), "Hurt", "Nine Inch Nails"))
    }

    func testAcceptsASharedArtistWhenCataloguesCreditDifferently() {
        XCTAssertTrue(matches(song("Numb / Encore", "Jay-Z & Linkin Park"), "Numb / Encore", "Linkin Park"))
    }

    /// Composer credit on one side, singer on the other, nothing shared: an exact runtime says they
    /// are one master; the remix and the cover from the same results don't agree on length.
    func testAcceptsAComposerCreditAgainstASingerCreditOnAnExactRuntime() {
        XCTAssertTrue(matches(song("Jhak Maar Ke", "Neeraj Shridhar", "3:53"), "Jhak Maar Ke", "Pritam", 233))
        XCTAssertFalse(matches(song("Jhak Maar Ke", "Leo Lz Mix", "4:01"), "Jhak Maar Ke", "Pritam", 233))
    }

    func testWillNotWaiveTheCreditCheckWithoutARuntimeToBackIt() {
        XCTAssertFalse(matches(song("Jhak Maar Ke", "Neeraj Shridhar"), "Jhak Maar Ke", "Pritam"))
        XCTAssertFalse(matches(song("Jhak Maar Ke", "Neeraj Shridhar", "3:53"), "Jhak Maar Ke", "Pritam", nil))
    }

    func testPrefersACreditedMatchOverARuntimeVouchedOne() {
        let target = TrackMatcher.Target("Jhak Maar Ke", "Pritam, Neeraj Shridhar", durationSec: 233)
        let vouched = song("Jhak Maar Ke", "Some Uploader", "3:53")
        let credited = song("Jhak Maar Ke", "Neeraj Shridhar", "3:53")
        XCTAssertEqual(TrackMatcher.best([vouched, credited], target), credited)
    }

    func testRefusesAnArtistWhoseNameMerelyContainsTheOneAskedFor() {
        XCTAssertFalse(matches(song("No One Knows", "Queens of the Stone Age"), "No One Knows", "Queen"))
    }

    func testRefusesADifferentTakeOfTheSameSong() {
        XCTAssertFalse(matches(song("Shape of You (Acoustic)", "Ed Sheeran"), "Shape of You", "Ed Sheeran"))
        XCTAssertFalse(matches(song("Shape of You", "Ed Sheeran"), "Shape of You (Acoustic)", "Ed Sheeran"))
        XCTAssertFalse(matches(song("Creep (Live)", "Radiohead"), "Creep", "Radiohead"))
        XCTAssertFalse(matches(song("Faded", "Alan Walker"), "Faded (Slowed + Reverb)", "Alan Walker"))
        // A stem carries the right title and artist and is not the song.
        XCTAssertFalse(matches(
            song("Apna Bana Le - Arijit Singh Vocals Only", "Arijit Singh, Sachin-Jigar"),
            "Apna Bana Le (From \"Bhediya\")", "Arijit Singh"
        ))
        XCTAssertFalse(matches(song("Kesariya (Instrumental)", "Arijit Singh"), "Kesariya", "Arijit Singh"))
        // Both sides saying the same thing is still a match.
        XCTAssertTrue(matches(song("Creep (Live)", "Radiohead"), "Creep [Live]", "Radiohead"))
    }

    /// One song recorded in two languages shares title, artist, album and length: only the label
    /// tells them apart (K007-K 6e697b2c).
    func testRefusesTheSameSongInAnotherLanguage() {
        XCTAssertFalse(matches(song("Song (Spanish Version)", "Laura Pausini"), "Song (Italian Version)", "Laura Pausini"))
        XCTAssertFalse(matches(song("Song (Versione Spagnola)", "Laura Pausini"), "Song", "Laura Pausini"))
        XCTAssertFalse(matches(song("Song", "Laura Pausini"), "Song - en Español", "Laura Pausini"))
        XCTAssertTrue(matches(song("Song [Versione Spagnola]", "Laura Pausini"), "Song (Spanish Version)", "Laura Pausini"))
        // A language in a name or a title is no label.
        XCTAssertTrue(matches(song("Song", "English Teacher"), "English Teacher - Song", "English Teacher"))
        XCTAssertTrue(matches(song("L'italiano", "Toto Cutugno"), "Toto Cutugno - L'italiano", "Toto Cutugno"))
        XCTAssertEqual(TrackMatcher.queries(TrackMatcher.Target("Song (Spanish Version)", "")), ["song spanish version"])
    }

    func testTreatsAnAlbumOrRadioVersionAsThePlainTrack() {
        XCTAssertTrue(matches(song("Africa", "Toto"), "Africa (Album Version)", "Toto"))
        XCTAssertTrue(matches(song("Clocks", "Coldplay"), "Clocks (Radio Edit)", "Coldplay"))
    }

    func testRefusesACandidateWhoseRuntimeIsNowhereNear() {
        XCTAssertFalse(matches(song("Levitating", "Dua Lipa", "1:00:12"), "Levitating", "Dua Lipa", 203))
        XCTAssertTrue(matches(song("Levitating", "Dua Lipa", "3:25"), "Levitating", "Dua Lipa", 203))
    }

    func testFallsBackToTitleAloneWhenNoArtistIsKnown() {
        XCTAssertTrue(matches(song("Clair de Lune", "Debussy"), "Clair de Lune", ""))
        XCTAssertFalse(matches(song("Reverie", "Debussy"), "Clair de Lune", ""))
    }

    func testJackAndJillWithAnAmpersandIsTheSameTitle() {
        XCTAssertTrue(matches(song("Jack & Jill", "Nursery"), "Jack and Jill", "Nursery"))
    }

    // MARK: Choosing between candidates

    func testPicksTheClosestCandidateRatherThanTheFirstAcceptableOne() {
        let target = TrackMatcher.Target("Paniyon Sa", "Atif Aslam", durationSec: 247)
        let wrongLength = song("Paniyon Sa", "Atif Aslam", "4:32")
        let right = song("Paniyon Sa", "Atif Aslam, Tulsi Kumar", "4:06")
        XCTAssertEqual(TrackMatcher.best([wrongLength, right], target), right)
    }

    /// JioSaavn lists these under the same title and artist though they are different recordings.
    func testUsesTheAlbumToSeparateDuplicateJioSaavnRecordings() {
        let target = TrackMatcher.Target("Brown Rang", "Yo Yo Honey Singh", durationSec: 175, album: "International Villager")
        var wanted = song("Brown Rang", "Yo Yo Honey Singh", "2:59")
        wanted.albumName = "International Villager"
        var wrongButCloser = song("Brown Rang", "Yo Yo Honey Singh", "2:54")
        wrongButCloser.albumName = "Chaar Ikke"
        XCTAssertEqual(TrackMatcher.best([wrongButCloser, wanted], target), wanted)
    }

    func testDetectsConflictingReleasesWhenTheRequestedAlbumIsUnknown() {
        let target = TrackMatcher.Target("Brown Rang", "Yo Yo Honey Singh", durationSec: 175)
        var villager = song("Brown Rang", "Yo Yo Honey Singh", "2:59")
        villager.albumName = "International Villager"
        var chaarIkke = song("Brown Rang", "Yo Yo Honey Singh", "2:54")
        chaarIkke.albumName = "Chaar Ikke"
        var deluxe = villager
        deluxe.albumName = "International Villager (Deluxe Edition)"

        XCTAssertTrue(TrackMatcher.hasConflictingAlbums([villager, chaarIkke], target))
        XCTAssertFalse(TrackMatcher.hasConflictingAlbums([villager, deluxe], target))
        var withAlbum = target
        withAlbum.album = "International Villager"
        XCTAssertFalse(TrackMatcher.hasConflictingAlbums([villager, chaarIkke], withAlbum))
    }

    func testUsesTheUniquelyFullestCreditToResolveAJioSaavnReleaseCollision() {
        let target = TrackMatcher.Target("Ek Dil Ek Jaan", "Shivam Pathak", durationSec: 220)
        var original = song("Ek Dil Ek Jaan", "Shivam Pathak, Mujtaba Aziz Naza, Kunal Pandit, Farhan Sabri", "3:40")
        original.albumName = "Padmaavat"
        var compilation = song("Ek Dil Ek Jaan", "Shivam Pathak", "3:39")
        compilation.albumName = "Top 20 - Romantic Songs 2018"
        var fromCompilation = song("Ek Dil Ek Jaan (From Padmaavat)", "Shivam Pathak, Sanjay Leela Bhansali, A.M. Turaz", "3:39")
        fromCompilation.albumName = "Bollywood Magic Mix"
        XCTAssertEqual(TrackMatcher.uniquelyMostCreditedCloseMatch([original, compilation, fromCompilation], target), original)
    }

    func testRetainsJioSaavnRefusalWhenConflictingReleasesTieOnCreditCoverage() {
        let target = TrackMatcher.Target("Mere Bina", "Pritam, Nikhil D'Souza", durationSec: 290)
        var first = song("Mere Bina", "Pritam, Nikhil D'Souza", "4:49")
        first.albumName = "Crook"
        var second = song("Mere Bina", "Pritam, Nikhil D'Souza", "4:51")
        second.albumName = "Sad Love Hits"
        XCTAssertNil(TrackMatcher.uniquelyMostCreditedCloseMatch([first, second], target))
    }

    func testTargetKeepsTheQueuedAlbumIdentity() {
        var queued = song("Brown Rang", "Yo Yo Honey Singh", "2:59")
        queued.albumName = "International Villager"
        queued.isExplicit = true
        let target = TrackMatcher.targetOf(queued)
        XCTAssertEqual(target.album, "International Villager")
        XCTAssertEqual(target.durationSec, 179)
        XCTAssertEqual(target.isExplicit, true)
    }

    func testExplicitYouTubeTrackCannotMatchTheCensoredEdition() {
        let target = TrackMatcher.Target("Starboy", "The Weeknd", durationSec: 230, album: "Starboy", isExplicit: true)
        var clean = song("Starboy", "The Weeknd", "3:50")
        clean.albumName = "Starboy"
        clean.isExplicit = false
        var uncensored = clean
        uncensored.videoId = "uncensored"
        uncensored.isExplicit = true
        XCTAssertEqual(TrackMatcher.best([clean, uncensored], target), uncensored)
        XCTAssertNil(TrackMatcher.score(clean, target))
    }

    func testUnknownYouTubeExplicitStateDoesNotRejectTheCreditedJioSaavnTrack() {
        let target = TrackMatcher.Target("For A Reason", "Karan Aujla, IKKY", durationSec: 180, isExplicit: nil)
        var wanted = song("For A Reason", "Karan Aujla, IKKY, Ikwinder Sahota, Milan D'Agostini", "3:00")
        wanted.videoId = "vLSaC03b"
        wanted.albumName = "P-POP CULTURE"
        wanted.isExplicit = true
        var remix = song("For A Reason", "Aye Manny", "3:00")
        remix.videoId = "sN24LH3L"
        remix.albumName = "For A Reason (Remix)"
        remix.isExplicit = false
        XCTAssertEqual(TrackMatcher.best([remix, wanted], target), wanted)
        XCTAssertEqual(TrackMatcher.ranked([remix, wanted], target), [wanted])
    }

    func testMissingYouTubeBadgeDoesNotRejectExplicitIReallyDo() {
        let target = TrackMatcher.Target("I Really Do...", "Karan Aujla", durationSec: 193)
        var wanted = song("I Really Do...", "Karan Aujla, IKKY, Ikwinder Sahota, Jamal Europe", "3:13")
        wanted.videoId = "1vja2Ptl"
        wanted.isExplicit = true
        var other = song("I Really Do...", "Arjun Viraat, Shefali Alvares", "3:02")
        other.videoId = "WeCT149y"
        other.isExplicit = false
        XCTAssertEqual(TrackMatcher.best([other, wanted], target), wanted)
    }

    /// YouTube presented the official video as a song row (isVideo false), 211 s against the 179 s
    /// audio; a 3:30 track by other artists must not win on runtime.
    func testUnlabelledMusicVideoTimingCannotMakeAnotherArtistTheBrownRangMatch() {
        let target = TrackMatcher.Target("Brown Rang", "Yo Yo Honey Singh", durationSec: 211, isVideo: false)
        var wantedAudio = song("Brown Rang", "Yo Yo Honey Singh", "2:59")
        wantedAudio.videoId = "vj2tW1iy"
        wantedAudio.albumName = "International Villager"
        var wrongExactRuntime = song("Brown Rang", "Lovely, Jais Rikhi, Love Sagar", "3:30")
        wrongExactRuntime.videoId = "UgOpg53G"
        wrongExactRuntime.albumName = "Brown Rang"
        XCTAssertEqual(TrackMatcher.best([wrongExactRuntime, wantedAudio], target), wantedAudio)
        XCTAssertEqual(TrackMatcher.ranked([wrongExactRuntime, wantedAudio], target), [wantedAudio])
        XCTAssertFalse(TrackMatcher.hasConflictingAlbums([wantedAudio], target))
    }

    func testManualVideoAudioSwitchAcceptsTheOfficialSongDespiteALongVisualIntro() {
        let target = TrackMatcher.Target("Big Dawgs", "Hanumankind, Kalmi", durationSec: 391, isVideo: true)
        var officialAudio = song("Big Dawgs", "Hanumankind, Kalmi", "3:11")
        officialAudio.videoId = "official-audio"
        var cover = song("Big Dawgs", "Unrelated Cover Artist", "6:31")
        cover.videoId = "cover"
        XCTAssertNil(TrackMatcher.best([officialAudio, cover], target))
        XCTAssertEqual(TrackMatcher.bestOfficialAudioForVideo([cover, officialAudio], target), officialAudio)
    }

    func testHasNothingToOfferWhenNoCandidateIsTheRecording() {
        let target = TrackMatcher.Target("Paniyon Sa", "Atif Aslam")
        XCTAssertNil(TrackMatcher.best([song("Paniyon Sa", "Some Cover Band")], target))
        XCTAssertNil(TrackMatcher.best([], target))
    }

    // MARK: Asking

    func testAsksForTheTitleACatalogueWouldFileTheTrackUnder() {
        let queries = TrackMatcher.queries(
            TrackMatcher.Target("Paniyon Sa (From \"Satyameva Jayate\") | Official Video", "Atif Aslam, Tulsi Kumar")
        )
        XCTAssertEqual(queries, ["paniyon sa atif aslam", "paniyon sa"])
    }

    func testKeepsTheVersionMarkerInTheQuery() {
        XCTAssertEqual(TrackMatcher.queries(TrackMatcher.Target("Shape of You (Acoustic)", "")), ["shape of you acoustic"])
    }

    func testHasNothingToAskForWithoutATitle() {
        XCTAssertTrue(TrackMatcher.queries(TrackMatcher.Target("", "Atif Aslam")).isEmpty)
    }

    // MARK: The mid-track swap guard

    func testOnlySwapsInACopyOfDemonstrablyTheSameLength() {
        let playing = TrackMatcher.Target("Jo Tere Sang", "Jeet Gannguli", durationSec: 306)
        XCTAssertTrue(TrackMatcher.withinSeconds(song("Jo Tere Sang", "x", "5:06"), playing, 2))
        XCTAssertTrue(TrackMatcher.withinSeconds(song("Jo Tere Sang", "x", "5:04"), playing, 2))
        XCTAssertFalse(TrackMatcher.withinSeconds(song("Jo Tere Sang", "x", "5:12"), playing, 2))
        XCTAssertFalse(TrackMatcher.withinSeconds(song("Jo Tere Sang", "x"), playing, 2))
        XCTAssertFalse(TrackMatcher.withinSeconds(song("Jo Tere Sang", "x", "5:06"), TrackMatcher.Target("Jo Tere Sang", "Jeet Gannguli"), 2))
    }

    func testReadsARuntimeOffAQueueRow() {
        XCTAssertEqual(TrackMatcher.secondsOf("3:45"), 225)
        XCTAssertEqual(TrackMatcher.secondsOf("1:02:03"), 3_723)
        XCTAssertNil(TrackMatcher.secondsOf(nil))
        XCTAssertNil(TrackMatcher.secondsOf("live"))
        XCTAssertNil(TrackMatcher.secondsOf("0:00"))
    }

    // MARK: TrackIdentityMismatchTest

    /// A catalogue target of 302 s against a 209 s cached rendition is a different edit; a small
    /// drift or an unknown side is not.
    func testSevereDurationMismatchIsDetectedOnlyPastTheLimit() {
        XCTAssertTrue(TrackMatcher.isSevereMismatch(expectedSec: 302, actualSec: 209))
        XCTAssertFalse(TrackMatcher.isSevereMismatch(expectedSec: 302, actualSec: 296))
        XCTAssertFalse(TrackMatcher.isSevereMismatch(expectedSec: 302, actualSec: 288))
        XCTAssertFalse(TrackMatcher.isSevereMismatch(expectedSec: nil, actualSec: 209))
        XCTAssertFalse(TrackMatcher.isSevereMismatch(expectedSec: 302, actualSec: nil))
    }

    /// The São Paulo regression: a 302 s catalogue track played from a 209 s YouTube video. The
    /// JioSaavn copy agrees with the catalogue runtime, not the video's, and must still match.
    func testSaoPauloRegressionMatchesAgainstTheCatalogueRuntime() {
        let catalogue = TrackMatcher.Target("Sao Paulo", "The Weeknd, Anitta", durationSec: 302)
        let youtubeVideoRuntime = 209
        XCTAssertTrue(TrackMatcher.isSevereMismatch(expectedSec: catalogue.durationSec, actualSec: youtubeVideoRuntime))
        let jioSaavnCandidate = 302
        XCTAssertFalse(SourceResolver.sameRecordingAs(jioSaavnCandidate, youtubeVideoRuntime))
        XCTAssertTrue(SourceResolver.sameRecordingAs(jioSaavnCandidate, catalogue.durationSec))
        XCTAssertTrue(TrackMatcher.withinSeconds(song("Sao Paulo", "The Weeknd, Anitta", "5:02"), catalogue, 2))
    }

    // MARK: TrackMatcherAccentsTest (Android 1.10.1, #1179)

    func testATurkishTitleMatchesItsUnaccentedUpload() {
        XCTAssertTrue(TrackMatcher.matches(song("Simarik", "Tarkan"), title: "Şımarık", artist: "Tarkan"))
        XCTAssertTrue(TrackMatcher.matches(song("Şımarık", "Tarkan"), title: "Simarik", artist: "Tarkan"))
    }

    func testAnAccentedArtistMatchesItsUnaccentedSpelling() {
        XCTAssertTrue(TrackMatcher.matches(song("Nilüfer", "Muslum Gurses"), title: "Nilüfer", artist: "Müslüm Gürses"))
    }

    func testADifferentTitleStillDoesNotMatch() {
        XCTAssertFalse(TrackMatcher.matches(song("Kuzu Kuzu", "Tarkan"), title: "Şımarık", artist: "Tarkan"))
    }

    /// Hindi vowel signs are combining marks; they tell these two words apart.
    func testOtherScriptsKeepTheirMarks() {
        XCTAssertNotEqual(TrackMatcher.foldLatin("दिल"), TrackMatcher.foldLatin("दल"))
    }
}

/// The cases the TV and the Windows app answer too, from the same file: `Fixtures/same_recording.json`.
/// `tv/prepare.sh` and `pc/prepare.sh` copy it next to their own tests, so a rule changed in one app
/// alone shows up here or there.
final class SharedTrackMatcherTests: XCTestCase {
    private struct Row: Decodable {
        var title: String
        var artist: String
        var seconds: Int?
        var album: String?
        var explicit: Bool?

        var song: Song {
            var song = Song(videoId: "x", title: title, artist: artist, durationText: seconds.map { String(format: "%d:%02d", $0 / 60, $0 % 60) })
            song.albumName = album
            song.isExplicit = explicit
            return song
        }

        var target: TrackMatcher.Target {
            TrackMatcher.Target(title, artist, durationSec: seconds, album: album, isExplicit: explicit)
        }
    }

    private struct Cases: Decodable {
        struct Pair: Decodable { var why: String, same: Bool, wanted: Row, found: Row }
        struct Pick: Decodable { var why: String, wanted: Row, found: [Row], pick: Int? }
        struct Query: Decodable { var wanted: Row, queries: [String] }
        var same: [Pair]
        var picks: [Pick]
        var queries: [Query]
    }

    func testEveryAppAnswersTheSame() throws {
        let cases = try JSONDecoder().decode(Cases.self, from: FixtureLoader(bundle: .module).data("same_recording.json"))
        XCTAssertGreaterThan(cases.same.count, 50)
        for pair in cases.same {
            XCTAssertEqual(TrackMatcher.score(pair.found.song, pair.wanted.target) != nil, pair.same, "\(pair.why): \(pair.wanted.title) / \(pair.found.title)")
        }
        for pick in cases.picks {
            let found = pick.found.enumerated().map { index, row in var song = row.song; song.videoId = "\(index)"; return song }
            XCTAssertEqual(TrackMatcher.best(found, pick.wanted.target)?.videoId, pick.pick.map(String.init), pick.why)
        }
        for query in cases.queries {
            XCTAssertEqual(TrackMatcher.queries(query.wanted.target), query.queries, query.wanted.title)
        }
    }
}

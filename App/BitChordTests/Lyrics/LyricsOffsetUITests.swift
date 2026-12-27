import BitChordCore
import Lyrics
import SwiftUI
import XCTest
@testable import BitChord

/// PORTING.md "Lyrics offset": the listener shifts lyric timing.
@MainActor
final class LyricsOffsetUITests: XCTestCase {
    /// +500 ms moves the highlight later. Five taps of + in the sheet, then the panel
    /// fed the same playback position lights the earlier line for half a second longer.
    func testPlusFiveHundredMillisecondsMovesTheHighlightLater() {
        let settings = makeTestSettings()
        let control = LyricsOffsetControl(settings: settings)
        for _ in 0..<5 { control.increase() }
        XCTAssertEqual(settings.lyricsOffsetMs, 500)
        XCTAssertEqual(control.readout, LyricsOffset.formatted(500, locale: LanguageBundle.locale))
        XCTAssertTrue(control.readout.hasPrefix("+"))

        let lines = LyricsDemo.wordSynced
        let playback = 12_200 // 0.2 s into "I hear you over the water" (12.0 s)
        let model = LyricsPanelModel()
        model.setLines(lines)

        model.update(positionMs: LyricsOffset.adjustedPosition(positionMs: playback, offsetMs: 0))
        XCTAssertEqual(model.scrollLine, 4, "without an offset the new line is lit")
        model.update(positionMs: LyricsOffset.adjustedPosition(positionMs: playback, offsetMs: settings.lyricsOffsetMs))
        XCTAssertNotEqual(model.scrollLine, 4, "with +500 ms it isn't yet")
        model.update(positionMs: LyricsOffset.adjustedPosition(positionMs: playback + 500, offsetMs: settings.lyricsOffsetMs))
        XCTAssertEqual(model.scrollLine, 4, "…and lights half a second later")

        // Tapping the line seeks to where it lands with the offset applied.
        XCTAssertEqual(LyricsOffset.seekTarget(lineTimeMs: lines[4].timeMs, offsetMs: 500), 12_500)
    }

    func testTheButtonsClampAndTheSliderSnapsToTheStep() {
        let settings = makeTestSettings()
        let control = LyricsOffsetControl(settings: settings)
        XCTAssertFalse(control.canReset)
        control.setFraction(1)
        XCTAssertEqual(settings.lyricsOffsetMs, 5_000)
        XCTAssertFalse(control.canIncrease)
        control.increase()
        XCTAssertEqual(settings.lyricsOffsetMs, 5_000)
        control.setFraction(0.5123)
        XCTAssertEqual(settings.lyricsOffsetMs % 100, 0)
        control.decrease()
        control.reset()
        XCTAssertEqual(settings.lyricsOffsetMs, 0)
        control.setFraction(0)
        XCTAssertFalse(control.canDecrease)
        XCTAssertEqual(control.readout.first, "-")
    }

    func testTheOffsetSheetRenders() {
        let settings = makeTestSettings()
        settings.lyricsOffsetMs = -1_200
        renderLyricsView(LyricsOffsetSheet(), settings: settings)
    }

    private struct DemoProvider: LyricsProvider {
        func lyrics(for request: LyricsProviderRequest) async throws -> LyricsProviderAnswer? { LyricsProviderAnswer(lines: LyricsDemo.wordSynced) }
    }

    /// With timed lyrics on screen the sheet moves this song's, and says what every song adds.
    func testTheSheetOffersTheSongPlaying() async {
        await enableAccessibilityTree()
        LanguageBundle.override = "it"
        addTeardownBlock { @MainActor in LanguageBundle.override = nil }
        let settings = makeSettingsTestSettings()
        settings.syncedLyrics = true
        settings.lyricsSources = [BitChordCore.LyricsSource.lrcLib]
        settings.lyricsOffsetMs = 200
        let app = makeSettingsTestApp(settings: settings)
        app.lyrics = LyricsRepository(overrides: [.lrcLib: DemoProvider()])
        let song = Song(videoId: "delaySong01", title: "Song", artist: "Artist", durationText: "3:20")
        _ = app.player.play([song])
        app.currentLyrics.update(song: song, playerDuration: 200, settings: settings)
        await waitUntil("the song's lyrics") { app.currentLyrics.session.lines != nil }
        app.lyricsDelay.setSong(-250, videoId: song.videoId, source: app.currentLyrics.session.source)

        let host = hostInScene(LyricsOffsetSheet().background(Color(red: 0.2, green: 0.14, blue: 0.28)).settingsTestEnvironment(app),
                               test: self, size: CGSize(width: 393, height: 420))
        try? await Task.sleep(for: .milliseconds(500))
        let labels = host.view.renderedLabels
        attachPicture(of: host.view, named: "lyrics-delay-this-song")
        XCTAssertTrue(labels.contains { $0.contains(LyricsOffset.formatted(-250, decimals: 2, locale: LanguageBundle.locale)) }, "\(labels)")
        XCTAssertTrue(labels.contains(L10n.lyricsOffsetPlusAll(LyricsOffset.formatted(200, locale: LanguageBundle.locale))), "\(labels)")
    }

    /// A song's own delay is added to the one of every song, and only for that song's lyrics.
    func testASongsOwnDelayIsAddedToTheOneOfEverySong() {
        let settings = makeTestSettings()
        settings.lyricsOffsetMs = 200
        let delay = LyricsDelay(settings: settings)
        XCTAssertEqual(delay.totalMs(videoId: "a", source: .lrcLib), 200)

        let control = LyricsOffsetControl(delay: delay, videoId: "a", source: .lrcLib)
        control.decrease()
        XCTAssertEqual(control.offsetMs, -50)
        XCTAssertEqual(settings.lyricsOffsetMs, 200, "the delay of every song is left alone")
        XCTAssertEqual(delay.totalMs(videoId: "a", source: .lrcLib), 150)
        XCTAssertEqual(delay.totalMs(videoId: "a", source: .biniLyrics), 200)
        XCTAssertEqual(delay.totalMs(videoId: "b", source: .lrcLib), 200)
        XCTAssertEqual(LyricsDelay(settings: settings).songMs(videoId: "a", source: .lrcLib), -50, "kept in the settings")

        control.reset()
        XCTAssertEqual(settings.songLyricsOffsets, "")
    }

    /// The add-on's copy starts later than YouTube's: the delay follows whichever plays.
    func testASongsDelayFollowsTheCopyThatPlays() {
        let delay = LyricsDelay(settings: makeTestSettings())
        var copy = SongLyricDelays.Copy.youtube
        delay.playingCopy = { _ in copy }
        delay.setSong(100, videoId: "a", source: .lrcLib)
        delay.copiesMeasured(videoId: "a", shiftMs: 320)
        XCTAssertEqual(delay.songMs(videoId: "a", source: .lrcLib), 100)
        copy = .addon
        XCTAssertEqual(delay.songMs(videoId: "a", source: .lrcLib), 420)

        // Measured before the delay is set, on a song that had none.
        delay.copiesMeasured(videoId: "b", shiftMs: -80)
        delay.setSong(200, videoId: "b", source: nil)
        copy = .youtube
        XCTAssertEqual(delay.songMs(videoId: "b", source: nil), 280)
    }

    func testTheBestPartStartsWhereItsLineIsSung() {
        let words = ["one two", "la la la", "three four", "la la la", "five six", "la la la"]
        let lines = words.enumerated().map { LyricLine(timeMs: 20_000 + $0.offset * 10_000, text: $0.element) }
        let start = BestPart.pick(nil, lines: lines, durationMs: 200_000)
        XCTAssertEqual(start.source, .lyrics)
        XCTAssertEqual(BestPart.pick(nil, lines: lines, delayMs: 700, durationMs: 200_000).startMs, start.startMs + 700)
    }
}

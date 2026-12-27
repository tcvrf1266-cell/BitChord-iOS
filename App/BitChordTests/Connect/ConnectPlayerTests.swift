import BitChordCore
import Connect
import MediaPlayer
import Playback
import PlaybackPolicy
import PlaybackQueue
import SwiftUI
import XCTest
@testable import BitChord

/// The player while another device makes the sound: what it shows, where its commands go, and the
/// music coming back.
@MainActor
final class ConnectPlayerTests: XCTestCase {
    private var sent: [ConnectMessage] = []

    private func songs() -> [Song] {
        (1...3).map { Song(videoId: String(format: "connect%04d", $0), title: "T\($0)", artist: "A", durationText: "3:20") }
    }

    private func speaker(for harness: PlayerHarness) -> ConnectSpeaker {
        let speaker = ConnectSpeaker(queue: harness.queue) { [unowned self] _, message in sent.append(message) }
        harness.player.remoteSpeaker = speaker
        return speaker
    }

    private var controls: [String] {
        sent.compactMap { if case .control(let control) = $0 { control.action } else { nil } }
    }

    private var loaded: [String] {
        sent.compactMap { if case .load(let load) = $0 { load.tracks[load.index].id } else { nil } }
    }

    private func playing(_ song: Song, atMs positionMs: Int64) -> ConnectState {
        ConnectState(active: true, playing: true, track: ConnectTrack(id: song.videoId, title: song.title, artist: song.artist),
                     positionMs: positionMs, durationMs: 200_000)
    }

    func testAnotherDeviceIsWhatThePlayerShowsAndControls() {
        let harness = PlayerHarness(test: self), player = harness.player
        let speaker = speaker(for: harness)
        XCTAssertNil(player.remote, "a speaker nobody chose changes nothing")

        XCTAssertTrue(speaker.start(on: .init(id: "tv", name: "TV"), positionMs: 0, play: false))
        let list = songs()
        player.play(list)
        XCTAssertEqual(loaded, [list[0].videoId], "the song picked here is sent there")
        XCTAssertNil(harness.engine.currentItem, "and nothing is opened on this device")

        // It began where it was told to, and later reports move the clock on.
        speaker.received(playing(list[0], atMs: 0))
        speaker.received(playing(list[0], atMs: 42_000))
        XCTAssertTrue(player.isPlaying)
        XCTAssertFalse(harness.engine.isPlaying)
        XCTAssertEqual(player.position, 42, accuracy: 1)
        XCTAssertEqual(player.duration, 200)
        XCTAssertEqual(player.pipelineStatus, .playing)

        player.pause()
        player.seek(to: 90)
        XCTAssertEqual(controls.filter { $0 == "pause" || $0 == "seek" }, ["pause", "seek"])
        XCTAssertFalse(player.playWhenReady)
        XCTAssertNil(harness.engine.currentItem)
    }

    func testTheMusicComesBackWhereTheOtherDeviceWas() throws {
        let harness = PlayerHarness(test: self), player = harness.player
        let speaker = speaker(for: harness)
        XCTAssertTrue(speaker.start(on: .init(id: "tv", name: "TV"), positionMs: 0, play: false))
        let list = songs()
        player.play(list)
        speaker.received(playing(list[0], atMs: 60_000))
        player.pause()

        let handback = try XCTUnwrap(speaker.leave(telling: true))
        player.connectTookBack(atMs: handback.positionMs, play: handback.wasPlaying)
        XCTAssertNil(player.remote)
        XCTAssertNotNil(harness.engine.currentItem, "this device opens it again")
        XCTAssertFalse(player.isPlaying, "it was paused there, so it is paused here")
        XCTAssertEqual(player.currentSong?.videoId, list[0].videoId)
    }

    /// The screens that differ while another device plays, laid out in both states.
    func testTheScreensLayOutWithTheMusicHereAndOnAnotherDevice() {
        let settings = makeTestSettings()
        settings.connectDevices = true
        let harness = PlayerHarness(test: self, settings: settings)
        let app = makeNowPlayingApp(settings: settings)
        let speaker = speaker(for: harness)
        let list = songs()
        XCTAssertTrue(speaker.start(on: .init(id: "tv", name: "TV"), positionMs: 0, play: false))
        harness.player.play(list)
        speaker.received(playing(list[0], atMs: 1_000))
        assertRendered(hostAndLayOut(NowPlayingScreen().nowPlayingEnvironment(app: app, harness: harness)), "player, on the TV")
        let there = hostAndLayOut(outputs().nowPlayingEnvironment(app: app, harness: harness))
        assertRendered(there, "outputs, on the TV")
        XCTAssertFalse(there.view.allSubviews.contains { $0 is MPVolumeView }, "this device's volume says nothing about the TV")
        assertRendered(hostAndLayOut(ConnectDevicesSheet().nowPlayingEnvironment(app: app, harness: harness)), "devices")
        speaker.leave(telling: false)
        let here = hostAndLayOut(outputs().nowPlayingEnvironment(app: app, harness: harness))
        assertRendered(here, "outputs, here")
        XCTAssertTrue(here.view.allSubviews.contains { $0 is MPVolumeView })
    }

    func testOnlyTheDeviceJustPickedAsksOverThePlayer() {
        var picks = ConnectPicks()
        let waiting: Set<String> = ["tv", "pc"]
        XCTAssertNil(picks.asking(waiting.contains), "a device that asks and wasn't picked stays quiet")
        picks.last = "mac"
        XCTAssertNil(picks.asking(waiting.contains), "nothing to ask about it")
        picks.last = "pc"
        XCTAssertEqual(picks.asking(waiting.contains), "pc")
        picks.asked.insert("pc")
        XCTAssertNil(picks.asking(waiting.contains), "put off once, it isn't asked over again")
        picks.last = "tv"
        XCTAssertEqual(picks.asking(waiting.contains), "tv")
    }

    func testTheProfileIsAskedAboutBeforeTheSources() {
        func device(_ id: String, platform: String = "windows", standing: ConnectHub.Device.Standing = .connected,
                    sources: Bool? = nil, profile: Bool? = nil, asks: Bool = false) -> ConnectHub.Device {
            .init(id: id, name: id, platform: platform, form: "", standing: standing, sharesSources: sources,
                  sharesProfile: profile, asksForProfile: asks)
        }
        let pc = device("pc"), tv = device("tv", platform: "android", asks: true)
        XCTAssertEqual(DeviceConnect.question([pc, tv], hasSources: true), .profile(tv))
        XCTAssertEqual(DeviceConnect.question([pc], hasSources: true), .sources(pc))
        XCTAssertNil(DeviceConnect.question([pc], hasSources: false), "no sources to share")
        XCTAssertNil(DeviceConnect.question([device("a", sources: false), device("b", profile: true), device("c", platform: "ios"),
                                             device("d", standing: .nearby)], hasSources: true))
    }

    private func outputs() -> some View {
        AudioOutputSheet(accountName: nil, makePipeline: {
            AudioPipeline.build(stats: nil, output: AudioOutputStatus.Snapshot(), dsp: AudioPipeline.DSPSettings())
        })
    }
}

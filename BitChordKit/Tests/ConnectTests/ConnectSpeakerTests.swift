import XCTest
import BitChordCore
import PlaybackQueue
@testable import Connect

/// The remote and the speaker, each with its own queue, over a wire that delivers when told to.
@MainActor
final class ConnectSpeakerTests: XCTestCase {
    private final class FakePlayer: ConnectPlayer {
        var connectPlayback = ConnectPlayback()
        var calls: [String] = []
        func connectPlay() { calls.append("play"); connectPlayback.isPlaying = connectPlayback.isLoaded }
        func connectPause() { calls.append("pause"); connectPlayback.isPlaying = false }
        func connectSeek(toMs ms: Int64) { calls.append("seek \(ms)"); connectPlayback.positionMs = ms }
        func connectSetVolume(_ level: Double) { connectPlayback.volume = level }
        func connectStop() { calls.append("stop"); connectPlayback = ConnectPlayback() }
    }

    private var clock: TimeInterval = 100
    private var sent: [ConnectMessage] = []
    private var here: PlaybackQueueController!
    private var speaker: ConnectSpeaker!
    private var there: PlaybackQueueController!
    private var player: FakePlayer!
    private var receiver: ConnectReceiver!
    private let tv = ConnectSpeaker.Peer(id: "tv", name: "TV")
    private let oldTV = ConnectSpeaker.Peer(id: "tv", name: "TV", followsQueue: false)

    override func setUp() async throws {
        await MainActor.run {
            clock = 100
            sent = []
            here = makeQueue()
            there = makeQueue()
            speaker = ConnectSpeaker(queue: here, now: { [unowned self] in clock }) { [unowned self] _, message in sent.append(message) }
            here.onCurrentItemChange = { [unowned self] in speaker.itemChanged($0) }
            player = FakePlayer()
            receiver = ConnectReceiver(queue: there, player: player)
            there.onCurrentItemChange = { [unowned self] change in
                player.connectPlayback.isLoaded = change.song != nil
                player.connectPlayback.positionMs = change.startPositionMs
                player.connectPlayback.durationMs = 200_000
                switch change.playback {
                case .play: player.connectPlayback.isPlaying = true
                case .pause: player.connectPlayback.isPlaying = false
                case .keep: break
                }
            }
        }
    }

    private func makeQueue() -> PlaybackQueueController {
        let settings = AppSettings(defaults: UserDefaults(suiteName: "connect-\(UUID().uuidString)")!)
        settings.autoplay = false
        return PlaybackQueueController(settings: settings)
    }

    private func id(_ n: Int) -> String { String(format: "song%07d", n) }
    private func song(_ n: Int) -> Song { Song(videoId: id(n), title: "T\(n)", artist: "A", durationText: "3:20") }
    private func ids(_ queue: PlaybackQueueController) -> [String] { queue.state.songs.map(\.videoId) }

    /// Everything sent so far reaches the other device, and its state and queue come back.
    private func exchange(replying: Bool = true) {
        let messages = sent
        sent = []
        for message in messages {
            switch message {
            case .load(let load): XCTAssertTrue(receiver.load(load))
            case .queue(let queue): receiver.apply(queue)
            case .control(let control): receiver.apply(control)
            case .release(let stop): if stop { player.connectStop() }
            default: break
            }
        }
        if replying { report() }
    }

    private func report() {
        speaker.received(receiver.state)
        if let window = receiver.window { speaker.received(window) }
    }

    private func startOn(_ peer: ConnectSpeaker.Peer? = nil, count: Int = 5, at index: Int = 0) {
        here.setItems((1...count).map(song), startIndex: index, playback: .play)
        sent = []
        XCTAssertTrue(speaker.start(on: peer ?? tv, positionMs: 42_000, play: true))
    }

    // MARK: Handing over

    func testHandingOverMovesTheQueueAndThePlayhead() {
        startOn(at: 2)
        XCTAssertTrue(speaker.playWhenReady && speaker.isBuffering && !speaker.isPlaying)
        XCTAssertEqual(speaker.position, 42)
        exchange()
        XCTAssertEqual(ids(there), ids(here))
        XCTAssertEqual(there.state.currentIndex, 2)
        XCTAssertTrue(speaker.isPlaying && !speaker.isBuffering)
        XCTAssertEqual(speaker.position, 42)
        XCTAssertEqual(speaker.duration, 200)
        clock += 3
        speaker.tick()
        XCTAssertEqual(speaker.position, 45, accuracy: 0.01)
        XCTAssertTrue(sent.isEmpty, "following what the other device says sends nothing back")
    }

    func testBringingTheMusicBackSaysWhereItWas() {
        startOn()
        exchange()
        clock += 8
        let back = speaker.leave(telling: true)
        XCTAssertEqual(back, .init(positionMs: 50_000, wasPlaying: true))
        XCTAssertFalse(speaker.isActive)
        exchange(replying: false)
        XCTAssertFalse(receiver.state.active)
        XCTAssertEqual(player.calls, ["pause", "stop"])
    }

    func testAFileOnlyThisDeviceHasStaysHereAndIsPassedOverLater() {
        let file = Song(videoId: "file:///a.flac", title: "Mine", artist: "Me")
        here.setItems([file, song(1)], startIndex: 0, playback: .play)
        XCTAssertFalse(speaker.start(on: tv, positionMs: 0, play: true))
        XCTAssertFalse(speaker.isActive)

        here.setItems([song(1), file, song(2)], startIndex: 0, playback: .play)
        XCTAssertTrue(speaker.start(on: tv, positionMs: 0, play: true))
        exchange()
        XCTAssertEqual(ids(there), [id(1), id(2)])
        var passed: [String] = []
        speaker.onUnplayable = { song, _ in passed.append(song.title) }
        here.skipToNext()
        exchange()
        XCTAssertEqual(passed, ["Mine"])
        XCTAssertEqual(here.currentSong?.videoId, id(2))
        XCTAssertEqual(there.currentSong?.videoId, id(2))
    }

    // MARK: Commands

    func testPauseHoldsAgainstAReportThatCrossedIt() {
        startOn()
        exchange()
        clock += 2
        speaker.pause()
        XCTAssertFalse(speaker.isPlaying)
        XCTAssertEqual(speaker.position, 44, accuracy: 0.01)
        report() // still playing when it was sent
        XCTAssertFalse(speaker.playWhenReady)
        exchange()
        clock += 5
        speaker.tick()
        XCTAssertFalse(speaker.isPlaying)
        speaker.play()
        exchange()
        XCTAssertTrue(speaker.isPlaying)
    }

    func testPausedOnTheOtherDeviceShowsHere() {
        startOn()
        exchange()
        clock += 5
        player.connectPause()
        player.connectPlayback.positionMs = 47_000
        report()
        XCTAssertFalse(speaker.playWhenReady)
        XCTAssertEqual(speaker.position, 47)
    }

    func testASeekShowsAtOnceAndAnOlderReportDoesNotPullItBack() {
        startOn()
        exchange()
        clock += 1
        speaker.seek(toMs: 120_000)
        XCTAssertEqual(speaker.position, 120)
        report()
        XCTAssertEqual(speaker.position, 120)
        exchange()
        clock += 2
        speaker.tick()
        XCTAssertEqual(speaker.position, 122, accuracy: 0.01)
    }

    func testNextAndATapJumpInsideTheQueueTheOtherDeviceHolds() {
        startOn()
        exchange()
        here.skipToNext()
        XCTAssertEqual(sent, [.control(ConnectControl("jump", id: id(2), index: 1))])
        exchange()
        XCTAssertEqual(there.currentSong?.videoId, id(2))
        XCTAssertTrue(speaker.isPlaying)
        here.jump(to: 3)
        exchange()
        XCTAssertEqual(there.currentSong?.videoId, here.currentSong?.videoId)
        XCTAssertEqual(Array(ids(there).suffix(1)), Array(ids(here).suffix(1)))
    }

    func testAnAlbumPickedHereIsLoadedThere() {
        startOn()
        exchange()
        here.setItems([song(7), song(8)], startIndex: 1, playback: .play)
        exchange()
        XCTAssertEqual(ids(there), [id(7), id(8)])
        XCTAssertEqual(there.currentSong?.videoId, id(8))
        XCTAssertTrue(speaker.isPlaying)
    }

    func testVolumeAndRepeatTravelBothWays() {
        startOn()
        exchange()
        speaker.setVolume(0.4)
        exchange()
        XCTAssertEqual(player.connectPlayback.volume, 0.4)
        clock += 5
        player.connectPlayback.volume = 0.7
        there.setRepeatMode(.one)
        report()
        XCTAssertEqual(speaker.volume, 0.7)
        XCTAssertEqual(here.state.repeatMode, .one)
        XCTAssertTrue(sent.isEmpty)
        here.setRepeatMode(.off)
        speaker.repeatChanged(to: .off)
        report()
        XCTAssertEqual(here.state.repeatMode, .off, "a report from before the press doesn't undo it")
        exchange()
        XCTAssertEqual(there.state.repeatMode, .off)
    }

    // MARK: The queues in step

    func testTheOtherDeviceMovingOnMovesTheQueueHere() {
        startOn()
        exchange()
        _ = there.trackDidFinish()
        report()
        XCTAssertEqual(here.currentSong?.videoId, id(2))
        XCTAssertTrue(sent.isEmpty)
    }

    func testAnEditHereReachesTheOtherDevice() {
        startOn(count: 3)
        exchange()
        here.addToQueue(song(9))
        speaker.upcomingChanged()
        exchange()
        XCTAssertEqual(ids(there), ids(here))
        XCTAssertEqual(there.state.songs.first { $0.videoId == id(9) }?.queueTier, .userQueue)
        let calls = player.calls
        speaker.upcomingChanged()
        XCTAssertTrue(sent.isEmpty, "the same queue isn't sent twice")
        XCTAssertEqual(player.calls, calls)
    }

    func testAnEditCrossingTheOtherDevicesOldReportSurvives() {
        startOn(count: 3)
        exchange()
        here.removeItems(in: 2..<3)
        speaker.upcomingChanged()
        report() // its queue from before the edit
        XCTAssertEqual(ids(here), [id(1), id(2)])
        exchange()
        XCTAssertEqual(ids(there), [id(1), id(2)])
        XCTAssertEqual(ids(here), [id(1), id(2)])
    }

    func testAnEditOnTheOtherDeviceShowsHere() {
        startOn(count: 3)
        exchange()
        there.appendItems([song(8)])
        report()
        XCTAssertEqual(ids(here), [id(1), id(2), id(3), id(8)])
        speaker.upcomingChanged()
        XCTAssertTrue(sent.isEmpty)
    }

    func testAnEditMadeAsTheTrackChangesStillLands() {
        startOn(count: 3)
        exchange()
        here.addToQueue(song(9))
        speaker.upcomingChanged()
        _ = there.trackDidFinish()
        exchange()
        XCTAssertEqual(there.currentSong?.videoId, id(2))
        XCTAssertEqual(here.currentSong?.videoId, id(2))
        XCTAssertEqual(Set(ids(there)), Set(ids(here)))
    }

    func testAnAndroidThatIgnoresEditsIsPutRightAtTheNextTrack() {
        startOn(oldTV, count: 3)
        exchange()
        here.playNext(song(9))
        speaker.upcomingChanged()
        XCTAssertTrue(sent.isEmpty)
        _ = there.trackDidFinish() // goes on to 2, not knowing of 9
        report()
        XCTAssertEqual(here.currentSong?.videoId, id(9))
        exchange()
        XCTAssertEqual(there.currentSong?.videoId, id(9))
        XCTAssertEqual(speaker.position, 0)
        XCTAssertTrue(speaker.isPlaying)
    }

    func testALongQueueGoesAsAWindow() {
        startOn(count: 400, at: 100)
        exchange()
        XCTAssertEqual(there.state.songs.count, ConnectProtocol.queueBehind + 1 + ConnectProtocol.queueAhead)
        XCTAssertEqual(there.state.currentIndex, ConnectProtocol.queueBehind)
        _ = there.trackDidFinish()
        report()
        XCTAssertEqual(here.currentSong?.videoId, id(102))
        speaker.upcomingChanged()
        exchange()
        XCTAssertEqual(there.state.upcomingCount, ConnectProtocol.queueAhead)
        XCTAssertGreaterThan(here.state.upcomingCount, ConnectProtocol.queueAhead, "the window doesn't cut this device's queue")
    }

    // MARK: A device already playing, gone or back

    func testADevicePlayingItsOwnMusicIsTakenAsItIs() {
        there.setItems([song(5), song(6)], startIndex: 1, startPositionMs: 9_000, playback: .play)
        here.setItems([song(1)], startIndex: 0)
        XCTAssertTrue(speaker.attach(to: tv, state: receiver.state, queue: receiver.window))
        XCTAssertEqual(ids(here), [id(5), id(6)])
        XCTAssertEqual(here.currentSong?.videoId, id(6))
        XCTAssertTrue(speaker.isPlaying)
        XCTAssertEqual(speaker.position, 9)
        XCTAssertTrue(sent.isEmpty)
        speaker.pause()
        exchange()
        XCTAssertEqual(player.calls, ["pause"])
    }

    func testAnotherSongStartedThereIsFollowed() {
        startOn(count: 2)
        exchange()
        clock += 30
        there.setItems([song(20), song(21)], startIndex: 0, playback: .play)
        speaker.received(receiver.state)
        XCTAssertEqual(here.currentSong?.videoId, id(20))
        speaker.received(receiver.window!)
        XCTAssertEqual(ids(here), [id(20), id(21)])
        XCTAssertTrue(sent.isEmpty)
    }

    func testPlayAfterTheOtherDeviceLetGoLoadsItAgainWhereItWas() {
        startOn(count: 2)
        exchange()
        clock += 6
        player.connectStop()
        speaker.received(receiver.state)
        XCTAssertFalse(speaker.playWhenReady)
        XCTAssertEqual(speaker.position, 48, accuracy: 0.01)
        XCTAssertTrue(speaker.isActive)
        speaker.play()
        guard case .load(let load)? = sent.first else { return XCTFail("nothing loaded") }
        XCTAssertEqual(load.positionMs, 48_000)
        exchange()
        XCTAssertTrue(speaker.isPlaying)
    }

    func testALostConnectionKeepsTheRemoteAndAsksAgainWhenBack() {
        startOn()
        exchange()
        speaker.connectionLost()
        XCTAssertTrue(speaker.isReconnecting && speaker.isActive)
        speaker.reconnected(as: tv)
        XCTAssertFalse(speaker.isReconnecting)
        XCTAssertEqual(sent, [.control(ConnectControl("sync"))])
    }

    func testARefusedQueueIsHandedBack() {
        startOn()
        var refused: String?
        speaker.onRefused = { refused = $0.name }
        speaker.receivedError("unplayable")
        XCTAssertEqual(refused, "TV")
        XCTAssertFalse(receiver.load(ConnectLoad(tracks: [ConnectTrack(id: "file:x", title: "x")], index: 0, positionMs: 0, playing: true)))
    }

    func testStoppingHereStopsThere() {
        startOn()
        exchange()
        here.setItems([], startIndex: 0)
        exchange()
        XCTAssertEqual(player.calls.last, "stop")
        XCTAssertFalse(speaker.playWhenReady)
    }
}

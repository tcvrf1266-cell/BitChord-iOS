import ActivityKit
import AVFoundation
import BitChordCore
import Foundation
import UIKit

/// Keeps the "now playing" Live Activity (``NowPlayingActivityAttributes``) in step with the player
/// while the "Live Activity in auto" setting is on. Off by default.
///
/// Why it exists: on a Feather install the widget can't see what plays (no App Group), and the
/// CarPlay Dashboard shows any app's Live Activities from iOS 26, so this is how the title reaches
/// the car's screen without a CarPlay entitlement.
///
/// Only in the car: it exists while the audio goes to CarPlay, so on the phone alone it doesn't
/// repeat what the Lock Screen's own player already shows (Edoardo, 17 Dec). When the car goes
/// away it ends after ``carGoneGrace``, long enough for a wireless link (ZLink) that drops and
/// comes back.
///
/// iOS lets an app start a Live Activity only while it is on screen. So one is started when the
/// app is open, the car is connected and music plays, then kept (updated, never ended on a pause)
/// until the car goes away, playback stops, the setting is turned off, or iOS ends it after its
/// eight hours. Updates go out only when what it draws changes (song, play/pause, a seek): the
/// bar runs by itself.
@available(iOS 18.0, *)
@MainActor
final class NowPlayingActivityObserver: PlaybackEventObserver {
    typealias State = NowPlayingActivityAttributes.ContentState

    private weak var player: PlayerController?
    private let settings: AppSettings
    private var activity: Activity<NowPlayingActivityAttributes>?
    private var lastState: State?
    /// Set when a start was refused (the app in the background, or Live Activities off): no new
    /// attempt until the app is opened again, so a background session doesn't retry every event.
    private var waitingForForeground = false
    private var settingTracker: ChangeTracker?
    private var foregroundObserver: NSObjectProtocol?
    private var routeObserver: NSObjectProtocol?
    /// The audio goes to CarPlay, as of the last read (``readRoute()``). False while the setting is off.
    private var inCar = false
    private var routeRead: Task<Void, Never>?
    /// Ends the activity once the car has been gone for ``carGoneGrace``.
    private var carGoneTimer: Task<Void, Never>?
    static let carGoneGrace: Duration = .seconds(300)

    init(player: PlayerController, settings: AppSettings) {
        self.player = player
        self.settings = settings
        // One a previous run left behind (iOS keeps it after the app quits) is adopted, not doubled.
        let leftOver = Activity<NowPlayingActivityAttributes>.activities
        activity = leftOver.first
        for extra in leftOver.dropFirst() {
            Task { await extra.end(nil, dismissalPolicy: .immediate) }
        }
        TrackLog.i("CarDash", "live activities \(ActivityAuthorizationInfo().areActivitiesEnabled ? "allowed" : "turned off in iOS Settings")"
                   + ", setting \(settings.carLiveActivity ? "on" : "off")"
                   + ", widget app group \(SharedAppGroup.containerMissing ? "missing, so its buttons stay live without a title" : "available")"
                   + (activity == nil ? "" : ", adopting the one already shown"),
                   about: nil)
        settingTracker = ChangeTracker.track({ settings.carLiveActivity }, initial: false) { [weak self] on in
            guard let self else { return }
            if on {
                self.waitingForForeground = false
                self.readRoute()
            } else {
                self.end(because: "the setting was turned off")
                self.routeRead?.cancel()
                self.inCar = false
            }
        }
        foregroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.waitingForForeground = false
                self?.refresh()
            }
        }
        routeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.readRoute() }
        }
        readRoute()
    }

    deinit {
        if let foregroundObserver { NotificationCenter.default.removeObserver(foregroundObserver) }
        if let routeObserver { NotificationCenter.default.removeObserver(routeObserver) }
        routeRead?.cancel()
        carGoneTimer?.cancel()
    }

    // MARK: The car

    /// Asks where the audio goes, off the main actor: a session read is a synchronous round trip to
    /// the audio server, 120-170 ms on Bluetooth. With the setting off nothing needs the answer.
    private func readRoute() {
        guard settings.carLiveActivity || activity != nil else { return }
        // The newest read wins: an older one that comes back late must not undo it.
        routeRead?.cancel()
        routeRead = Task { [weak self] in
            let car = await Task.detached(priority: .utility) {
                AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .carAudio }
            }.value
            guard !Task.isCancelled else { return }
            self?.outputRead(inCar: car)
        }
    }

    private func outputRead(inCar car: Bool) {
        if car != inCar { TrackLog.i("CarDash", "output is \(car ? "CarPlay" : "no longer CarPlay")", about: nil) }
        inCar = car
        if car {
            carGoneTimer?.cancel()
            carGoneTimer = nil
            refresh()
        } else if activity != nil, carGoneTimer == nil {
            // Also a left-over activity at launch with no car around. A countdown already running
            // is left alone, so other route changes don't put the end off.
            scheduleCarGoneEnd()
        }
    }

    private func scheduleCarGoneEnd() {
        carGoneTimer?.cancel()
        carGoneTimer = Task { [weak self] in
            try? await Task.sleep(for: Self.carGoneGrace)
            guard !Task.isCancelled, let self, !self.inCar else { return }
            self.end(because: "CarPlay has been gone for \(Int(Self.carGoneGrace.components.seconds / 60)) minutes")
        }
    }

    // MARK: Playback events

    func playback(didStart song: Song, durationMs: Int64, isPlaying: Bool, previous: Song?, previousListened: Bool, previousPositionMs: Int64) {
        refresh(playing: isPlaying)
    }

    func playback(didChangePlaying isPlaying: Bool, song: Song, positionMs: Int64, durationMs: Int64) {
        refresh(playing: isPlaying)
    }

    func playback(progress song: Song, positionMs: Int64, durationMs: Int64, isPlaying: Bool) {
        // Every few seconds: costs nothing unless the bar drifted (a seek) or the length arrived.
        refresh(playing: isPlaying)
    }

    func playbackDidStop() {
        end(because: "playback stopped")
    }

    // MARK: State

    private func currentState(playing: Bool?) -> State? {
        guard let player, let song = player.currentSong else { return nil }
        let isPlaying = playing ?? player.playWhenReady
        let duration = player.duration.isFinite ? max(0, player.duration) : 0
        let position = player.position.isFinite ? min(max(0, player.position), duration > 0 ? duration : .greatestFiniteMagnitude) : 0
        let runs = isPlaying && duration > 0 && abs(player.speed - 1) < 0.01
        return State(title: song.title, artist: song.artist, isPlaying: isPlaying,
                     startedAt: runs ? Date().addingTimeInterval(-position) : nil,
                     duration: duration, position: position)
    }

    private func refresh(playing: Bool? = nil) {
        guard settings.carLiveActivity else { return }
        // Out of the car only a running one is kept up to date (it ends after the grace period).
        guard inCar || activity != nil else { return }
        guard let state = currentState(playing: playing) else { return }
        if let activity, activity.activityState == .active || activity.activityState == .stale {
            guard state.differsVisibly(from: lastState) else { return }
            lastState = state
            Task { await activity.update(ActivityContent(state: state, staleDate: nil)) }
            return
        }
        if let activity {
            // Ended by iOS (eight hours) or swiped away: a new one waits for the app to be opened.
            TrackLog.i("CarDash", "live activity was \(activity.activityState == .dismissed ? "dismissed" : "ended") outside the app", about: nil)
            self.activity = nil
            lastState = nil
            waitingForForeground = true
        }
        // Only in the car, and only a playing song starts one: a paused queue restored at launch
        // shouldn't.
        guard inCar, state.isPlaying, !waitingForForeground else { return }
        start(state)
    }

    private func start(_ state: State) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            TrackLog.i("CarDash", "live activity not started: Live Activities are off for BitChord in iOS Settings", about: nil)
            waitingForForeground = true
            return
        }
        do {
            activity = try Activity.request(attributes: NowPlayingActivityAttributes(),
                                            content: ActivityContent(state: state, staleDate: nil),
                                            pushType: nil)
            lastState = state
            TrackLog.i("CarDash", "live activity started", about: nil)
        } catch {
            // Most often: the app isn't on screen. Tried again when it is.
            waitingForForeground = true
            let onScreen = UIApplication.shared.applicationState == .active
            TrackLog.i("CarDash", "live activity not started (\(onScreen ? "app on screen" : "app in the background")): \(error.localizedDescription)", about: nil)
        }
    }

    private func end(because reason: String) {
        lastState = nil
        carGoneTimer?.cancel()
        carGoneTimer = nil
        guard let activity else { return }
        self.activity = nil
        TrackLog.i("CarDash", "live activity ended: \(reason)", about: nil)
        Task { await activity.end(nil, dismissalPolicy: .immediate) }
    }
}

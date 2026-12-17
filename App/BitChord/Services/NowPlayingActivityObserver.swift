import ActivityKit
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
/// iOS lets an app start a Live Activity only while it is on screen. So one is started when the
/// app is open and music plays, then kept (updated, never ended on a pause) until playback stops,
/// the setting is turned off, or iOS ends it after its eight hours. Updates go out only when what
/// it draws changes (song, play/pause, a seek): the bar runs by itself.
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
                self.refresh()
            } else {
                self.end(because: "the setting was turned off")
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
    }

    deinit {
        if let foregroundObserver { NotificationCenter.default.removeObserver(foregroundObserver) }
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
        // Only a playing song starts one: a paused queue restored at launch shouldn't.
        guard state.isPlaying, !waitingForForeground else { return }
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
        guard let activity else { return }
        self.activity = nil
        TrackLog.i("CarDash", "live activity ended: \(reason)", about: nil)
        Task { await activity.end(nil, dismissalPolicy: .immediate) }
    }
}

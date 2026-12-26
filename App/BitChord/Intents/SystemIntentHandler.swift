import BitChordCore
import Foundation
import WidgetKit

/// The app's side of ``SystemIntentHandling``: the widget buttons and "play X", run against the
/// player. Registered by its Objective-C name so the Shared intents can find it without the widget
/// (which compiles the same intents) needing to know the app's types.
@objc(BitChordSystemIntentHandler)
final class SystemIntentHandler: NSObject, SystemIntentHandling, SystemControlHandling {
    @MainActor
    static func openSearch() throws {
        guard let model = SystemAppAccess.model() else { throw CocoaError(.featureUnsupported) }
        DebugLog.i("Controls", "Control Center: open Search")
        model.router.nowPlaying.close()
        model.router.sheet = nil
        model.router.select(.search)
    }

    @MainActor
    static func setSleepTimer(enabled: Bool) throws {
        guard let player = SystemAppAccess.model()?.player else { throw CocoaError(.featureUnsupported) }
        DebugLog.i("Controls", "Control Center: sleep timer \(enabled ? "on" : "off")" + (enabled && player.sleepTimer != nil ? " (already running, kept)" : ""))
        if enabled {
            // A late request must not reset a timer already chosen in the player.
            if player.sleepTimer == nil { player.startSleepTimer(minutes: 30) }
        } else {
            player.cancelSleepTimer()
        }
        if #available(iOS 18.0, *) { PlayerControlState.publishTimer(of: player) }
    }

    @MainActor
    static func perform(_ action: WidgetTransportAction) async {
        guard let model = SystemAppAccess.model() else { return }
        WidgetTransport.perform(action, player: model.player)
    }

    @MainActor
    static func play(request: String?) async -> SystemPlayOutcome {
        guard let model = SystemAppAccess.model() else { return .unavailable }
        return await VoicePlayback.play(request: request, player: model.player, router: model.router, search: VoicePlayback.searchSongs(model.repository))
    }
}

/// Writes what the Control Center controls show, and asks them to redraw, only on a change.
@available(iOS 18.0, *)
@MainActor
extension PlayerControlState {
    static func publishPlayback(_ playing: Bool) {
        guard let defaults = NowPlayingSnapshot.sharedDefaults,
              defaults.object(forKey: playback.rawValue) as? Bool != playing else { return }
        defaults.set(playing, forKey: playback.rawValue)
        ControlCenter.shared.reloadControls(ofKind: playback.rawValue)
    }

    static func publishTimer(of player: PlayerController) {
        guard let defaults = NowPlayingSnapshot.sharedDefaults else { return }
        // The engine's deadline is on a monotonic clock local to this process; the control only
        // needs a wall-clock date. "After this song" has no deadline: it counts as on until it fires.
        let end = player.sleepTimer.map { timer in
            timer.afterTrack ? Date.distantFuture : Date(timeIntervalSinceNow: player.sleepTimerRemaining ?? 0)
        }
        let previous = defaults.object(forKey: sleepTimer.rawValue) as? Date
        if let end, let previous, abs(end.timeIntervalSince(previous)) < 1 { return }
        guard end != previous else { return }
        defaults.set(end, forKey: sleepTimer.rawValue)
        ControlCenter.shared.reloadControls(ofKind: sleepTimer.rawValue)
    }
}

/// What a widget button does (MediaWidgetActions.execute).
@MainActor
enum WidgetTransport {
    static func perform(
        _ action: WidgetTransportAction,
        player: PlayerController,
        defaults: UserDefaults? = NowPlayingSnapshot.sharedDefaults,
        reloadWidgets: Bool = true
    ) {
        // No live or restored queue means the buttons have nothing to control.
        guard player.currentSong != nil else { return }
        switch action {
        case .togglePlayPause:
            // Follows playWhenReady, like the glyph: a tap during a stream's resolve pauses it.
            player.togglePlayPause()
        case .next:
            // Skipping while paused leaves you paused, here as everywhere else.
            _ = player.next()
        case .previous:
            _ = player.previous()
        case .like:
            // Optimistic, with the YouTube write behind it; the snapshot observer republishes.
            _ = player.toggleLike()
        case .shuffle:
            player.toggleShuffle()
            publishQueueShape(of: player, to: defaults, reload: reloadWidgets)
        }
    }

    /// Shuffle changes the widget's face (the 4×1's Shuffle, and which ends of the queue are
    /// dimmed). WidgetSnapshotObserver picks that up on its next main-actor turn, but the widget
    /// redraws as soon as the intent returns, so the snapshot is written here synchronously too.
    static func publishQueueShape(of player: PlayerController, to defaults: UserDefaults?, reload: Bool) {
        guard var snapshot = NowPlayingSnapshot.load(from: defaults) else { return }
        snapshot.shuffleEnabled = player.shuffleEnabled
        snapshot.hasNext = player.hasNext
        snapshot.hasPrevious = player.hasPrevious
        snapshot.save(to: defaults)
        if reload { WidgetCenter.shared.reloadAllTimelines() }
    }
}

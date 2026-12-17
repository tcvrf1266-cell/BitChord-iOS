import AppIntents
import SwiftUI
import WidgetKit

// Ports widget/MediaWidget.kt (MediaWidgetSquare, MediaWidgetWide) and widget/MediaWidgetPill.kt:
// the three entries Android's widget picker offers, in its order.

@main
struct BitChordWidgetBundle: WidgetBundle {
    var body: some Widget {
        NowPlayingSquareWidget()
        NowPlayingWideWidget()
        NowPlayingPillWidget()
        NowPlayingLockScreenWidget()
        if #available(iOS 18.0, *) {
            PlaybackControl()
            NextTrackControl()
            QuickSearchControl()
            SleepTimerControl()
            // "Now playing" Live Activity, also on the CarPlay Dashboard (iOS 26+).
            NowPlayingLiveActivity()
        }
    }
}

// MARK: - Control Center (iOS 18), from K007-K/BitChord 4bf3222

@available(iOS 18.0, *)
extension PlayerControlState: ControlValueProvider {
    var previewValue: Bool { false }

    /// What the app last wrote. No App Group (a re-signed install) reads as off rather than an
    /// error, so the control still draws and its button still works.
    func currentValue() async throws -> Bool {
        guard let defaults = NowPlayingSnapshot.sharedDefaults else { return false }
        switch self {
        case .playback:
            return defaults.bool(forKey: rawValue)
        case .sleepTimer:
            guard let end = defaults.object(forKey: rawValue) as? Date else { return false }
            return end > .now
        }
    }
}

@available(iOS 18.0, *)
struct PlaybackControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: PlayerControlState.playback.rawValue, provider: PlayerControlState.playback) { playing in
            ControlWidgetButton(action: TogglePlaybackIntent()) {
                Label(playing ? SharedStrings.widgetPause : SharedStrings.widgetPlay,
                      systemImage: playing ? "pause.fill" : "play.fill")
            }
        }
        .displayName(LocalizedStringResource("control_play_pause", defaultValue: "Play/Pause", bundle: .atURL(SharedStrings.bundle.bundleURL)))
    }
}

@available(iOS 18.0, *)
struct NextTrackControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.music.bitchord.control.next") {
            ControlWidgetButton(action: NextTrackIntent()) {
                Label(SharedStrings.tr("control_next_track", "Next Track"), systemImage: "forward.end.fill")
            }
        }
        .displayName(LocalizedStringResource("control_next_track", defaultValue: "Next Track", bundle: .atURL(SharedStrings.bundle.bundleURL)))
    }
}

@available(iOS 18.0, *)
struct QuickSearchControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.music.bitchord.control.search") {
            ControlWidgetButton(action: QuickSearchIntent()) {
                Label(SharedStrings.tr("control_quick_search", "Quick Search"), systemImage: "magnifyingglass")
            }
        }
        .displayName(LocalizedStringResource("control_quick_search", defaultValue: "Quick Search", bundle: .atURL(SharedStrings.bundle.bundleURL)))
    }
}

@available(iOS 18.0, *)
struct SleepTimerControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: PlayerControlState.sleepTimer.rawValue, provider: PlayerControlState.sleepTimer) { enabled in
            ControlWidgetToggle(isOn: enabled, action: SetSleepTimerIntent()) {
                Label(SharedStrings.tr("sleep_timer", "Sleep timer"), systemImage: "moon.zzz.fill")
            }
        }
        .displayName(LocalizedStringResource("sleep_timer", defaultValue: "Sleep timer", bundle: .atURL(SharedStrings.bundle.bundleURL)))
        .description(LocalizedStringResource("control_sleep_timer_description", defaultValue: "Start a 30-minute sleep timer or cancel the current timer.", bundle: .atURL(SharedStrings.bundle.bundleURL)))
    }
}

/// "Now playing 2×2".
struct NowPlayingSquareWidget: Widget {
    static let kind = "com.music.bitchord.widget.square"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Self.kind, provider: NowPlayingProvider()) { entry in
            CompactWidgetView(snapshot: entry.snapshot, art: entry.art)
        }
        .configurationDisplayName(SharedStrings.widgetSquareLabel)
        .description(SharedStrings.widgetSquareDescription)
        .supportedFamilies([.systemSmall])
        // The band runs edge to edge over the cover, as on Android; the views pad themselves.
        .contentMarginsDisabled()
    }
}

/// "Now playing 4×2".
struct NowPlayingWideWidget: Widget {
    static let kind = "com.music.bitchord.widget.wide"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Self.kind, provider: NowPlayingProvider()) { entry in
            WideWidgetView(snapshot: entry.snapshot, art: entry.art)
        }
        .configurationDisplayName(SharedStrings.widgetWideLabel)
        .description(SharedStrings.widgetWideDescription)
        .supportedFamilies([.systemMedium])
        .contentMarginsDisabled()
    }
}

/// "Now playing 4×1". iOS has no one-row Home Screen size; the medium slot is the closest.
struct NowPlayingPillWidget: Widget {
    static let kind = "com.music.bitchord.widget.pill"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Self.kind, provider: NowPlayingProvider()) { entry in
            PillWidgetView(snapshot: entry.snapshot, art: entry.art)
        }
        .configurationDisplayName(SharedStrings.widgetPillLabel)
        .description(SharedStrings.widgetPillDescription)
        .supportedFamilies([.systemMedium])
        .contentMarginsDisabled()
    }
}

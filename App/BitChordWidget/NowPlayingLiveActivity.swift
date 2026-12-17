import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

// The "now playing" Live Activity (NowPlayingActivityAttributes): Lock Screen, Dynamic Island,
// and the small family that CarPlay (iOS 26 and later) and Apple Watch draw. CarPlay's is not
// interactive, so the small view carries no buttons; the Lock Screen one has the transport, whose
// intents run in the app's process like the widget's.

@available(iOS 18.0, *)
struct NowPlayingLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: NowPlayingActivityAttributes.self) { context in
            NowPlayingActivityView(state: context.state)
                .activityBackgroundTint(Color.black.opacity(0.75))
                .activitySystemActionForegroundColor(.white)
                .widgetURL(SharedConstants.openPlayerURL)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: "music.note")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.center) {
                    NowPlayingActivityTitles(state: context.state, alignment: .center)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 6) {
                        NowPlayingActivityBar(state: context.state)
                        NowPlayingActivityTransport(isPlaying: context.state.isPlaying)
                    }
                }
            } compactLeading: {
                Image(systemName: context.state.isPlaying ? "waveform" : "music.note")
                    .foregroundStyle(.white)
            } compactTrailing: {
                Image(systemName: context.state.isPlaying ? "pause.fill" : "play.fill")
                    .foregroundStyle(.white)
            } minimal: {
                Image(systemName: "music.note")
                    .foregroundStyle(.white)
            }
            .widgetURL(SharedConstants.openPlayerURL)
        }
        .supplementalActivityFamilies([.small])
    }
}

/// The Lock Screen banner, or the CarPlay/Watch tile when the family is small.
@available(iOS 18.0, *)
private struct NowPlayingActivityView: View {
    var state: NowPlayingActivityAttributes.ContentState

    @Environment(\.activityFamily) private var family

    var body: some View {
        switch family {
        case .small:
            // CarPlay Dashboard: glanceable and not interactive (Apple, WWDC25 "Turbocharge your
            // app for CarPlay"), so the title, the artist and the running bar only.
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: state.isPlaying ? "waveform" : "pause.fill")
                        .font(.system(size: 12, weight: .semibold))
                    Text(SharedStrings.appName)
                        .font(.system(size: 12, weight: .semibold))
                        .opacity(0.7)
                }
                NowPlayingActivityTitles(state: state, alignment: .leading)
                NowPlayingActivityBar(state: state)
            }
            .foregroundStyle(.white)
            .padding(10)
        default:
            VStack(spacing: 10) {
                HStack(spacing: 12) {
                    Image(systemName: "music.note")
                        .font(.system(size: 22, weight: .semibold))
                        .frame(width: 44, height: 44)
                        .background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                    NowPlayingActivityTitles(state: state, alignment: .leading)
                    Spacer(minLength: 0)
                }
                NowPlayingActivityBar(state: state)
                NowPlayingActivityTransport(isPlaying: state.isPlaying)
            }
            .foregroundStyle(.white)
            .padding(14)
        }
    }
}

@available(iOS 18.0, *)
private struct NowPlayingActivityTitles: View {
    var state: NowPlayingActivityAttributes.ContentState
    var alignment: HorizontalAlignment

    var body: some View {
        VStack(alignment: alignment, spacing: 2) {
            Text(state.title)
                .font(.system(.subheadline, weight: .semibold))
                .lineLimit(1)
            if !state.artist.isEmpty {
                Text(state.artist)
                    .font(.system(.caption, weight: .medium))
                    .opacity(0.75)
                    .lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// A bar that runs by itself while playing (no updates needed) and stands still when paused.
@available(iOS 18.0, *)
private struct NowPlayingActivityBar: View {
    var state: NowPlayingActivityAttributes.ContentState

    var body: some View {
        if let start = state.startedAt, let end = state.endsAt, end > start {
            ProgressView(timerInterval: start...end, countsDown: false) {
                EmptyView()
            } currentValueLabel: {
                EmptyView()
            }
            .tint(.white)
        } else if state.duration > 0 {
            ProgressView(value: min(max(state.position / state.duration, 0), 1))
                .tint(.white)
        }
    }
}

/// Previous, play/pause, next: the widget's intents, performed in the app's process.
@available(iOS 18.0, *)
private struct NowPlayingActivityTransport: View {
    var isPlaying: Bool

    var body: some View {
        HStack(spacing: 0) {
            Button(intent: PreviousTrackIntent()) {
                Image(systemName: "backward.fill").frame(maxWidth: .infinity, minHeight: 32)
            }
            .accessibilityLabel(SharedStrings.widgetPrevious)
            Button(intent: TogglePlaybackIntent()) {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill").frame(maxWidth: .infinity, minHeight: 32)
            }
            .accessibilityLabel(isPlaying ? SharedStrings.widgetPause : SharedStrings.widgetPlay)
            Button(intent: NextTrackIntent()) {
                Image(systemName: "forward.fill").frame(maxWidth: .infinity, minHeight: 32)
            }
            .accessibilityLabel(SharedStrings.widgetNext)
        }
        .buttonStyle(.plain)
        .font(.system(size: 18, weight: .semibold))
        .foregroundStyle(.white)
    }
}

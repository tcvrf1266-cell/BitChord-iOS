import AppIntents
import ImageIO
import SwiftUI
import UIKit
import WidgetKit

// The Lock Screen widget (K007-K/BitChord has a set like it): what the app last published, as the
// Home Screen widgets read it, drawn for the Lock Screen's three accessory sizes. Progress runs live
// while playing (the system advances a timer-driven bar, so no timeline entries are spent on it) and
// the play/pause glyph is the same App Intent the Home Screen widgets use.

struct LockScreenEntry: TimelineEntry {
    var date: Date
    var snapshot: NowPlayingSnapshot?
    /// A small tile of the cover, for the rectangular size only.
    var cover: UIImage?
}

/// Its own provider: the Home Screen one bakes two blurred covers at up to 720 px, and a Lock Screen
/// tile is 40 pt. Only a small thumbnail is decoded here, straight from the file.
struct LockScreenProvider: TimelineProvider {
    func placeholder(in context: Context) -> LockScreenEntry {
        LockScreenEntry(date: .now, snapshot: WidgetFace.previewSnapshot, cover: nil)
    }

    func getSnapshot(in context: Context, completion: @escaping (LockScreenEntry) -> Void) {
        if context.isPreview, NowPlayingSnapshot.load() == nil {
            completion(placeholder(in: context))
            return
        }
        completion(current(family: context.family))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<LockScreenEntry>) -> Void) {
        // The app reloads every timeline when the track or its state changes.
        completion(Timeline(entries: [current(family: context.family)], policy: .never))
    }

    private func current(family: WidgetFamily) -> LockScreenEntry {
        let snapshot = NowPlayingSnapshot.load()
        var cover: UIImage?
        if family == .accessoryRectangular, let url = snapshot?.artworkFileURL {
            cover = Self.thumbnail(at: url)
        }
        return LockScreenEntry(date: .now, snapshot: snapshot, cover: cover)
    }

    /// The cover decoded at thumbnail size by ImageIO, never whole.
    static func thumbnail(at url: URL, maxPixels: Int = 132) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }
}

struct NowPlayingLockScreenWidget: Widget {
    static let kind = SharedConstants.lockScreenWidgetKind

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Self.kind, provider: LockScreenProvider()) { entry in
            LockScreenWidgetView(snapshot: entry.snapshot, cover: entry.cover)
        }
        .configurationDisplayName(SharedStrings.widgetLockLabel)
        .description(SharedStrings.widgetLockDescription)
        .supportedFamilies([.accessoryRectangular, .accessoryCircular, .accessoryInline])
    }
}

struct LockScreenWidgetView: View {
    var snapshot: NowPlayingSnapshot?
    var cover: UIImage?

    @Environment(\.widgetFamily) private var family

    var body: some View {
        let face = WidgetFace(snapshot, sharedGroupMissing: SharedAppGroup.containerMissing)
        switch family {
        case .accessoryCircular:
            circular(face)
                .containerBackground(for: .widget) { AccessoryWidgetBackground() }
                .widgetURL(SharedConstants.openPlayerURL)
        case .accessoryInline:
            Label {
                Text(face.pillTitle)
            } icon: {
                Image(systemName: face.isPlaying ? "waveform" : "music.note")
            }
            .containerBackground(for: .widget) { Color.clear }
            .widgetURL(SharedConstants.openPlayerURL)
        default:
            rectangular(face)
                .containerBackground(for: .widget) { Color.clear }
                .widgetURL(SharedConstants.openPlayerURL)
        }
    }

    // MARK: Rectangular

    private func rectangular(_ face: WidgetFace) -> some View {
        HStack(spacing: 7) {
            if let cover {
                Image(uiImage: cover)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 40, height: 40)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(face.title)
                    .font(.system(.headline, weight: .semibold))
                    .lineLimit(1)
                    .widgetAccentable()
                if let artist = face.artist {
                    Text(artist)
                        .font(.caption)
                        .lineLimit(1)
                        .opacity(0.8)
                }
                progressBar
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            toggleButton(face, size: 18)
        }
    }

    // MARK: Circular

    private func circular(_ face: WidgetFace) -> some View {
        ZStack {
            progressRing
            toggleButton(face, size: 16)
        }
    }

    // MARK: Parts

    /// Live while playing; where it stopped while paused; absent with nothing known.
    @ViewBuilder
    private var progressBar: some View {
        if let span = Self.playingSpan(snapshot) {
            ProgressView(timerInterval: span, countsDown: false) { EmptyView() } currentValueLabel: { EmptyView() }
                .progressViewStyle(.linear)
        } else if let fraction = Self.pausedFraction(snapshot) {
            ProgressView(value: fraction)
                .progressViewStyle(.linear)
        }
    }

    @ViewBuilder
    private var progressRing: some View {
        if let span = Self.playingSpan(snapshot) {
            ProgressView(timerInterval: span, countsDown: false) { EmptyView() } currentValueLabel: { EmptyView() }
                .progressViewStyle(.circular)
        } else {
            Gauge(value: Self.pausedFraction(snapshot) ?? 0) { EmptyView() }
                .gaugeStyle(.accessoryCircularCapacity)
        }
    }

    @ViewBuilder
    private func toggleButton(_ face: WidgetFace, size: CGFloat) -> some View {
        let glyph = Image(systemName: face.toggleSymbol)
            .font(.system(size: size, weight: .semibold))
            .frame(width: 30, height: 30)
            .contentShape(Rectangle())
        if face.hasTrack {
            Button(intent: TogglePlaybackIntent()) { glyph }
                .buttonStyle(.plain)
                .accessibilityLabel(face.toggleLabel)
        } else {
            glyph.opacity(WidgetFace.disabledOpacity).accessibilityLabel(face.toggleLabel)
        }
    }

    /// When the track started and when it ends, counted from the moment the app sampled it, in
    /// wall-clock time at the playback speed (a 3-minute track at 1.5× spans 2 minutes); nil
    /// unless playing with a known length.
    static func playingSpan(_ snapshot: NowPlayingSnapshot?) -> ClosedRange<Date>? {
        guard let snapshot, snapshot.isPlaying, snapshot.durationMs > 0 else { return nil }
        let speed = min(max(snapshot.speed, 0.25), 4)
        let duration = Double(snapshot.durationMs) / 1_000
        let position = min(max(Double(snapshot.positionMs) / 1_000, 0), duration)
        let start = snapshot.updatedAt.addingTimeInterval(-position / speed)
        return start...start.addingTimeInterval(duration / speed)
    }

    static func pausedFraction(_ snapshot: NowPlayingSnapshot?) -> Double? {
        guard let snapshot, snapshot.durationMs > 0 else { return nil }
        return min(max(Double(snapshot.positionMs) / Double(snapshot.durationMs), 0), 1)
    }
}

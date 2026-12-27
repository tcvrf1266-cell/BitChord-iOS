// DownloadedQualitySheet.swift — Summarizes downloaded and local audio tracks with inspected resolution, codec, bitrate, size, and tier filters.
import BitChordCore
import OSLog
import SwiftUI

private let qualitySheetLog = Logger(subsystem: "com.music.bitchord", category: "DownloadQualitySheet")

/// Inspects and displays audio quality details across all tracks in Downloads or Local Music.
struct DownloadedQualitySheet: View {
    let title: String
    let songs: [Song]
    let onPlay: (Song) -> Void
    let onOpenActions: (Song) -> Void

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var specsById: [String: DownloadedAudioSpecs] = [:]
    @State private var isScanning = true
    @State private var selectedTier: DownloadedQualityTier?
    @State private var expandedSongId: String?

    var body: some View {
        VStack(spacing: 0) {
            header
            tierFilterStrip
            Divider()
            contentList
        }
        .padding(.top, 20)
        .presentationDragIndicator(.visible)
        .environment(\.layoutDirection, LanguageBundle.layoutDirection)
        .accessibilityIdentifier("sheet.downloadedQuality")
        .task(id: songs.map(\.videoId)) {
            await scanSongs()
        }
    }

    // MARK: - Header & Filters

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(L10n.audioQuality)
                        .font(.title3.bold())
                        .accessibilityAddTraits(.isHeader)
                    if isScanning {
                        ProgressView()
                            .controlSize(.mini)
                    }
                }
                Text(summarySubtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(L10n.done) {
                dismiss()
            }
            .fontWeight(.semibold)
            .accessibilityIdentifier("downloadedQuality.done")
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 12)
    }

    private var tierFilterStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                filterChip(label: "All (\(songs.count))", active: selectedTier == nil) {
                    selectedTier = nil
                }
                ForEach(availableTiers) { tier in
                    let count = count(for: tier)
                    filterChip(label: "\(tier.shortLabel) (\(count))", active: selectedTier == tier) {
                        selectedTier = selectedTier == tier ? nil : tier
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 12)
        }
    }

    private func filterChip(label: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button {
            Haptics.shared.play(.select)
            withAnimation(.snappy(duration: 0.2)) { action() }
        } label: {
            Text(label)
                .font(.caption.weight(.semibold))
                .foregroundStyle(active ? Color.white : Color.primary)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(active ? Color.accentColor : Color(.tertiarySystemFill), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Content

    @ViewBuilder
    private var contentList: some View {
        if songs.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "waveform")
                    .font(.system(size: 32))
                    .foregroundStyle(.secondary)
                Text(L10n.qualityNoTracks)
                    .font(.headline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(32)
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(filteredRows.enumerated()), id: \.element.song.videoId) { index, row in
                        rowView(song: row.song, specs: row.specs)
                        if index < filteredRows.count - 1 {
                            Divider()
                                .padding(.leading, 78)
                        }
                    }
                }
                .padding(.bottom, 28)
            }
        }
    }

    private func rowView(song: Song, specs: DownloadedAudioSpecs) -> some View {
        let isExpanded = expandedSongId == song.videoId
        return VStack(alignment: .leading, spacing: 10) {
            Button {
                Haptics.shared.play(.tap)
                withAnimation(.snappy(duration: 0.22)) {
                    expandedSongId = isExpanded ? nil : song.videoId
                }
            } label: {
                HStack(spacing: 12) {
                    LocalArtwork(song: song, pixels: ArtworkSize.row, cornerRadius: AppTheme.artCorner)
                        .frame(width: 46, height: 46)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(song.title)
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(song.artist.isEmpty ? L10n.unknownArtist : song.artist)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Text(specs.summaryLine)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    QualityTierBadge(tier: specs.tier, label: specs.shortBadge ?? specs.tier.shortLabel)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                expandedDetails(for: song, specs: specs)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
    }

    private func expandedDetails(for song: Song, specs: DownloadedAudioSpecs) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            AudioSpecsDetailRows(specs: specs)
            HStack(spacing: 10) {
                Button {
                    Haptics.shared.play(.tap)
                    dismiss()
                    onPlay(song)
                } label: {
                    Label(L10n.play, systemImage: AppSymbol.play)
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Color.accentColor.opacity(0.16), in: Capsule())
                        .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.plain)

                Button {
                    Haptics.shared.play(.tap)
                    dismiss()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                        onOpenActions(song)
                    }
                } label: {
                    Label(L10n.qualitySongMenu, systemImage: AppSymbol.more)
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Color(.tertiarySystemFill), in: Capsule())
                        .foregroundStyle(.primary)
                }
                .buttonStyle(.plain)
            }
            .padding(.top, 2)
        }
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - Derived Data & Inspection

    private var rowsWithSpecs: [(song: Song, specs: DownloadedAudioSpecs)] {
        songs.map { song in
            return (song, specsById[song.videoId] ?? DownloadedAudioSpecs.fallback(for: song))
        }
        .sorted {
            if $0.specs.tier.sortOrder != $1.specs.tier.sortOrder {
                return $0.specs.tier.sortOrder < $1.specs.tier.sortOrder
            }
            return $0.song.title.localizedCaseInsensitiveCompare($1.song.title) == .orderedAscending
        }
    }

    private var filteredRows: [(song: Song, specs: DownloadedAudioSpecs)] {
        guard let selectedTier else { return rowsWithSpecs }
        return rowsWithSpecs.filter { $0.specs.tier == selectedTier }
    }

    private var availableTiers: [DownloadedQualityTier] {
        let present = Set(rowsWithSpecs.map(\.specs.tier))
        return DownloadedQualityTier.allCases.filter { present.contains($0) }
    }

    private func count(for tier: DownloadedQualityTier) -> Int {
        rowsWithSpecs.filter { $0.specs.tier == tier }.count
    }

    private var summarySubtitle: String {
        if isScanning && specsById.isEmpty {
            return "\(title) · Inspecting \(songs.count) track\(songs.count == 1 ? "" : "s")..."
        }
        let rows = filteredRows
        let totalBytes = rows.reduce(Int64(0)) { $0 + ($1.specs.fileSizeBytes ?? 0) }
        var parts = ["\(rows.count) track\(rows.count == 1 ? "" : "s")"]
        if totalBytes > 0 {
            parts.append(ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file))
        }
        let hiResCount = rows.filter { $0.specs.tier == .hiResLossless }.count
        let losslessCount = rows.filter { $0.specs.tier == .lossless }.count
        if selectedTier == nil {
            if hiResCount > 0 { parts.append("\(hiResCount) Hi-Res") }
            if losslessCount > 0 { parts.append("\(losslessCount) Lossless") }
        }
        return parts.joined(separator: " · ")
    }

    @MainActor
    private func scanSongs() async {
        isScanning = true
        defer { isScanning = false }
        do {
            try Task.checkCancellation()
            let library = model.downloadLibrary
            let inputs = songs.map { song -> (song: Song, fileURL: URL?) in
                let diskURL = library.savedFileURL(for: song.videoId)
                    ?? song.localPath.map { URL(fileURLWithPath: $0) }
                return (song, diskURL)
            }
            let inspected = await DownloadedAudioInspector.shared.inspectAll(inputs)
            guard !Task.isCancelled else { return }
            specsById = inspected
        } catch is CancellationError {
            return
        } catch {
            qualitySheetLog.error("Failed scanning downloaded song quality: \(error.localizedDescription, privacy: .public)")
        }
    }
}

/// Shared key-value breakdown of audio technical specs used in Downloads and the song menu.
struct AudioSpecsDetailRows: View {
    let specs: DownloadedAudioSpecs
    var sourceLabel: String? = nil
    var labelColor: Color = .secondary
    var valueColor: Color = .primary

    var body: some View {
        VStack(spacing: 6) {
            row(L10n.qualityTier, specs.tier.displayName)
            if let sourceLabel {
                row(L10n.source, sourceLabel)
            }
            if let codec = specs.codecDisplay {
                row(L10n.qualityCodec, codec)
            }
            if let depth = specs.formattedBitDepth {
                row(L10n.pipelineBitDepth, depth)
            }
            if let rate = specs.formattedSampleRate {
                row(L10n.pipelineSampleRate, rate)
            }
            if let bitrate = specs.formattedBitrate {
                row(L10n.pipelineBitrate, bitrate)
            }
            if let channels = specs.formattedChannels {
                row(L10n.qualityChannels, channels)
            }
            if let container = specs.container {
                row(L10n.qualityContainer, ".\(container)")
            }
            if let size = specs.formattedFileSize {
                row(L10n.qualityFileSize, size)
            }
            if let badge = specs.recordedBadge, !badge.isEmpty {
                row(L10n.qualityDownloadFormat, badge)
            }
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
                .font(.caption)
                .foregroundStyle(labelColor)
            Spacer()
            Text(value)
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(valueColor)
        }
    }
}

/// Inline sub-panel in the song actions menu showing detailed audio specs for a track.
struct AudioQualityPanel: View {
    let specs: DownloadedAudioSpecs
    var sourceLabel: String?
    var labelColor: Color = .secondary
    var valueColor: Color = .primary
    var dividerColor: Color = Color(.separator)
    let onBack: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SheetPanelHeader(title: L10n.audioQuality, subtitle: specs.tier.displayName, onBack: onBack)
            SheetDivider(color: dividerColor)
            VStack(alignment: .leading, spacing: 12) {
                QualityTierBadge(tier: specs.tier, label: specs.shortBadge ?? specs.tier.shortLabel)
                AudioSpecsDetailRows(
                    specs: specs,
                    sourceLabel: sourceLabel,
                    labelColor: labelColor,
                    valueColor: valueColor
                )
            }
            .padding(.horizontal, AppTheme.gutter)
            .padding(.vertical, 14)
        }
    }
}

/// Compact pill badge used both in the Audio Quality breakdown sheet and LocalSongRow.
struct QualityTierBadge: View {
    let tier: DownloadedQualityTier
    let label: String

    var body: some View {
        Text(label)
            .font(.caption2.weight(.semibold).monospacedDigit())
            .lineLimit(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .foregroundStyle(foregroundColor)
            .background(backgroundColor, in: Capsule())
    }

    private var foregroundColor: Color {
        switch tier {
        case .hiResLossless, .lossless, .dolbyAtmos:
            return Color.accentColor
        case .high, .standard, .unknown:
            return .secondary
        }
    }

    private var backgroundColor: Color {
        switch tier {
        case .hiResLossless, .lossless, .dolbyAtmos:
            return Color.accentColor.opacity(0.15)
        case .high, .standard, .unknown:
            return Color(.tertiarySystemFill)
        }
    }
}

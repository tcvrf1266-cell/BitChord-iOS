// Sheet for manually dragging songs into a custom playlist order.

import BitChordCore
import SwiftUI

struct PlaylistReorderSheet: View {
    let item: BrowseItem

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var rows: [ReorderTrack] = []

    private var store: CollectionsStore { CollectionsStore.shared(for: model) }
    private var page: DetailPage? { store.page(item.browseId) }
    private var storeSongs: [Song] { page?.songs.value ?? [] }
    private var canMove: Bool { store.isPlaylistReorderable(item.browseId) && rows.count >= 2 }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .task(id: item.browseId) {
            syncRows()
            if store.page(item.browseId)?.songs.value == nil {
                await store.openPage(item.browseId, seed: item, type: .playlist)
            }
            await store.loadPlaylistsIfNeeded()
            await store.resolvePlaylistOwnership(item.browseId)
            syncRows()
        }
        .onChange(of: storeSongs.map(\.id)) { _, newIds in
            if newIds != rows.map(\.song.id) {
                syncRows()
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sheet.playlistReorder")
        .inAppLayoutDirection()
    }

    private var header: some View {
        let resolvedTitle = item.title.isEmpty ? (page?.title ?? L10n.reorderPlaylist) : item.title
        let subtitle: String = {
            if rows.count >= 2 {
                return "\(L10n.songCountPlural(rows.count)) · \(L10n.dragToReorder)"
            }
            if !rows.isEmpty {
                return L10n.songCountPlural(rows.count)
            }
            return item.subtitle
        }()

        return HStack(spacing: 14) {
            ArtworkImage(page?.thumbnailUrl ?? item.thumbnailUrl, pixels: ArtworkSize.row, cornerRadius: AppTheme.artCorner)
                .artworkFrame(44, cornerRadius: AppTheme.artCorner)
            VStack(alignment: .leading, spacing: 2) {
                Text(resolvedTitle)
                    .font(.title3.bold())
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                if !subtitle.isEmpty {
                    HStack(spacing: 6) {
                        Text(subtitle)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        if store.isPageLoading(item.browseId) {
                            ProgressView()
                                .controlSize(.mini)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(L10n.done) {
                Haptics.shared.play(.tap)
                dismiss()
            }
            .font(.body.weight(.semibold))
            .accessibilityIdentifier("playlistReorder.done")
        }
        .padding(.horizontal, 20)
        .padding(.top, 20)
        .padding(.bottom, 14)
    }

    @ViewBuilder
    private var content: some View {
        if store.isPageLoading(item.browseId) && rows.isEmpty {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if case .error(let message) = page?.songs, rows.isEmpty {
            MessageState(message: message, actionLabel: store.pageFailed(item.browseId) ? L10n.retry : nil) {
                Task { await store.openPage(item.browseId, seed: item, type: .playlist) }
            }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if rows.isEmpty {
            MessageState(message: L10n.noTracksHere)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List {
                ForEach(rows) { row in
                    ReorderTrackRow(song: row.song)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 12))
                        .listRowSeparatorTint(.primary.opacity(0.08))
                        .deleteDisabled(true)
                        .moveDisabled(!canMove)
                }
                .onMove { offsets, destination in
                    guard canMove else { return }
                    Haptics.shared.play(.select)
                    rows.move(fromOffsets: offsets, toOffset: destination)
                    store.reorderPlaylist(item.browseId, fromOffsets: offsets, toOffset: destination)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.editMode, canMove ? .constant(.active) : .constant(.inactive))
            .accessibilityIdentifier("playlistReorder.list")
        }
    }

    private func syncRows() {
        var counts: [String: Int] = [:]
        rows = storeSongs.map { song in
            let rowId: String
            if let setVideoId = song.setVideoId, !setVideoId.isEmpty {
                rowId = "set:\(setVideoId)"
            } else {
                let occurrence = counts[song.videoId, default: 0]
                counts[song.videoId] = occurrence + 1
                rowId = "vid:\(song.videoId)#\(occurrence)"
            }
            return ReorderTrack(id: rowId, song: song)
        }
    }
}

private struct ReorderTrack: Identifiable {
    let id: String
    let song: Song
}

private struct ReorderTrackRow: View {
    let song: Song

    var body: some View {
        HStack(spacing: 12) {
            ArtworkImage(song: song, pixels: ArtworkSize.row, cornerRadius: AppTheme.artCorner)
                .artworkFrame(44, cornerRadius: 7)
            VStack(alignment: .leading, spacing: 2) {
                ExplicitSongTitle(song: song, font: CollectionsType.title)
                HStack(spacing: 6) {
                    Text(song.artist)
                        .font(CollectionsType.bodySmall)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if let duration = song.durationText, !duration.isEmpty {
                        Text("· \(duration)")
                            .font(CollectionsType.bodySmall)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(Rectangle())
    }
}

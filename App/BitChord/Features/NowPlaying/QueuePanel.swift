import BitChordCore
import PlaybackQueue
import SwiftUI

/// The live queue, in the player itself (ports ui/player/PlayerQueue.kt's InlineQueue).
///
/// What's playing, then each section in running order — what the listener queued ("Next in
/// queue", with Clear), the album or playlist ("Next from …"), and AutoPlay's suggestions under
/// their own heading. Tap a row to jump to it, drag it by its handle to reorder it within its own
/// section — a drag never leaves its section, and the playing row doesn't move. As in Android 1.10
/// a row is swiped rather than ✕'d: toward the trailing edge to take it out, toward the leading
/// edge to queue it (play next or add to queue, per the swipe setting), and a removal or Clear can
/// be undone for a few seconds. Select picks several rows at once for a playlist, removal or
/// download (QueueSelection.kt). (Android drew the lifted row itself over a LazyColumn; a List's
/// own reordering and swipe actions are the native equivalents.) While a Listen Together host
/// holds the controls the queue is there to be looked at, not worked.
///
/// Drawn in white over the player's backdrop, and scrolls back to the top on a track change.
struct QueuePanel: View {
    @Environment(PlayerController.self) private var player
    @Environment(AppModel.self) private var model
    @State private var hasScrolledOnce = false
    @State private var selecting = false
    @State private var selected: Set<String> = []

    var body: some View {
        let sections = player.sections
        let showHistory = player.settings.showQueueHistory
        let locked = player.controlsLocked
        let selectable = Self.selectableRows(sections)
        VStack(alignment: .leading, spacing: 4) {
            header(sections: sections, selectable: selectable, locked: locked)
            ScrollViewReader { proxy in
                List {
                    // Each heading is the first row of its section, never a Section header: a
                    // plain List pins its headers to the top while their rows scroll on under
                    // them, and Android's headings are ordinary LazyColumn items that scroll
                    // away with the list.
                    if !sections.history.isEmpty {
                        Section {
                            QueueHeading(title: L10n.previouslyPlayed)
                                .padding(.top, 12)
                                .padding(.bottom, 6)
                                .queueHeadingRow()
                            ForEach(sections.history) { row in
                                rowView(row, locked: locked, draggable: false)
                                    .moveDisabled(true)
                            }
                        }
                    }
                    if let now = sections.nowPlaying {
                        Section {
                            QueueHeading(title: L10n.nowPlaying)
                                .padding(.top, 12)
                                .padding(.bottom, 6)
                                .queueHeadingRow()
                                .id(QueueListAnchor.top)
                            QueueRowView(row: now, isCurrent: true, locked: locked || selecting,
                                         onJump: { if !selecting { jump(now) } })
                                .moveDisabled(true)
                        }
                    }
                    if !sections.user.isEmpty {
                        Section {
                            QueueHeading(title: L10n.nextInQueue) {
                                ClearQueueButton(locked: locked || selecting, font: .subheadline.weight(.semibold)) { clear() }
                            }
                            .padding(.top, 16)
                            .padding(.bottom, 6)
                            .queueHeadingRow()
                            rows(sections.user, section: .user, locked: locked)
                        }
                    }
                    if !sections.context.isEmpty {
                        Section {
                            QueueHeading(title: sections.contextTitle.map(L10n.nextFrom) ?? L10n.queue)
                                .padding(.top, 16)
                                .padding(.bottom, 6)
                                .queueHeadingRow()
                            rows(sections.context, section: .context, locked: locked)
                        }
                    }
                    if sections.showsAutoplaySection(autoplayEnabled: player.isAutoplayEnabled) {
                        Section {
                            AutoplayHeading(hasTracks: !sections.autoplay.isEmpty)
                                .queueHeadingRow()
                            rows(sections.autoplay, section: .autoplay, locked: locked)
                        }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                // Rows size themselves (a track row is 56pt tall, a heading shorter), as
                // LazyColumn items do.
                .environment(\.defaultMinListRowHeight, 0)
                .listSectionSpacing(0)
                .mask(FadingEdges())
                .overlay(alignment: .bottom) { undoNotice }
                .onAppear {
                    if !hasScrolledOnce {
                        proxy.scrollTo(QueueListAnchor.top, anchor: .top)
                        hasScrolledOnce = true
                    }
                }
                .onChange(of: player.currentIndex) { _, _ in
                    // Rows being picked stay where the listener is looking.
                    guard !selecting else { return }
                    if hasScrolledOnce {
                        withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo(QueueListAnchor.top, anchor: .top) }
                    } else {
                        proxy.scrollTo(QueueListAnchor.top, anchor: .top)
                        hasScrolledOnce = true
                    }
                }
                .onChange(of: showHistory) { _, _ in
                    if hasScrolledOnce {
                        withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo(QueueListAnchor.top, anchor: .top) }
                    } else {
                        proxy.scrollTo(QueueListAnchor.top, anchor: .top)
                        hasScrolledOnce = true
                    }
                }
            }
            if selecting {
                QueueSelectionBar(
                    enabled: !selectedRows(in: selectable).isEmpty,
                    onPlaylist: { addSelectionToPlaylist(selectable) },
                    onRemove: { removeSelection(selectable) },
                    onDownload: { downloadSelection(selectable) }
                )
                .padding(.top, 4)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.2), value: selecting)
        .animation(.spring(duration: 0.3), value: player.queueUndo?.id)
        // A host taking the controls closes a selection, as it ends a drag.
        .onChange(of: locked) { _, locked in if locked { endSelection() } }
        // Rows that left the queue leave the selection.
        .onChange(of: selectable.map(\.key)) { _, keys in selected.formIntersection(keys) }
        .accessibilityIdentifier("nowPlaying.queuePanel")
    }

    // MARK: Header

    @ViewBuilder
    private func header(sections: QueueSections, selectable: [QueueRow], locked: Bool) -> some View {
        HStack(spacing: 4) {
            Text(selecting ? L10n.queueSelectedCount(selectedRows(in: selectable).count) : L10n.queue)
                .font(.title2.weight(.bold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .contentTransition(.numericText())
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            if selecting {
                Button(L10n.queueSelectAll) {
                    Haptics.shared.play(.select)
                    selected = Set(selectable.map(\.key))
                }
                .font(.headline)
                .foregroundStyle(.white.opacity(selectable.isEmpty ? 0.25 : 0.75))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .contentShape(Capsule())
                .buttonStyle(.plain)
                .disabled(selectable.isEmpty)
                Button { endSelection() } label: {
                    Image(systemName: "xmark")
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 32, height: 32)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.queueCloseSelection)
            } else {
                let savable = Self.savableSongs(player.songs)
                if CollectionsStore.shared(for: model).service.isSignedIn, !savable.isEmpty {
                    Button {
                        Haptics.shared.play(.tap)
                        model.router.present(.saveAsPlaylist(savable))
                    } label: {
                        Image(systemName: AppSymbol.playlistAdd)
                            .font(.headline)
                            .foregroundStyle(.white.opacity(0.75))
                            .frame(width: 36, height: 32)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.saveQueueAsPlaylist)
                    .accessibilityIdentifier("queue.save")
                }
                if sections.canClearUserQueue {
                    ClearQueueButton(locked: locked, font: .headline) { clear() }
                }
                Button(L10n.queueSelect) { startSelection() }
                    .font(.headline)
                    .foregroundStyle(.white.opacity(locked || selectable.isEmpty ? 0.25 : 0.75))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .contentShape(Capsule())
                    .buttonStyle(.plain)
                    .disabled(locked || selectable.isEmpty)
                    .accessibilityIdentifier("queue.select")
            }
        }
    }

    // MARK: Rows

    @ViewBuilder
    private func rows(_ rows: [QueueRow], section: QueueSection, locked: Bool) -> some View {
        ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
            rowView(row, locked: locked, draggable: true)
                .moveDisabled(locked || selecting)
                .prefetchingCovers(after: index, in: rows) { [$0.song.thumbnailUrl] }
        }
        .onMove { offsets, destination in
            move(in: rows, offsets: offsets, destination: destination)
        }
    }

    /// A row that isn't the playing one: swipeable, selectable.
    private func rowView(_ row: QueueRow, locked: Bool, draggable: Bool) -> some View {
        let swipes = !locked && !selecting
        let queueNext = player.settings.swipeToPlayNext
        return QueueRowView(
            row: row,
            isCurrent: false,
            locked: locked,
            draggable: draggable && !selecting,
            selection: selecting ? selected.contains(row.key) : nil,
            queueLabel: queueNext ? L10n.playNext : L10n.addToQueue,
            onJump: { selecting ? toggle(row) : jump(row) },
            onRemove: { remove(row) },
            onQueue: { requeue(row) }
        )
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            if swipes {
                Button(role: .destructive) { remove(row) } label: {
                    Label(L10n.removeFromQueue, systemImage: "trash")
                }
            }
        }
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            if swipes {
                Button { requeue(row) } label: {
                    Label(queueNext ? L10n.playNext : L10n.addToQueue,
                          systemImage: queueNext ? AppSymbol.playNext : AppSymbol.addToQueue)
                }
                .tint(.accentColor)
            }
        }
    }

    @ViewBuilder
    private var undoNotice: some View {
        if let undo = player.queueUndo {
            QueueUndoNotice(message: undo.message) {
                Haptics.shared.play(.tap)
                withAnimation(.easeOut(duration: 0.2)) { player.undoQueueRemoval() }
            }
            .padding(.bottom, 10)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .task(id: undo.id) {
                // The offer lapses after a moment, or as soon as the queue is put away.
                try? await Task.sleep(for: .seconds(5))
                withAnimation(.easeOut(duration: 0.25)) { player.dismissQueueUndo(undo.id) }
            }
        }
    }

    // MARK: Selection

    /// Every row a selection can hold: all but the playing one (QueueTracks.rows).
    static func selectableRows(_ sections: QueueSections) -> [QueueRow] {
        sections.history + sections.user + sections.context + sections.autoplay
    }

    /// What a playlist can keep of the queue, in running order and with what has already played:
    /// the songs YouTube Music has, once each. A file that was brought in has no place there.
    static func savableSongs(_ songs: [Song]) -> [Song] {
        var seen = Set<String>()
        return songs.filter { BestPart.isYouTubeId($0.videoId) && seen.insert($0.videoId).inserted }
    }

    private func selectedRows(in rows: [QueueRow]) -> [QueueRow] {
        rows.filter { selected.contains($0.key) }
    }

    private func startSelection() {
        Haptics.shared.play(.tap)
        selected = []
        selecting = true
    }

    private func endSelection() {
        selecting = false
        selected = []
    }

    private func toggle(_ row: QueueRow) {
        Haptics.shared.play(.select)
        if selected.contains(row.key) { selected.remove(row.key) } else { selected.insert(row.key) }
    }

    private func addSelectionToPlaylist(_ rows: [QueueRow]) {
        let songs = selectedRows(in: rows).map(\.song)
        guard !songs.isEmpty else { return }
        endSelection()
        model.router.present(.playlistPicker(songs))
    }

    private func removeSelection(_ rows: [QueueRow]) {
        let indices = selectedRows(in: rows).map(\.timelineIndex)
        guard !indices.isEmpty else { return }
        Haptics.shared.play(.tap)
        endSelection()
        withAnimation(.easeOut(duration: 0.2)) { _ = player.removeEntries(at: indices) }
    }

    private func downloadSelection(_ rows: [QueueRow]) {
        let songs = selectedRows(in: rows).map(\.song)
        guard !songs.isEmpty else { return }
        Haptics.shared.play(.tap)
        endSelection()
        CollectionsStore.shared(for: model).enqueueDownloads(songs, nil)
    }

    // MARK: Actions

    private func jump(_ row: QueueRow) {
        Haptics.shared.play(.tap)
        player.jump(to: row.timelineIndex)
    }

    private func remove(_ row: QueueRow) {
        Haptics.shared.play(.tap)
        withAnimation(.easeOut(duration: 0.2)) { _ = player.removeEntries(at: [row.timelineIndex]) }
    }

    private func requeue(_ row: QueueRow) {
        Haptics.shared.play(.select)
        withAnimation(.easeOut(duration: 0.2)) { _ = player.requeue(at: row.timelineIndex) }
    }

    private func clear() {
        Haptics.shared.play(.toggleOff)
        withAnimation(.easeOut(duration: 0.2)) { _ = player.clearQueue() }
    }

    private func move(in rows: [QueueRow], offsets: IndexSet, destination: Int) {
        guard let (from, to) = QueuePanelMove.timelineMove(rows: rows.map(\.timelineIndex), offsets: offsets, destination: destination) else { return }
        Haptics.shared.play(.select)
        player.move(from: from, to: to)
    }
}

private enum QueueListAnchor: Hashable {
    case top
}

/// SwiftUI's `onMove` in a section's terms, as the one queue move PlaybackQueue takes.
enum QueuePanelMove {
    /// The timeline move for dragging the row at `offsets` (one row) of a section whose rows sit at
    /// `rows` in the timeline to `destination` ("insert before this position" in the section, as
    /// `onMove` reports it). Nil for a no-op.
    static func timelineMove(rows: [Int], offsets: IndexSet, destination: Int) -> (from: Int, to: Int)? {
        guard offsets.count == 1, let source = offsets.first, rows.indices.contains(source) else { return nil }
        // "Insert before `destination`" counts the moving row itself when it lies above.
        let target = destination > source ? destination - 1 : destination
        let clamped = min(max(target, 0), rows.count - 1)
        guard clamped != source else { return nil }
        return (rows[source], rows[clamped])
    }
}

// MARK: - Rows

private struct QueueRowView: View {
    let row: QueueRow
    let isCurrent: Bool
    let locked: Bool
    var draggable: Bool = true
    /// Whether the row is picked, while the queue is selecting; nil otherwise.
    var selection: Bool? = nil
    var queueLabel: String = ""
    let onJump: () -> Void
    var onRemove: (() -> Void)? = nil
    var onQueue: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 12) {
            if let selection {
                Image(systemName: selection ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(.white.opacity(selection ? 1 : 0.45))
                    .frame(width: 24)
                    .accessibilityHidden(true)
            } else if !isCurrent && !locked && draggable {
                // The handle says the row can be moved; the List's reorder drag starts on a
                // long press anywhere on the row, the handle included.
                Image(systemName: "line.3.horizontal")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.4))
                    .frame(width: 20)
                    .padding(.leading, -4)
                    .accessibilityHidden(true)
            }
            // Clipped to its 44pt square as Android's AsyncImage is: ArtworkImage lays out at the
            // filled image's own aspect ratio, so wide (video) art otherwise spills over the title.
            ArtworkImage(song: row.song, pixels: ArtworkSize.row, cornerRadius: 6)
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                ExplicitSongTitle(song: row.song, font: .body.weight(.semibold), color: .white.opacity(isCurrent ? 1 : 0.92))
                Text(row.song.artist)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if isCurrent {
                Image(systemName: "waveform")
                    .font(.subheadline)
                    .foregroundStyle(.white)
                    .accessibilityLabel(L10n.nowPlaying)
            }
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        // Disabled rather than ignored while the host holds the queue.
        .onTapGesture { if !locked { onJump() } }
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selection == true ? [.isButton, .isSelected] : .isButton)
        // The swipes, offered to VoiceOver and Switch Control as actions: with the row's remove
        // button gone, a swipe is otherwise the only way to take a song out.
        .accessibilityActions {
            if !locked && selection == nil {
                if let onRemove {
                    Button(L10n.removeFromQueue, action: onRemove)
                }
                if let onQueue {
                    Button(queueLabel, action: onQueue)
                }
            }
        }
        .accessibilityHint(isCurrent || locked || selection != nil ? "" : L10n.dragToReorder)
        .accessibilityIdentifier(isCurrent ? "queue.nowPlaying" : "queue.row")
    }
}

/// "Removed …  Undo", over the foot of the list (QueueActionNotice.kt's undo notice).
/// Search says "Recent searches cleared" the same way.
struct QueueUndoNotice: View {
    let message: String
    var identifier = "queue.undo"
    let onUndo: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Text(message)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
            Spacer(minLength: 4)
            Button(L10n.queueUndoAction, action: onUndo)
                .font(.subheadline.weight(.bold))
                .foregroundStyle(Color.accentColor)
                .buttonStyle(.plain)
                .accessibilityIdentifier(identifier)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.black.opacity(0.6), in: Capsule())
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.12), lineWidth: 0.5))
        .padding(.horizontal, 8)
        .accessibilityElement(children: .combine)
    }
}

/// What a selection can do (QueueSelectionBar): add to a playlist, take out of the queue, download.
private struct QueueSelectionBar: View {
    let enabled: Bool
    let onPlaylist: () -> Void
    let onRemove: () -> Void
    let onDownload: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            item(symbol: AppSymbol.plus, label: L10n.queueAddToPlaylist, action: onPlaylist)
            item(symbol: "trash", label: L10n.queueSelectionRemove, action: onRemove)
            item(symbol: AppSymbol.download, label: L10n.queueDownload, action: onDownload)
        }
        // Capped so the three actions stay grouped on an iPad.
        .frame(maxWidth: 520)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 4)
        .padding(.vertical, 6)
        .background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func item(symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.title3)
                Text(label)
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.38)
    }
}

private struct QueueHeading<Trailing: View>: View {
    let title: String
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack {
            Text(title)
                .font(.headline)
                .foregroundStyle(.white.opacity(0.75))
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            trailing
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension QueueHeading where Trailing == EmptyView {
    init(title: String) {
        self.init(title: title) { EmptyView() }
    }
}

struct AutoplayHeading: View {
    let hasTracks: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            // Scaled into its box, as Android's 18dp vector is (the path is 17.8 of its 24-unit
            // viewport): a symbol set by font alone drew wider than the box, and the row, which has
            // no leading inset, cut it off.
            Image(systemName: AppSymbol.infinity)
                .resizable()
                .fontWeight(.semibold)
                .scaledToFit()
                .frame(width: 13.5)
                .foregroundStyle(.white.opacity(0.75))
                .frame(width: 18, height: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.autoplay)
                    .font(.headline)
                    .foregroundStyle(.white)
                Text(hasTracks ? L10n.autoplayQueueDescription : L10n.autoplayEmptyDescription)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.55))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 14)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

private struct ClearQueueButton: View {
    let locked: Bool
    var font: Font = .headline
    let action: () -> Void

    var body: some View {
        Button(L10n.clear, action: action)
            .font(font)
            .foregroundStyle(.white.opacity(locked ? 0.25 : 0.75))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .contentShape(Capsule())
            .buttonStyle(.plain)
            .disabled(locked)
            .accessibilityIdentifier("queue.clear")
    }
}

private extension View {
    /// A section heading as an ordinary list row: full width, no background, no separator,
    /// and not a place a dragged row can be dropped on.
    func queueHeadingRow() -> some View {
        listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .moveDisabled(true)
    }
}

/// Softens the list where it meets the header and the controls (Android's fadingEdges, 28dp).
private struct FadingEdges: View {
    var body: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 28)
            Color.black
            LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 28)
        }
    }
}

import BitChordCore
import SwiftUI

// The two sort controls of MainActivity.kt's top bar: the track-list sort on an album or playlist
// page (FrostedSortMenu) and the Library "Show all" grid's sort (a DropdownMenu).

extension SongSort {
    var label: String {
        switch self {
        case .default: return L10n.sortDefault
        case .titleAsc: return L10n.sortTitleAscending
        case .titleDesc: return L10n.sortTitleDescending
        case .dateAddedAsc: return L10n.sortDateAddedOldest
        case .dateAddedDesc: return L10n.sortDateAdded
        }
    }

    var isDateAdded: Bool { self == .dateAddedAsc || self == .dateAddedDesc }

    /// The date row flips direction; a fresh activation lands on newest first, the point of it.
    var flippedDateDirection: SongSort {
        switch self {
        case .dateAddedDesc: return .dateAddedAsc
        case .dateAddedAsc: return .dateAddedDesc
        default: return .dateAddedDesc
        }
    }
}

extension LibrarySort {
    var label: String {
        switch self {
        case .default: return L10n.sortDefault
        case .titleAsc: return L10n.sortTitleAscending
        case .titleDesc: return L10n.sortTitleDescending
        }
    }
}

/// The track-list sort button and its menu. Android drew a frosted panel under the bar; the iOS
/// equivalent is a popover on its own material, kept as a popover on iPhone so it can stay open
/// while the date row flips direction and the list reorders behind it (a `Menu` closes on every
/// tap).
struct SongSortButton: View {
    let browseId: String

    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @State private var open = false

    private var store: CollectionsStore { CollectionsStore.shared(for: model) }

    private var canReorder: Bool {
        store.isPlaylistReorderable(browseId) && (store.page(browseId)?.songs.value?.count ?? 0) >= 2
    }

    var body: some View {
        Button {
            Haptics.shared.play(.tap)
            open = true
        } label: {
            Image(systemName: "arrow.up.arrow.down")
        }
        .accessibilityLabel(L10n.sortSongs)
        .accessibilityIdentifier("detail.sort")
        .task(id: browseId) {
            await store.loadPlaylistsIfNeeded()
            await store.resolvePlaylistOwnership(browseId)
        }
        .popover(isPresented: $open, arrowEdge: .top) {
            SongSortPanel(
                selected: settings.detailSongSort(for: browseId),
                onSelect: { option in
                    settings.setDetailSongSort(option, for: browseId)
                    open = false
                },
                onFlipDate: {
                    settings.setDetailSongSort(settings.detailSongSort(for: browseId).flippedDateDirection, for: browseId)
                },
                onReorder: canReorder ? {
                    settings.setDetailSongSort(.default, for: browseId)
                    let page = store.page(browseId)
                    let item = BrowseItem(
                        browseId: browseId,
                        title: page?.title ?? "",
                        subtitle: page?.subtitle ?? "",
                        thumbnailUrl: page?.thumbnailUrl,
                        type: .playlist
                    )
                    open = false
                    model.router.presentAfterTransition(.reorderPlaylist(item))
                } : nil
            )
            .presentationCompactAdaptation(.popover)
        }
    }
}

/// The panel: "Date added" first as one row whose arrow shows and flips the direction, then the
/// other orders with a tick on the chosen one.
struct SongSortPanel: View {
    let selected: SongSort
    let onSelect: (SongSort) -> Void
    let onFlipDate: () -> Void
    var onReorder: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                Haptics.shared.play(.tick)
                withAnimation(.easeInOut(duration: 0.2)) { onFlipDate() }
            } label: {
                row(L10n.sortDateAddedToggle) {
                    if selected.isDateAdded {
                        Image(systemName: "arrow.up")
                            .foregroundStyle(Color.accentColor)
                            .rotationEffect(.degrees(selected == .dateAddedAsc ? 180 : 0))
                    }
                }
            }
            .accessibilityValue(selected.isDateAdded ? selected.label : "")
            ForEach(SongSort.allCases.filter { !$0.isDateAdded }, id: \.self) { option in
                Button {
                    Haptics.shared.play(.select)
                    onSelect(option)
                } label: {
                    row(option.label) {
                        if option == selected {
                            Image(systemName: AppSymbol.check).foregroundStyle(Color.accentColor)
                        }
                    }
                }
                .accessibilityAddTraits(option == selected ? .isSelected : [])
            }
            if let onReorder {
                Divider().padding(.vertical, 4)
                Button {
                    Haptics.shared.play(.tap)
                    onReorder()
                } label: {
                    row(L10n.sortCustomOrder) {
                        Image(systemName: "arrow.up.and.down.text.horizontal")
                            .foregroundStyle(Color.accentColor)
                    }
                }
                .accessibilityIdentifier("detail.sort.reorder")
            }
        }
        .buttonStyle(.plain)
        .padding(.vertical, 8)
        .frame(minWidth: 240)
        .accessibilityIdentifier("detail.sortMenu")
    }

    private func row(_ title: String, @ViewBuilder trailing: () -> some View) -> some View {
        HStack {
            Text(title).font(CollectionsType.body)
            Spacer(minLength: 16)
            trailing()
        }
        .padding(.horizontal, 20)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }
}

/// The Library grid's sort (MainActivity's DropdownMenu over `LibrarySort`): a native menu with a
/// tick on the current order.
struct LibrarySortButton: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var settings = settings
        Menu {
            Picker(L10n.sortLibrary, selection: $settings.librarySort) {
                ForEach(LibrarySort.allCases, id: \.self) { option in
                    Text(option.label).tag(option)
                }
            }
        } label: {
            Image(systemName: "arrow.up.arrow.down")
        }
        .accessibilityLabel(L10n.sortLibrary)
        .accessibilityIdentifier("library.sort")
    }
}

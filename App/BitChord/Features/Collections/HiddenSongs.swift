import BitChordCore
import Observation
import SwiftUI

/// Songs and videos hidden from a long press: gone from Home, search and the radio's picks on this
/// device, and listed in Settings → Hidden songs and artists to bring back. Each id keeps its title and artist
/// so that list can name it. A playlist or album opened on purpose still plays everything in it.
@MainActor @Observable
final class HiddenSongs {
    static let shared = HiddenSongs()

    struct Entry: Codable, Hashable, Identifiable {
        let videoId: String
        var title: String
        var artist: String
        var thumbnailUrl: String?
        var isVideo: Bool
        var hiddenAt: Date
        var id: String { videoId }
    }

    /// Newest first.
    private(set) var entries: [Entry] = []
    /// The same ids, for the filters' lookups.
    private(set) var ids: Set<String> = []

    /// The most kept; past it the oldest go.
    static let limit = 2_000
    private static let key = "hidden_songs_v1"
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        reload()
    }

    /// Reads the list again, after the profile sync brought another device's.
    func reload() {
        entries = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([Entry].self, from: $0) } ?? []
        ids = Set(entries.map(\.videoId))
    }

    func hides(_ videoId: String?) -> Bool {
        guard let videoId, !ids.isEmpty else { return false }
        return ids.contains(videoId)
    }

    func hide(_ song: Song) {
        guard !song.videoId.isEmpty, !ids.contains(song.videoId) else { return }
        let entry = Entry(videoId: song.videoId, title: song.title, artist: song.artist,
                          thumbnailUrl: song.thumbnailUrl, isVideo: song.isVideo, hiddenAt: .now)
        entries.insert(entry, at: 0)
        if entries.count > Self.limit { entries.removeLast(entries.count - Self.limit) }
        ids = Set(entries.map(\.videoId))
        save()
        TrackLog.i("Hidden", "hid \(song.isVideo ? "video" : "song") \(song.videoId) (\(ids.count) hidden)", about: nil)
    }

    func unhide(_ videoId: String) {
        guard ids.contains(videoId) else { return }
        entries.removeAll { $0.videoId == videoId }
        ids.remove(videoId)
        save()
    }

    func unhideAll() {
        entries = []
        ids = []
        save()
    }

    /// `songs` without the hidden ones.
    func visible(_ songs: [Song]) -> [Song] {
        ids.isEmpty ? songs : songs.filter { !ids.contains($0.videoId) }
    }

    /// Home's shelves without hidden cards, and without a shelf left with none.
    func visible(_ shelves: [HomeShelf]) -> [HomeShelf] {
        guard !ids.isEmpty else { return shelves }
        return shelves.compactMap { shelf in
            guard shelf.items.contains(where: { hides($0.videoId) }) else { return shelf }
            var kept = shelf
            kept.items = shelf.items.filter { !hides($0.videoId) }
            return kept.items.isEmpty ? nil : kept
        }
    }

    /// Search rows without hidden tracks.
    func visible(_ rows: [SearchResult]) -> [SearchResult] {
        guard !ids.isEmpty else { return rows }
        return rows.filter { row in
            switch row {
            case .topTrack(let song), .track(let song): return !ids.contains(song.videoId)
            case .browse: return true
            }
        }
    }

    private func save() {
        // A few hundred kilobytes at the very most, written on a tap.
        if let data = try? JSONEncoder().encode(entries) { defaults.set(data, forKey: Self.key) }
    }
}

/// Settings → Hidden songs and artists: what has been hidden and who isn't to be recommended, newest
/// first, each brought back with a swipe or all at once.
struct HiddenSongsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var confirmingAll = false
    private var hidden: HiddenSongs { .shared }
    private var muted: MutedArtistsStore { .shared }
    private var isEmpty: Bool { hidden.entries.isEmpty && muted.artists.isEmpty }

    var body: some View {
        NavigationStack {
            List {
                if isEmpty {
                    Text(L10n.hiddenSongsEmpty)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .multilineTextAlignment(.center)
                        .padding(.vertical, 24)
                        .listRowBackground(Color.clear)
                }
                if !muted.artists.isEmpty { mutedSection }
                if !hidden.entries.isEmpty {
                    Section {
                        ForEach(hidden.entries) { entry in
                            HStack(spacing: 12) {
                                CroppedArtwork(raw: entry.thumbnailUrl, pixels: ArtworkSize.row, width: 44, cornerRadius: 6)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(entry.title).lineLimit(1)
                                    Text(entry.isVideo ? "\(L10n.hiddenVideoLabel) · \(entry.artist)" : entry.artist)
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 8)
                                Button(L10n.unhide) {
                                    withAnimation { hidden.unhide(entry.videoId) }
                                }
                                .buttonStyle(.borderless)
                                .font(.footnote.weight(.semibold))
                            }
                            .swipeActions {
                                Button(L10n.unhide) { withAnimation { hidden.unhide(entry.videoId) } }
                                    .tint(.accentColor)
                            }
                        }
                    } header: {
                        Text(L10n.hiddenSongsOnly)
                    } footer: {
                        Text(L10n.hiddenSongsFooter)
                    }
                }
            }
            .navigationTitle(L10n.hiddenSongsTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.done) { dismiss() }
                }
                if !isEmpty {
                    ToolbarItem(placement: .topBarLeading) {
                        Button(L10n.unhideAll) { confirmingAll = true }
                    }
                }
            }
            .confirmationDialog(L10n.unhideAll, isPresented: $confirmingAll, titleVisibility: .visible) {
                Button(L10n.unhideAll) { withAnimation {
                    hidden.unhideAll()
                    muted.unmuteAll()
                } }
                Button(L10n.cancel, role: .cancel) {}
            }
        }
    }

    private var mutedSection: some View {
        Section {
            ForEach(muted.artists.entries) { entry in
                HStack(spacing: 12) {
                    Image(systemName: "person.crop.circle.badge.minus")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                        .frame(width: 44)
                        .accessibilityHidden(true)
                    Text(entry.name).lineLimit(1)
                    Spacer(minLength: 8)
                    Button(L10n.unmuteArtistShort) { withAnimation { muted.unmute(name: entry.name, artistId: entry.artistId) } }
                        .buttonStyle(.borderless)
                        .font(.footnote.weight(.semibold))
                }
                .swipeActions {
                    Button(L10n.unmuteArtistShort) { withAnimation { muted.unmute(name: entry.name, artistId: entry.artistId) } }
                        .tint(.accentColor)
                }
            }
        } header: {
            Text(L10n.mutedArtists)
        } footer: {
            Text(L10n.mutedArtistsFooter)
        }
    }
}

import BitChordCore
import Observation
import SwiftUI

/// The artists the listener asked not to be recommended (``MutedArtists``), kept with the profile.
/// Set from a song's menu and from an artist's page; listed with the hidden songs, to undo.
@MainActor @Observable
final class MutedArtistsStore {
    static let shared = MutedArtistsStore()

    private(set) var artists = MutedArtists()

    private static let key = "muted_artists_v1"
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        reload()
    }

    /// Reads the list again, after the profile sync brought another device's.
    func reload() {
        let entries = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([MutedArtists.Entry].self, from: $0) } ?? []
        artists = MutedArtists(entries)
    }

    /// Mutes or unmutes the artist, takes what AutoPlay had lined up of theirs out of the queue, and
    /// says so.
    func toggle(name: String, artistId: String?, thumbnailUrl: String?, player: PlayerController) {
        let muted = artists.contains(name: name, artistId: artistId)
        if muted {
            unmute(name: name, artistId: artistId)
        } else {
            mute(.init(name: name, artistId: artistId, thumbnailUrl: thumbnailUrl))
            player.dropRecommended { [artists] in artists.mutes($0) }
        }
        Haptics.shared.play(.select)
        player.notice = QueueNotice(message: muted ? L10n.artistUnmuted(name) : L10n.artistMuted(name),
                                    symbol: muted ? "person.crop.circle.badge.checkmark" : "person.crop.circle.badge.minus")
    }

    func mute(_ entry: MutedArtists.Entry) {
        artists.mute(entry)
        save()
        TrackLog.i("Hidden", "an artist is no longer recommended (\(artists.entries.count) in all)", about: nil)
    }

    func unmute(name: String, artistId: String? = nil) {
        artists.unmute(name: name, artistId: artistId)
        save()
    }

    func unmuteAll() {
        artists = MutedArtists()
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(artists.entries) { defaults.set(data, forKey: Self.key) }
    }
}

import BitChordCore
import Foundation
import Observation
import PlaybackPolicy

/// Whether the connection is too weak right now for the chosen audio quality and the extras (a
/// looping canvas, the music-video picture) together. With "Audio first" on, the extras pause
/// while it is, before the adaptive quality has to lower the audio, and come back once it
/// recovers (``AudioFirstPolicy``). Re-read on every speed sample, every change of network, and
/// every half minute.
@MainActor
@Observable
final class AudioFirstGate {
    /// The connection can't carry the audio and the extras together.
    private(set) var weak = false

    @ObservationIgnored private let ceiling: PlaybackQualityCeiling
    @ObservationIgnored private var speedToken: UUID?
    @ObservationIgnored private var watching: Task<Void, Never>?

    init(ceiling: PlaybackQualityCeiling) {
        self.ceiling = ceiling
        speedToken = ceiling.observeSpeed { [weak self] in
            Task { @MainActor in self?.reconsider() }
        }
        watching = Task { [weak self, ceiling] in
            await withTaskGroup(of: Void.self) { group in
                group.addTask {
                    for await _ in ceiling.networkUpdates() {
                        await self?.reconsider()
                    }
                }
                group.addTask {
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .seconds(30))
                        await self?.reconsider()
                    }
                }
            }
        }
    }

    func reconsider() {
        let kbps = ceiling.measuredKbps
        let now = AudioFirstPolicy.pausesExtras(status: ceiling.networkStatus, kbps: kbps,
                                                wanted: ceiling.chosenQuality, pausedNow: weak)
        guard now != weak else { return }
        weak = now
        TrackLog.i("Playback", "audio first: the connection "
                   + (now ? "is too weak for \(ceiling.chosenQuality.rawValue.lowercased()) audio and the canvas or video together"
                          : "carries the audio and the extras again")
                   + (kbps.map { " (\(Int($0)) kbps measured)" } ?? (ceiling.networkStatus.isConstrained ? " (Low Data Mode)" : "")),
                   about: nil)
    }
}

extension AppModel {
    /// "Audio first" is on and the connection is weak: the canvas and the music-video picture wait.
    var extrasHeldForAudio: Bool { settings.audioFirst && audioFirstGate.weak }
}

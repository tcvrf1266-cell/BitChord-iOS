import AudioCache
import AVFoundation
import BitChordCore

/// Finds a copy of the playing song that can sound at once, for when the playing one can't. Answers
/// nil when there is none, or none that can be reached right now; otherwise what puts the song's row
/// on that copy and hands back its item, called only if the wait is still on by then.
public typealias QuickerCopySource = @MainActor (PlayableItem) async -> (@MainActor () -> PlayableItem?)?

/// A copy that has gone silent for want of bytes hands over to one that can play.
///
/// A raw FLAC is only sought exactly by reading it from its start, so a seek past what has arrived
/// waits for everything up to there: 40 s of silence on mobile data (log of 2026-12-26, 'Kickstart My
/// Heart'), through every further seek. And a FLAC asks for eight times the link YouTube's copy does:
/// 13.6 s and 9.2 s of stall at 14 s into 'Jump' (2026-12-25). Whoever owns the item gets the better
/// copy back once it is all on disk, with the usual upgrade.
extension AudioPlayerEngine {
    /// How long a seek may stay silent before another copy is looked for.
    static let silentSeekLimit: Duration = .seconds(2)
    /// How long a stall may last before that.
    static let stallLimit: Duration = .seconds(3)
    /// A seek whose bytes would take longer than this at the link's measured speed doesn't get the
    /// ``silentSeekLimit`` first.
    static let longWait: TimeInterval = 4
    /// How often another copy is asked for again while the silence lasts.
    private static let quickerCopyRetry: Duration = .seconds(5)

    /// Watches `item`, opened at or sought to `target` mid-song, until it sounds there.
    func watchSilentSeek(_ item: PlayableItem, at target: TimeInterval) {
        silenceWatch?.cancel()
        guard target > 0, quickerCopy != nil else { return }
        let generation = loadGeneration
        silenceWatch = Task { [weak self] in
            let wait = await self?.estimatedWait(for: item, at: target)
            if wait.map({ $0 < Self.longWait }) ?? true {
                guard (try? await Task.sleep(for: Self.silentSeekLimit)) != nil else { return }
            }
            await self?.takeQuickerCopy(
                of: item, at: target, because: "a seek" + (wait.map { ", whose bytes would take \(Int($0.rounded())) s," } ?? "")
            ) { engine in
                engine.loadGeneration == generation && (engine.isLoadingItem ? engine.playWhenReady : engine.isSilent(at: target))
            }
        }
    }

    /// Watches a stall of the playing entry at `at`.
    func watchLongStall(_ entry: DeckEntry, at: TimeInterval) {
        silenceWatch?.cancel()
        guard quickerCopy != nil else { return }
        silenceWatch = Task { [weak self, weak entry] in
            guard (try? await Task.sleep(for: Self.stallLimit)) != nil, let item = entry?.item else { return }
            await self?.takeQuickerCopy(of: item, at: at, because: "a stall") { [weak entry] engine in
                entry != nil && engine.active.current === entry && !engine.isLoadingItem && engine.isSilent(at: at)
            }
        }
    }

    /// Whether the listener wants music and the session deck still sits at `time`, or hasn't got there.
    private func isSilent(at time: TimeInterval) -> Bool {
        playWhenReady && currentItem != nil && (awaitedSeek != nil || abs(active.position - time) < 0.25)
    }

    private func takeQuickerCopy(of item: PlayableItem, at: TimeInterval, because reason: String,
                                 while isStillSilent: @MainActor (AudioPlayerEngine) -> Bool) async {
        let started = ContinuousClock.now
        while !Task.isCancelled, currentItem?.id == item.id, isStillSilent(self), let quickerCopy {
            if let take = await quickerCopy(item) {
                guard !Task.isCancelled, currentItem?.id == item.id, isStillSilent(self), let quicker = take() else { return }
                PlaybackLog.warning("\(item.id): \(reason) keeps it silent at \(String(format: "%.1f", at))s; "
                    + "going over to \(quicker.id), found in \(TrackLog.ms(since: started))ms", about: item.trackID)
                DiagnosticCounters.shared.bump(DiagnosticCounter.quickerCopy)
                load(quicker, startingAt: at, playWhenReady: nil)
                return
            }
            guard (try? await Task.sleep(for: Self.quickerCopyRetry)) != nil else { return }
        }
    }

    /// The seconds the link would need for the bytes an exact seek to `target` waits for; nil when
    /// that isn't known (no opened copy, or no speed measured lately).
    private func estimatedWait(for item: PlayableItem, at target: TimeInterval) async -> TimeInterval? {
        let length = duration
        guard length > 0, let asset = openedAudio[item.id]?.asset,
              let missing = await AudioStreamCache.bytesMissing(of: asset, before: min(target / length, 1)) else { return nil }
        guard missing > 0 else { return 0 }
        // Whichever kind of connection has the faster one: too short a wait only means the usual limit.
        guard let kbps = [true, false].compactMap({ ConnectionSpeed.shared.estimateKbps(cellular: $0) }).max(), kbps > 0 else { return nil }
        return Double(missing) * 8 / 1_000 / kbps
    }
}

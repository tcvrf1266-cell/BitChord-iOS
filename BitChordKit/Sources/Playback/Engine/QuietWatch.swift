import AVFoundation
import BitChordCore
import Foundation

/// Notices the playing deck turned down or filtered to nothing while no crossfade or swap is
/// running: the track "plays" (the clock moves, the player says playing) but nothing is heard.
/// A fade left behind by a transition would sound exactly like that, and the playhead watch can't
/// see it because the clock keeps moving.
///
/// Fed from the engine's position tick, on the main thread; it reads values the engine already
/// holds and never touches the audio thread.
struct QuietWatch {
    /// A gain under this is silence for the listener.
    static let gainFloor: Float = 0.05
    /// A low-pass cutoff under this leaves only a rumble.
    static let muffledBelowHz: Float = 300
    /// How long the deck has to stay quiet before it is reported: longer than any fade-in.
    static let reportAfter: TimeInterval = 1.5

    struct Reading: Equatable {
        var wall: TimeInterval
        var gain: Float
        var lowPassHz: Float
        /// Playing, with no transition or swap that sets the gain on purpose.
        var unattended: Bool
        var item: ObjectIdentifier?
    }

    enum Report: Equatable {
        /// Quiet for `lasted` seconds so far.
        case began(lasted: TimeInterval)
        /// The quiet stretch reported earlier is over after `lasted` seconds.
        case ended(lasted: TimeInterval)
    }

    private var since: TimeInterval?
    private var reported = false
    private var item: ObjectIdentifier?

    static func isQuiet(_ reading: Reading) -> Bool {
        reading.unattended && (reading.gain < gainFloor || reading.lowPassHz < muffledBelowHz)
    }

    mutating func feed(_ reading: Reading) -> Report? {
        var report: Report?
        if reading.item != item || !Self.isQuiet(reading) {
            if reported, let since { report = .ended(lasted: reading.wall - since) }
            since = nil
            reported = false
            item = reading.item
            guard Self.isQuiet(reading) else { return report }
        }
        let start = since ?? reading.wall
        since = start
        if !reported, reading.wall - start >= Self.reportAfter {
            reported = true
            return .began(lasted: reading.wall - start)
        }
        return report
    }
}

extension DiagnosticCounter {
    /// The playing deck was turned down (or filtered) to nothing with no transition running.
    static let quiet = "audio.quiet"
}

extension AudioPlayerEngine {
    /// Logs a quiet stretch on the active deck (see ``QuietWatch``).
    func watchQuiet(on deck: PlaybackDeck, entry: DeckEntry) {
        let reading = QuietWatch.Reading(
            wall: ProcessInfo.processInfo.systemUptime,
            gain: deck.volume,
            lowPassHz: deck.transitionFilter.lowPassHz,
            unattended: playWhenReady && deck.player.timeControlStatus == .playing
                && !crossfade.isTransitioning && swapTask == nil,
            item: ObjectIdentifier(entry.playerItem)
        )
        guard let report = quietWatch.feed(reading) else { return }
        let state = "deck \(deck.id.rawValue) at gain \(String(format: "%.2f", deck.volume)) (sleep gain "
            + "\(String(format: "%.2f", deck.sleepGain))), low-pass \(Int(deck.transitionFilter.lowPassHz)) Hz"
        switch report {
        case .began(let lasted):
            DiagnosticCounters.shared.bump(DiagnosticCounter.quiet)
            TrackLog.w(PlaybackDeck.glitchCategory, "quiet: playing but turned down for \(String(format: "%.1f", lasted))s "
                + "at \(String(format: "%.1f", deck.position))s with no crossfade or swap running; \(state), \(entry.item.id)",
                about: entry.item.trackID)
        case .ended(let lasted):
            TrackLog.i(PlaybackDeck.glitchCategory, "quiet over after \(String(format: "%.1f", lasted))s; \(state)",
                about: entry.item.trackID)
        }
    }
}

import Foundation

/// What the karaoke slider is working with on the song playing, for the label above it: which
/// engine makes the voice, and what is still being prepared.
enum KaraokeVoiceState: Equatable, Sendable {
    /// The instant estimate, because separation is off in Settings.
    case instant
    /// The separated voice is on its way (`highQuality`: from the downloaded model); the instant
    /// estimate plays meanwhile.
    case preparing(highQuality: Bool)
    /// The song isn't on the phone yet, so there is nothing to separate.
    case waitingForSong
    /// The separated voice plays (or will, once the slider leaves the centre).
    case separated(highQuality: Bool)
    /// The instant estimate plays: why the separated voice doesn't.
    case held(Hold)

    enum Hold: Equatable, Sendable {
        case heat
        case memory
        /// The voice only fits the song at normal speed.
        case speed
        /// This song can't be separated.
        case failed
    }

    /// Whether something is on its way, so the interface shows it working.
    var isWorking: Bool {
        switch self {
        case .preparing, .waitingForSong: true
        case .instant, .separated, .held: false
        }
    }

    /// For the diagnostic log.
    var logName: String {
        switch self {
        case .instant: "instant voice"
        case .preparing(let high): high ? "preparing the high-quality voice" : "preparing the separated voice"
        case .waitingForSong: "waiting for the song"
        case .separated(let high): high ? "high-quality voice" : "built-in model's voice"
        case .held(let hold): "instant voice (\(hold))"
        }
    }

    /// The state from what the job and the deck report.
    ///
    /// - Parameters:
    ///   - ready: the model that made the voice at the playhead (true: the downloaded one), nil
    ///     when that part isn't separated.
    ///   - fallback: why the deck last played the estimate; nil when no deck has the voice yet.
    ///   - offCentre: the slider is off the centre, so the deck really plays one or the other.
    static func current(ready: Bool?, fallback: VocalFallback?, offCentre: Bool, hold: Hold?, waiting: Bool,
                        highQuality: Bool) -> KaraokeVoiceState {
        if let ready {
            // At the centre nothing plays the voice: it is there, and that is what counts.
            guard offCentre else { return .separated(highQuality: ready) }
            switch fallback {
            case .playing: return .separated(highQuality: ready)
            case .speed: return .held(.speed)
            case .notYet, nil: return .preparing(highQuality: ready)
            }
        }
        if let hold { return .held(hold) }
        return waiting ? .waitingForSong : .preparing(highQuality: highQuality)
    }

    /// The deck's side of it.
    enum VocalFallback: Equatable, Sendable { case playing, speed, notYet }
}

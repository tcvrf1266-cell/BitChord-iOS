import Automix

/// How fast the separation runs against the music: where the next window should start, and when
/// the high-quality model has to give way to the bundled one.
///
/// On an iPhone 14 Pro the high-quality model takes 2.4 to 3.5 s for 6 s of song, and 4 to 4.4 s
/// for the first two windows, while the model loads and the app has other work. That is still
/// faster than the music, so slow windows alone change nothing: it gives way only when it is about
/// to be overtaken.
struct KaraokePace {
    private let quality: KaraokeSeparator.Quality
    /// How long the next window should take, seconds.
    private(set) var expected: Double
    private var slowWindows = 0

    init(quality: KaraokeSeparator.Quality) {
        self.quality = quality
        expected = Self.first(quality)
    }

    /// A first window, model loading included.
    private static func first(_ quality: KaraokeSeparator.Quality) -> Double { quality == .high ? 4 : 4.5 }

    /// The model left memory: the next window loads it again.
    mutating func modelReleased() { expected = max(expected, Self.first(quality)) }

    /// A window of `window` seconds of song took `wall`, with `reserve` seconds of voice now ready
    /// past the playhead. True when the high-quality model can't stay ahead of the music: two
    /// windows in a row slower than it plays (or near it), and little left in reserve.
    mutating func tookTooLong(_ wall: Double, window: Double, reserve: Double) -> Bool {
        // A window the app was suspended in says nothing about the next.
        expected = min(wall, window)
        guard quality == .high else { return false }
        slowWindows = wall > window * 0.9 ? slowWindows + 1 : 0
        return slowWindows >= 2 && reserve < 2 * window
    }
}

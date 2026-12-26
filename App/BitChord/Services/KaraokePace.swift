import Automix

/// How fast the separation runs against the music: where the next window should start, how many
/// threads it gets, and when the high-quality model has to give way to the bundled one.
///
/// On an iPhone 14 Pro the high-quality model takes 2.4 to 3.5 s for 6 s of song, and 4 to 4.4 s
/// for the first two windows, while the model loads and the app has other work. That is still
/// faster than the music, so slow windows alone change nothing: it gives way only when it is about
/// to be overtaken.
struct KaraokePace {
    private let quality: KaraokeSeparator.Quality
    /// How long the next window should take, seconds.
    private(set) var expected: Double
    /// How many threads the next window gets. The high-quality model on one takes about a quarter
    /// longer than on two and a third less processor time (measured on a server), so one is enough,
    /// and warms the phone less, once the voice is well ahead of the music.
    private(set) var threads = 2
    private var slowWindows = 0
    /// Whether one thread is fast enough here: false once a window took longer than it plays.
    private var oneThreadKeepsUp = true

    /// The voice ready past the playhead, seconds, from which one thread does, and that when the
    /// phone is warm or saving power; under ``tight`` it is two again (a seek leaves nothing ready).
    static let ample = 30.0
    static let ampleWhenStrained = 15.0
    static let tight = 12.0

    init(quality: KaraokeSeparator.Quality) {
        self.quality = quality
        expected = Self.first(quality)
    }

    /// A first window, model loading included.
    private static func first(_ quality: KaraokeSeparator.Quality) -> Double { quality == .high ? 4 : 4.5 }

    /// The model left memory: the next window loads it again.
    mutating func modelReleased() { expected = max(expected, Self.first(quality)) }

    /// The threads for the next window, with `reserve` seconds of voice ready past the playhead.
    /// `strained`: the phone is warm or in Low Power Mode.
    mutating func chooseThreads(reserve: Double, strained: Bool) -> Int {
        guard quality == .high, oneThreadKeepsUp else {
            threads = 2
            return threads
        }
        if threads == 1 {
            if reserve < Self.tight {
                threads = 2
                // The model opens anew for them.
                expected = max(expected, Self.first(quality))
            }
        } else if reserve >= (strained ? Self.ampleWhenStrained : Self.ample) {
            threads = 1
        }
        return threads
    }

    /// A window of `window` seconds of song took `wall`, with `reserve` seconds of voice now ready
    /// past the playhead. True when the high-quality model can't stay ahead of the music: two
    /// windows in a row slower than it plays (or near it), and little left in reserve.
    mutating func tookTooLong(_ wall: Double, window: Double, reserve: Double) -> Bool {
        // Slow on purpose: it says nothing about the two threads a seek would get.
        guard threads > 1 else {
            if wall > window { oneThreadKeepsUp = false }
            return false
        }
        // A window the app was suspended in says nothing about the next.
        expected = min(wall, window)
        guard quality == .high else { return false }
        slowWindows = wall > window * 0.9 ? slowWindows + 1 : 0
        return slowWindows >= 2 && reserve < 2 * window
    }
}

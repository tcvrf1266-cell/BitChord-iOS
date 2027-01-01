import Foundation

// The styles of the newer Automix, which PC and TV mix with: a port of BitChord for Android v1.12's
// MixStyles.kt (GPL-3.0), which mirrors the PC's styles.ts. Each style is data, not code: per deck,
// how the gain, the three EQ bands, the two filters and the echo send move over the blend.
// Nothing uses these in the app yet: see MixPlanner.

public enum MixStyleId: String, Sendable, CaseIterable {
    case seam
    case crossfade
    case softLanding = "soft-landing"
    case filterHandover = "filter-handover"
    case echoOut = "echo-out"
    case bassSwap = "bass-swap"
    case filterSweep = "filter-sweep"
    case earlyHandover = "early-handover"
    case quickSwap = "quick-swap"
    case beatEchoOut = "beat-echo-out"
    /// Only for a mix that respects the lyrics, when nothing longer spares the words: see ``WordGuard``.
    case wordJoin = "word-join"
}

/// What a lane drives: the fader (0...1), the EQ bands (dB), the high-pass and low-pass cutoffs
/// (Hz), the echo send (0...1).
public enum MixLane: String, Sendable, CaseIterable { case gain, low, mid, high, hp, lp, echo }

/// How a lane travels from the previous key to this one.
public enum MixEase: Sendable { case linear, `in`, out, cos, sin }

/// One keyframe: `value` at blend progress `at` (0...1), reached from the key before along `ease`.
public struct MixKey: Sendable, Equatable {
    public var at: Double
    public var value: Double
    public var ease: MixEase

    init(_ at: Double, _ value: Double, _ ease: MixEase = .linear) {
        self.at = at
        self.value = value
        self.ease = ease
    }
}

public struct MixStyle: Sendable, Equatable {
    public var id: MixStyleId
    /// What the stats line calls it.
    public var name: String
    /// Needs both songs on one tempo: the incoming track is stretched onto the outgoing one.
    public var beatMatched = false
    /// Placed on the outgoing song's bars (needs its beat grid at the end), beat-matched or not.
    public var onGrid = false
    /// The blend's length in outgoing bars (on-grid styles), at most; shortened to fit.
    public var bars: Int?
    /// The fewest bars it still works in; below it the planner substitutes a shorter style.
    public var minBars = 0
    /// The blend's length in seconds for off-grid styles.
    public var seconds: Double?
    /// Where in the blend (0...1) the incoming song starts playing (0 = at the blend's start).
    public var inStartsAt = 0.0
    /// Where the bass changes hands (0...1), for the mix view; nil when it doesn't.
    public var bassSwapAt: Double?
    public var out: [MixLane: [MixKey]]
    public var into: [MixLane: [MixKey]]

    /// True when the outgoing side goes out through the echo.
    public var echoes: Bool { out[.echo] != nil }
}

public enum MixStyles {
    static let kill = -12.0
    static let softKill = -9.0
    static let openLow = 20.0
    static let openHigh = 20_000.0

    /// Equal-power gain cross over the whole blend.
    private static let equalOut = [MixKey(0, 1), MixKey(1, 0, .cos)]
    private static let equalIn = [MixKey(0, 0), MixKey(1, 1, .sin)]

    /// The bass changes hands over `width` of the blend, centred on `at`.
    private static func bassOut(_ at: Double, _ width: Double, _ depth: Double = kill) -> [MixKey] {
        [MixKey(0, 0), MixKey(at - width / 2, 0), MixKey(at + width / 2, depth)]
    }

    private static func bassIn(_ at: Double, _ width: Double, _ depth: Double = kill) -> [MixKey] {
        [MixKey(0, depth), MixKey(at - width / 2, depth), MixKey(at + width / 2, 0)]
    }

    public static let all: [MixStyleId: MixStyle] = Dictionary(uniqueKeysWithValues: [
        // A gapless join: the next song starts as this one's sound ends.
        MixStyle(
            id: .seam, name: "gapless", seconds: 0.08,
            out: [.gain: [MixKey(0, 1), MixKey(1, 0)]],
            into: [.gain: [MixKey(0, 0), MixKey(1, 1)]]
        ),
        MixStyle(id: .crossfade, name: "crossfade", seconds: 8, out: [.gain: equalOut], into: [.gain: equalIn]),
        // This song has sung its last word and rings out; the next one is there at once.
        MixStyle(id: .wordJoin, name: "after the last word", seconds: 1, out: [.gain: equalOut], into: [.gain: [MixKey(0, 1)]]),
        // For quiet, rubato or acoustic songs: this one rings out as it would on its own, the next
        // one eases in under it and takes its lows only at the end.
        MixStyle(
            id: .softLanding, name: "soft landing", seconds: 10,
            out: [.gain: [MixKey(0, 1), MixKey(0.6, 0.75), MixKey(1, 0, .cos)]],
            into: [.gain: [MixKey(0, 0), MixKey(1, 1, .in)], .low: [MixKey(0, -6), MixKey(0.7, -6), MixKey(1, 0)]]
        ),
        // Two tempi that can't be matched: placed on this song's phrase, it drains out through a
        // rising high-pass while the next opens from a low-pass.
        MixStyle(
            id: .filterHandover, name: "filter handover", onGrid: true, bars: 8, minBars: 2, bassSwapAt: 0.5,
            out: [.gain: equalOut, .hp: [MixKey(0, openLow), MixKey(1, 1800)], .low: bassOut(0.5, 0.125)],
            into: [.gain: equalIn, .lp: [MixKey(0, 350), MixKey(1, openHigh)], .low: bassIn(0.5, 0.125)]
        ),
        // This song's last beats go into the echo and it thins and fades away under it; the next
        // song starts on its own downbeat, at its own tempo, while the echo rings.
        MixStyle(
            id: .echoOut, name: "echo out", onGrid: true, bars: 4, minBars: 2, inStartsAt: 0.4,
            out: [
                .echo: [MixKey(0, 0), MixKey(0.25, 0), MixKey(0.45, 0.8), MixKey(0.65, 0)],
                .gain: [MixKey(0, 1), MixKey(0.25, 1), MixKey(0.45, 0.7), MixKey(0.65, 0, .cos)],
                .hp: [MixKey(0, openLow), MixKey(0.25, openLow), MixKey(0.45, 400, .in)],
            ],
            into: [
                .gain: [MixKey(0, 0), MixKey(0.4, 0), MixKey(0.7, 1, .sin)],
                .low: [MixKey(0, kill), MixKey(0.6, kill), MixKey(0.8, 0)],
            ]
        ),
        // The classic: a long equal-power blend on one tempo, the bass swapped halfway.
        MixStyle(
            id: .bassSwap, name: "bass swap", beatMatched: true, onGrid: true, bars: 16, minBars: 8, bassSwapAt: 0.5,
            out: [.gain: equalOut, .low: bassOut(0.5, 0.0625), .high: [MixKey(0, 0), MixKey(1, -8)]],
            into: [.gain: equalIn, .low: bassIn(0.5, 0.0625), .high: [MixKey(0, -8), MixKey(1, 0)]]
        ),
        // On one tempo: the next song comes up through an opening low-pass in the first half, this
        // one leaves through a rising high-pass in the second.
        MixStyle(
            id: .filterSweep, name: "filter sweep", beatMatched: true, onGrid: true, bars: 8, minBars: 8, bassSwapAt: 0.5,
            out: [
                .gain: [MixKey(0, 1), MixKey(0.5, 0.9), MixKey(1, 0, .cos)],
                .hp: [MixKey(0, openLow), MixKey(0.5, openLow), MixKey(1, 1800, .in)],
                .low: bassOut(0.5, 0.125),
            ],
            into: [
                .gain: [MixKey(0, 0), MixKey(0.5, 0.85, .sin), MixKey(1, 1)],
                .lp: [MixKey(0, 400), MixKey(0.6, openHigh, .out)],
                .low: bassIn(0.5, 0.125),
            ]
        ),
        // On one tempo, for an incoming song that starts strong: it takes over in the first third
        // and this one's tail fades out under it.
        MixStyle(
            id: .earlyHandover, name: "early handover", beatMatched: true, onGrid: true, bars: 8, minBars: 8, bassSwapAt: 0.3,
            out: [
                .gain: [MixKey(0, 1), MixKey(0.3, 0.8), MixKey(1, 0, .cos)],
                .low: bassOut(0.3, 0.125),
                .high: [MixKey(0, 0), MixKey(1, -10)],
            ],
            into: [.gain: [MixKey(0, 0), MixKey(0.3, 1, .sin)], .low: bassIn(0.3, 0.125)]
        ),
        // On one tempo, short: for little room, or two vocals that mustn't overlap long.
        MixStyle(
            id: .quickSwap, name: "quick swap", beatMatched: true, onGrid: true, bars: 4, minBars: 1, bassSwapAt: 0.5,
            out: [.gain: equalOut, .low: bassOut(0.5, 0.2, softKill), .mid: [MixKey(0, 0), MixKey(1, -6)]],
            into: [.gain: equalIn, .low: bassIn(0.5, 0.2, softKill)]
        ),
        // On one tempo: this song's last beats go into the echo, in time with the next one, which
        // drops in under the echo with its bass.
        MixStyle(
            id: .beatEchoOut, name: "echo out on the beat", beatMatched: true, onGrid: true, bars: 4, minBars: 2, bassSwapAt: 0.5,
            out: [
                .echo: [MixKey(0, 0), MixKey(0.3, 0), MixKey(0.5, 0.75), MixKey(0.6, 0)],
                .gain: [MixKey(0, 1), MixKey(0.5, 1), MixKey(0.6, 0, .in)],
                .hp: [MixKey(0, openLow), MixKey(0.3, openLow), MixKey(0.55, 500, .in)],
            ],
            into: [
                .gain: [MixKey(0, 0), MixKey(0.4, 0.3), MixKey(0.6, 1, .sin)],
                .low: [MixKey(0, kill), MixKey(0.45, kill), MixKey(0.55, 0)],
            ]
        ),
    ].map { ($0.id, $0) })

    public static func style(_ id: MixStyleId) -> MixStyle { all[id]! }

    /// The style nearest to `id` for a player with no echo.
    static func withoutEcho(_ id: MixStyleId) -> MixStyleId {
        switch id {
        case .echoOut: return .filterHandover
        case .beatEchoOut: return .quickSwap
        default: return id
        }
    }

    /// A lane's resting value, where a style doesn't name it.
    public static func rest(_ lane: MixLane) -> Double {
        switch lane {
        case .gain: return 1
        case .low, .mid, .high, .echo: return 0
        case .hp: return openLow
        case .lp: return openHigh
        }
    }

    private static func shape(_ ease: MixEase, _ u: Double) -> Double {
        switch ease {
        case .in: return u * u
        case .out: return 1 - (1 - u) * (1 - u)
        case .sin: return Foundation.sin(u * .pi / 2)
        case .cos: return 1 - Foundation.cos(u * .pi / 2)
        case .linear: return u
        }
    }

    /// A lane's value at blend progress `x` (0...1); before its first key it holds that key, after
    /// its last, the last. Filter cutoffs travel in octaves, not hertz: a linear sweep would sit
    /// near the top and then fall off a cliff.
    public static func laneValue(_ lane: MixLane, _ keys: [MixKey]?, _ x: Double) -> Double {
        guard let keys, let first = keys.first else { return rest(lane) }
        if x <= first.at { return first.value }
        for (a, b) in zip(keys, keys.dropFirst()) where x <= b.at {
            let span = b.at - a.at
            let u = span > 0 ? shape(b.ease, (x - a.at) / span) : 1
            if lane == .hp || lane == .lp { return exp(log(a.value) + (log(b.value) - log(a.value)) * u) }
            return a.value + (b.value - a.value) * u
        }
        return keys[keys.count - 1].value
    }

    /// `style`'s outgoing (or incoming) `lane` at `x`.
    public static func value(_ style: MixStyle, outgoing: Bool, _ lane: MixLane, _ x: Double) -> Double {
        laneValue(lane, (outgoing ? style.out : style.into)[lane], x)
    }
}

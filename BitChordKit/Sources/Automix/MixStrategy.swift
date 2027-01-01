import Foundation

// Which style suits a pair: a port of MixStrategy.kt of BitChord for Android v1.12 (GPL-3.0), which
// mirrors the PC's strategy.ts.

/// What the planner knows about the pair, from both songs' analysis.
public struct PairFacts: Sendable, Equatable {
    /// Both songs are analysed.
    public var haveAnalysis: Bool
    /// The outgoing song has a usable beat grid at its end.
    public var outGrid: Bool
    /// Both grids are usable and the tempi are close enough to stretch the incoming song onto the
    /// outgoing one.
    public var beatLocked: Bool
    /// Their keys clash on the Camelot wheel (both keys confidently read).
    public var keysClash: Bool
    /// Both songs are sung where they would overlap (the vocal mask).
    public var vocalClash: Bool
    /// Either song has too loose a pulse for a groove mix: rubato, acoustic, ambient.
    public var soft: Bool
    /// The incoming song comes in at full energy.
    public var strongEntry: Bool
    /// Seconds of the outgoing song left from the earliest start to its audible end.
    public var runwaySec: Double
    /// Outgoing bars that fit in that room and under the length cap; 0 without a grid.
    public var barsAvailable: Int
    public var outId: String
    public var inId: String
}

public struct MixDecision: Sendable, Equatable {
    /// The style that plays.
    public var style: MixStyle
    /// The style the strategy picked, before any substitution.
    public var selected: MixStyleId
    /// The strategy that picked it.
    public var strategy: String
    /// Why, for the stats line.
    public var why: String
    /// "short-runway bass-swap → quick-swap" when the pick was swapped.
    public var substitute: String?
}

enum MixStrategy {
    /// Less than this left and there is no mix, only a gapless join.
    static let minRunwaySec = 1.5

    private struct Strategy {
        var name: String
        var why: String
        var applies: (PairFacts) -> Bool
        var candidates: (PairFacts) -> [(MixStyleId, Int)]
    }

    private static func strategies() -> [Strategy] {
        [
            Strategy(
                name: "groove", why: "one tempo, keys and vocals clear",
                applies: { $0.beatLocked && !$0.soft && !$0.keysClash && !$0.vocalClash },
                candidates: { [(.bassSwap, 2), (.filterSweep, 2), (.earlyHandover, $0.strongEntry ? 3 : 1)] }
            ),
            Strategy(
                name: "groove-clash", why: "one tempo, but the keys or the vocals clash: kept short",
                applies: { $0.beatLocked && !$0.soft },
                candidates: { [(.beatEchoOut, $0.vocalClash ? 2 : 1), (.quickSwap, $0.vocalClash ? 1 : 2)] }
            ),
            Strategy(
                name: "phrase", why: "tempi too far apart to match: placed on the phrase",
                applies: { $0.outGrid && !$0.soft },
                candidates: {
                    $0.vocalClash || $0.keysClash ? [(.echoOut, 2), (.filterHandover, 1)] : [(.filterHandover, 2), (.echoOut, 1)]
                }
            ),
            Strategy(
                name: "soft", why: "a loose pulse: no beat mix",
                applies: { $0.soft }, candidates: { _ in [(.softLanding, 1)] }
            ),
        ]
    }

    /// djb2 over the UTF-8 bytes of "out:in", as an unsigned 32-bit number: a pair mixes the same
    /// every time, and the same on every device.
    static func pairHash(_ outId: String, _ inId: String) -> UInt32 {
        "\(outId):\(inId)".utf8.reduce(5381) { ($0 &<< 5) &+ $0 &+ UInt32($1) }
    }

    private static func pick(_ candidates: [(MixStyleId, Int)], _ facts: PairFacts) -> MixStyleId {
        let usable = candidates.filter { id, weight in
            let style = MixStyles.style(id)
            return weight > 0 && (!style.onGrid || style.minBars <= facts.barsAvailable)
        }
        guard let top = usable.map(\.1).max() else { return candidates[0].0 }
        let tied = usable.filter { $0.1 == top }
        return tied[Int(pairHash(facts.outId, facts.inId) % UInt32(tied.count))].0
    }

    static func select(_ facts: PairFacts) -> MixDecision {
        if facts.runwaySec < minRunwaySec {
            return MixDecision(
                style: MixStyles.style(.seam), selected: .seam, strategy: "refused",
                why: "\(Double(Int(facts.runwaySec * 10)) / 10) s left: gapless"
            )
        }
        if !facts.haveAnalysis {
            return MixDecision(style: MixStyles.style(.crossfade), selected: .crossfade, strategy: "fallback", why: "not analysed in time")
        }
        guard let strategy = strategies().first(where: { $0.applies(facts) }) else {
            return MixDecision(
                style: MixStyles.style(.crossfade), selected: .crossfade, strategy: "fallback",
                why: facts.outGrid ? "no strategy fits" : "this song has no beat grid at its end"
            )
        }
        let selected = pick(strategy.candidates(facts), facts)
        var style = MixStyles.style(selected)
        var substitute: String?
        if style.onGrid && style.minBars > facts.barsAvailable {
            let quick = MixStyles.style(.quickSwap)
            let shorter: MixStyleId = style.beatMatched && facts.barsAvailable >= quick.minBars ? .quickSwap : .crossfade
            substitute = "short-runway \(selected.rawValue) → \(shorter.rawValue)"
            style = MixStyles.style(shorter)
        }
        return MixDecision(style: style, selected: selected, strategy: strategy.name, why: strategy.why, substitute: substitute)
    }
}

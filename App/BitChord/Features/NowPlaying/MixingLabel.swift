import BitChordCore
import SwiftUI

// The word the PC and the TV show while Automix blends two songs (mixSync.ts and MixingLabel.tsx on
// the PC): a ripple leaves the middle of the word and lifts its letters one after the other, and the
// seek bar fills and breathes until the blend is over.

/// The ripple's shape, without a view: where a letter is, and how bright, at one moment.
enum MixRipple {
    struct Sample: Equatable {
        var y: Double
        var scaleX: Double
        var scaleY: Double
        var opacity: Double
    }

    /// How long one ripple takes, and how much later each letter away from the middle follows.
    static let period = 1.5
    static let lag = 0.11
    /// How long the seek bar takes to breathe once, and how low it goes.
    static let breath = 1.8
    static let breathRest = 0.45

    private static let stops: [(t: Double, value: Sample)] = [
        (0.0, Sample(y: 0.6, scaleX: 0.97, scaleY: 1.02, opacity: 0.56)),
        (0.25, Sample(y: -1.9, scaleX: 1.06, scaleY: 1.08, opacity: 1)),
        (0.55, Sample(y: 0.9, scaleX: 1.03, scaleY: 0.95, opacity: 0.72)),
        (0.8, Sample(y: -0.3, scaleX: 0.99, scaleY: 1.01, opacity: 0.62)),
        (1.0, Sample(y: 0.6, scaleX: 0.97, scaleY: 1.02, opacity: 0.56)),
    ]

    /// The ripple `phase` of the way through, which wraps around at 1.
    static func sample(_ phase: Double) -> Sample {
        let t = phase - phase.rounded(.down)
        let next = stops.firstIndex { $0.t > t } ?? stops.count - 1
        let a = stops[next - 1], b = stops[next]
        let u = 0.5 - 0.5 * cos(.pi * (t - a.t) / (b.t - a.t))
        func mix(_ path: KeyPath<Sample, Double>) -> Double {
            a.value[keyPath: path] + (b.value[keyPath: path] - a.value[keyPath: path]) * u
        }
        return Sample(y: mix(\.y), scaleX: mix(\.scaleX), scaleY: mix(\.scaleY), opacity: mix(\.opacity))
    }

    /// The same, for letter `index` of `count` at `time` seconds: the middle of the word goes first.
    static func sample(at time: Double, letter index: Int, of count: Int) -> Sample {
        let fromMiddle = (abs(Double(index) - Double(count - 1) / 2)).rounded(.down)
        return sample((time - fromMiddle * lag) / period)
    }

    /// How bright the seek bar's fill is at `time` seconds.
    static func breathing(at time: Double) -> Double {
        let c = 0.5 + 0.5 * cos(2 * .pi * time / breath)
        return breathRest + (1 - breathRest) * c * c
    }

    /// The word in pieces that move on their own. Scripts whose letters join or stack (Arabic,
    /// Hindi and their neighbours) would fall apart, so there the word moves whole.
    static func pieces(of word: String) -> [String] {
        let separable = word.unicodeScalars.allSatisfy { $0.value < 0x0590 || $0.value >= 0x3000 }
        return separable ? word.map(String.init) : [word]
    }
}

/// "Mixing", while Automix is heard blending two songs.
struct MixingLabel: View {
    /// The mini player's size.
    var compact = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(AppSettings.self) private var settings

    var body: some View {
        let pieces = MixRipple.pieces(of: L10n.mixing)
        Group {
            if reduceMotion || settings.reduceAnimation {
                Text(L10n.mixing)
            } else {
                TimelineView(.animation) { context in
                    let time = context.date.timeIntervalSinceReferenceDate
                    HStack(spacing: 0) {
                        ForEach(pieces.indices, id: \.self) { index in
                            let ripple = MixRipple.sample(at: time, letter: index, of: pieces.count)
                            Text(pieces[index])
                                .scaleEffect(x: ripple.scaleX, y: ripple.scaleY)
                                .offset(y: ripple.y * (compact ? 0.72 : 1))
                                .opacity(ripple.opacity)
                        }
                    }
                }
            }
        }
        .font(compact ? .caption2.weight(.semibold) : .caption.weight(.semibold))
        .lineLimit(1)
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.mixing)
    }
}

/// The seek bar's fill breathing while two songs blend; still, and cheap, the rest of the time.
struct MixBreathing: ViewModifier {
    let active: Bool

    func body(content: Content) -> some View {
        TimelineView(.animation(paused: !active)) { context in
            content.opacity(active ? MixRipple.breathing(at: context.date.timeIntervalSinceReferenceDate) : 1)
        }
    }
}

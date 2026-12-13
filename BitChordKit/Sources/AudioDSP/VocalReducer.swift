import Foundation

/// Karaoke: turns the lead voice down so the listener can sing over the song.
///
/// A lead vocal is almost always mixed in the centre, the same in both channels, while most of the
/// band is spread across the stereo image. So the centre (mid) signal is split off, and only its
/// voice band (``lowCutHz`` to ``highCutHz``) is turned down: the kick and the bass below it and the
/// air above it stay, which is what keeps a plain left-minus-right "karaoke" filter from sounding
/// hollow. The sides are untouched. A mono track has no sides and is left alone.
///
/// O(1) per sample: two biquads on the mid signal, no FFT, nothing allocated on the audio thread.
/// It is a cheap estimate, not a separation model: reverb and backing vocals panned wide remain.
public final class VocalReducer: FloatAudioProcessor, @unchecked Sendable {

    /// Where the voice band starts and ends.
    public static let lowCutHz: Double = 150
    public static let highCutHz: Double = 6_500
    /// How much of the centred voice band is taken out when the reducer is on (0.85 = to 15%).
    public static let reduction: Float = 0.85
    /// How long the voice takes to go down or come back when the switch flips, so it never clicks.
    public static let rampSeconds: Double = 0.25

    /// One second-order section's coefficients (RBJ cookbook, normalised by a0) and its state.
    struct Biquad {
        var b0: Float = 1, b1: Float = 0, b2: Float = 0, a1: Float = 0, a2: Float = 0
        var z1: Float = 0, z2: Float = 0

        @inline(__always)
        mutating func run(_ x: Float) -> Float {
            let y = b0 * x + z1
            z1 = b1 * x - a1 * y + z2
            z2 = b2 * x - a2 * y
            return y
        }

        mutating func clear() {
            z1 = 0
            z2 = 0
        }

        static func highPass(_ hz: Double, sampleRate: Double) -> Biquad {
            let (cosine, alpha) = shape(hz, sampleRate)
            let a0 = 1 + alpha
            return Biquad(b0: Float((1 + cosine) / 2 / a0), b1: Float(-(1 + cosine) / a0), b2: Float((1 + cosine) / 2 / a0),
                          a1: Float(-2 * cosine / a0), a2: Float((1 - alpha) / a0))
        }

        static func lowPass(_ hz: Double, sampleRate: Double) -> Biquad {
            let (cosine, alpha) = shape(hz, sampleRate)
            let a0 = 1 + alpha
            return Biquad(b0: Float((1 - cosine) / 2 / a0), b1: Float((1 - cosine) / a0), b2: Float((1 - cosine) / 2 / a0),
                          a1: Float(-2 * cosine / a0), a2: Float((1 - alpha) / a0))
        }

        /// Butterworth (Q = 1/√2), with the corner kept under Nyquist.
        private static func shape(_ hz: Double, _ sampleRate: Double) -> (cosine: Double, alpha: Double) {
            let corner = min(hz, sampleRate * 0.45)
            let omega = 2 * Double.pi * corner / sampleRate
            return (cos(omega), sin(omega) / 2.0.squareRoot())
        }
    }

    private struct RenderState {
        var sampleRate: Double = 0
        var channelCount = 0
        var highPass = Biquad()
        var lowPass = Biquad()
        /// The reduction actually applied, moving toward the target a sample at a time.
        var current: Float = 0
        var step: Float = 0
    }

    private let enabledFlag = AtomicWord(0)
    private let render: UnsafeMutablePointer<RenderState>

    public init() {
        render = .allocate(capacity: 1)
        render.initialize(to: RenderState())
    }

    deinit {
        render.deallocate()
    }

    /// The listener's switch. Takes effect at the next block, ramped; safe from any thread.
    public var isEnabled: Bool {
        get { enabledFlag.load() != 0 }
        set { enabledFlag.store(newValue ? 1 : 0) }
    }

    /// Whether samples are being changed: on, or still ramping back after being switched off.
    public var isActive: Bool { isEnabled || render.pointee.current > 0 }

    public func configure(sampleRate: Double, channelCount: Int) {
        let rs = render
        rs.pointee.sampleRate = sampleRate
        rs.pointee.channelCount = channelCount
        guard sampleRate > 0 else { return }
        rs.pointee.highPass = .highPass(Self.lowCutHz, sampleRate: sampleRate)
        rs.pointee.lowPass = .lowPass(Self.highCutHz, sampleRate: sampleRate)
        rs.pointee.step = Self.reduction / Float(max(Self.rampSeconds * sampleRate, 1))
        // A new item starts where the switch is, without a ramp.
        rs.pointee.current = isEnabled ? Self.reduction : 0
    }

    public func process(_ channels: DSPChannels) {
        let frameCount = channels.frameCount
        guard frameCount > 0, channels.channelCount == 2 else { return }
        let rs = render
        let target: Float = enabledFlag.load() != 0 ? Self.reduction : 0
        var current = rs.pointee.current
        // Off and fully ramped down: the audio passes untouched, and the filters stay cleared so
        // switching on later doesn't replay stale state.
        guard target > 0 || current > 0 else { return }
        let step = rs.pointee.step
        var highPass = rs.pointee.highPass
        var lowPass = rs.pointee.lowPass

        let left = channels.base(of: 0)
        let right = channels.base(of: 1)
        let stride = channels.stride
        var frame = 0
        while frame < frameCount {
            if current < target {
                current = min(current + step, target)
            } else if current > target {
                current = max(current - step, target)
            }
            let index = frame * stride
            let inLeft = left[index]
            let inRight = right[index]
            let mid = (inLeft + inRight) * 0.5
            let side = (inLeft - inRight) * 0.5
            let voice = lowPass.run(highPass.run(mid))
            let keptMid = mid - voice * current
            left[index] = keptMid + side
            right[index] = keptMid - side
            frame += 1
        }
        if current == 0 {
            highPass.clear()
            lowPass.clear()
        }
        rs.pointee.current = current
        rs.pointee.highPass = highPass
        rs.pointee.lowPass = lowPass
    }

    public func flush() {
        render.pointee.highPass.clear()
        render.pointee.lowPass.clear()
    }

    public func reset() {
        let rs = render
        rs.pointee = RenderState()
    }
}

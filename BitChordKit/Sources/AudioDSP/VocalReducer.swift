import Foundation

/// Karaoke: turns the lead voice down so the listener can sing over the song, or, with the
/// ``balance`` slider, moves anywhere between the voice alone and the song without it.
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

    /// How far the voice band and the rest of the song can each be turned down by the balance.
    /// Without a separation model the centred voice band is only an estimate of the voice, so the
    /// two ends are as clean as mid/side allows, not studio stems.
    public static let balanceRange: ClosedRange<Float> = -1...1

    /// The gains for a balance position: the estimated voice (`voice`) and everything else (`band`).
    ///
    /// 0 is the song as it is. Upward (toward +1) the rest of the song goes down to nothing and the
    /// voice stays; downward (toward −1) the voice goes down to nothing and the rest stays. Linear
    /// in between, so half way is half level.
    public static func gains(balance: Float) -> (voice: Float, band: Float) {
        let b = min(max(balance.isFinite ? balance : 0, balanceRange.lowerBound), balanceRange.upperBound)
        return b >= 0 ? (1, 1 - b) : (1 + b, 1)
    }

    private struct RenderState {
        var sampleRate: Double = 0
        var channelCount = 0
        var highPass = Biquad()
        var lowPass = Biquad()
        /// The gains actually applied, each moving toward its target a sample at a time.
        var voice: Float = 1
        var band: Float = 1
        var step: Float = 0
    }

    private let enabledFlag = AtomicWord(0)
    /// The balance as a `Float`'s bit pattern.
    private let balanceWord = AtomicWord(Int64(Float(0).bitPattern))
    private let render: UnsafeMutablePointer<RenderState>

    public init() {
        render = .allocate(capacity: 1)
        render.initialize(to: RenderState())
    }

    deinit {
        render.deallocate()
    }

    /// The listener's on/off switch: the centred voice turned down by ``reduction``. Takes effect at
    /// the next block, ramped; safe from any thread. A ``balance`` off centre takes precedence.
    public var isEnabled: Bool {
        get { enabledFlag.load() != 0 }
        set { enabledFlag.store(newValue ? 1 : 0) }
    }

    /// The karaoke slider, −1 (only the rest of the song) … 0 (the song as it is) … +1 (only the
    /// voice); see ``gains(balance:)``. Ramped like the switch; safe from any thread.
    public var balance: Float {
        get { Float(bitPattern: UInt32(truncatingIfNeeded: balanceWord.load())) }
        set {
            let clamped = newValue.isFinite ? min(max(newValue, Self.balanceRange.lowerBound), Self.balanceRange.upperBound) : 0
            balanceWord.store(Int64(clamped.bitPattern))
        }
    }

    /// The gains the switch and the slider ask for right now.
    private func targets() -> (voice: Float, band: Float) {
        let b = balance
        if b != 0 { return Self.gains(balance: b) }
        return enabledFlag.load() != 0 ? (1 - Self.reduction, 1) : (1, 1)
    }

    /// Whether samples are being changed: on, off centre, or still ramping back.
    public var isActive: Bool {
        let target = targets()
        return target.voice != 1 || target.band != 1 || render.pointee.voice != 1 || render.pointee.band != 1
    }

    public func configure(sampleRate: Double, channelCount: Int) {
        let rs = render
        rs.pointee.sampleRate = sampleRate
        rs.pointee.channelCount = channelCount
        guard sampleRate > 0 else { return }
        rs.pointee.highPass = .highPass(Self.lowCutHz, sampleRate: sampleRate)
        rs.pointee.lowPass = .lowPass(Self.highCutHz, sampleRate: sampleRate)
        rs.pointee.step = 1 / Float(max(Self.rampSeconds * sampleRate, 1))
        // A new item starts where the switch and the slider are, without a ramp.
        let target = targets()
        rs.pointee.voice = target.voice
        rs.pointee.band = target.band
    }

    @inline(__always)
    private static func approach(_ value: Float, _ target: Float, _ step: Float) -> Float {
        value < target ? min(value + step, target) : max(value - step, target)
    }

    public func process(_ channels: DSPChannels) {
        let frameCount = channels.frameCount
        guard frameCount > 0, channels.channelCount == 2 else { return }
        let rs = render
        let target = targets()
        var voiceGain = rs.pointee.voice
        var bandGain = rs.pointee.band
        // Centred and fully ramped back: the audio passes untouched, and the filters stay cleared
        // so moving off centre later doesn't replay stale state.
        guard target.voice != 1 || target.band != 1 || voiceGain != 1 || bandGain != 1 else { return }
        let step = rs.pointee.step
        var highPass = rs.pointee.highPass
        var lowPass = rs.pointee.lowPass

        let left = channels.base(of: 0)
        let right = channels.base(of: 1)
        let stride = channels.stride
        var frame = 0
        while frame < frameCount {
            voiceGain = Self.approach(voiceGain, target.voice, step)
            bandGain = Self.approach(bandGain, target.band, step)
            let index = frame * stride
            let inLeft = left[index]
            let inRight = right[index]
            let mid = (inLeft + inRight) * 0.5
            let voice = lowPass.run(highPass.run(mid))
            // band·(x − voice) + voice·voice-gain, per channel: the voice estimate is centred.
            let lift = (voiceGain - bandGain) * voice
            left[index] = bandGain * inLeft + lift
            right[index] = bandGain * inRight + lift
            frame += 1
        }
        if voiceGain == 1 && bandGain == 1 {
            highPass.clear()
            lowPass.clear()
        }
        rs.pointee.voice = voiceGain
        rs.pointee.band = bandGain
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

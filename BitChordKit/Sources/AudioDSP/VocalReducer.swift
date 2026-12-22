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
        /// What lies below the voice band (low-pass at ``lowCutHz``) and above it (high-pass at
        /// ``highCutHz``), taken *out of* the centre rather than the voice passed *through* a
        /// band-pass: see ``process(_:sourceFramePosition:)``.
        var below = Biquad()
        var above = Biquad()
        /// The gains actually applied, each moving toward its target a sample at a time.
        var voice: Float = 1
        var band: Float = 1
        var step: Float = 0
        /// How much of the voice comes from the separated stem rather than the estimate, 0…1,
        /// moving a sample at a time (``stemStep``) so a stem arriving or running out never clicks.
        var stemWeight: Float = 0
        var stemStep: Float = 0
        /// Frames the crossing takes: the stem must reach this far past a block to stay on it.
        var stemCrossFrames = 0
        /// Where the audio is, counted from the frames that really went by: see ``SourceClock``.
        var clock = SourceClock()
    }

    /// Follows where in the item each block is.
    ///
    /// The player gives a time with every block, but on an iPhone those times are not steady for a
    /// 96 kHz FLAC: over a song they wander by up to 60 ms against the audio, which itself runs on
    /// without a break (log of 1.11.142: the same song measured at +4720 and +10688 frames a few
    /// seconds apart, always with a perfect match). A separated voice read by those times is heard
    /// a moment before or after the song's own. So the clock starts from the player's time and
    /// then counts the frames played, and goes back to the player's time only for a real move: a
    /// seek (``VocalReducer/seekSeconds`` off or more) or another speed.
    struct SourceClock {
        private(set) var isRunning = false
        /// The frame the next block starts at, by count.
        private var next: Int64 = 0
        private var lastPosition: Int64 = 0
        private var lastFrames = 0
        /// How far the last block's time was from following on the one before.
        private var lastSlip: Int64 = 0
        /// The player's time against the count, for the log.
        private var lastDeviation: Int64 = 0

        struct Reading {
            /// The block's first frame; nil before the player has given any time.
            var start: Int64?
            /// Whether the block plays at normal speed from a known place.
            var holds: Bool
            /// The clock was set anew by a seek: what played before is no use.
            var jumped = false
            /// The player's time moved against its audio in this block, and how far it is off now.
            var step = false
            var deviation: Int64 = 0
        }

        mutating func read(position: Int64?, frames: Int, seekFrames: Int64) -> Reading {
            guard let position else {
                // The first blocks after a seek can come without a time: count on, but nothing is
                // certain until a time arrives.
                guard isRunning else { return Reading(start: nil, holds: false) }
                let start = next
                next += Int64(frames)
                lastPosition += Int64(lastFrames)
                lastFrames = frames
                lastSlip = 0
                return Reading(start: start, holds: false)
            }
            guard isRunning else {
                isRunning = true
                set(position, frames)
                return Reading(start: position, holds: false)
            }
            let slip = position - lastPosition - Int64(lastFrames)
            // Another speed moves every block by the same extra amount; a wandering time moves once.
            let another = abs(slip) > VocalReducer.timingToleranceFrames && abs(lastSlip) > VocalReducer.timingToleranceFrames
                && abs(slip) <= seekFrames && abs(slip - lastSlip) <= max(8, abs(slip) / 4)
            let deviation = position - next
            guard !another, abs(deviation) <= seekFrames else {
                set(position, frames)
                lastSlip = another ? slip : 0
                return Reading(start: position, holds: !another, jumped: !another)
            }
            let start = next
            let step = abs(deviation - lastDeviation) > VocalReducer.timingToleranceFrames
            next += Int64(frames)
            lastPosition = position
            lastFrames = frames
            lastSlip = slip
            lastDeviation = deviation
            return Reading(start: start, holds: true, step: step, deviation: deviation)
        }

        private mutating func set(_ position: Int64, _ frames: Int) {
            next = position + Int64(frames)
            lastPosition = position
            lastFrames = frames
            lastSlip = 0
            lastDeviation = 0
        }
    }

    /// Why a block played on the estimate instead of the separated stem (``stemFallback``).
    public enum StemFallback: Int64, Sendable {
        case none = 0
        /// No stem was handed over for this song.
        case noStem = 1
        /// The stem doesn't reach this part of the song yet.
        case notReady = 2
        /// Playing at another speed (or the tap didn't say where it is): the stem would drift.
        case timing = 3
        /// The stem was made at another sample rate than the item plays at.
        case sampleRate = 4
        /// The stem's timing against what the player plays isn't confirmed yet.
        case aligning = 5
    }

    /// How long the voice takes to cross between the estimate and the stem.
    public static let stemCrossSeconds: Double = 0.05

    private let enabledFlag = AtomicWord(0)
    /// The balance as a `Float`'s bit pattern.
    private let balanceWord = AtomicWord(Int64(Float(0).bitPattern))
    private let render: UnsafeMutablePointer<RenderState>

    // The separated voice (the "Rapido" engine). The main actor owns every stem it hands over and
    // publishes an unretained pointer plus a generation; the audio thread reads the generation,
    // then the pointer, and acknowledges that generation once its block is done. A stem replaced
    // on the main actor is kept (``retiredStems``) until the audio thread has acknowledged the
    // generation after it, so a stem is never freed on the audio thread or while it reads it.
    private let stemBits = AtomicWord(0)
    private let stemGeneration = AtomicWord(0)
    private let stemAcknowledged = AtomicWord(0)
    /// The generation a new item began at (``detachStem()``): stems up to it belong to the item before.
    private let stemDetachedAt = AtomicWord(-1)
    private let fallbackWord = AtomicWord(StemFallback.noStem.rawValue)
    private let stemFramesWord = AtomicWord(0)
    private let estimateFramesWord = AtomicWord(0)
    private let lastBlockWord = AtomicWord(0)
    private let timeStepsWord = AtomicWord(0)
    private let timeDeviationWord = AtomicWord(0)
    private let ownerLock = NSLock()
    private var ownedStem: VocalStemBuffer?
    private var retiredStems: [VocalStemBuffer] = []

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
        rs.pointee.below = .lowPass(Self.lowCutHz, sampleRate: sampleRate)
        rs.pointee.above = .highPass(Self.highCutHz, sampleRate: sampleRate)
        rs.pointee.step = 1 / Float(max(Self.rampSeconds * sampleRate, 1))
        rs.pointee.stemStep = 1 / Float(max(Self.stemCrossSeconds * sampleRate, 1))
        rs.pointee.stemCrossFrames = Int((Self.stemCrossSeconds * sampleRate).rounded(.up)) + 1
        rs.pointee.stemWeight = 0
        rs.pointee.clock = SourceClock()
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
        process(channels, sourceFramePosition: nil)
    }

    /// Runs over one block. [sourceFramePosition] is the block's first frame on the item's own
    /// timeline: with it, and a stem from ``setStem(_:)`` that covers the block at the item's
    /// sample rate, the voice is the separated stem; otherwise the centred-band estimate.
    public func process(_ channels: DSPChannels, sourceFramePosition: Int64?) {
        let frameCount = channels.frameCount
        guard frameCount > 0, channels.channelCount == 2 else { return }
        let rs = render
        lastBlockWord.store(Int64(bitPattern: mach_absolute_time()))
        // Read in this order (see ``setStem(_:)``): the generation, then the stem it covers.
        let generation = stemGeneration.load()
        let stem = generation > stemDetachedAt.load() ? Self.stem(fromBits: stemBits.load()) : nil
        defer { stemAcknowledged.store(generation) }

        // Where the block is, before the centre shortcut so the count stays current.
        let reading = rs.pointee.clock.read(position: sourceFramePosition, frames: frameCount,
                                            seekFrames: Int64(Self.seekSeconds * rs.pointee.sampleRate))
        if reading.step {
            timeStepsWord.add(1)
            stem?.noteTimeStep()
        }
        if abs(reading.deviation) > timeDeviationWord.load() { timeDeviationWord.store(abs(reading.deviation)) }
        let sourceStart = reading.start.map { Int($0) }
        // The player's own audio, by source frame, for the separation job's alignment check.
        let probe: VocalStemBuffer? = sourceStart != nil ? stem : nil
        let probeStart = sourceStart ?? 0
        // First, so a voice measured before a seek is not played after it.
        probe?.beginRunIfBroken(at: probeStart)

        let target = targets()
        var voiceGain = rs.pointee.voice
        var bandGain = rs.pointee.band
        // Centred and fully ramped back: the audio passes untouched, and the filters stay cleared
        // so moving off centre later doesn't replay stale state.
        guard target.voice != 1 || target.band != 1 || voiceGain != 1 || bandGain != 1 else {
            rs.pointee.stemWeight = 0
            // Still measured, so the voice is in step already when the slider leaves the centre.
            if let probe {
                let left = channels.base(of: 0)
                let right = channels.base(of: 1)
                for frame in 0..<frameCount {
                    let index = frame * channels.stride
                    probe.recordProbe((left[index] + right[index]) * 0.5, at: probeStart + frame)
                }
                probe.finishProbe(from: probeStart, to: probeStart + frameCount)
            }
            return
        }

        let fallback: StemFallback
        var stemStart = 0
        if stem == nil {
            fallback = .noStem
        } else if let stem, abs(stem.sampleRate - rs.pointee.sampleRate) > 0.5 {
            fallback = .sampleRate
        } else if !reading.holds {
            fallback = .timing
        } else if let stem, !stem.isAligned {
            fallback = .aligning
        } else if let stem, let position = sourceStart.map({ $0 + stem.offsetFrames }),
                  stem.covers(position, count: min(frameCount + rs.pointee.stemCrossFrames, stem.frameCount - position)),
                  stem.covers(position, count: frameCount) {
            // It reaches a crossing's length past this block too (or to the song's end), so where
            // it stops the voice is already back on the estimate.
            fallback = .none
            stemStart = position
        } else {
            fallback = .notReady
        }
        fallbackWord.store(fallback.rawValue)
        let useStem = fallback == .none
        let stemTarget: Float = useStem ? 1 : 0
        var stemWeight = rs.pointee.stemWeight
        // Fading out of the stem needs the stem's samples too; without them (a seek past what is
        // ready, the stem taken away) it is dropped at once: the seek's flush hides that.
        if !useStem && stemWeight > 0 {
            if !reading.jumped, let stem, let position = sourceStart.map({ $0 + stem.offsetFrames }), fallback != .sampleRate,
               stem.covers(position, count: frameCount) {
                stemStart = position
            } else {
                stemWeight = 0
            }
        }
        let stemStep = rs.pointee.stemStep
        (useStem ? stemFramesWord : estimateFramesWord).add(Int64(frameCount))

        let step = rs.pointee.step
        var below = rs.pointee.below
        var above = rs.pointee.above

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
            probe?.recordProbe(mid, at: probeStart + frame)
            // The voice band as the centre minus what lies below and above it. Subtracting the
            // filtered parts (rather than passing the voice through a band-pass) leaves the voice
            // itself untouched in phase, so taking it out of the song cancels it instead of
            // leaving a phase-shifted copy that sounds like the voice twice.
            let centre = mid - below.run(mid)
            let estimate = centre - above.run(centre)
            var voiceLeft = estimate
            var voiceRight = estimate
            if stemWeight > 0 || useStem {
                stemWeight = Self.approach(stemWeight, stemTarget, stemStep)
                if stemWeight > 0, let stem {
                    let separated = stem.sample(at: stemStart + frame)
                    voiceLeft = estimate + stemWeight * (separated.left - estimate)
                    voiceRight = estimate + stemWeight * (separated.right - estimate)
                }
            }
            // band·(x − voice) + voice·voice-gain, per channel.
            let lift = voiceGain - bandGain
            left[index] = bandGain * inLeft + lift * voiceLeft
            right[index] = bandGain * inRight + lift * voiceRight
            frame += 1
        }
        if voiceGain == 1 && bandGain == 1 {
            below.clear()
            above.clear()
            stemWeight = 0
        }
        rs.pointee.voice = voiceGain
        rs.pointee.band = bandGain
        rs.pointee.stemWeight = stemWeight
        rs.pointee.below = below
        rs.pointee.above = above
        probe?.finishProbe(from: probeStart, to: probeStart + frameCount)
    }

    /// Frames of drift between blocks still counted as normal speed (rounding of the tap's times).
    static let timingToleranceFrames: Int64 = 4
    /// A time this far from where the audio should be is a seek. The player's times move by less
    /// while the audio runs on: 62 ms at most in the log of 1.11.142, and 171 ms (16,384 frames at
    /// 96 kHz) on the simulator when the tap is put in mid-song (`KaraokeAlignmentTests` prints it).
    static let seekSeconds = 0.2

    @inline(__always)
    private static func stem(fromBits bits: Int64) -> VocalStemBuffer? {
        guard bits != 0, let raw = UnsafeRawPointer(bitPattern: Int(bits)) else { return nil }
        return Unmanaged<VocalStemBuffer>.fromOpaque(raw).takeUnretainedValue()
    }

    // MARK: The separated voice ("Rapido" engine), main actor side

    /// Hands over the separated voice for the song this reducer plays (nil: back to the estimate).
    /// The reducer keeps it alive; a replaced stem is let go here, on the caller's thread, once the
    /// audio thread has moved past it. Any thread but the audio thread.
    public func setStem(_ stem: VocalStemBuffer?) {
        ownerLock.lock()
        defer { ownerLock.unlock() }
        if let old = ownedStem, old !== stem { retiredStems.append(old) }
        ownedStem = stem
        let bits: Int64 = stem.map { Int64(Int(bitPattern: Unmanaged.passUnretained($0).toOpaque())) } ?? 0
        // Pointer first, then the generation: a reader that sees the new generation sees this stem.
        stemBits.store(bits)
        stemGeneration.store(stemGeneration.load() + 1)
        pruneRetiredStemsLocked()
    }

    /// A new item began on this chain: the stem handed over so far was made for the one before,
    /// so it is not read again until the next ``setStem(_:)``. Safe on the audio thread (one atomic
    /// store); the stem itself stays alive until then.
    public func detachStem() {
        stemDetachedAt.store(stemGeneration.load())
    }

    /// Whether the stem handed over last was detached by a new item since.
    public var isStemDetached: Bool {
        stemDetachedAt.load() >= stemGeneration.load()
    }

    /// The stem handed over last, if any.
    public var stem: VocalStemBuffer? {
        ownerLock.lock()
        defer { ownerLock.unlock() }
        return ownedStem
    }

    /// Lets go of replaced stems the audio thread no longer reads. Called by ``setStem(_:)``; call
    /// it too from time to time while the slider is in use (a stem is many megabytes).
    public func releaseRetiredStems() {
        ownerLock.lock()
        pruneRetiredStemsLocked()
        ownerLock.unlock()
    }

    /// How many replaced stems are still held (tests).
    var retiredStemCount: Int {
        ownerLock.lock()
        defer { ownerLock.unlock() }
        return retiredStems.count
    }

    private func pruneRetiredStemsLocked() {
        // Nothing reads the stem when no block runs (paused, the deck idle), so an acknowledgement
        // may never come; the retired stems then wait for the next call.
        if stemAcknowledged.load() == stemGeneration.load() { retiredStems.removeAll() }
    }

    /// Why the last block off centre played on the estimate (``StemFallback/none``: on the stem).
    public var stemFallback: StemFallback {
        StemFallback(rawValue: fallbackWord.load()) ?? .noStem
    }

    /// Frames played off centre on the stem and on the estimate since the last call; resets both.
    public func takeEngineFrames() -> (stem: Int64, estimate: Int64) {
        (stemFramesWord.exchange(0), estimateFramesWord.exchange(0))
    }

    /// When the last block ran (`mach_absolute_time`), 0 before any: of two decks that began the
    /// same song, the one that is playing it.
    public var lastBlockTime: UInt64 { UInt64(bitPattern: lastBlockWord.load()) }

    /// How unsteady the player's times were against its own audio since the last call (how many
    /// times they moved, and the furthest they were off, in frames); resets both.
    public func takeTimeWander() -> (steps: Int64, frames: Int64) {
        (timeStepsWord.exchange(0), timeDeviationWord.exchange(0))
    }

    public func flush() {
        render.pointee.below.clear()
        render.pointee.above.clear()
    }

    public func reset() {
        let rs = render
        rs.pointee = RenderState()
    }

    /// Acknowledges the current stem generation without a block (tests, and a deck that stopped:
    /// no block is running, so nothing reads the stem).
    func acknowledgeStemForTesting() {
        stemAcknowledged.store(stemGeneration.load())
    }
}

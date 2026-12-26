import AVFoundation
import os
#if targetEnvironment(macCatalyst)
import CoreAudio // Where the Mac keeps UnsafeMutableAudioBufferListPointer.
#endif

/// An Automix loop mix rendered ahead of time (Automix's `LoopMixRender`): planar stereo at
/// `sampleRate`, `left[i]` / `right[i]` sounding at mix frame `firstFrame + i`. Mix frame 0 is the
/// moment the outgoing song reaches its loop start.
public struct RenderedLoopMix: Sendable {
    public var sampleRate: Double
    public var firstFrame: Int
    public var left: [Float]
    public var right: [Float]

    public init(sampleRate: Double, firstFrame: Int, left: [Float], right: [Float]) {
        self.sampleRate = sampleRate
        self.firstFrame = firstFrame
        self.left = left
        self.right = right
    }

    public var frameCount: Int { min(left.count, right.count) }
}

/// One deck's side of a loop mix, inside its item's processing tap, ahead of the DSP chain (so EQ
/// and loudness apply to the mix as to the song).
///
/// Both sides read the same rendered mix, placed on each item's own timeline: the tap knows which
/// item frame every buffer holds, so the splice is sample-exact however far ahead the player renders.
///
/// **Outgoing**: the song's own audio until 25 ms before its loop start, crossed over those 25 ms
/// to the mix (the mix's outgoing deck fades in over the same frames, on the same audio); then the
/// mix alone until the switch, faded out over ``switchSeconds`` there, then silence.
///
/// **Incoming**: silent until the switch — from before the player is even prerolled, so not one
/// buffer of the song leaks out early — then the mix, faded in over the same ``switchSeconds`` (the
/// two players run in step, so the two halves of the crossing are the same audio), until the
/// incoming deck lets go into the song: there the song's own audio fades in over the 25 ms the
/// mix's deck fades out over.
///
/// The controller supplies the mix and sets the switch once the incoming player is known to be
/// running; until then the outgoing side plays the mix on and the incoming one stays silent.
final class LoopMixSplice: @unchecked Sendable {
    enum Role: Sendable { case outgoing, incoming }

    /// The crossing between the two players at the switch.
    static let switchSeconds: TimeInterval = 0.02

    let role: Role
    /// The item second at mix second 0.
    let origin: TimeInterval
    /// Mix second where the incoming song's own audio comes back (incoming side).
    let element: TimeInterval
    /// The song <-> mix crossing, seconds.
    let handover: TimeInterval

    private var lock = os_unfair_lock()
    private var mix: RenderedLoopMix?
    private var gain: Float = 1
    private var switchSeconds: TimeInterval?
    private var reached: TimeInterval?
    private var mismatched = false

    init(role: Role, origin: TimeInterval, element: TimeInterval, handover: TimeInterval, mix: RenderedLoopMix? = nil) {
        self.role = role
        self.origin = origin
        self.element = element
        self.handover = max(handover, 0.001)
        self.mix = mix
    }

    /// Hands over the rendered mix, and the gain to play it at (incoming side: the outgoing song's
    /// normalization gain over this one's, so it sounds the same through either deck). Main actor.
    func supply(_ mix: RenderedLoopMix, gain: Float) {
        os_unfair_lock_lock(&lock)
        self.mix = mix
        self.gain = gain.isFinite && gain > 0 ? gain : 1
        os_unfair_lock_unlock(&lock)
    }

    /// Sets the mix second the players switch at. Main actor.
    func setSwitch(at seconds: TimeInterval) {
        os_unfair_lock_lock(&lock)
        switchSeconds = seconds
        os_unfair_lock_unlock(&lock)
    }

    /// The furthest mix second this side has processed, or nil before any buffer.
    var reachedSeconds: TimeInterval? {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        return reached
    }

    /// The tap's format can't carry the mix (another rate, more than two channels).
    var isMismatched: Bool {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        return mismatched
    }

    /// Whether `format` can carry a mix at `sampleRate`.
    static func accepts(_ format: AudioTapFormat, sampleRate: Double?) -> Bool {
        guard format.isFloat, format.isNonInterleaved, format.bitsPerChannel == 32,
              (1...2).contains(format.channelCount), format.sampleRate > 0 else { return false }
        guard let sampleRate else { return true }
        return abs(format.sampleRate - sampleRate) < 1
    }

    /// Render thread. Splices `frames` frames starting at item frame `itemFrame`, in place.
    func apply(_ buffers: UnsafeMutableAudioBufferListPointer, frames: Int, format: AudioTapFormat, itemFrame: Int) {
        guard frames > 0, format.sampleRate > 0 else { return }
        let rate = format.sampleRate
        let first = itemFrame - Int((origin * rate).rounded())
        os_unfair_lock_lock(&lock)
        var mix = self.mix
        let gain = self.gain
        let switchAt = switchSeconds
        let accepted = Self.accepts(format, sampleRate: mix?.sampleRate)
        if !accepted { mismatched = true }
        let end = Double(first + frames) / rate
        reached = max(reached ?? end, end)
        os_unfair_lock_unlock(&lock)
        // A format the mix can't go into: the outgoing song plays on as it is (the controller sees
        // the mismatch and abandons the mix); the incoming one is still held silent to its handover.
        if !accepted {
            guard role == .incoming, format.isFloat, format.isNonInterleaved, format.bitsPerChannel == 32 else { return }
            mix = nil
        }
        guard buffers.count >= min(format.channelCount, 2), let left0 = buffers[0].mData?.assumingMemoryBound(to: Float.self) else { return }
        let right0 = format.channelCount >= 2 ? buffers[1].mData?.assumingMemoryBound(to: Float.self) : nil
        let channels = right0 == nil ? 1 : 2

        let handoverFrames = max(Int((handover * rate).rounded()), 1)
        let elementFrame = Int((element * rate).rounded())
        let last = first + frames
        // Nothing to do across the whole buffer: by far the commonest case.
        switch role {
        case .outgoing:
            if last <= -handoverFrames { return }
        case .incoming:
            if first >= elementFrame + handoverFrames, mix.map({ first >= $0.firstFrame + $0.frameCount }) ?? true { return }
        }
        let crossing = max(Int((Self.switchSeconds * rate).rounded()), 1)
        let switchFrame = switchAt.map { Int(($0 * rate).rounded()) } ?? Int.max
        let switchEnd = switchFrame == Int.max ? Int.max : switchFrame + crossing
        let shape = Shape(role: role, handoverFrames: handoverFrames, elementFrame: elementFrame,
                          switchFrame: switchFrame, switchEnd: switchEnd, crossing: crossing, gain: gain)

        guard let mix else {
            for i in 0..<frames {
                let song = shape.gains(at: first + i).song
                left0[i] *= song
                if channels == 2, let right0 { right0[i] *= song }
            }
            return
        }
        let mixStart = mix.firstFrame
        let mixCount = mix.frameCount
        mix.left.withUnsafeBufferPointer { left in
            mix.right.withUnsafeBufferPointer { right in
                for i in 0..<frames {
                    let f = first + i
                    let (song, gainNow) = shape.gains(at: f)
                    let index = f - mixStart
                    let inMix = gainNow > 0 && index >= 0 && index < mixCount
                    let l = inMix ? left[index] * gainNow : 0
                    let r = inMix ? right[index] * gainNow : 0
                    if let right0 {
                        left0[i] = left0[i] * song + l
                        right0[i] = right0[i] * song + r
                    } else {
                        left0[i] = left0[i] * song + (l + r) * 0.5
                    }
                }
            }
        }
    }

    /// The song's and the mix's gains through one buffer.
    private struct Shape {
        var role: Role
        var handoverFrames: Int
        var elementFrame: Int
        var switchFrame: Int
        /// `switchFrame` plus the crossing; `Int.max` while no switch is set.
        var switchEnd: Int
        var crossing: Int
        var gain: Float

        @inline(__always)
        func gains(at f: Int) -> (song: Float, mix: Float) {
            switch role {
            case .outgoing:
                if f < -handoverFrames { return (1, 0) }
                let song: Float = f >= 0 ? 0 : Float(-f) / Float(handoverFrames)
                let mix: Float
                if f < switchFrame {
                    mix = 1
                } else if f < switchEnd {
                    mix = 1 - Float(f - switchFrame) / Float(crossing)
                } else {
                    mix = 0
                }
                return (song, mix * gain)
            case .incoming:
                let song: Float
                if f < elementFrame {
                    song = 0
                } else if f >= elementFrame + handoverFrames {
                    song = 1
                } else {
                    song = Float(f - elementFrame) / Float(handoverFrames)
                }
                let mix: Float
                if f < switchFrame {
                    mix = 0
                } else if f < switchEnd {
                    mix = Float(f - switchFrame) / Float(crossing)
                } else {
                    mix = 1
                }
                return (song, mix * gain)
            }
        }
    }
}

/*
 * BitChord: renders an Automix loop mix ahead of time. Ported from BitChord Android's
 * LoopMixSession.build (Kushagra Singh): the same decks, envelopes and handover, rendered to a
 * buffer on a worker thread instead of inside the audio sink.
 * GPL-3.0-or-later, with the rest of BitChord.
 */

import Foundation
import LoopMixRenderer

/// A rendered loop mix: planar stereo at `sampleRate`, `left[i]` / `right[i]` sounding at mix frame
/// `firstFrame + i`, mix frame 0 being the moment the outgoing song reaches its loop start.
public struct LoopMixAudio: Sendable {
    public var sampleRate: Double
    public var firstFrame: Int
    public var left: [Float]
    public var right: [Float]
}

public enum LoopMixRender {
    /// Seconds of each song decoded either side of what the decks play.
    static let prerollSeconds = 1.0
    static let tailSeconds = 3.0
    /// Rendered past the incoming deck's handover, so the splice never runs short of it.
    static let marginSeconds = 0.1
    /// The highest rate the decks are rendered at: past 48 kHz, twice the work for nothing heard.
    public static let maxSampleRate = 48_000.0
    static let block = 4_096

    /// Decodes the two loops (and what plays around them) from the files the analysis read, and
    /// renders the mix. Nil when either won't decode, the two aren't at one rate, or `abort` says
    /// stop. Blocking work: call it off the main thread. `incomingLevel` scales the incoming deck.
    public static func render(
        plan: LoopMix.Plan,
        outgoing: URL,
        incoming: URL,
        incomingLevel: Float,
        abort: @escaping @Sendable () -> Bool = { false }
    ) async -> LoopMixAudio? {
        let clock = LoopMix.Clock(plan: plan)
        guard let outRegion = await AutomixAudioDecoder.decodeStereo(
            outgoing,
            from: max(0, plan.out.loopStart - prerollSeconds),
            to: plan.out.loopEnd + 0.5,
            abort: abort
        ), !abort() else { return nil }
        guard let inRegion = await AutomixAudioDecoder.decodeStereo(
            incoming,
            from: max(0, plan.incoming.loopStart - prerollSeconds),
            to: clock.elementTrackTime + tailSeconds,
            abort: abort
        ), !abort() else { return nil }
        return render(plan: plan, clock: clock, out: outRegion, incoming: inRegion, incomingLevel: incomingLevel, abort: abort)
    }

    /// Renders the mix from decoded regions. Nil when they don't fit the plan or each other.
    public static func render(
        plan: LoopMix.Plan,
        clock: LoopMix.Clock,
        out: AutomixAudioDecoder.StereoPCM,
        incoming: AutomixAudioDecoder.StereoPCM,
        incomingLevel: Float,
        abort: () -> Bool = { false }
    ) -> LoopMixAudio? {
        let sr = out.sampleRate
        guard sr > 0, sr <= maxSampleRate, abs(incoming.sampleRate - sr) < 1 else { return nil }
        // Each region has to hold its loop: a region starting late (a short read) can't.
        guard out.startSeconds <= plan.out.loopStart, incoming.startSeconds <= plan.incoming.loopStart,
              out.startSeconds + Double(out.left.count) / sr >= plan.out.loopEnd,
              incoming.startSeconds + Double(incoming.left.count) / sr >= plan.incoming.loopEnd else { return nil }
        guard let renderer = bc_loopmix_create(Int32(sr.rounded())) else { return nil }
        defer { bc_loopmix_destroy(renderer) }

        let beats = clock.beats
        func samples(_ region: AutomixAudioDecoder.StereoPCM, _ seconds: Double) -> Double {
            (seconds - region.startSeconds) * sr
        }
        let knotFrames = (0...beats).map { clock.beatTimes[$0] * sr }

        // Outgoing: its loop, knot by knot, looping on (it stops at the release).
        let outPositions = (0...beats).map { samples(out, clock.outPositionAt($0)) }
        bc_loopmix_set_deck(
            renderer, Int32(BC_LOOPMIX_OUT),
            out.left, out.right, Int64(min(out.left.count, out.right.count)),
            out.startSeconds,
            Int64(samples(out, plan.out.loopStart).rounded()), Int64(samples(out, plan.out.loopEnd).rounded()), 1e18,
            knotFrames, outPositions, Int32(knotFrames.count),
            false, clock.releaseAt + 0.05, 0.4, 1
        )
        // Incoming: its loop until the release, then on from the loop end at rate 1.
        let inPositions = (0...beats).map { samples(incoming, clock.inPositionAt($0)) }
        bc_loopmix_set_deck(
            renderer, Int32(BC_LOOPMIX_IN),
            incoming.left, incoming.right, Int64(min(incoming.left.count, incoming.right.count)),
            incoming.startSeconds,
            Int64(samples(incoming, plan.incoming.loopStart).rounded()), Int64(samples(incoming, plan.incoming.loopEnd).rounded()),
            samples(incoming, clock.inReleasePosition),
            knotFrames, inPositions, Int32(knotFrames.count),
            true, clock.elementAt + 2.0, 0.4, incomingLevel.isFinite && incomingLevel > 0 ? incomingLevel : 1
        )

        // Gains: the outgoing deck takes over from its song, the incoming loop rises over the
        // entry and the ramp, the outgoing one falls away.
        let h = LoopMix.handoverSec
        envelope(renderer, BC_LOOPMIX_OUT, BC_LOOPMIX_GAIN,
                 [-h, 0, clock.enterEnd, clock.rampEnd, clock.releaseAt], [0, 1, 1, 0.6, 0])
        envelope(renderer, BC_LOOPMIX_IN, BC_LOOPMIX_GAIN, [0, clock.enterEnd, clock.rampEnd], [0, 0.55, 1])
        // Bass: the incoming loop comes in without it; they swap over one bar mid-ramp.
        let swapFrom = clock.handoffAt - clock.swapBar / 2
        let swapTo = clock.handoffAt + clock.swapBar / 2
        let cut = Float(LoopMix.bassCutDb)
        envelope(renderer, BC_LOOPMIX_OUT, BC_LOOPMIX_LOW_DB, [swapFrom, swapTo], [0, cut])
        envelope(renderer, BC_LOOPMIX_IN, BC_LOOPMIX_LOW_DB, [swapFrom, swapTo], [cut, 0])
        // The outgoing loop drains away through a rising high-pass once the tempo has arrived.
        envelope(renderer, BC_LOOPMIX_OUT, BC_LOOPMIX_HIGH_PASS_HZ, [clock.rampEnd, clock.releaseAt],
                 [Float(LoopMix.highPassFromHz), Float(LoopMix.highPassToHz)], exponential: true)
        bc_loopmix_prepare(renderer)
        // The incoming deck hands over to its own player at the same track position.
        bc_loopmix_set_fade_out(renderer, Int32(BC_LOOPMIX_IN), clock.elementTrackTime)

        let first = Int(bc_loopmix_first_frame(renderer))
        let last = Int(((clock.elementAt + h + marginSeconds) * sr).rounded(.up))
        let total = last - first
        // Ten minutes of mix is no plan this code made.
        guard total > 0, total < Int(sr * 600) else { return nil }
        var left = [Float](repeating: 0, count: total)
        var right = [Float](repeating: 0, count: total)
        var scratch = [Float](repeating: 0, count: block * 2)
        var frame = first
        while frame < last {
            if abort() { return nil }
            let count = min(block, last - frame)
            scratch.withUnsafeMutableBufferPointer { buffer in
                bc_loopmix_render(renderer, Int64(frame), buffer.baseAddress, Int32(count))
            }
            let offset = frame - first
            scratch.withUnsafeBufferPointer { interleaved in
                left.withUnsafeMutableBufferPointer { l in
                    right.withUnsafeMutableBufferPointer { r in
                        for i in 0..<count {
                            l[offset + i] = interleaved[2 * i]
                            r[offset + i] = interleaved[2 * i + 1]
                        }
                    }
                }
            }
            frame += count
        }
        return LoopMixAudio(sampleRate: sr, firstFrame: first, left: left, right: right)
    }

    private static func envelope(
        _ renderer: OpaquePointer, _ deck: Int, _ kind: Int, _ times: [Double], _ values: [Float], exponential: Bool = false
    ) {
        bc_loopmix_set_envelope(renderer, Int32(deck), Int32(kind), times, values, Int32(min(times.count, values.count)), exponential)
    }
}

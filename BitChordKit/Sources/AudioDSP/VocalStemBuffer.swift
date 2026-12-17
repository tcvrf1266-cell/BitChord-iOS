import Foundation
import os

/// The voice of one song as audio (the karaoke slider's "Rapido" engine), filled in the background
/// a second at a time and read on the audio thread.
///
/// Stored in one-second chunks of interleaved stereo 16-bit samples, at the item's own sample rate
/// and on its own timeline (frame `f` here sounds with source frame `f` of the item). A chunk is
/// written whole, then published with one atomic store; the audio thread reads a chunk only once
/// it sees it published, so it never waits and never reads a half-written chunk. Nothing is freed
/// until the buffer itself goes. 16 bits are plenty for an ingredient mixed back under the song:
/// the rounding sits 96 dB down.
public final class VocalStemBuffer: @unchecked Sendable {
    public let sampleRate: Double
    public let frameCount: Int
    public let chunkFrames: Int
    private let slots: [AtomicWord]

    public init(sampleRate: Double, frameCount: Int) {
        self.sampleRate = sampleRate
        self.frameCount = max(frameCount, 0)
        chunkFrames = max(Int(sampleRate.rounded()), 1)
        let chunks = (self.frameCount + chunkFrames - 1) / chunkFrames
        slots = (0..<chunks).map { _ in AtomicWord(0) }
    }

    deinit {
        for slot in slots {
            let bits = slot.load()
            if bits != 0, let pointer = UnsafeMutablePointer<Int16>(bitPattern: Int(bits)) { pointer.deallocate() }
        }
    }

    /// Frames this many into the song: the chunk count it spans.
    public var chunkCount: Int { slots.count }

    /// Writer side (one writer at a time): stores `left`/`right` from frame `start`, publishing every
    /// chunk the stretch covers whole (or to the song's end). A chunk already published is left as
    /// it is. Returns how many chunks were published.
    @discardableResult
    public func store(from start: Int, left: [Float], right: [Float]) -> Int {
        let count = min(left.count, right.count)
        guard start >= 0, count > 0 else { return 0 }
        var published = 0
        var chunk = (start + chunkFrames - 1) / chunkFrames
        while chunk < slots.count {
            let first = chunk * chunkFrames
            let last = min(first + chunkFrames, frameCount)
            guard last <= start + count else { break }
            if slots[chunk].load() == 0 {
                let frames = last - first
                let pointer = UnsafeMutablePointer<Int16>.allocate(capacity: 2 * chunkFrames)
                pointer.initialize(repeating: 0, count: 2 * chunkFrames)
                for offset in 0..<frames {
                    pointer[2 * offset] = Self.quantize(left[first - start + offset])
                    pointer[2 * offset + 1] = Self.quantize(right[first - start + offset])
                }
                slots[chunk].store(Int64(Int(bitPattern: pointer)))
                published += 1
            }
            chunk += 1
        }
        return published
    }

    /// Whether every frame of `start ..< start + count` is in.
    public func covers(_ start: Int, count: Int) -> Bool {
        guard start >= 0, count > 0, start + count <= frameCount else { return false }
        var chunk = start / chunkFrames
        let lastChunk = (start + count - 1) / chunkFrames
        while chunk <= lastChunk {
            if slots[chunk].load() == 0 { return false }
            chunk += 1
        }
        return true
    }

    /// The first frame of the first chunk not yet published at or after the chunk holding `frame`,
    /// or nil when everything from there to the song's end is in.
    public func firstGap(from frame: Int) -> Int? {
        var chunk = max(frame, 0) / chunkFrames
        while chunk < slots.count {
            if slots[chunk].load() == 0 { return chunk * chunkFrames }
            chunk += 1
        }
        return nil
    }

    /// The frame where the published stretch holding `frame` ends (`frame` itself when that
    /// chunk is not in yet).
    public func readyEnd(from frame: Int) -> Int {
        guard frame >= 0 else { return frame }
        return max(min(firstGap(from: frame) ?? frameCount, frameCount), frame)
    }

    /// Seconds of the song published so far.
    public var secondsReady: Double {
        var frames = 0
        for (index, slot) in slots.enumerated() where slot.load() != 0 {
            frames += min(chunkFrames, frameCount - index * chunkFrames)
        }
        return Double(frames) / sampleRate
    }

    /// Audio thread: the voice at `frame` (which ``covers(_:count:)`` has vouched for).
    @inline(__always)
    func sample(at frame: Int) -> (left: Float, right: Float) {
        let chunk = frame / chunkFrames
        guard chunk >= 0, chunk < slots.count,
              let pointer = UnsafeMutablePointer<Int16>(bitPattern: Int(slots[chunk].load())) else { return (0, 0) }
        let offset = 2 * (frame - chunk * chunkFrames)
        return (Float(pointer[offset]) / 32_767, Float(pointer[offset + 1]) / 32_767)
    }

    @inline(__always)
    static func quantize(_ value: Float) -> Int16 {
        guard value.isFinite else { return 0 }
        return Int16((min(max(value, -1), 1) * 32_767).rounded())
    }
}

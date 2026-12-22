import Foundation
import os

/// The voice of one song as audio (the karaoke slider's "Rapido" engine), filled in the background
/// a second at a time and read on the audio thread.
///
/// Frames are counted on the item's own timeline at its own rate (`sampleRate`): frame `f` here
/// sounds with source frame `f` of the item, give or take ``offsetFrames``. Storage is kept at
/// `sampleRate / factor` (``factor`` 2 above 48 kHz, 4 above 96 kHz): the model works at 44.1 kHz,
/// so a hi-res song's voice holds nothing above that, and a quarter of the samples is a quarter of
/// the memory (a 4-minute 192 kHz song: ~45 MB rather than ~180). Read back with linear
/// interpolation.
///
/// Stored in one-second chunks of interleaved stereo 16-bit samples. A chunk is written whole,
/// then published with one atomic store; the audio thread reads a chunk only once it sees it
/// published, so it never waits and never reads a half-written chunk. Nothing is freed until the
/// buffer itself goes. 16 bits are plenty for an ingredient mixed back under the song: the
/// rounding sits 96 dB down.
///
/// The buffer also keeps a **probe**: the last ~0.35 s of what the player actually played (the
/// centre of the stereo mix, by source frame), written by the vocals stage on the audio thread.
/// The separation job compares it with its own decode of the same frames to measure how far the
/// two timelines are apart and sets ``offsetFrames``: a voice played even a few milliseconds
/// early or late is heard twice instead of taken out. An offset holds for one unbroken **run** of
/// playback only: after a seek or a new item the player's times are off by another amount, so the
/// voice waits until the new run has been measured.
public final class VocalStemBuffer: @unchecked Sendable {
    /// The item's rate; frames are counted at this rate.
    public let sampleRate: Double
    public let frameCount: Int
    /// Item frames per chunk (one second).
    public let chunkFrames: Int
    /// Item frames per stored sample.
    public let factor: Int
    /// Stored samples per chunk.
    let samplesPerChunk: Int
    private let slots: [AtomicWord]
    private let offsetWord = AtomicWord(0)
    /// The run ``offsetFrames`` was measured on, 0 for none.
    private let alignedRun = AtomicWord(0)

    // The probe ring: `probeLength` (a power of two) mono samples, slot = frame & mask.
    public let probeLength: Int
    private let probeMask: Int
    private let probe: UnsafeMutablePointer<Float>
    /// The source frame just past the newest probe sample, -1 before any.
    private let probeEnd = AtomicWord(-1)
    /// Where the player's current unbroken run began (a seek or a new item starts a new one).
    private let probeRunStart = AtomicWord(0)
    /// The current run's number, from 1; 0 before anything played.
    private let probeRun = AtomicWord(0)
    /// The first frame of the block being recorded that isn't digital silence, -1 before any.
    /// Audio thread only.
    private var blockFirstSound = -1

    private let timeStepWord = AtomicWord(0)

    /// Audio thread: the player's time moved against its audio, by too little for a seek. Most
    /// likely only the time did, but if the audio jumped with it the voice is out of step now.
    func noteTimeStep() { timeStepWord.add(1) }

    /// How many times that happened: the job looks at the alignment again when it changes.
    public var timeSteps: Int64 { timeStepWord.load() }

    /// The storage factor for an item at `sampleRate`: 1 up to 48 kHz, 2 up to 96 kHz, 4 above,
    /// and 1 whenever a second doesn't divide evenly.
    public static func factor(for sampleRate: Double) -> Int {
        let frames = max(Int(sampleRate.rounded()), 1)
        let wanted = sampleRate > 96_500 ? 4 : sampleRate > 48_500 ? 2 : 1
        return frames % wanted == 0 ? wanted : 1
    }

    public init(sampleRate: Double, frameCount: Int, factor: Int? = nil) {
        self.sampleRate = sampleRate
        self.frameCount = max(frameCount, 0)
        chunkFrames = max(Int(sampleRate.rounded()), 1)
        let chosen = max(factor ?? Self.factor(for: sampleRate), 1)
        self.factor = chunkFrames % chosen == 0 ? chosen : 1
        samplesPerChunk = chunkFrames / self.factor
        let chunks = (self.frameCount + chunkFrames - 1) / chunkFrames
        slots = (0..<chunks).map { _ in AtomicWord(0) }
        var length = 1
        while length < chunkFrames / 3 { length <<= 1 }
        probeLength = length
        probeMask = length - 1
        probe = .allocate(capacity: length)
        probe.initialize(repeating: 0, count: length)
    }

    deinit {
        for slot in slots {
            let bits = slot.load()
            if bits != 0, let pointer = UnsafeMutablePointer<Int16>(bitPattern: Int(bits)) { pointer.deallocate() }
        }
        probe.deallocate()
    }

    /// The rate stored samples are at: what the separation should produce.
    public var storageRate: Double { sampleRate / Double(factor) }

    /// Chunks in the song.
    public var chunkCount: Int { slots.count }

    /// Bytes the voice takes once the whole song is in.
    public var byteSize: Int { slots.count * samplesPerChunk * 2 * MemoryLayout<Int16>.size }

    /// How many item frames the player's timeline is behind the separation's: the voice for player
    /// frame `p` is read at `p + offsetFrames`. Set by the separation job's alignment check.
    public var offsetFrames: Int {
        get { Int(offsetWord.load()) }
        set { offsetWord.store(Int64(newValue)) }
    }

    /// Whether the separation job has confirmed ``offsetFrames`` against what the player plays in
    /// the run it is in now. Until then the vocals stage doesn't play this voice (the instant
    /// estimate does): a voice out of step with the song is heard twice instead of taken out.
    public var isAligned: Bool {
        let run = probeRun.load()
        return run > 0 && alignedRun.load() == run
    }

    /// The offset measured on `run` (from ``readProbe()``). It lets the voice play only while the
    /// player is still in that run.
    public func confirm(offset: Int, run: Int64) {
        offsetWord.store(Int64(offset))
        alignedRun.store(run)
    }

    /// Takes the confirmation back: the voice waits for the next ``confirm(offset:run:)``.
    public func unalign() {
        alignedRun.store(0)
    }

    /// Writer side (one writer at a time): stores the voice from item frame `start`, `left`/`right`
    /// at ``storageRate`` (sample `k` sounds at item frame `start + k × factor`), publishing every
    /// chunk the stretch covers whole (or to the song's end). A chunk already published is left as
    /// it is. Returns how many chunks were published.
    @discardableResult
    public func store(from start: Int, left: [Float], right: [Float]) -> Int {
        let count = min(left.count, right.count)
        guard start >= 0, count > 0 else { return 0 }
        let end = start + count * factor
        var published = 0
        var chunk = (start + chunkFrames - 1) / chunkFrames
        while chunk < slots.count {
            let first = chunk * chunkFrames
            let last = min(first + chunkFrames, frameCount)
            guard last <= end else { break }
            if slots[chunk].load() == 0 {
                let pointer = UnsafeMutablePointer<Int16>.allocate(capacity: 2 * samplesPerChunk)
                pointer.initialize(repeating: 0, count: 2 * samplesPerChunk)
                let base = (first - start) / factor
                let stored = (last - first + factor - 1) / factor
                for index in 0..<min(stored, samplesPerChunk) where base + index < count {
                    pointer[2 * index] = Self.quantize(left[base + index])
                    pointer[2 * index + 1] = Self.quantize(right[base + index])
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

    /// Audio thread: the voice at item frame `frame` (which ``covers(_:count:)`` has vouched for).
    @inline(__always)
    func sample(at frame: Int) -> (left: Float, right: Float) {
        let chunk = frame / chunkFrames
        guard chunk >= 0, chunk < slots.count,
              let pointer = UnsafeMutablePointer<Int16>(bitPattern: Int(slots[chunk].load())) else { return (0, 0) }
        let local = frame - chunk * chunkFrames
        if factor == 1 {
            return (Float(pointer[2 * local]) / 32_767, Float(pointer[2 * local + 1]) / 32_767)
        }
        let index = local / factor
        let fraction = Float(local - index * factor) / Float(factor)
        let a = (Float(pointer[2 * index]), Float(pointer[2 * index + 1]))
        var b = a
        if index + 1 < samplesPerChunk {
            b = (Float(pointer[2 * index + 2]), Float(pointer[2 * index + 3]))
        } else if chunk + 1 < slots.count,
                  let next = UnsafeMutablePointer<Int16>(bitPattern: Int(slots[chunk + 1].load())) {
            b = (Float(next[0]), Float(next[1]))
        }
        return ((a.0 + fraction * (b.0 - a.0)) / 32_767, (a.1 + fraction * (b.1 - a.1)) / 32_767)
    }

    // MARK: Probe

    /// Audio thread: what the player plays at `frame` (the centre of the mix).
    @inline(__always)
    func recordProbe(_ value: Float, at frame: Int) {
        guard frame >= 0 else { return }
        probe[frame & probeMask] = value
        if value != 0, blockFirstSound < 0 { blockFirstSound = frame }
    }

    /// Audio thread: the block just recorded ran from `start` to `end`. A block that doesn't
    /// carry on from the one before (a seek, a new item) starts a new run.
    ///
    /// The player opens a run with 8,192 frames of plain silence that already carry a time (on the
    /// simulator, after every start and seek), and the song sets in within a block. There is
    /// nothing in the silence to compare, and it would spoil the first measurement, so the probe
    /// begins at the first frame with sound.
    @inline(__always)
    func finishProbe(from start: Int, to end: Int) {
        beginRunIfBroken(at: start)
        // Nothing heard in this run before this block.
        if probeRunStart.load() == Int64(max(start, 0)) {
            // Before the new end, so a reader never sees a stretch with the silence in it.
            probeRunStart.store(Int64(blockFirstSound >= 0 ? blockFirstSound : max(end, 0)))
        }
        blockFirstSound = -1
        probeEnd.store(Int64(end))
    }

    /// Audio thread, before a block from `start` is played: a block that doesn't carry on from the
    /// one before starts a new run, whose offset nobody has measured yet.
    @inline(__always)
    func beginRunIfBroken(at start: Int) {
        guard probeRun.load() == 0 || probeEnd.load() != Int64(start) else { return }
        // Frames before the song's beginning are not recorded.
        probeRunStart.store(Int64(max(start, 0)))
        probeEnd.store(Int64(start))
        probeRun.store(probeRun.load() + 1)
    }

    /// The last ``probeLength`` frames the player played, their first source frame and the run
    /// they belong to, or nil when too little was recorded or the player moved on mid-copy. Any
    /// thread but the audio thread.
    public func readProbe() -> (start: Int, samples: [Float], run: Int64)? {
        // Read the run first: a jump after it shows as a changed run below.
        let run = probeRun.load()
        let runStart = Int(probeRunStart.load())
        let end = Int(probeEnd.load())
        // Only one unbroken run: older slots hold frames from before a seek.
        guard run > 0, end - runStart >= probeLength else { return nil }
        let start = end - probeLength
        var samples = [Float](repeating: 0, count: probeLength)
        for index in 0..<probeLength { samples[index] = probe[(start + index) & probeMask] }
        // Overwritten while copying (the player ran on more than a quarter of the ring, or
        // jumped): no use.
        let after = Int(probeEnd.load())
        guard probeRun.load() == run, after >= end, after - end < probeLength / 4 else { return nil }
        // The part written over during the copy is the oldest; drop it.
        let spoiled = after - end
        return (start + spoiled, Array(samples[spoiled...]), run)
    }

    @inline(__always)
    static func quantize(_ value: Float) -> Int16 {
        guard value.isFinite else { return 0 }
        return Int16((min(max(value, -1), 1) * 32_767).rounded())
    }
}

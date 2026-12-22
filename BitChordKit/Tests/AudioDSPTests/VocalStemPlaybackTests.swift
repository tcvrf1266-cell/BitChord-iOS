import XCTest
@testable import AudioDSP

/// The karaoke slider's "Rapido" engine on the audio thread: the separated voice (``VocalStemBuffer``)
/// read by source frame inside ``VocalReducer``, with the instant estimate as the fallback.
final class VocalStemPlaybackTests: XCTestCase {

    private let sampleRate = 44_100.0
    private let frames = 88_200
    private let block = 512

    /// A voice that is NOT centred (1 kHz, left only: the instant estimate can't take it out
    /// cleanly) plus an anti-phase 3 kHz band.
    private func voice(_ frame: Int) -> Float {
        Float(0.4 * sin(2 * .pi * 1_000 * Double(frame) / sampleRate))
    }

    private func band(_ frame: Int) -> Float {
        Float(0.3 * sin(2 * .pi * 3_000 * Double(frame) / sampleRate))
    }

    private func song() -> [Float] {
        var samples = [Float](repeating: 0, count: frames * 2)
        for frame in 0..<frames {
            samples[frame * 2] = voice(frame) + band(frame)
            samples[frame * 2 + 1] = -band(frame)
        }
        return samples
    }

    /// The separated voice, exactly: left = the voice, right = nothing.
    private func stem(upTo end: Int? = nil, sampleRate: Double? = nil) -> VocalStemBuffer {
        let buffer = VocalStemBuffer(sampleRate: sampleRate ?? self.sampleRate, frameCount: frames)
        let count = end ?? frames
        buffer.store(from: 0, left: (0..<count).map(voice), right: [Float](repeating: 0, count: count))
        // In step with the first run of playback the buffer sees.
        buffer.confirm(offset: 0, run: 1)
        return buffer
    }

    /// Runs `reducer` over the song in blocks, each tagged with a source position `step` × its
    /// index apart (`step` = `block` is normal speed), plus what the player's times are off by.
    private func play(_ reducer: VocalReducer, step: Int? = nil, positioned: Bool = true, off: (Int) -> Int = { _ in 0 }) -> [Float] {
        var output = song()
        output.withUnsafeMutableBufferPointer { buffer in
            var frame = 0
            var index = 0
            while frame < frames {
                let count = min(block, frames - frame)
                let position = Int64(index * (step ?? block) + off(index))
                reducer.process(DSPChannels(interleaved: buffer.baseAddress! + frame * 2, channelCount: 2, frameCount: count),
                                sourceFramePosition: positioned ? position : nil)
                frame += count
                index += 1
            }
        }
        return output
    }

    private func makeReducer(balance: Float, stem: VocalStemBuffer?) -> VocalReducer {
        let reducer = VocalReducer()
        reducer.configure(sampleRate: sampleRate, channelCount: 2)
        reducer.balance = balance
        reducer.setStem(stem)
        return reducer
    }

    private func amplitude(_ samples: [Float], channel: Int, hz: Double, from settle: Double = 0.4) -> Double {
        DSPTestSignals.amplitude(of: samples, channel: channel, channelCount: 2, hz: hz,
                                 sampleRate: sampleRate, settleFrames: Int(sampleRate * settle))
    }

    // MARK: The buffer

    func testTheBufferPublishesWholeChunksOnly() {
        let buffer = VocalStemBuffer(sampleRate: 1_000, frameCount: 2_500)
        XCTAssertEqual(buffer.chunkCount, 3)
        XCTAssertFalse(buffer.covers(0, count: 1))
        // 1.5 s from 0: the first chunk only; the half chunk waits for the rest.
        XCTAssertEqual(buffer.store(from: 0, left: [Float](repeating: 0.5, count: 1_500), right: [Float](repeating: -0.25, count: 1_500)), 1)
        XCTAssertTrue(buffer.covers(0, count: 1_000))
        XCTAssertFalse(buffer.covers(500, count: 600))
        XCTAssertEqual(buffer.firstGap(from: 0), 1_000)
        XCTAssertEqual(buffer.firstGap(from: 1_700), 1_000)
        XCTAssertEqual(buffer.readyEnd(from: 300), 1_000)
        XCTAssertEqual(buffer.readyEnd(from: 1_300), 1_300, "not in yet")
        // The last chunk is short (the song's end) and is published whole once reached.
        XCTAssertEqual(buffer.store(from: 1_000, left: [Float](repeating: 0.1, count: 1_500), right: [Float](repeating: 0.1, count: 1_500)), 2)
        XCTAssertTrue(buffer.covers(0, count: 2_500))
        XCTAssertFalse(buffer.covers(2_000, count: 501), "past the song's end")
        XCTAssertEqual(buffer.secondsReady, 2.5, accuracy: 1e-9)
        XCTAssertNil(buffer.firstGap(from: 0))
        XCTAssertEqual(buffer.readyEnd(from: 1_200), 2_500)
        let sample = buffer.sample(at: 10)
        XCTAssertEqual(sample.left, 0.5, accuracy: 1e-4)
        XCTAssertEqual(sample.right, -0.25, accuracy: 1e-4)
        // Published chunks are not written again.
        XCTAssertEqual(buffer.store(from: 0, left: [Float](repeating: 0.9, count: 1_000), right: [Float](repeating: 0.9, count: 1_000)), 0)
        XCTAssertEqual(buffer.sample(at: 10).left, 0.5, accuracy: 1e-4)
    }

    func testQuantizingClampsAndRefusesNonFiniteValues() {
        XCTAssertEqual(VocalStemBuffer.quantize(2), 32_767)
        XCTAssertEqual(VocalStemBuffer.quantize(-2), -32_767)
        XCTAssertEqual(VocalStemBuffer.quantize(.nan), 0)
        XCTAssertEqual(VocalStemBuffer.quantize(.infinity), 0)
    }

    // MARK: Playback

    func testWithAStemTheBottomTakesOutEvenAVoiceThatIsNotCentred() {
        let before = amplitude(song(), channel: 0, hz: 1_000)
        let instant = amplitude(play(makeReducer(balance: -1, stem: nil)), channel: 0, hz: 1_000)
        let rapido = makeReducer(balance: -1, stem: stem())
        let output = play(rapido)
        let after = amplitude(output, channel: 0, hz: 1_000)
        XCTAssertEqual(rapido.stemFallback, .none)
        XCTAssertGreaterThan(instant, before * 0.3, "the mid/side estimate can't find a voice panned left")
        XCTAssertLessThan(after, before * 0.001, "the separated voice is taken out to nothing")
        XCTAssertEqual(amplitude(output, channel: 1, hz: 3_000), 0.3, accuracy: 0.003, "the band stays as it was")
    }

    func testWithAStemTheTopLeavesOnlyTheVoice() {
        let output = play(makeReducer(balance: 1, stem: stem()))
        XCTAssertEqual(amplitude(output, channel: 0, hz: 1_000), 0.4, accuracy: 0.004)
        XCTAssertLessThan(amplitude(output, channel: 0, hz: 3_000), 0.001)
        XCTAssertLessThan(amplitude(output, channel: 1, hz: 3_000), 0.001)
    }

    func testWhereTheStemIsNotReadyTheInstantEngineCarriesOn() {
        // Ready for the first second only.
        let partial = makeReducer(balance: -1, stem: stem(upTo: frames / 2))
        let output = play(partial)
        let instant = play(makeReducer(balance: -1, stem: nil))
        XCTAssertEqual(partial.stemFallback, .notReady)
        // From 1.1 s (the crossing ends before 1 s) both engines are the estimate, sample for sample.
        let tail = Int(sampleRate * 1.1) * 2
        XCTAssertEqual(Array(output[tail...]), Array(instant[tail...]))
        // Before it (and before the crossing back, which starts ~50 ms ahead of 1 s), the stem did its job.
        XCTAssertLessThan(DSPTestSignals.amplitude(of: Array(output[..<(Int(sampleRate * 0.9) * 2)]), channel: 0, channelCount: 2, hz: 1_000,
                                                   sampleRate: sampleRate, settleFrames: Int(sampleRate * 0.4)),
                          0.001)
        let counts = partial.takeEngineFrames()
        XCTAssertGreaterThan(counts.stem, 0)
        XCTAssertGreaterThan(counts.estimate, 0)
        XCTAssertEqual(partial.takeEngineFrames().stem, 0, "taking the counts resets them")
    }

    func testTheCrossingBetweenEnginesHasNoJump() {
        let output = play(makeReducer(balance: -1, stem: stem(upTo: frames / 2)))
        // Biggest sample-to-sample step on the left: a hard switch would jump by the voice's level.
        var largest: Float = 0
        for frame in 1..<frames {
            largest = max(largest, abs(output[frame * 2] - output[(frame - 1) * 2]))
        }
        // The band alone moves by at most 2π·3000/44100·0.3 ≈ 0.13 a sample, the voice by 0.057.
        XCTAssertLessThan(largest, 0.2)
    }

    func testAnotherSpeedFallsBackRatherThanDrift() {
        let fast = makeReducer(balance: -1, stem: stem())
        let output = play(fast, step: block * 5 / 4)
        XCTAssertEqual(fast.stemFallback, .timing)
        // Two blocks tell another speed from a time that moved once; from then on it is the estimate.
        let settled = Int(sampleRate * 0.1) * 2
        XCTAssertEqual(Array(output[settled...]), Array(play(makeReducer(balance: -1, stem: nil))[settled...]))
        let unknown = makeReducer(balance: -1, stem: stem())
        _ = play(unknown, positioned: false)
        XCTAssertEqual(unknown.stemFallback, .timing)
    }

    func testAStemAtAnotherSampleRateIsNotUsed() {
        let other = makeReducer(balance: -1, stem: stem(sampleRate: 48_000))
        XCTAssertEqual(play(other), play(makeReducer(balance: -1, stem: nil)))
        XCTAssertEqual(other.stemFallback, .sampleRate)
    }

    func testAtTheCentreTheSongPassesUntouchedEvenWithAStem() {
        let reducer = makeReducer(balance: 0, stem: stem())
        XCTAssertEqual(play(reducer), song())
        XCTAssertFalse(reducer.isActive)
    }

    func testANewItemDetachesTheStemUntilTheNextHandOver() {
        let made = stem()
        let reducer = makeReducer(balance: -1, stem: made)
        reducer.detachStem()
        XCTAssertTrue(reducer.isStemDetached)
        XCTAssertEqual(play(reducer), play(makeReducer(balance: -1, stem: nil)))
        XCTAssertEqual(reducer.stemFallback, .noStem)
        reducer.setStem(made)
        XCTAssertFalse(reducer.isStemDetached)
        _ = play(reducer)
        XCTAssertEqual(reducer.stemFallback, .none)
    }

    func testAReplacedStemIsLetGoOnlyOnceTheAudioThreadMovedPastIt() {
        let reducer = makeReducer(balance: -1, stem: nil)
        weak var first: VocalStemBuffer?
        do {
            let made = stem()
            first = made
            reducer.setStem(made)
        }
        reducer.acknowledgeStemForTesting()
        reducer.setStem(stem())
        XCTAssertNotNil(first, "still held: no block has run since it was replaced")
        XCTAssertEqual(reducer.retiredStemCount, 1)
        _ = play(reducer)
        reducer.releaseRetiredStems()
        XCTAssertEqual(reducer.retiredStemCount, 0)
        XCTAssertNil(first, "freed here, on the caller's thread")
        reducer.setStem(nil)
        XCTAssertNil(reducer.stem)
    }

    // MARK: In step with the player

    func testAVoiceNotYetCheckedAgainstThePlayerIsNotPlayed() {
        let unchecked = stem()
        unchecked.unalign()
        let reducer = makeReducer(balance: -1, stem: unchecked)
        XCTAssertEqual(play(reducer), play(makeReducer(balance: -1, stem: nil)), "the instant engine plays, sample for sample")
        XCTAssertEqual(reducer.stemFallback, .aligning)
    }

    func testTheOffsetLinesTheVoiceUpWithWhatThePlayerPlays() {
        // The separation's timeline runs 300 frames (6.8 ms) after the player's.
        let lag = 300
        func lagged(offset: Int) -> VocalStemBuffer {
            let buffer = VocalStemBuffer(sampleRate: sampleRate, frameCount: frames + lag)
            let count = frames + lag
            buffer.store(from: 0, left: (0..<count).map { $0 >= lag ? voice($0 - lag) : 0 }, right: [Float](repeating: 0, count: count))
            buffer.confirm(offset: offset, run: 1)
            return buffer
        }
        let before = amplitude(song(), channel: 0, hz: 1_000)
        let inStep = amplitude(play(makeReducer(balance: -1, stem: lagged(offset: lag))), channel: 0, hz: 1_000)
        let outOfStep = amplitude(play(makeReducer(balance: -1, stem: lagged(offset: 0))), channel: 0, hz: 1_000)
        XCTAssertLessThan(inStep, before * 0.001, "in step, the voice is taken out")
        XCTAssertGreaterThan(outOfStep, before * 0.5, "out of step, it is heard twice: why the voice waits for the check")
    }

    func testTheVocalsStageRecordsWhatThePlayerPlayedForTheCheck() {
        let made = stem()
        XCTAssertNil(made.readProbe(), "nothing played yet")
        _ = play(makeReducer(balance: -1, stem: made))
        guard let probe = made.readProbe() else { return XCTFail("no probe") }
        XCTAssertEqual(probe.samples.count, made.probeLength)
        XCTAssertEqual(probe.start, frames - made.probeLength)
        let input = song()
        for index in Swift.stride(from: 0, to: probe.samples.count, by: 997) {
            let frame = probe.start + index
            XCTAssertEqual(probe.samples[index], (input[frame * 2] + input[frame * 2 + 1]) * 0.5, accuracy: 1e-6)
        }
    }

    func testTheProbeKeepsOnlyTheRunSinceTheLastJump() {
        let buffer = VocalStemBuffer(sampleRate: sampleRate, frameCount: frames)
        func record(from start: Int, count: Int) {
            var at = start
            while at < start + count {
                let length = min(block, start + count - at)
                for frame in at..<(at + length) { buffer.recordProbe(Float(frame), at: frame) }
                buffer.finishProbe(from: at, to: at + length)
                at += length
            }
        }
        record(from: 0, count: buffer.probeLength + 1_000)
        XCTAssertEqual(buffer.readProbe()?.start, 1_000)
        // A seek: until a whole probe's length has played from there, the old frames are no use.
        record(from: 40_000, count: 5_000)
        XCTAssertNil(buffer.readProbe())
        record(from: 45_000, count: buffer.probeLength)
        let probe = buffer.readProbe()
        XCTAssertEqual(probe?.start, 45_000)
        XCTAssertEqual(probe?.samples.first, Float(probe?.start ?? -1))
        XCTAssertEqual(probe?.samples.last, Float((probe?.start ?? 0) + buffer.probeLength - 1))
    }

    /// An iPhone's times for a 96 kHz FLAC wander by tens of milliseconds while the audio runs on
    /// (log of 1.11.142). The voice has to stay under the audio, not under the times.
    func testTimesThatWanderDoNotMoveTheVoice() {
        // Up to ±60 ms, a step every few blocks, as a sawtooth.
        let wander: (Int) -> Int = { index in index < 8 ? 0 : 2_600 - ((index / 6) * 397) % 5_200 }
        let made = stem()
        let reducer = makeReducer(balance: -1, stem: made)
        let output = play(reducer, off: wander)
        XCTAssertEqual(output, play(makeReducer(balance: -1, stem: stem())), "sample for sample as with steady times")
        XCTAssertTrue(made.isAligned)
        XCTAssertLessThan(amplitude(output, channel: 0, hz: 1_000), 0.001)
        let wandered = reducer.takeTimeWander()
        XCTAssertGreaterThan(wandered.steps, 10)
        XCTAssertGreaterThan(wandered.frames, 2_000)
        XCTAssertEqual(reducer.takeTimeWander().steps, 0)
        // And what is measured is one unbroken run.
        XCTAssertEqual(made.readProbe()?.run, 1)
    }

    /// With the tap put in mid-song the player's time moves once by 16,384 frames at 96 kHz
    /// (171 ms) and the audio carries on: not a seek, so what was measured still holds.
    func testATimeThatMovesOnceByATapsLengthIsNotASeek() {
        let made = stem()
        let reducer = makeReducer(balance: -1, stem: made)
        let moved = Int(0.171 * sampleRate)
        let output = play(reducer, off: { $0 < 5 ? 0 : moved })
        XCTAssertEqual(output, play(makeReducer(balance: -1, stem: stem())))
        XCTAssertTrue(made.isAligned)
        XCTAssertEqual(made.readProbe()?.run, 1)
        XCTAssertEqual(made.timeSteps, 1, "the job looks at the alignment again")
    }

    /// The player opens every start and seek with silence that ends within a block: the check
    /// begins where the song does.
    func testTheSilenceARunOpensWithIsNotMeasured() {
        let buffer = VocalStemBuffer(sampleRate: sampleRate, frameCount: frames)
        func record(from start: Int, to end: Int, _ value: (Int) -> Float) {
            for frame in start..<end { buffer.recordProbe(value(frame), at: frame) }
            buffer.finishProbe(from: start, to: end)
        }
        // A silent block, then one the song sets in 700 frames into.
        let first = 3_700
        record(from: 1_000, to: 3_000) { _ in 0 }
        record(from: 3_000, to: first + buffer.probeLength - 1) { $0 < first ? 0 : 0.5 }
        XCTAssertNil(buffer.readProbe(), "the silence doesn't count")
        record(from: first + buffer.probeLength - 1, to: first + buffer.probeLength) { _ in 0 }
        let probe = buffer.readProbe()
        XCTAssertEqual(probe?.start, first)
        XCTAssertEqual(probe?.run, 1)
        XCTAssertEqual(probe?.samples.first, 0.5)
        XCTAssertEqual(probe?.samples.last, 0, "a pause within the music does")
    }

    /// After a seek the player's times are off by another amount: the voice waits to be measured
    /// again, and then plays.
    func testASeekAsksForANewCheck() {
        let made = stem()
        let reducer = makeReducer(balance: -1, stem: made)
        let seek = (frames / block) / 2
        _ = play(reducer, off: { $0 < seek ? 0 : -20_000 })
        XCTAssertFalse(made.isAligned)
        XCTAssertEqual(reducer.stemFallback, .aligning)
        guard let probe = made.readProbe() else { return XCTFail("no probe") }
        XCTAssertEqual(probe.run, 2)
        made.confirm(offset: 0, run: 1)
        XCTAssertFalse(made.isAligned, "a check of the stretch before the seek says nothing about this one")
        made.confirm(offset: 0, run: probe.run)
        XCTAssertTrue(made.isAligned)
    }

    /// The check goes on with the slider at the centre, so the voice is ready when it moves.
    func testTheCheckNeedsNoSliderOffCentre() {
        let made = stem()
        XCTAssertEqual(play(makeReducer(balance: 0, stem: made)), song())
        XCTAssertEqual(made.readProbe()?.samples.count, made.probeLength)
    }

    /// A song that starts a moment before its first frame is measured like any other.
    func testARunFromBeforeTheSongsStartIsMeasured() {
        let made = stem()
        _ = play(makeReducer(balance: -1, stem: made), off: { _ in -1_000 })
        XCTAssertNotNil(made.readProbe())
    }

    // MARK: Hi-res

    func testHiResVoicesAreStoredAtUpTo48kHz() {
        XCTAssertEqual(VocalStemBuffer.factor(for: 44_100), 1)
        XCTAssertEqual(VocalStemBuffer.factor(for: 48_000), 1)
        XCTAssertEqual(VocalStemBuffer.factor(for: 88_200), 2)
        XCTAssertEqual(VocalStemBuffer.factor(for: 96_000), 2)
        XCTAssertEqual(VocalStemBuffer.factor(for: 176_400), 4)
        XCTAssertEqual(VocalStemBuffer.factor(for: 192_000), 4)
        let hiRes = VocalStemBuffer(sampleRate: 192_000, frameCount: 192_000 * 240)
        XCTAssertEqual(hiRes.storageRate, 48_000)
        XCTAssertLessThan(Double(hiRes.byteSize) / 1_000_000, 50, "a 4-minute 192 kHz song: under 50 MB")
    }

    func testAHiResVoiceReadsBackSmoothlyEvenAcrossAChunkEdge() {
        let rate = 192_000.0
        let buffer = VocalStemBuffer(sampleRate: rate, frameCount: Int(rate) * 2)
        XCTAssertEqual(buffer.factor, 4)
        func tone(_ frame: Double) -> Float { Float(0.5 * sin(2 * .pi * 1_000 * frame / rate)) }
        let count = Int(buffer.storageRate) * 2
        let left = (0..<count).map { tone(Double($0 * 4)) }
        XCTAssertEqual(buffer.store(from: 0, left: left, right: left.map { -$0 }), 2)
        var worst: Float = 0
        // (The song's very last stored sample has nothing after it to lean towards: not checked.)
        for frame in Array(Swift.stride(from: 0, to: Int(rate) * 2 - 8, by: 7)) + Array((Int(rate) - 8)...(Int(rate) + 8)) {
            let sample = buffer.sample(at: frame)
            worst = max(worst, abs(sample.left - tone(Double(frame))), abs(sample.right + tone(Double(frame))))
        }
        XCTAssertLessThan(worst, 0.005)
    }
}

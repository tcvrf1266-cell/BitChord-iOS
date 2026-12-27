import XCTest
@testable import BitChord

/// The karaoke job's reads have to start at the frame they say, or the voice separated from them
/// lies beside the song's own.
final class KaraokeSongReaderTests: XCTestCase {
    private let rate = 8_000.0
    private let frameLength = 1_152

    /// A song in which every moment is found in one place only.
    private func makeSong(seconds: Int) -> [Float] {
        var state: UInt32 = 0x2545_F491
        return (0..<seconds * Int(rate)).map { _ in
            state ^= state << 13
            state ^= state >> 17
            state ^= state << 5
            return (Float(state >> 16) / 32_768 - 1) * 0.5
        }
    }

    /// How a file is read: `start` is where the read is asked to begin, the result where it really does.
    private func file(_ song: [Float], startsAt real: @escaping @Sendable (Int) -> Int) -> KaraokeSongReader.RawRead {
        let rate = self.rate
        return { start, end, keepFrom in
            let dropped = keepFrom - start
            let first = real(start) + dropped
            let last = min(first + end - keepFrom, song.count)
            guard first >= 0, last > first else { return nil }
            let samples = Array(song[first..<last])
            return DecodedAudio(left: samples, right: samples, sampleRate: rate, firstFrame: keepFrom)
        }
    }

    private func check(_ reader: KaraokeSongReader, against song: [Float], file: StaticString = #filePath, line: UInt = #line) {
        for seconds in [0, 3.21, 17.5, 41.037] {
            let read = reader.decode(from: seconds, to: seconds + 0.5)
            let first = Int((seconds * rate).rounded())
            XCTAssertEqual(read?.firstFrame, first, file: file, line: line)
            XCTAssertEqual(read?.left, Array(song[first..<(first + 4_000)]), "from \(seconds) s", file: file, line: line)
        }
    }

    /// What an iPhone does with a raw FLAC (log of 1.11.166): the audio comes from the start of the
    /// FLAC frame, under the time asked for.
    func testAFileReadOnlyAtItsFramesIsReadAtThem() {
        let song = makeSong(seconds: 60), length = frameLength
        let raw = file(song) { $0 / length * length }
        let trial = KaraokeSongReader.chooseMethod(sampleRate: rate, frameLength: length, playable: 60, raw: raw)
        XCTAssertEqual(trial.method, .atFrames(of: length))
        // The log tells what the other way would have got.
        XCTAssertTrue(trial.note.contains("anywhere -384 and -960 frames off"), trial.note)
        check(KaraokeSongReader(sampleRate: rate, method: trial.method, raw: raw), against: song)
    }

    func testAFileReadExactlyAnywhereNeedsNothing() {
        let song = makeSong(seconds: 60)
        let raw = file(song) { $0 }
        let trial = KaraokeSongReader.chooseMethod(sampleRate: rate, frameLength: nil, playable: 60, raw: raw)
        XCTAssertEqual(trial.method, .anywhere)
        check(KaraokeSongReader(sampleRate: rate, method: trial.method, raw: raw), against: song)
    }

    /// Anything else that is off is read from its beginning, which is always right.
    func testAFileThatIsNeverWhereItSaysIsReadFromTheTop() {
        let song = makeSong(seconds: 60)
        let raw = file(song) { $0 == 0 ? 0 : $0 + 700 }
        for length in [nil, frameLength] {
            let trial = KaraokeSongReader.chooseMethod(sampleRate: rate, frameLength: length, playable: 60, raw: raw)
            XCTAssertEqual(trial.method, .fromTheTop, trial.note)
            check(KaraokeSongReader(sampleRate: rate, method: trial.method, raw: raw), against: song)
        }
    }

    /// A song silent at the first place is tried at the second; one silent at both can't be told.
    func testSilenceTellsNothing() {
        let length = frameLength
        var song = makeSong(seconds: 100)
        for index in 0..<Int(30 * rate) { song[index] = 0 }
        let raw = file(song) { $0 / length * length }
        XCTAssertEqual(KaraokeSongReader.chooseMethod(sampleRate: rate, frameLength: length, playable: 100, raw: raw).method, .atFrames(of: length))
        let silent = file([Float](repeating: 0, count: song.count)) { $0 }
        XCTAssertEqual(KaraokeSongReader.chooseMethod(sampleRate: rate, frameLength: length, playable: 100, raw: silent).method, .fromTheTop)
    }

    func testTheFrameLengthComesFromTheHeader() {
        let start = Array("fLaC".utf8) + [0x00, 0, 0, 34]
        XCTAssertEqual(KaraokeSongReader.flacFrameLength(header: start + [0x12, 0x00, 0x12, 0x00]), 4_608)
        XCTAssertEqual(KaraokeSongReader.flacFrameLength(header: Array("fLaC".utf8) + [0x80, 0, 0, 34, 0x10, 0x00, 0x10, 0x00]), 4_096)
        XCTAssertNil(KaraokeSongReader.flacFrameLength(header: start + [0x02, 0x40, 0x12, 0x00]), "frames of different lengths")
        XCTAssertNil(KaraokeSongReader.flacFrameLength(header: Array("ID3 and more".utf8)))
        XCTAssertNil(KaraokeSongReader.flacFrameLength(header: []))
    }
}

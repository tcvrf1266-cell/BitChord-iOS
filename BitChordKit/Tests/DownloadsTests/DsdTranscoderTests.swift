import AVFoundation
import XCTest
@testable import Downloads

/// DSD import: the containers read as Android reads them, and a modulated sine coming out of the
/// decimator as the sine.
final class DsdTranscoderTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appending(path: "dsd-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    /// `seconds` of a 1 kHz sine at `amplitude` through a first-order sigma-delta modulator at
    /// DSD64, one array of bits per channel.
    private func modulated(seconds: Double, amplitude: Double, channels: Int) -> [[Bool]] {
        let rate = 2_822_400.0
        let count = Int(seconds * rate)
        return (0..<channels).map { _ in
            var integrator = 0.0
            var output = 1.0
            return (0..<count).map { k in
                let x = amplitude * sin(2 * .pi * 1_000 * Double(k) / rate)
                integrator += x - output
                output = integrator >= 0 ? 1 : -1
                return output > 0
            }
        }
    }

    private func le(_ value: UInt64, _ bytes: Int) -> [UInt8] { (0..<bytes).map { UInt8((value >> (8 * UInt64($0))) & 0xff) } }

    /// A DSF file of `bits`, least significant bit first, with `id3` appended as its metadata.
    private func dsf(_ bits: [[Bool]], id3: [UInt8] = []) -> Data {
        let channels = bits.count
        let samples = bits[0].count
        let bytesPerChannel = (samples + 7) / 8
        let blocks = (bytesPerChannel + 4_095) / 4_096
        var data = [UInt8](repeating: 0, count: blocks * 4_096 * channels)
        for channel in 0..<channels {
            for (k, bit) in bits[channel].enumerated() where bit {
                let byte = k / 8
                data[(byte / 4_096) * 4_096 * channels + channel * 4_096 + byte % 4_096] |= UInt8(1 << (k % 8))
            }
        }
        let dataChunk = 12 + data.count
        let fileSize = 28 + 52 + dataChunk + id3.count
        var file: [UInt8] = Array("DSD ".utf8) + le(28, 8) + le(UInt64(fileSize), 8) + le(id3.isEmpty ? 0 : UInt64(28 + 52 + dataChunk), 8)
        file += Array("fmt ".utf8) + le(52, 8) + le(1, 4) + le(0, 4) + le(UInt64(channels), 4) + le(UInt64(channels), 4)
        file += le(2_822_400, 4) + le(1, 4) + le(UInt64(samples), 8) + le(4_096, 4) + le(0, 4)
        file += Array("data".utf8) + le(UInt64(dataChunk), 8) + data + id3
        return Data(file)
    }

    private func id3(title: String, artist: String) -> [UInt8] {
        func frame(_ id: String, _ text: String) -> [UInt8] {
            let body = [UInt8(3)] + Array(text.utf8)
            let size = body.count
            return Array(id.utf8) + [UInt8(size >> 24 & 0x7f), UInt8(size >> 16 & 0x7f), UInt8(size >> 8 & 0x7f), UInt8(size & 0x7f)] + [0, 0] + body
        }
        let frames = frame("TIT2", title) + frame("TPE1", artist)
        let size = frames.count
        return Array("ID3".utf8) + [4, 0, 0] + [UInt8(size >> 21 & 0x7f), UInt8(size >> 14 & 0x7f), UInt8(size >> 7 & 0x7f), UInt8(size & 0x7f)] + frames
    }

    func testReadsADsfHeaderAndItsTag() throws {
        let url = directory.appending(path: "tone.dsf")
        try dsf(modulated(seconds: 0.1, amplitude: 0.5, channels: 2), id3: id3(title: "Tone", artist: "Synth")).write(to: url)
        let file = try DsdTranscoder.read(url)
        XCTAssertEqual(file.format.container, .dsf)
        XCTAssertEqual(file.format.bitRate, 2_822_400)
        XCTAssertEqual(file.format.channels, 2)
        XCTAssertEqual(file.format.sampleCount, 282_240)
        XCTAssertTrue(file.format.leastSignificantBitFirst)
        XCTAssertEqual(file.format.rateName, "DSD64")
        XCTAssertEqual(file.format.decimation, 16)
        XCTAssertEqual(file.tags.title, "Tone")
        XCTAssertEqual(file.tags.artist, "Synth")
    }

    func testATagSaidToBePastTheEndOfTheFileIsLeftOut() throws {
        let url = directory.appending(path: "hurt.dsf")
        var bytes = dsf(modulated(seconds: 0.1, amplitude: 0.5, channels: 2), id3: id3(title: "Tone", artist: "Synth"))
        bytes.replaceSubrange(20..<28, with: Data(repeating: 0xFF, count: 8))
        try bytes.write(to: url)
        let file = try DsdTranscoder.read(url)
        XCTAssertEqual(file.format.sampleCount, 282_240)
        XCTAssertNil(file.tags.title)
    }

    func testRefusesWhatIsNotDsd() throws {
        let url = directory.appending(path: "fake.dsf")
        try Data("RIFF0000WAVE".utf8).write(to: url)
        XCTAssertThrowsError(try DsdTranscoder.read(url))
    }

    func testDecodesAModulatedSineToTheSineAt176kHz() throws {
        let source = directory.appending(path: "tone.dsf")
        let amplitude = 0.5
        try dsf(modulated(seconds: 0.5, amplitude: amplitude, channels: 2)).write(to: source)
        let file = try DsdTranscoder.read(source)
        let destination = directory.appending(path: "tone.m4a")
        try DsdTranscoder.transcode(file, from: source, to: destination)

        let decoded = try AVAudioFile(forReading: destination)
        XCTAssertEqual(decoded.fileFormat.sampleRate, 176_400)
        XCTAssertEqual(decoded.length, file.format.pcmFrames)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: decoded.processingFormat, frameCapacity: AVAudioFrameCount(decoded.length)))
        try decoded.read(into: buffer)
        let left = UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength))
        // Away from the edges, where the filter runs on half a window.
        let middle = left[8_820..<(left.count - 8_820)]
        let rms = sqrt(middle.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(middle.count))
        XCTAssertEqual(rms, amplitude / 2.0.squareRoot(), accuracy: 0.02)
        XCTAssertLessThanOrEqual(middle.map { abs($0) }.max() ?? 0, Float(amplitude) * 1.05)
    }

    func testTheDecimatorReadsOnlyTheBytesItsFramesNeed() throws {
        let format = DsdFormat(container: .dff, bitRate: 2_822_400, channels: 1, sampleCount: 2_822_400, dataOffset: 0, dataBytes: 352_800)
        let decimator = DsdDecimator(format: format)
        XCTAssertEqual(decimator.groups, 64)
        XCTAssertEqual(decimator.step, 2)
        let (low, high) = decimator.byteRange(frames: 0..<10, total: format.bytesPerChannel)
        XCTAssertEqual(low, 0)
        XCTAssertEqual(high, 9 * 2 + 32)
        let (low2, high2) = decimator.byteRange(frames: 1_000..<1_010, total: format.bytesPerChannel)
        XCTAssertEqual(low2, 1_000 * 2 + 32 - 64)
        XCTAssertEqual(high2, 1_009 * 2 + 32)
    }

    func testTheFilterHasUnityGain() {
        let taps = DsdFilter.coefficients(bitRate: 2_822_400, taps: 512)
        XCTAssertEqual(taps.count, 512)
        XCTAssertEqual(taps.reduce(0, +), 1, accuracy: 1e-12)
        XCTAssertEqual(taps[0], taps[511], accuracy: 1e-15)
    }
}

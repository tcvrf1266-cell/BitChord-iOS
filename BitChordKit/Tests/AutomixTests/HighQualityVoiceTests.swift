import XCTest
@testable import Automix

/// The karaoke slider's downloaded model: its spectrogram both ways, the file it is installed from,
/// and (live only) the model itself.
final class HighQualityVoiceTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = try SyntheticAudio.temporaryDirectory(for: self)
    }

    private func planes(_ samples: [Float], with spectrum: VoiceModelSpectrum) -> (real: [Float], imaginary: [Float]) {
        var real = [Float](repeating: 0, count: VoiceModelSpectrum.planeSize)
        var imaginary = real
        real.withUnsafeMutableBufferPointer { re in
            imaginary.withUnsafeMutableBufferPointer { im in
                spectrum.forward(samples, real: re.baseAddress!, imaginary: im.baseAddress!)
            }
        }
        return (real, imaginary)
    }

    /// Reference values from NumPy: `rfft` of the reflect-padded, unwindowed frames, over 64.
    func testTheSpectrumIsTheOneTheModelWasTrainedOn() throws {
        let spectrum = try XCTUnwrap(VoiceModelSpectrum())
        let samples = (0..<VoiceModelSpectrum.segment).map { index -> Float in
            let time = Double(index) / 44_100
            return Float(0.5 * sin(2 * Double.pi * 440 * time) + 0.25 * sin(2 * Double.pi * 3_000 * time + 1))
        }
        let made = planes(samples, with: spectrum)
        let expected: [(frame: Int, bin: Int, real: Float, imaginary: Float)] = [
            (0, 0, 0.50449, 0), (0, 41, 3.29438, 0), (0, 279, -3.1823, 0),
            (1, 41, -7.25431, 3.92189), (1, 279, 3.75666, 2.05916),
            (100, 0, -0.07872, 0), (100, 41, 13.96611, -6.80463), (100, 279, -5.06287, 3.89842), (100, 2_048, -0.00129, 0),
            (336, 41, 5.45531, 5.26041), (337, 41, -4.13016, -0.2601), (337, 279, 2.02049, 0.9217), (337, 2_048, -0.00225, 0),
        ]
        for value in expected {
            let at = value.bin * VoiceModelSpectrum.frames + value.frame
            XCTAssertEqual(made.real[at], value.real, accuracy: 0.002, "real, frame \(value.frame) bin \(value.bin)")
            XCTAssertEqual(made.imaginary[at], value.imaginary, accuracy: 0.002, "imaginary, frame \(value.frame) bin \(value.bin)")
        }
    }

    func testTheSpectrumGivesTheSoundBack() throws {
        let spectrum = try XCTUnwrap(VoiceModelSpectrum())
        for count in [VoiceModelSpectrum.segment, 100_000] {
            // In steps: as one expression it was more than Xcode 26.6 would type-check.
            let samples: [Float] = (0..<count).map { index in
                let time = Double(index)
                let low = sin(time * 0.031) * 0.4, high = sin(time * 0.7) * 0.1
                return Float(low + high)
            }
            let made = planes(samples, with: spectrum)
            let back = spectrum.inverse(real: made.real, imaginary: made.imaginary, count: count)
            XCTAssertEqual(back.count, count)
            let worst = zip(samples, back).map { abs($0 - $1) }.max() ?? 1
            XCTAssertLessThan(worst, 1e-4)
        }
    }

    func testOnlyTheKnownFileIsInstalled() throws {
        let folder = directory.appending(path: "model")
        XCTAssertNil(KaraokeVoiceModel.installedURL(in: folder))

        // The right size with other contents: refused, and nothing is left behind.
        let fake = directory.appending(path: "download")
        try Data(count: KaraokeVoiceModel.byteCount).write(to: fake)
        XCTAssertThrowsError(try KaraokeVoiceModel.install(fake, in: folder))
        XCTAssertNil(KaraokeVoiceModel.installedURL(in: folder))

        try Data("abc".utf8).write(to: fake)
        XCTAssertTrue(KaraokeVoiceModel.isTheModel(fake, byteCount: 3, digest: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"))
        XCTAssertFalse(KaraokeVoiceModel.isTheModel(fake, byteCount: 4, digest: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"))

        try KaraokeVoiceModel.delete(in: folder)
        try KaraokeVoiceModel.delete(in: folder)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    func testTheWindowsFitTheModels() {
        for separator in [KaraokeSeparator(), KaraokeSeparator(highQualityModel: directory.appending(path: "none"))] {
            let plan = separator.plan
            XCTAssertLessThan(plan.leadIn + plan.window + plan.leadOut, separator.maximumSeconds)
            XCTAssertEqual(plan.window, plan.window.rounded(), "the voice is stored in whole seconds")
        }
    }

    /// The real file from its real address: downloads, installs, and takes a sung line out of drums
    /// and bass. Skipped unless `BITCHORD_LIVE_TESTS=1`.
    func testLiveTheDownloadedModelSeparatesAVoice() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["BITCHORD_LIVE_TESTS"] == "1", "live tests need BITCHORD_LIVE_TESTS=1")
        // The model in a debug build on a CI Mac: over a minute, and correctness is what is tested.
        executionTimeAllowance = 240
        let (download, response) = try await URLSession.shared.download(from: KaraokeVoiceModel.remoteURL)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        try KaraokeVoiceModel.install(download, in: directory)
        let separator = KaraokeSeparator(highQualityModel: try XCTUnwrap(KaraokeVoiceModel.installedURL(in: directory)))
        defer { separator.release() }
        try XCTSkipUnless(separator.isConfigured, "no model runtime in this build")

        for rate in [44_100.0, 96_000.0] {
            let (voice, mix) = Self.sungLine(seconds: 7.75, rate: rate)
            // The second time on one thread, as the job does once it is ahead: the model opens anew.
            separator.threads = rate > 44_100 ? 1 : 2
            let started = Date()
            let made = try XCTUnwrap(separator.voice(left: mix, right: mix, sampleRate: rate))
            XCTAssertEqual(made.left.count, mix.count)
            var signal = 0.0
            var error = 0.0
            for index in 0..<voice.count {
                signal += Double(voice[index] * voice[index])
                error += Double((made.left[index] - voice[index]) * (made.left[index] - voice[index]))
            }
            let sdr = 10 * log10(signal / max(error, 1e-12))
            // The same line through the same model in Python: 27.8 dB.
            XCTAssertGreaterThan(sdr, 20, "at \(rate) Hz, in \(Date().timeIntervalSince(started)) s")
            print("HIGH QUALITY VOICE at \(rate) Hz: \(sdr) dB in \(Date().timeIntervalSince(started)) s, \(Self.footprint() / 1_048_576) MB after")
        }

        // The model stays open for a whole song, so what it needs to run has to come back after
        // every window: about 1,600 MB stayed taken without that.
        let open = Self.footprint()
        separator.release()
        let released = Self.footprint()
        XCTAssertLessThan(Int64(open) - Int64(released), 500 * 1_048_576, "\(open / 1_048_576) MB open, \(released / 1_048_576) MB released")
    }

    private static func footprint() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? info.phys_footprint : 0
    }

    /// Five notes of an "a"-like vowel with vibrato, over noise hits and a 55 Hz bass.
    private static func sungLine(seconds: Double, rate: Double) -> (voice: [Float], mix: [Float]) {
        let count = Int(seconds * rate)
        var voice = [Float](repeating: 0, count: count)
        var mix = voice
        var phase = 0.0
        var state: UInt32 = 0x2545_F491
        func weight(_ frequency: Double) -> Double {
            let first: Double = exp(-pow((frequency - 700) / 250, 2))
            let second: Double = 0.6 * exp(-pow((frequency - 1_200) / 300, 2))
            let third: Double = 0.3 * exp(-pow((frequency - 2_600) / 400, 2))
            return first + second + third
        }
        for index in 0..<count {
            let time = Double(index) / rate
            let inNote = time.truncatingRemainder(dividingBy: 0.5)
            let note = 220 * pow(2, Double(Int(time / 0.5) % 5) * 2 / 12)
            phase += 2 * Double.pi * note * (1 + 0.01 * sin(2 * Double.pi * 5.5 * time)) / rate
            var sung = 0.0
            for harmonic in 1..<16 { sung += weight(Double(harmonic) * note) * sin(Double(harmonic) * phase) }
            sung *= 0.12 * min(1, inNote / 0.03, (0.5 - inNote) / 0.05)
            state ^= state << 13
            state ^= state >> 17
            state ^= state << 5
            let noise: Double = Double(state >> 16) / 32_768 - 1
            let hit: Double = 0.3 * noise * exp(-inNote / 0.03)
            let bass: Double = 0.2 * sin(2 * Double.pi * 55 * time)
            voice[index] = Float(sung)
            mix[index] = Float(sung + hit + bass)
        }
        return (voice, mix)
    }
}

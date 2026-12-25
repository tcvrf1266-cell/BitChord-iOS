import AVFoundation
import XCTest
@testable import AudioCache

/// A FLAC on disk shown as FLAC in MP4: the same sound, exactly timed, without reading it through.
final class FLACFrameListTests: XCTestCase {
    private func flac(seconds: Double, sampleRate: Double = 44_100) throws -> Data {
        let url = try makeTemporaryDirectory().appending(path: "tone.flac")
        try writeTone(to: url, seconds: seconds, sampleRate: sampleRate)
        return try Data(contentsOf: url)
    }

    private func list(_ data: Data, piece: Int = 1 << 20) async throws -> FLACFrameList? {
        try await FLACFrameList.read(length: Int64(data.count), piece: piece) { offset, most in
            data.subdata(in: Int(offset)..<min(data.count, Int(offset) + most))
        }
    }

    func testEveryFrameIsListedHoweverTheFileIsRead() async throws {
        let data = try flac(seconds: 7.3)
        let found = try await list(data)
        let whole = try XCTUnwrap(found)
        XCTAssertEqual(whole.info.sampleRate, 44_100)
        XCTAssertEqual(whole.info.channels, 2)
        XCTAssertEqual(whole.samples, UInt64(7.3 * 44_100))
        XCTAssertEqual(whole.start + whole.sizes.reduce(0) { $0 + Int64($1) }, Int64(data.count))
        for piece in [97, 5_000] {
            let same = try await list(data, piece: piece)
            XCTAssertEqual(same, whole, "read \(piece) bytes at a time")
        }
    }

    func testAFileThatIsNotWholeOrNotAFLACIsLeftAlone() async throws {
        let data = try flac(seconds: 3)
        var hurt = data
        hurt.replaceSubrange((data.count / 2)..<(data.count / 2 + 20_000), with: Data(count: 20_000))
        var tagged = data
        tagged.append(Data("TAG".utf8) + Data(count: 125))
        for (name, file) in [("cut short", data.dropLast(500)), ("with a hole", hurt), ("with a tag after it", tagged), ("something else", Data(count: 4_000))] {
            let found = try await list(Data(file))
            XCTAssertNil(found, name)
        }
    }

    /// Bit for bit, from the top and from the middle, at the rates music comes in.
    func testItSoundsTheSame() async throws {
        for rate in [44_100.0, 96_000, 192_000] {
            let data = try flac(seconds: 12, sampleRate: rate)
            let found = try await list(data)
            let view = try XCTUnwrap(found?.view(fileLength: Int64(data.count)))
            let folder = try makeTemporaryDirectory()
            let plain = folder.appending(path: "plain.flac"), listed = folder.appending(path: "listed.m4a")
            try data.write(to: plain)
            try (view.header + data.dropFirst(Int(view.bodyStart))).write(to: listed)
            for from in [0.0, 7.7] {
                let expected = try await sound(of: plain, from: from), got = try await sound(of: listed, from: from)
                XCTAssertEqual(got.start, expected.start, accuracy: 0.000_01, "\(rate) from \(from)")
                XCTAssertTrue(got.pcm == expected.pcm, "\(rate) from \(from): \(got.pcm.count) and \(expected.pcm.count) bytes")
            }
        }
    }

    func testACachedFLACOpensExactlyTimedOnceItIsWhole() async throws {
        let data = try flac(seconds: 20)
        let source = MemoryAudioSource(data, mimeType: "audio/flac", rangeBytes: 16 * 1_024)
        let cache = try makeCache()
        let key = AudioCacheKey.source("addon", track: "listed")
        let plain = cache.makeAsset(for: key, source: source)
        _ = try await readThroughCache(cache, key: key, source: source, range: 0..<20_000)
        let early = await AudioStreamCache.framesListed(plain)
        XCTAssertNil(early, "not all here yet")

        await assertCachesCompletely(cache, key, source: source)
        let found = await AudioStreamCache.framesListed(plain)
        let listed = try XCTUnwrap(found)
        let exact = try await listed.load(.providesPreciseDurationAndTiming)
        XCTAssertTrue(exact)
        let duration = try await listed.load(.duration).seconds
        XCTAssertEqual(duration, 20, accuracy: 0.001)
        let track = try await listed.loadTracks(withMediaType: .audio).first
        let format = try await XCTUnwrap(track).load(.formatDescriptions).first?.audioStreamBasicDescription
        XCTAssertEqual(format?.mFormatID, kAudioFormatFLAC, "still lossless to everything that asks")
        XCTAssertEqual(format?.mSampleRate, 44_100)
        let frames = try await decodeAllFrames(of: listed)
        XCTAssertEqual(frames, 20 * 44_100)
    }

    func testAnAACHasNoFramesToList() async throws {
        let url = try makeTemporaryDirectory().appending(path: "tone.m4a")
        try writeTone(to: url, seconds: 3)
        let source = MemoryAudioSource(try Data(contentsOf: url))
        let cache = try makeCache()
        let key = AudioCacheKey.youtube(videoId: "aac")
        await assertCachesCompletely(cache, key, source: source)
        let listed = await AudioStreamCache.framesListed(cache.makeAsset(for: key, source: source))
        XCTAssertNil(listed)
    }

    private func sound(of url: URL, from: Double) async throws -> (start: Double, pcm: Data) {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let track = try await asset.loadTracks(withMediaType: .audio)[0]
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ])
        reader.add(output)
        reader.timeRange = CMTimeRange(start: CMTime(seconds: from, preferredTimescale: 44_100), duration: CMTime(seconds: 3, preferredTimescale: 1))
        XCTAssertTrue(reader.startReading())
        var start: Double?, pcm = Data()
        while let buffer = output.copyNextSampleBuffer() {
            start = start ?? buffer.presentationTimeStamp.seconds
            if let block = buffer.dataBuffer { pcm.append(try block.dataBytes()) }
        }
        return (start ?? -1, pcm)
    }
}

import AudioDSP
import AVFoundation
import Automix
import BitChordCore
import Darwin
import Foundation
import Playback
import UIKit

/// The karaoke slider's "Rapido" engine: separates the voice of the song playing, in the
/// background, a window at a time from the playhead, into a ``VocalStemBuffer`` that the playing
/// deck's ``VocalReducer`` reads by source frame. Until a part is ready the instant estimate plays
/// it, and the reducer crosses between the two without a click.
///
/// Stability first: one job at a time, at utility priority, CPU only (the bundled open-unmix model
/// in a session of its own, freed when the job ends), never more than ``aheadSeconds`` ahead of
/// the playhead. It pauses while the app is in the background, after a memory warning and while
/// the device is hot, and stops at the next song or when the setting goes off. It reads the
/// playing asset as ``SpectralCheck`` does (`AudioPlayerEngine.currentAssetForAnalysis()`), so a
/// stream is read through the same cache the player fills.
@MainActor
final class KaraokeStemJob {
    /// One separation window, seconds, plus the context read on each side (the model's input
    /// is ~22.3 s wide at 44.1 kHz).
    nonisolated static let windowSeconds = 20.0
    nonisolated static let leadIn = 1.0
    nonisolated static let leadOut = 0.5
    /// How far ahead of the playhead the job runs before it waits.
    nonisolated static let aheadSeconds = 90.0

    private let engine: AudioPlayerEngine
    private let processors: [AudioDSPProcessor]
    private var task: Task<Void, Never>?
    /// Names the running job, so a stopped one finishing late changes nothing.
    private var token = UUID()
    /// The song the running job separates.
    private(set) var trackID: String?
    private(set) var stem: VocalStemBuffer?

    init(engine: AudioPlayerEngine, processors: [AudioDSPProcessor]) {
        self.engine = engine
        self.processors = processors
    }

    var isRunning: Bool { task != nil }

    /// Starts separating `trackID` unless that is already under way. Main actor.
    func start(trackID: String) {
        if self.trackID == trackID, task != nil || stem != nil {
            // Already under way or done: make sure the playing deck has the voice (a reopened
            // item detaches it).
            if let stem { for processor in processors { processor.setKaraokeStem(stem, forTrack: trackID) } }
            return
        }
        stop(reason: nil)
        guard let target = engine.currentAssetForAnalysis(),
              engine.currentItem?.trackID == trackID, engine.currentItem?.id == target.itemID else {
            DebugLog.i("Karaoke", "karaoke: separation not started (the song's audio isn't open yet); the instant engine plays")
            return
        }
        let separator = KaraokeSeparator(threads: 2)
        guard separator.isConfigured else {
            DebugLog.w("Karaoke", "karaoke: no separation model in this build; the instant engine plays")
            return
        }
        let token = UUID()
        self.token = token
        self.trackID = trackID
        let asset = target.asset
        task = Task.detached(priority: .utility) { [weak self] in
            await Self.run(job: self, token: token, trackID: trackID, asset: asset, separator: separator)
        }
    }

    /// Stops the job and lets go of its voice on every deck. `reason` goes to the log.
    func stop(reason: String?) {
        guard task != nil || stem != nil else { return }
        task?.cancel()
        task = nil
        token = UUID()
        if let reason, let trackID { DebugLog.i("Karaoke", "karaoke: separation stopped (\(reason)) for \(trackID)") }
        trackID = nil
        stem = nil
        for processor in processors { processor.setKaraokeStem(nil, forTrack: nil) }
    }

    /// Hands the voice to the deck playing its song (again, if a new item detached it). Main actor.
    fileprivate func publish(_ stem: VocalStemBuffer, for trackID: String, token: UUID) {
        guard self.token == token, self.trackID == trackID, task != nil else { return }
        self.stem = stem
        for processor in processors { processor.setKaraokeStem(stem, forTrack: trackID) }
    }

    fileprivate func finished(token: UUID) {
        guard self.token == token else { return }
        task = nil
    }

    /// The engine in use for `trackID`, for the log: "Rapido" when the playing deck reads the
    /// voice, else the instant engine and why.
    func engineDescription(forTrack trackID: String) -> String {
        guard self.trackID == trackID, let stem else {
            return isRunning ? "instant engine, separation starting" : "instant engine"
        }
        let ready = String(format: "%.0f s of %.0f s separated", stem.secondsReady, Double(stem.frameCount) / stem.sampleRate)
        for processor in processors {
            guard let state = processor.karaokeStemState(forTrack: trackID) else { continue }
            if state.attached && state.fallback == .none { return "Rapido engine, \(ready)" }
            return "instant engine (\(Self.describe(state.fallback, attached: state.attached))), \(ready)"
        }
        return "instant engine (deck not on this song), \(ready)"
    }

    static func describe(_ fallback: VocalReducer.StemFallback, attached: Bool) -> String {
        guard attached else { return "voice not handed to the deck yet" }
        switch fallback {
        case .none: return "on the separated voice"
        case .noStem: return "no separated voice"
        case .notReady: return "this part not separated yet"
        case .timing: return "playback speed not 1x"
        case .sampleRate: return "sample rate differs"
        }
    }

    // MARK: Worker (off the main actor)

    private enum Pause: Equatable, Sendable { case background, memory, heat }

    private nonisolated static let decodeQueue = DispatchQueue(label: "com.music.bitchord.karaoke.separate", qos: .utility)

    private nonisolated static func run(job: KaraokeStemJob?, token: UUID, trackID: String, asset: AVURLAsset,
                                        separator: KaraokeSeparator) async {
        // The model's session goes with the job, off the main actor.
        defer { separator.release() }
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first,
              let duration = try? await asset.load(.duration).seconds, duration.isFinite, duration > 1 else {
            DebugLog.w("Karaoke", "karaoke: separation failed (no audio track or length); the instant engine plays")
            await MainActor.run { job?.finished(token: token) }
            return
        }
        var buffer: VocalStemBuffer?
        var pause: Pause?
        var windows = 0
        var announced = false
        while !Task.isCancelled {
            // Pauses: checked before every window, logged when they change.
            let state: (background: Bool, position: TimeInterval) = await MainActor.run {
                (UIApplication.shared.applicationState == .background, job?.engine.position ?? 0)
            }
            let now: Pause? = state.background ? .background
                : AppHealthMonitor.analysisHold.value ? .memory
                : ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue ? .heat
                : nil
            if now != pause {
                if let now {
                    let why = now == .background ? "app in the background" : now == .memory ? "memory warning" : "device hot"
                    DebugLog.i("Karaoke", "karaoke: separation paused (\(why))")
                } else if pause != nil {
                    DebugLog.i("Karaoke", "karaoke: separation resumed")
                }
                pause = now
            }
            if pause != nil {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                continue
            }

            // Where to separate next: the first gap from the playhead, else from the start.
            let playhead = max(0, min(state.position, duration))
            var start = floor(playhead)
            if let buffer {
                let frame = Int(playhead * buffer.sampleRate)
                if let gap = buffer.firstGap(from: frame) {
                    start = Double(gap) / buffer.sampleRate
                } else if let gap = buffer.firstGap(from: 0) {
                    start = Double(gap) / buffer.sampleRate
                } else {
                    DebugLog.i("Karaoke", "karaoke: the whole song is separated (\(windows) windows)")
                    break
                }
                if start > playhead + aheadSeconds {
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    continue
                }
            }
            if !announced {
                DebugLog.i("Karaoke", "karaoke: separating the voice from \(Int(start)) s (Rapido engine, model on CPU)")
                announced = true
            }

            let from = max(0, start - leadIn)
            let to = min(duration, start + windowSeconds + leadOut)
            let clock = Date()
            let cpuBefore = processCPUSeconds()
            let outcome: WindowOutcome = await withCheckedContinuation { continuation in
                decodeQueue.async {
                    continuation.resume(returning: separateWindow(asset: asset, track: track, from: from, to: to, start: start,
                                                                  duration: duration, existing: buffer, separator: separator))
                }
            }
            if Task.isCancelled { break }
            let made: VocalStemBuffer
            let published: Int
            switch outcome {
            case .failed(let why):
                DebugLog.w("Karaoke", "karaoke: separation failed at \(Int(start)) s (\(why)); the instant engine plays from there")
                await MainActor.run { job?.finished(token: token) }
                return
            case .done(let stem, let count):
                made = stem
                published = count
            }
            guard published > 0 else {
                DebugLog.w("Karaoke", "karaoke: separation made no progress at \(Int(start)) s; stopped, the instant engine plays")
                break
            }
            buffer = made
            windows += 1
            let wall = Date().timeIntervalSince(clock)
            let cpu = processCPUSeconds() - cpuBefore
            let held = windows == 1 ? String(format: ", %.0f MB held for the song", Double(made.frameCount * 4) / 1_000_000) : ""
            DebugLog.i("Karaoke", String(format: "karaoke: voice ready %.0f–%.0f s (window %d in %.2f s, app CPU %.2f s, %.0f Hz%@)",
                                         start, min(start + windowSeconds, duration), windows, wall, cpu, made.sampleRate, held))
            await MainActor.run { job?.publish(made, for: trackID, token: token) }
        }
        await MainActor.run { job?.finished(token: token) }
    }

    private enum WindowOutcome: Sendable {
        case done(VocalStemBuffer, published: Int)
        case failed(String)
    }

    /// Decodes `from ..< to`, separates it, and stores the part from `start` on (to the song's end
    /// when the window reaches it) into `existing`, or into a new buffer at the audio's own rate.
    private nonisolated static func separateWindow(asset: AVAsset, track: AVAssetTrack, from: Double, to: Double, start: Double,
                                                   duration: Double, existing: VocalStemBuffer?,
                                                   separator: KaraokeSeparator) -> WindowOutcome {
        guard let audio = decode(asset: asset, track: track, from: from, to: to) else { return .failed("decode") }
        guard let voice = separator.voice(left: audio.left, right: audio.right, sampleRate: audio.sampleRate) else {
            return .failed("model")
        }
        let buffer: VocalStemBuffer
        if let existing {
            guard abs(existing.sampleRate - audio.sampleRate) < 0.5 else { return .failed("sample rate changed") }
            buffer = existing
        } else {
            buffer = VocalStemBuffer(sampleRate: audio.sampleRate, frameCount: Int((duration * audio.sampleRate).rounded(.up)))
        }
        let startFrame = Int((start * audio.sampleRate).rounded())
        let offset = max(0, startFrame - audio.firstFrame)
        guard offset < voice.left.count else { return .failed("window before its start") }
        var end = min(voice.left.count, offset + Int(windowSeconds * audio.sampleRate))
        var left = Array(voice.left[offset..<end])
        var right = Array(voice.right[offset..<end])
        let storeFrom = audio.firstFrame + offset
        // The song's last window: up to the buffer's end, silence past the decoded audio.
        if to >= duration - 0.01 {
            end = buffer.frameCount - storeFrom
            if end > left.count {
                left += [Float](repeating: 0, count: end - left.count)
                right += [Float](repeating: 0, count: end - right.count)
            }
        }
        return .done(buffer, published: buffer.store(from: storeFrom, left: left, right: right))
    }

    private struct DecodedAudio: Sendable {
        var left: [Float]
        var right: [Float]
        var sampleRate: Double
        /// The source frame of `left[0]`, from the first buffer's presentation time: the same
        /// timeline the processing tap reports, so the voice lines up with the song sample for sample.
        var firstFrame: Int
    }

    private nonisolated static func decode(asset: AVAsset, track: AVAssetTrack, from: Double, to: Double) -> DecodedAudio? {
        guard to > from, let reader = try? AVAssetReader(asset: asset) else { return nil }
        reader.timeRange = CMTimeRange(start: CMTime(seconds: from, preferredTimescale: 48_000),
                                       end: CMTime(seconds: to, preferredTimescale: 48_000))
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsNonInterleaved: false,
            AVLinearPCMIsBigEndianKey: false,
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        guard reader.startReading() else { return nil }
        var left: [Float] = []
        var right: [Float] = []
        var sampleRate = 0.0
        var firstFrame: Int?
        while let sample = output.copyNextSampleBuffer() {
            guard let format = CMSampleBufferGetFormatDescription(sample),
                  let description = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee,
                  let block = CMSampleBufferGetDataBuffer(sample) else { continue }
            let channels = Int(description.mChannelsPerFrame)
            let frames = CMSampleBufferGetNumSamples(sample)
            guard channels > 0, frames > 0, description.mSampleRate > 0 else { continue }
            if firstFrame == nil {
                sampleRate = description.mSampleRate
                firstFrame = Int((CMSampleBufferGetPresentationTimeStamp(sample).seconds * sampleRate).rounded())
                left.reserveCapacity(Int((to - from + 0.5) * sampleRate))
                right.reserveCapacity(Int((to - from + 0.5) * sampleRate))
            }
            var data = [Float](repeating: 0, count: frames * channels)
            let status = data.withUnsafeMutableBytes { bytes in
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: bytes.count, destination: bytes.baseAddress!)
            }
            guard status == kCMBlockBufferNoErr else {
                reader.cancelReading()
                return nil
            }
            for frame in 0..<frames {
                let base = frame * channels
                left.append(data[base])
                right.append(data[base + min(1, channels - 1)])
            }
        }
        guard reader.status == .completed, let firstFrame, !left.isEmpty else { return nil }
        return DecodedAudio(left: left, right: right, sampleRate: sampleRate, firstFrame: firstFrame)
    }

    /// The app's CPU time so far (user + system, every thread), for the log: separation runs
    /// beside playback, and a glitch report should show whether it was busy then.
    private nonisolated static func processCPUSeconds() -> Double {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { return 0 }
        func seconds(_ time: timeval) -> Double { Double(time.tv_sec) + Double(time.tv_usec) / 1_000_000 }
        return seconds(usage.ru_utime) + seconds(usage.ru_stime)
    }
}

import Accelerate
import AudioDSP
import AVFoundation
import Automix
import BitChordCore
import Darwin
import Foundation
import os
import Playback
import UIKit

/// Where the separation job reads a song from: a file of its own, never the player's asset.
struct KaraokeSource: Sendable {
    var url: URL
    /// How much of the song is on disk, 0…1 (1 for a whole file).
    var readyFraction: Double
    /// Cache key or "file", for the log.
    var label: String
}

/// The karaoke slider's separated voice ("Rapido" with the bundled model, "Alta qualità" with the
/// one downloaded from Settings): separates the voice of the song playing, in the
/// background, a window at a time from the playhead, into a ``VocalStemBuffer`` that the playing
/// deck's ``VocalReducer`` reads by source frame. Until a part is ready, and until the voice is
/// confirmed in step with what the player plays, the instant estimate plays it, and the reducer
/// crosses between the two without a click.
///
/// Stability first: one job at a time, at utility priority, CPU only (a model session of its own,
/// freed when the job ends or pauses), never more than ``aheadSeconds`` ahead of the playhead.
/// The high-quality model needs ``highQualityMemory`` free to start, and hands the rest of the song
/// to the bundled one when it can't keep ahead of the music. It pauses while the app is in the background, after a memory warning and while
/// the device is hot, and stops at the next song or when the setting goes off.
///
/// It never touches the player's own asset: it opens its own on the song's file (a local file, or
/// the audio cache's copy of the rendition playing, and only the part already on disk). A song
/// that isn't on disk is not separated.
///
/// **Alignment.** The vocals stage keeps the last half second of what the player played, by source
/// frame (``VocalStemBuffer/readProbe()``). After each window the job decodes the same frames itself
/// and cross-correlates the two: the lag is the offset between the player's timeline and its own,
/// which it sets on the buffer (``VocalStemBuffer/offsetFrames``). Only a confirmed match lets the
/// voice play. The decode is exact; it is the times the player gives its tap that are off, by the
/// same amount for as long as an item plays: 85 ms late for a 96 kHz FLAC, 59 ms early when the tap
/// goes in mid-song (FLACTimelineTests, on a simulator).
@MainActor
final class KaraokeStemJob {
    /// Memory iOS must still grant the app before the high-quality model is loaded: its runs peak
    /// near 1 GB, and the app must stay far from its limit.
    nonisolated static let highQualityMemory = 1_500_000_000
    /// The high-quality model has to run this many times faster than the music, or the bundled one
    /// takes over (after two slow windows in a row: the first also loads the model).
    nonisolated static let highQualitySpeed = 1.5
    /// Two windows' estimates of the voice differ a little: they are crossed over this long, so the
    /// joint doesn't tick.
    nonisolated static let joinSeconds = 0.03
    /// How far ahead of the playhead the job runs before it waits.
    nonisolated static let aheadSeconds = 90.0
    /// The alignment search: ± this many seconds, and the match needed to trust it. Once in step,
    /// a check looks only ± ``alignmentRecheckSeconds`` around the offset it has.
    nonisolated static let alignmentSearchSeconds = 0.6
    nonisolated static let alignmentRecheckSeconds = 0.01
    nonisolated static let alignmentMatch: Float = 0.9

    private let engine: AudioPlayerEngine
    private let processors: [AudioDSPProcessor]
    /// The song's copy on disk for `trackID` (the cache's rendition the player reads), if any.
    var cachedCopy: @Sendable (String) async -> KaraokeSource? = { _ in nil }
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
            if let stem {
                let before = processors.compactMap { $0.karaokeStemState(forTrack: trackID) }
                for processor in processors { processor.setKaraokeStem(stem, forTrack: trackID) }
                // A deck taking it anew may play on another timeline: the job checks it again.
                if before.contains(where: { !$0.attached }) { stem.isAligned = false }
            }
            return
        }
        stop(reason: nil)
        guard let item = engine.currentItem, item.trackID == trackID else {
            DebugLog.i("Karaoke", "karaoke: separation not started (the song isn't open yet); the instant engine plays")
            return
        }
        let separator = Self.makeSeparator()
        guard separator.isConfigured else {
            DebugLog.w("Karaoke", "karaoke: no separation model in this build; the instant engine plays")
            return
        }
        let token = UUID()
        self.token = token
        self.trackID = trackID
        let file = item.fileURL
        let duration = item.duration
        let cachedCopy = self.cachedCopy
        task = Task.detached(priority: .utility) { [weak self] in
            await Self.run(job: self, token: token, trackID: trackID, file: file, itemDuration: duration,
                           cachedCopy: cachedCopy, separator: separator)
        }
    }

    /// The downloaded model when it is there and there is room for it, else the bundled one.
    private static func makeSeparator() -> KaraokeSeparator {
        guard let model = KaraokeVoiceModel.installedURL() else { return KaraokeSeparator(threads: 2) }
        #if !targetEnvironment(simulator)
        let available = os_proc_available_memory()
        guard available >= highQualityMemory else {
            DebugLog.i("Karaoke", "karaoke: only \(available / 1_000_000) MB free, the high-quality model needs more; the bundled one separates this song")
            return KaraokeSeparator(threads: 2)
        }
        #endif
        return KaraokeSeparator(highQualityModel: model, threads: 2)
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
    /// True when a deck on the song took it anew (the first time, or after a new item detached it).
    fileprivate func publish(_ stem: VocalStemBuffer, for trackID: String, token: UUID) -> Bool {
        guard self.token == token, self.trackID == trackID, task != nil else { return false }
        let before = processors.compactMap { $0.karaokeStemState(forTrack: trackID) }
        self.stem = stem
        for processor in processors { processor.setKaraokeStem(stem, forTrack: trackID) }
        return before.contains { !$0.attached }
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
            if state.attached && state.fallback == .none { return "separated voice, \(ready)" }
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
        case .aligning: return "checking the voice is in step with the song"
        }
    }

    // MARK: Worker (off the main actor)

    private enum Pause: Equatable, Sendable { case background, memory, heat, caching }

    private nonisolated static let decodeQueue = DispatchQueue(label: "com.music.bitchord.karaoke.separate", qos: .utility)

    private nonisolated static func run(job: KaraokeStemJob?, token: UUID, trackID: String, file: URL?, itemDuration: TimeInterval?,
                                        cachedCopy: @escaping @Sendable (String) async -> KaraokeSource?,
                                        separator chosen: KaraokeSeparator) async {
        var separator = chosen
        // The model's session goes with the job, off the main actor.
        defer { separator.release() }
        func end() async { await MainActor.run { job?.finished(token: token) } }

        // The song's own file: the local file, or the cache's copy of what the player reads.
        var source: KaraokeSource
        if let file {
            source = KaraokeSource(url: file, readyFraction: 1, label: "file")
        } else if let cached = await cachedCopy(trackID) {
            source = cached
        } else {
            DebugLog.i("Karaoke", "karaoke: the song isn't in the audio cache, nothing to separate; the instant engine plays")
            await end()
            return
        }
        let asset = AVURLAsset(url: source.url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let assetDuration = (try? await asset.load(.duration))?.seconds
        guard let track = (try? await asset.loadTracks(withMediaType: .audio))?.first,
              let duration = [itemDuration, assetDuration].compactMap({ $0 }).first(where: { $0.isFinite && $0 > 1 }) else {
            DebugLog.w("Karaoke", "karaoke: separation failed (no audio track or length in \(source.label)); the instant engine plays")
            await end()
            return
        }
        var buffer: VocalStemBuffer?
        var pause: Pause?
        var windows = 0
        var announced = false
        var wholeSong = false
        var alignmentLogged: (offset: Int, matched: Bool)?
        var tail: VoiceTail?
        var slowWindows = 0
        var resting = false
        var lastCheck = Date()

        /// Measures the voice against what the player played and, on a clear match, lets it play.
        /// `retries`: further tries 0.8 s apart while the probe fills or the match is unclear.
        func align(_ made: VocalStemBuffer, retries: Int) async {
            // In step already: a look around the known offset is enough, unless it no longer fits.
            if made.isAligned,
               case .measured(let offset, let match) = await onDecodeQueue({ measureAlignment(buffer: made, asset: asset, track: track, near: made.offsetFrames) }),
               match >= alignmentMatch {
                made.offsetFrames = offset
                return
            }
            var check = await onDecodeQueue { measureAlignment(buffer: made, asset: asset, track: track) }
            var tries = 0
            while tries < retries, !Task.isCancelled {
                if case .measured(_, let match) = check, match >= alignmentMatch { break }
                tries += 1
                try? await Task.sleep(nanoseconds: 800_000_000)
                check = await onDecodeQueue { measureAlignment(buffer: made, asset: asset, track: track) }
            }
            switch check {
            case .measured(let offset, let match) where match >= alignmentMatch:
                made.offsetFrames = offset
                made.isAligned = true
                if alignmentLogged?.offset != offset || alignmentLogged?.matched != true {
                    DebugLog.i("Karaoke", String(format: "karaoke: alignment with the player %+d frames (%.1f ms), match %.3f; the separated voice plays",
                                                 offset, Double(offset) / made.sampleRate * 1000, match))
                    alignmentLogged = (offset, true)
                }
            case .measured(let offset, let match):
                // Already in step: one unclear reading (a quiet passage) changes nothing.
                if !made.isAligned, alignmentLogged?.matched != false {
                    DebugLog.i("Karaoke", String(format: "karaoke: alignment unclear (best %+d frames, match %.3f); the instant engine plays until it is",
                                                 offset, match))
                    alignmentLogged = (offset, false)
                }
            case .noProbe:
                break
            }
        }

        while !Task.isCancelled {
            // The playing deck keeps the voice: a reopened item (a seek can reopen it) detaches it,
            // and its timeline may differ, so a deck taking it anew waits for a fresh alignment.
            if let buffer {
                let anew = await MainActor.run { job?.publish(buffer, for: trackID, token: token) ?? false }
                if anew {
                    buffer.isAligned = false
                    alignmentLogged = nil
                }
                // In step, it is looked at again now and then: a pause or a new output can move
                // the player's times with no new item.
                if !buffer.isAligned || Date().timeIntervalSince(lastCheck) > 10 {
                    await align(buffer, retries: anew ? 3 : 0)
                    lastCheck = Date()
                }
            }
            if Task.isCancelled { break }

            // Pauses: checked before every window, logged when they change.
            let state: (background: Bool, position: TimeInterval) = await MainActor.run {
                (UIApplication.shared.applicationState == .background, job?.engine.position ?? 0)
            }
            let playhead = max(0, min(state.position, duration))
            var start = floor(playhead)
            if let buffer {
                let frame = Int(playhead * buffer.sampleRate)
                if let gap = buffer.firstGap(from: frame) {
                    start = Double(gap) / buffer.sampleRate
                } else if let gap = buffer.firstGap(from: 0) {
                    start = Double(gap) / buffer.sampleRate
                } else {
                    // All in: the model goes; the job stays to keep the voice on the deck and in step.
                    if !wholeSong {
                        DebugLog.i("Karaoke", "karaoke: the whole song is separated (\(windows) windows)")
                        separator.release()
                        wholeSong = true
                    }
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    continue
                }
            }
            let plan = separator.plan
            let from = max(0, start - plan.leadIn)
            let to = min(duration, start + plan.window + plan.leadOut)
            // A cached copy still downloading: separate only what is on disk, a few seconds short
            // of where its bytes end.
            if source.readyFraction < 1, let refreshed = await cachedCopy(trackID) {
                source.readyFraction = refreshed.readyFraction
            }
            let ready = source.readyFraction >= 1 ? duration : source.readyFraction * duration - 3
            let now: Pause? = state.background ? .background
                : AppHealthMonitor.analysisHold.value ? .memory
                : ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue ? .heat
                : to > ready ? .caching
                : nil
            if now != pause {
                if let now {
                    let why: String
                    switch now {
                    case .background: why = "app in the background"
                    case .memory: why = "memory warning"
                    case .heat: why = "device hot"
                    case .caching: why = String(format: "waiting for the song to download, %.0f s on disk", max(ready, 0))
                    }
                    DebugLog.i("Karaoke", "karaoke: separation paused (\(why))")
                    // The model's memory goes too: a small app in the background is the last one
                    // iOS closes, and this one may be playing.
                    separator.release()
                } else if pause != nil {
                    DebugLog.i("Karaoke", "karaoke: separation resumed")
                }
                pause = now
            }
            if pause != nil {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                continue
            }
            // Far enough ahead: wait. The large model leaves memory meanwhile, and comes back only
            // once a third of the lead is left, not for every window.
            if buffer != nil, start > playhead + (resting ? aheadSeconds / 3 : aheadSeconds) {
                if !resting, separator.quality == .high {
                    separator.release()
                    resting = true
                }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                continue
            }
            resting = false
            if !announced {
                DebugLog.i("Karaoke", "karaoke: separating the voice from \(Int(start)) s of \(source.label) (\(separator.quality == .high ? "Alta qualita" : "Rapido") engine, model on CPU)")
                announced = true
            }

            let clock = Date()
            let cpuBefore = processCPUSeconds()
            let existing = buffer
            let windowStart = start
            let voiceModel = separator
            let before = tail
            let outcome: WindowOutcome = await onDecodeQueue {
                separateWindow(asset: asset, track: track, from: from, to: to, start: windowStart,
                               duration: duration, existing: existing, tail: before, separator: voiceModel)
            }
            if Task.isCancelled { break }
            let made: VocalStemBuffer
            let published: Int
            switch outcome {
            case .failed(let why) where separator.quality == .high:
                DebugLog.w("Karaoke", "karaoke: the high-quality model failed at \(Int(start)) s (\(why)); the bundled one goes on")
                separator.release()
                separator = KaraokeSeparator(threads: 2)
                continue
            case .failed(let why):
                DebugLog.w("Karaoke", "karaoke: separation failed at \(Int(start)) s (\(why)); the instant engine plays from there")
                await end()
                return
            case .done(let stem, let count, let rest):
                made = stem
                published = count
                tail = rest
            }
            guard published > 0 else {
                DebugLog.w("Karaoke", "karaoke: separation made no progress at \(Int(start)) s; stopped, the instant engine plays")
                break
            }
            windows += 1
            let wall = Date().timeIntervalSince(clock)
            let cpu = processCPUSeconds() - cpuBefore
            let held = windows == 1
                ? String(format: ", stored at %.0f Hz, %.0f MB for the song", made.storageRate, Double(made.byteSize) / 1_000_000) : ""
            DebugLog.i("Karaoke", String(format: "karaoke: voice ready %.0f–%.0f s (window %d in %.2f s, app CPU %.2f s, %.0f Hz%@)",
                                         start, min(start + plan.window, duration), windows, wall, cpu, made.sampleRate, held))
            if separator.quality == .high {
                // What the large model costs this iPhone, once it is loaded and working.
                if windows <= 2 { DebugLog.i("Karaoke", "karaoke: with the high-quality model loaded: \(AppHealthMonitor.snapshot())") }
                slowWindows = wall * highQualitySpeed > plan.window ? slowWindows + 1 : 0
                if slowWindows == 2 {
                    DebugLog.i("Karaoke", "karaoke: the high-quality model can't keep up; the bundled one separates the rest of the song")
                    separator.release()
                    separator = KaraokeSeparator(threads: 2)
                }
            }
            if buffer == nil {
                // The first window: hand it over and let the probe fill before the first check.
                buffer = made
                let anew = await MainActor.run { job?.publish(made, for: trackID, token: token) ?? false }
                if anew || !made.isAligned { await align(made, retries: 4) }
            } else {
                // Later windows: the check at the top of the loop also follows any drift.
                buffer = made
                await align(made, retries: 0)
            }
        }
        await end()
    }

    private nonisolated static func onDecodeQueue<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            decodeQueue.async { continuation.resume(returning: work()) }
        }
    }

    private enum WindowOutcome: Sendable {
        case done(VocalStemBuffer, published: Int, tail: VoiceTail?)
        case failed(String)
    }

    /// The voice a window estimated just past what it stored, to cross into the next window's.
    struct VoiceTail: Sendable {
        /// Item frame of the first sample.
        var frame: Int
        var left: [Float]
        var right: [Float]

        /// Crosses from this tail into a window stored from `frame`; nothing unless they meet.
        func cross(into left: inout [Float], _ right: inout [Float], from frame: Int) {
            guard frame == self.frame else { return }
            let count = min(self.left.count, left.count)
            for index in 0..<count {
                let weight = Float(index + 1) / Float(count + 1)
                left[index] = self.left[index] * (1 - weight) + left[index] * weight
                right[index] = self.right[index] * (1 - weight) + right[index] * weight
            }
        }
    }

    /// Decodes `from ..< to`, separates it, and stores the part from `start` on (to the song's end
    /// when the window reaches it) into `existing`, or into a new buffer at the audio's own rate.
    private nonisolated static func separateWindow(asset: AVAsset, track: AVAssetTrack, from: Double, to: Double, start: Double,
                                                   duration: Double, existing: VocalStemBuffer?, tail: VoiceTail?,
                                                   separator: KaraokeSeparator) -> WindowOutcome {
        guard var audio = decode(asset: asset, track: track, from: from, to: to) else { return .failed("decode") }
        let buffer: VocalStemBuffer
        if let existing {
            guard abs(existing.sampleRate - audio.sampleRate) < 0.5 else { return .failed("sample rate changed") }
            buffer = existing
        } else {
            buffer = VocalStemBuffer(sampleRate: audio.sampleRate, frameCount: Int((duration * audio.sampleRate).rounded(.up)))
        }
        // Stored samples sit every `factor` frames from frame 0: start the decode on that grid.
        let factor = buffer.factor
        let skip = (factor - ((audio.firstFrame % factor) + factor) % factor) % factor
        if skip > 0 {
            guard audio.left.count > skip else { return .failed("decode") }
            audio.left.removeFirst(skip)
            audio.right.removeFirst(skip)
            audio.firstFrame += skip
        }
        guard let voice = separator.voice(left: audio.left, right: audio.right, sampleRate: audio.sampleRate,
                                          outputRate: buffer.storageRate) else {
            return .failed("model")
        }
        // Voice sample k sounds at item frame audio.firstFrame + k × factor (both on the grid).
        let startFrame = Int((start * audio.sampleRate).rounded())
        let first = max(0, (startFrame - audio.firstFrame + factor - 1) / factor)
        guard first < voice.left.count else { return .failed("window before its start") }
        let last = min(voice.left.count, first + Int(separator.plan.window * buffer.storageRate))
        var left = Array(voice.left[first..<last])
        var right = Array(voice.right[first..<last])
        let storeFrom = audio.firstFrame + first * factor
        tail?.cross(into: &left, &right, from: storeFrom)
        let joinEnd = min(voice.left.count, last + Int(joinSeconds * buffer.storageRate))
        let rest = joinEnd > last
            ? VoiceTail(frame: audio.firstFrame + last * factor, left: Array(voice.left[last..<joinEnd]), right: Array(voice.right[last..<joinEnd]))
            : nil
        // The song's last window: up to the buffer's end, silence past the decoded audio.
        if to >= duration - 0.01 {
            let wanted = (buffer.frameCount - storeFrom + factor - 1) / factor
            if wanted > left.count {
                left += [Float](repeating: 0, count: wanted - left.count)
                right += [Float](repeating: 0, count: wanted - right.count)
            }
        }
        return .done(buffer, published: buffer.store(from: storeFrom, left: left, right: right), tail: rest)
    }

    enum AlignmentCheck: Sendable {
        case measured(offset: Int, match: Float)
        case noProbe
    }

    /// The player's last half second (the probe) against the job's own decode of the same frames:
    /// the lag with the best normalised cross-correlation of the centre signal, anywhere in the
    /// search or, with `near`, close to that offset only.
    nonisolated static func measureAlignment(buffer: VocalStemBuffer, asset: AVAsset, track: AVAssetTrack, near: Int? = nil) -> AlignmentCheck {
        guard let probe = buffer.readProbe(), probe.samples.count > 1_000 else { return .noProbe }
        // Silence aligns with anything.
        var energy: Float = 0
        vDSP_svesq(probe.samples, 1, &energy, vDSP_Length(probe.samples.count))
        guard energy / Float(probe.samples.count) > 1e-6 else { return .noProbe }
        let rate = buffer.sampleRate
        let search = Int((near == nil ? alignmentSearchSeconds : alignmentRecheckSeconds) * rate)
        let centre = near ?? 0
        let from = max(0, Double(probe.start + centre - search) / rate)
        let to = Double(probe.start + centre + probe.samples.count + search) / rate
        guard to > from, let audio = decode(asset: asset, track: track, from: from, to: to) else { return .noProbe }
        let offset = bestLag(player: probe.samples, playerStart: probe.start + centre, mine: zip(audio.left, audio.right).map { ($0 + $1) * 0.5 },
                             mineStart: audio.firstFrame, step: buffer.factor, search: search)
        return offset.map { .measured(offset: centre + $0.offset, match: $0.match) } ?? .noProbe
    }

    /// The lag (in frames) with the best normalised cross-correlation between `player` (frames from
    /// `playerStart`) and `mine` (frames from `mineStart`), within ± `search` frames, searched every
    /// `step` frames and then settled to the frame: the player's frame p sounds like my frame p + offset.
    nonisolated static func bestLag(player: [Float], playerStart: Int, mine: [Float], mineStart: Int,
                                    step: Int, search: Int) -> (offset: Int, match: Float)? {
        let step = max(step, 1)
        let a = stride(from: 0, to: player.count, by: step).map { player[$0] }
        let b = stride(from: 0, to: mine.count, by: step).map { mine[$0] }
        guard a.count > 16, !b.isEmpty else { return nil }
        let base = Int((Double(playerStart - mineStart) / Double(step)).rounded())
        let reach = max(search / step, 1)
        var aEnergy: Float = 0
        vDSP_svesq(a, 1, &aEnergy, vDSP_Length(a.count))
        // The energy of any stretch of `b` from running sums, so each lag costs one dot product.
        var energyUpTo = [Double](repeating: 0, count: b.count + 1)
        for index in 0..<b.count { energyUpTo[index + 1] = energyUpTo[index] + Double(b[index]) * Double(b[index]) }
        var best: (lag: Int, match: Float)?
        b.withUnsafeBufferPointer { pointer in
            for lag in -reach...reach {
                let at = base + lag
                guard at >= 0, at + a.count <= b.count else { continue }
                var dot: Float = 0
                vDSP_dotpr(a, 1, pointer.baseAddress! + at, 1, &dot, vDSP_Length(a.count))
                let bEnergy = Float(energyUpTo[at + a.count] - energyUpTo[at])
                let match = dot / max((aEnergy * bEnergy).squareRoot(), 1e-9)
                if best == nil || match > best!.match { best = (lag, match) }
            }
        }
        guard let coarse = best else { return nil }
        // To the frame: a voice one 96 kHz frame out no longer cancels its highest notes.
        var exact: (offset: Int, match: Float)?
        for at in ((base + coarse.lag - 1) * step)...((base + coarse.lag + 1) * step) {
            guard at >= 0, at + player.count <= mine.count else { continue }
            var dot: Float = 0
            var playerEnergy: Float = 0
            var mineEnergy: Float = 0
            mine.withUnsafeBufferPointer { pointer in
                vDSP_dotpr(player, 1, pointer.baseAddress! + at, 1, &dot, vDSP_Length(player.count))
                vDSP_svesq(pointer.baseAddress! + at, 1, &mineEnergy, vDSP_Length(player.count))
            }
            vDSP_svesq(player, 1, &playerEnergy, vDSP_Length(player.count))
            let match = dot / max((playerEnergy * mineEnergy).squareRoot(), 1e-9)
            if exact == nil || match > exact!.match { exact = (at + mineStart - playerStart, match) }
        }
        return exact
    }

    private struct DecodedAudio: Sendable {
        var left: [Float]
        var right: [Float]
        var sampleRate: Double
        /// The source frame of `left[0]`, from the first buffer's presentation time.
        var firstFrame: Int
    }

    private nonisolated static func decode(asset: AVAsset, track: AVAssetTrack, from: Double, to: Double) -> DecodedAudio? {
        guard to > from, let reader = try? AVAssetReader(asset: asset) else { return nil }
        reader.timeRange = CMTimeRange(start: CMTime(seconds: from, preferredTimescale: 192_000),
                                       end: CMTime(seconds: to, preferredTimescale: 192_000))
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

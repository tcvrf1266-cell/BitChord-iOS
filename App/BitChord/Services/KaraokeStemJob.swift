import Accelerate
import AudioDSP
import AVFoundation
import Automix
import BitChordCore
import Darwin
import Foundation
import Observation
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
/// to the bundled one when it can't keep ahead of the music (``KaraokePace``). It pauses while the
/// app is in the background, after a memory warning and while the device is hot, and stops at the
/// next song or when the setting goes off.
///
/// It never touches the player's own asset: it opens its own on the song's file (a local file, or
/// the audio cache's copy of the rendition playing, and only the part already on disk). It waits
/// for a song that isn't on disk yet, and starts over on the new copy when the player moves to
/// another one (the FLAC taking over from the stream).
///
/// **Alignment.** The vocals stage keeps the last third of a second of what the player played, by
/// source frame (``VocalStemBuffer/readProbe()``). The job decodes the same frames itself and
/// cross-correlates the two: the lag is the offset between the player's timeline and its own, which
/// it sets on the buffer (``VocalStemBuffer/confirm(offset:run:)``). Only a confirmed match lets the
/// voice play. The job reads the song exactly (``KaraokeSongReader``); it is the times the player
/// gives its tap that are off, by an amount that holds until the next seek. This runs beside
/// the separation, so the voice is in step as soon as its first window is ready.
///
/// ``state`` says what is going on, for the label above the slider.
@MainActor @Observable
final class KaraokeStemJob {
    /// Memory iOS must still grant the app before the high-quality model is loaded: its runs peak
    /// near 1 GB, and the app must stay far from its limit.
    nonisolated static let highQualityMemory = 1_500_000_000
    /// Two windows' estimates of the voice differ a little: they are crossed over this long, so the
    /// joint doesn't tick.
    nonisolated static let joinSeconds = 0.03
    /// How far ahead of the playhead the job runs before it waits.
    nonisolated static let aheadSeconds = 90.0
    /// The alignment search: ± this many seconds, and the match needed to trust it. Once in step,
    /// a check every ``alignmentCheckInterval`` looks only ± ``alignmentRecheckSeconds`` around the
    /// offset it has.
    nonisolated static let alignmentSearchSeconds = 0.6
    nonisolated static let alignmentRecheckSeconds = 0.01
    nonisolated static let alignmentMatch: Float = 0.9
    nonisolated static let alignmentCheckInterval: TimeInterval = 3

    @ObservationIgnored private let engine: AudioPlayerEngine
    @ObservationIgnored private let processors: [AudioDSPProcessor]
    /// The song's copy on disk for `trackID` (the cache's rendition the player reads), if any.
    @ObservationIgnored var cachedCopy: @Sendable (String) async -> KaraokeSource? = { _ in nil }
    @ObservationIgnored private var task: Task<Void, Never>?
    /// Keeps the voice on the playing deck and in step with it.
    @ObservationIgnored private var aligner: Task<Void, Never>?
    /// Refreshes ``state`` while a song is being separated.
    @ObservationIgnored private var watcher: Task<Void, Never>?
    /// Names the running job, so a stopped one finishing late changes nothing.
    @ObservationIgnored private var token = UUID()
    /// The song the running job separates.
    @ObservationIgnored private(set) var trackID: String?
    @ObservationIgnored private(set) var stem: VocalStemBuffer?

    /// What the interface shows; ``KaraokeVoiceState/instant`` while nothing is being separated.
    private(set) var state = KaraokeVoiceState.instant
    // What the worker reports, for ``state``.
    @ObservationIgnored private var hold: KaraokeVoiceState.Hold?
    @ObservationIgnored private var waitingForSong = false
    @ObservationIgnored private var highQuality = false
    /// Set when the job's own reads of this song turned out not to be where they say.
    @ObservationIgnored private var readsFromTheTop = false
    /// The seconds of the song the high-quality model separated.
    @ObservationIgnored private var highQualitySeconds = IndexSet()

    init(engine: AudioPlayerEngine, processors: [AudioDSPProcessor]) {
        self.engine = engine
        self.processors = processors
    }

    var isRunning: Bool { task != nil }

    /// Starts separating `trackID` unless that is already under way or done. It may be called
    /// before the song is open: the job waits for it. Main actor.
    func start(trackID: String) {
        if self.trackID == trackID, task != nil || stem != nil { return }
        stop(reason: nil)
        let separator = Self.makeSeparator()
        guard separator.isConfigured else {
            DebugLog.w("Karaoke", "karaoke: no separation model in this build; the instant engine plays")
            return
        }
        let token = UUID()
        self.token = token
        self.trackID = trackID
        hold = nil
        readsFromTheTop = false
        waitingForSong = false
        highQuality = separator.quality == .high
        highQualitySeconds = IndexSet()
        let cachedCopy = self.cachedCopy
        task = Task.detached(priority: .utility) { [weak self] in
            await Self.run(job: self, token: token, trackID: trackID, cachedCopy: cachedCopy, separator: separator)
        }
        watcher = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                self.refreshState()
                // Nobody sees it in the background.
                let away = UIApplication.shared.applicationState == .background
                try? await Task.sleep(nanoseconds: away ? 2_000_000_000 : 300_000_000)
            }
        }
        refreshState()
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
        guard task != nil || stem != nil || trackID != nil else { return }
        task?.cancel()
        task = nil
        aligner?.cancel()
        aligner = nil
        watcher?.cancel()
        watcher = nil
        token = UUID()
        if let reason, let trackID { DebugLog.i("Karaoke", "karaoke: separation stopped (\(reason)) for \(trackID)") }
        trackID = nil
        stem = nil
        for processor in processors { processor.setKaraokeStem(nil, forTrack: nil) }
        if state != .instant { state = .instant }
    }

    // MARK: What the worker reports (main actor)

    /// What the engine has open, when that is the song of the job `token`.
    private func openItem(token: UUID) -> (file: URL?, duration: TimeInterval?)? {
        guard self.token == token, let item = engine.currentItem, item.trackID == trackID else { return nil }
        return (item.fileURL, item.duration)
    }

    /// The voice's buffer for the copy of the song now playing: handed to its deck, still empty,
    /// so the check against the player runs while the first window is separated.
    private func adopt(_ stem: VocalStemBuffer, reader: KaraokeSongReader, token: UUID) {
        guard self.token == token, task != nil else { return }
        self.stem = stem
        highQualitySeconds = IndexSet()
        _ = handOver()
        aligner?.cancel()
        aligner = Task.detached(priority: .utility) { [weak self] in
            await Self.keepInStep(job: self, token: token, buffer: stem, reader: reader)
        }
    }

    /// Hands the voice to the deck playing its song (again, if a new item detached it: a seek can
    /// reopen it). False when the job was stopped or has moved on to another copy.
    private func handOver(_ expected: VocalStemBuffer? = nil) -> Bool {
        guard let stem, let trackID, expected == nil || expected === stem else { return false }
        for processor in processors { processor.setKaraokeStem(stem, forTrack: trackID) }
        return true
    }

    /// The offset moved while the player's times didn't: what the job reads isn't where it says, and
    /// neither is the voice made from it.
    private func readingMoved(token: UUID) {
        guard self.token == token, !readsFromTheTop else { return }
        DebugLog.w("Karaoke", "karaoke: the song's stretches don't stay in place; reading it from the top from now on")
        readsFromTheTop = true
        stem?.unalign()
    }

    private func report(token: UUID, hold: KaraokeVoiceState.Hold? = nil, waitingForSong: Bool = false, highQuality: Bool) {
        guard self.token == token else { return }
        self.hold = hold
        self.waitingForSong = waitingForSong
        self.highQuality = highQuality
        refreshState()
    }

    private func separated(token: UUID, from: Double, to: Double, highQuality: Bool) {
        guard self.token == token else { return }
        if highQuality, to > from { highQualitySeconds.insert(integersIn: Int(from)..<Int(to.rounded(.up))) }
        refreshState()
    }

    private func finished(token: UUID, failed: Bool) {
        guard self.token == token else { return }
        task = nil
        if failed {
            hold = .failed
            refreshState()
        }
    }

    /// The slider's position on the decks.
    private var isOffCentre: Bool { processors.contains { $0.chain.vocals.balance != 0 } }

    private func refreshState() {
        guard trackID != nil else { return }
        let next = currentState()
        // Written only when it changes: the interface redraws on every write.
        guard next != state else { return }
        state = next
        DebugLog.i("Karaoke", "karaoke: shown above the slider: \(next.logName)")
    }

    private func currentState() -> KaraokeVoiceState {
        var ready: Bool?
        if let stem {
            let second = Int(max(engine.position, 0))
            if stem.covers(Int(Double(second) * stem.sampleRate), count: 1) { ready = highQualitySeconds.contains(second) }
        }
        let fallback = deckState().map { deck -> KaraokeVoiceState.VocalFallback in
            guard deck.attached else { return .notYet }
            switch deck.fallback {
            case .none: return .playing
            // The clock is set anew for a moment after a seek; another speed stays.
            case .timing: return engine.rate == 1 ? .notYet : .speed
            case .noStem, .notReady, .sampleRate, .aligning: return .notYet
            }
        }
        return .current(ready: ready, fallback: fallback, offCentre: isOffCentre, hold: hold, waiting: waitingForSong,
                        highQuality: highQuality)
    }

    /// The deck playing the song. Both can have begun it (a reopened or repeated song): the one
    /// that played last counts.
    private func deckState() -> (attached: Bool, fallback: VocalReducer.StemFallback, lastBlock: UInt64)? {
        guard let trackID else { return nil }
        return processors.compactMap { $0.karaokeStemState(forTrack: trackID) }.max { $0.lastBlock < $1.lastBlock }
    }

    /// The engine in use for `trackID`, for the log: the separated voice when the playing deck
    /// reads it, else the instant engine and why.
    func engineDescription(forTrack trackID: String) -> String {
        guard self.trackID == trackID, let stem else {
            return isRunning ? "instant engine, separation starting" : "instant engine"
        }
        let ready = String(format: "%.0f s of %.0f s separated", stem.secondsReady, Double(stem.frameCount) / stem.sampleRate)
        guard let deck = deckState() else { return "instant engine (deck not on this song), \(ready)" }
        if deck.attached && deck.fallback == .none { return "separated voice, \(ready)" }
        return "instant engine (\(Self.describe(deck.fallback, attached: deck.attached))), \(ready)"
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
    /// The check has a queue of its own: a window takes seconds, and the voice waits for the check.
    private nonisolated static let alignQueue = DispatchQueue(label: "com.music.bitchord.karaoke.align", qos: .utility)

    private nonisolated static func run(job: KaraokeStemJob?, token: UUID, trackID: String,
                                        cachedCopy: @escaping @Sendable (String) async -> KaraokeSource?,
                                        separator chosen: KaraokeSeparator) async {
        var separator = chosen
        // The model's session goes with the job, off the main actor.
        defer { separator.release() }
        func report(hold: KaraokeVoiceState.Hold? = nil, waiting: Bool = false) async {
            let high = separator.quality == .high
            await MainActor.run { job?.report(token: token, hold: hold, waitingForSong: waiting, highQuality: high) }
        }

        // One turn per copy of the song: again when the player moves to another one.
        while !Task.isCancelled {
            // The song's own file: the local file, or the cache's copy of what the player reads.
            var found: (source: KaraokeSource, itemDuration: TimeInterval?)?
            var tries = 0
            while found == nil, !Task.isCancelled {
                if let item = await MainActor.run(body: { job?.openItem(token: token) }) {
                    if let file = item.file {
                        found = (KaraokeSource(url: file, readyFraction: 1, label: "file"), item.duration)
                    } else if let cached = await cachedCopy(trackID) {
                        found = (cached, item.duration)
                    }
                }
                guard found == nil else { break }
                tries += 1
                if tries == 3 {
                    DebugLog.i("Karaoke", "karaoke: waiting for the song to open and reach the audio cache; the instant engine plays")
                    await report(waiting: true)
                }
                try? await Task.sleep(nanoseconds: tries < 10 ? 500_000_000 : 2_000_000_000)
            }
            guard let song = found, !Task.isCancelled else { break }
            let result = await separate(job: job, token: token, trackID: trackID, source: song.source, itemDuration: song.itemDuration,
                                        cachedCopy: cachedCopy, separator: &separator)
            switch result {
            case .anotherCopy, .anotherReading:
                await report()
            case .notYet:
                await report(waiting: true)
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            case .stopped:
                await MainActor.run { job?.finished(token: token, failed: false) }
                return
            case .failed(let why):
                DebugLog.w("Karaoke", "karaoke: separation failed (\(why)); the instant engine plays")
                await MainActor.run { job?.finished(token: token, failed: true) }
                return
            }
        }
        await MainActor.run { job?.finished(token: token, failed: false) }
    }

    private enum SongOutcome: Sendable {
        case stopped
        /// The player reads the song from another copy now.
        case anotherCopy
        /// The song's stretches didn't stay in place against the player: read it from the top.
        case anotherReading
        /// Too little of the copy is on disk to open it.
        case notYet
        case failed(String)
    }

    /// Separates the song from one copy, a window at a time, until it is stopped or the player
    /// moves to another copy.
    private nonisolated static func separate(job: KaraokeStemJob?, token: UUID, trackID: String, source first: KaraokeSource,
                                             itemDuration: TimeInterval?,
                                             cachedCopy: @escaping @Sendable (String) async -> KaraokeSource?,
                                             separator: inout KaraokeSeparator) async -> SongOutcome {
        var source = first
        let asset = AVURLAsset(url: source.url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let assetDuration = (try? await asset.load(.duration))?.seconds
        guard let track = (try? await asset.loadTracks(withMediaType: .audio))?.first,
              let duration = [itemDuration, assetDuration].compactMap({ $0 }).first(where: { $0.isFinite && $0 > 1 }) else {
            return source.readyFraction < 1 ? .notYet : .failed("no audio track or length in \(source.label)")
        }
        // Whether the file knows where its audio is; the option above only asks for a precise answer.
        let indexed = (try? await AVURLAsset(url: source.url).load(.providesPreciseDurationAndTiming)) ?? false
        let playable = source.readyFraction >= 1 ? duration : source.readyFraction * duration - 3
        // A file without an index is tried a little way in: that much has to be there.
        guard indexed || source.readyFraction >= 1 || playable > 10 else { return .notYet }
        let onlyFromTheTop = await MainActor.run { job?.readsFromTheTop ?? false }
        let url = source.url
        guard let (reader, note) = await onQueue(decodeQueue, {
            KaraokeSongReader.open(url: url, asset: asset, track: track, playable: playable, indexed: indexed, onlyFromTheTop: onlyFromTheTop)
        }) else {
            return source.readyFraction < 1 ? .notYet : .failed("decode of \(source.label)")
        }
        let sampleRate = reader.sampleRate
        let buffer = VocalStemBuffer(sampleRate: sampleRate, frameCount: Int((duration * sampleRate).rounded(.up)))
        DebugLog.i("Karaoke", String(format: "karaoke: separating %@ (%@ engine, model on CPU; %.0f Hz, stored at %.0f Hz, %.0f MB for the song)",
                                     source.label, separator.quality == .high ? "Alta qualita" : "Rapido",
                                     sampleRate, buffer.storageRate, Double(buffer.byteSize) / 1_000_000))
        DebugLog.i("Karaoke", "karaoke: reading the song \(reader.method.logName) (\(note))")
        await MainActor.run { job?.adopt(buffer, reader: reader, token: token) }

        var pause: Pause?
        var windows = 0
        var wholeSong = false
        var tail: VoiceTail?
        var pace = KaraokePace(quality: separator.quality)
        var resting = false

        while !Task.isCancelled {
            // How much of the song is on disk, and whether the player still reads this copy.
            if source.label != "file", let now = await cachedCopy(trackID) {
                guard now.label == source.label else {
                    DebugLog.i("Karaoke", "karaoke: the player moved from \(source.label) to \(now.label); separating that one")
                    return .anotherCopy
                }
                source.readyFraction = now.readyFraction
            }
            if Task.isCancelled { break }

            // Pauses: checked before every window, logged when they change.
            let player: (background: Bool, position: TimeInterval, playing: Bool, fromTheTop: Bool) = await MainActor.run {
                (UIApplication.shared.applicationState == .background, job?.engine.position ?? 0, job?.engine.isPlaying ?? false,
                 job?.readsFromTheTop ?? false)
            }
            if player.fromTheTop, reader.method != .fromTheTop { return .anotherReading }
            let playhead = max(0, min(player.position, duration))
            guard let start = nextWindow(in: buffer, playhead: playhead, lead: player.playing ? pace.expected : 0) else {
                // All in: the model goes; the voice stays on the deck and in step (``keepInStep``).
                if !wholeSong {
                    DebugLog.i("Karaoke", "karaoke: the whole song is separated (\(windows) windows)")
                    separator.release()
                    wholeSong = true
                }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                continue
            }
            let plan = separator.plan
            let from = max(0, start - plan.leadIn)
            let to = min(duration, start + plan.window + plan.leadOut)
            // A cached copy still downloading: separate only what is on disk, a few seconds short
            // of where its bytes end.
            let ready = source.readyFraction >= 1 ? duration : source.readyFraction * duration - 3
            let now: Pause? = player.background ? .background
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
                    pace.modelReleased()
                } else if pause != nil {
                    DebugLog.i("Karaoke", "karaoke: separation resumed")
                }
                pause = now
                let high = separator.quality == .high
                let hold: KaraokeVoiceState.Hold? = now == .memory ? .memory : now == .heat ? .heat : nil
                await MainActor.run { job?.report(token: token, hold: hold, waitingForSong: now == .caching, highQuality: high) }
            }
            if pause != nil {
                // The download is what the listener is waiting for: look again soon.
                try? await Task.sleep(nanoseconds: pause == .caching ? 1_000_000_000 : 3_000_000_000)
                continue
            }
            // Far enough ahead: wait. The large model leaves memory meanwhile, and comes back only
            // once a third of the lead is left, not for every window.
            if start > playhead + (resting ? aheadSeconds / 3 : aheadSeconds) {
                if !resting, separator.quality == .high {
                    separator.release()
                    pace.modelReleased()
                    resting = true
                }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                continue
            }
            resting = false

            // Less power once the voice is well ahead, sooner on a phone that is warm or saving it.
            let readyEnd = buffer.readyEnd(from: Int(playhead * sampleRate))
            let process = ProcessInfo.processInfo
            let threads = pace.chooseThreads(reserve: readyEnd >= buffer.frameCount ? .infinity : Double(readyEnd) / sampleRate - playhead,
                                             strained: process.isLowPowerModeEnabled || process.thermalState != .nominal)
            separator.threads = threads

            let clock = Date()
            let cpuBefore = processCPUSeconds()
            let voiceModel = separator
            let before = tail
            let outcome: WindowOutcome = await onQueue(decodeQueue) {
                separateWindow(reader: reader, from: from, to: to, start: start,
                               duration: duration, buffer: buffer, tail: before, separator: voiceModel)
            }
            if Task.isCancelled { break }
            let published: Int
            let reading: Double
            switch outcome {
            case .failed(let why) where separator.quality == .high:
                DebugLog.w("Karaoke", "karaoke: the high-quality model failed at \(Int(start)) s (\(why)); the bundled one goes on")
                separator.release()
                separator = KaraokeSeparator(threads: 2)
                pace = KaraokePace(quality: .fast)
                await MainActor.run { job?.report(token: token, highQuality: false) }
                continue
            case .failed(let why):
                return .failed("\(why) at \(Int(start)) s")
            case .done(let count, let rest, let seconds):
                published = count
                tail = rest
                reading = seconds
            }
            guard published > 0 else { return .failed("no progress at \(Int(start)) s") }
            windows += 1
            let wall = Date().timeIntervalSince(clock)
            let cpu = processCPUSeconds() - cpuBefore
            let end = min(start + plan.window, duration)
            let high = separator.quality == .high
            let reserve: Double = await MainActor.run {
                job?.separated(token: token, from: start, to: end, highQuality: high)
                let position = max(0, min(job?.engine.position ?? 0, duration))
                return Double(buffer.readyEnd(from: Int(position * sampleRate))) / sampleRate - position
            }
            DebugLog.i("Karaoke", String(format: "karaoke: voice ready %.0f–%.0f s (window %d in %.2f s, app CPU %.2f s, %.0f Hz, %.0f s ahead, read in %.2f s, threads %d)",
                                         start, end, windows, wall, cpu, sampleRate, max(reserve, 0), reading, threads))
            // What the large model costs this iPhone, once it is loaded and working.
            if high, windows <= 2 {
                let peak = AppHealthMonitor.peakFootprintBytes().map(AppHealthMonitor.megabytes) ?? "unknown"
                DebugLog.i("Karaoke", "karaoke: with the high-quality model loaded: \(AppHealthMonitor.snapshot()); at most \(peak) since launch")
            }
            if pace.tookTooLong(wall, window: plan.window, reserve: reserve) {
                DebugLog.i("Karaoke", "karaoke: the high-quality model can't keep up; the bundled one separates the rest of the song")
                separator.release()
                separator = KaraokeSeparator(threads: 2)
                pace = KaraokePace(quality: .fast)
                await MainActor.run { job?.report(token: token, highQuality: false) }
            }
        }
        return .stopped
    }

    /// Where the next window starts, seconds: the first part of the song not separated yet from
    /// where the playhead will be when the window is done (`lead` from now). Starting at the
    /// playhead itself would spend the window on music already gone by when it is ready, and the
    /// voice would come and go for the first half minute. Parts passed over are filled in last; nil
    /// when nothing is left.
    nonisolated static func nextWindow(in buffer: VocalStemBuffer, playhead: Double, lead: Double) -> Double? {
        let frames = [playhead + lead, playhead, 0].map { Int($0 * buffer.sampleRate) }
        return frames.lazy.compactMap { buffer.firstGap(from: $0) }.first.map { Double($0) / buffer.sampleRate }
    }

    /// Keeps the voice on the playing deck and measures it against what the player plays: at once
    /// after a start or a seek (the voice waits for it), then every ``alignmentCheckInterval``, or
    /// at once when the player's time moved.
    private nonisolated static func keepInStep(job: KaraokeStemJob?, token: UUID, buffer: VocalStemBuffer, reader: KaraokeSongReader) async {
        var measured: (start: Int, run: Int64)?
        var logged: (offset: Int, run: Int64, matched: Bool)?
        var lastCheck = Date.distantPast
        var steps: Int64 = 0
        var doubtful = false
        var moves = 0
        // Reading from the top takes a second or two far into a song, and stays in place.
        let interval = reader.method == .fromTheTop ? alignmentCheckInterval * 10 : alignmentCheckInterval
        while !Task.isCancelled {
            guard await MainActor.run(body: { job?.handOver(buffer) ?? false }) else { return }
            let aligned = buffer.isAligned
            // Paused, the same moment would be measured over and over.
            if let probe = buffer.readProbe(), measured.map({ $0 != (probe.start, probe.run) }) ?? true,
               !aligned || doubtful || buffer.timeSteps != steps || Date().timeIntervalSince(lastCheck) >= interval {
                let stepped = doubtful || buffer.timeSteps != steps
                // A step in the last moments is only half in the probe: once more after this.
                doubtful = buffer.timeSteps != steps
                steps = buffer.timeSteps
                measured = (probe.start, probe.run)
                lastCheck = Date()
                let known = buffer.offsetFrames
                var check = aligned
                    ? await onQueue(alignQueue) { measureAlignment(buffer: buffer, reader: reader, near: known) } : .noProbe
                if case .measured(_, let match, _) = check, match >= alignmentMatch {} else {
                    check = await onQueue(alignQueue) { measureAlignment(buffer: buffer, reader: reader) }
                }
                if case .measured(let offset, let match, let run) = check, !Task.isCancelled {
                    if match >= alignmentMatch {
                        if let last = logged, last.matched, last.run == run, !stepped, abs(last.offset - offset) > 2 {
                            moves += 1
                            if moves == 2, reader.method != .fromTheTop {
                                await MainActor.run { job?.readingMoved(token: token) }
                                return
                            }
                        }
                        buffer.confirm(offset: offset, run: run)
                        // A line for every start and seek, and for an offset that moved.
                        if logged.map({ $0.run != run || !$0.matched || abs($0.offset - offset) > 2 }) ?? true {
                            DebugLog.i("Karaoke", String(format: "karaoke: alignment with the player %+d frames (%.1f ms), match %.3f; the separated voice plays",
                                                         offset, Double(offset) / buffer.sampleRate * 1000, match))
                            logged = (offset, run, true)
                        }
                    } else if !aligned, logged.map({ $0.run != run }) ?? true {
                        // In step already, one unclear reading (a quiet passage) changes nothing.
                        DebugLog.i("Karaoke", String(format: "karaoke: alignment unclear (best %+d frames, match %.3f); the instant engine plays until it is",
                                                     offset, match))
                        logged = (offset, run, false)
                    }
                }
            }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
    }

    private nonisolated static func onQueue<T: Sendable>(_ queue: DispatchQueue, _ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: work()) }
        }
    }

    private enum WindowOutcome: Sendable {
        /// `reading`: how long decoding the stretch took, seconds.
        case done(published: Int, tail: VoiceTail?, reading: Double)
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
    /// when the window reaches it) into `buffer`.
    private nonisolated static func separateWindow(reader: KaraokeSongReader, from: Double, to: Double, start: Double,
                                                   duration: Double, buffer: VocalStemBuffer, tail: VoiceTail?,
                                                   separator: KaraokeSeparator) -> WindowOutcome {
        let clock = Date()
        guard var audio = reader.decode(from: from, to: to) else { return .failed("decode") }
        let reading = Date().timeIntervalSince(clock)
        guard abs(buffer.sampleRate - audio.sampleRate) < 0.5 else { return .failed("sample rate changed") }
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
        return .done(published: buffer.store(from: storeFrom, left: left, right: right), tail: rest, reading: reading)
    }

    enum AlignmentCheck: Sendable {
        /// `run`: the stretch of playback it was measured on.
        case measured(offset: Int, match: Float, run: Int64)
        case noProbe
    }

    /// The player's last half second (the probe) against the job's own decode of the same frames:
    /// the lag with the best normalised cross-correlation of the centre signal, anywhere in the
    /// search or, with `near`, close to that offset only.
    nonisolated static func measureAlignment(buffer: VocalStemBuffer, reader: KaraokeSongReader, near: Int? = nil) -> AlignmentCheck {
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
        guard to > from, let audio = reader.decode(from: from, to: to) else { return .noProbe }
        let offset = bestLag(player: probe.samples, playerStart: probe.start + centre, mine: audio.centre,
                             mineStart: audio.firstFrame, step: buffer.factor, search: search)
        return offset.map { .measured(offset: centre + $0.offset, match: $0.match, run: probe.run) } ?? .noProbe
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

    /// The app's CPU time so far (user + system, every thread), for the log: separation runs
    /// beside playback, and a glitch report should show whether it was busy then.
    private nonisolated static func processCPUSeconds() -> Double {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { return 0 }
        func seconds(_ time: timeval) -> Double { Double(time.tv_sec) + Double(time.tv_usec) / 1_000_000 }
        return seconds(usage.ru_utime) + seconds(usage.ru_stime)
    }
}

import AudioDSP
import AVFoundation
import BitChordCore
import os
import Playback
#if targetEnvironment(macCatalyst)
import CoreAudio // Where the Mac keeps UnsafeMutableAudioBufferListPointer.
#endif

// Plugs the AudioDSP chain into the engine's processing tap (Playback report: "DSP"), one chain
// per deck, and maps the listener's settings onto it.

/// What the stream resolver learned about each item's loudness, readable from the render thread.
///
/// Items played through the audio cache open as `.asset` sources, and an asset carries no
/// loudness figure: the resolved stream's `loudnessDb` would otherwise never reach the tap. The
/// source factory records it here as each stream resolves (before AVFoundation has a single
/// frame), and the processor falls back to it when the engine hands it nil.
final class StreamFactsBook: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: [String: Facts]())

    struct Facts: Hashable, Sendable {
        var loudnessDb: Double?
        var stream: ResolvedStream?
    }

    func record(itemID: String, stream: ResolvedStream) {
        lock.withLock { $0[itemID] = Facts(loudnessDb: stream.loudnessDb, stream: stream) }
    }

    /// Drops what an earlier resolve recorded for `itemID`, once the item plays a copy nothing resolved.
    func forget(itemID: String) {
        lock.withLock { $0[itemID] = nil }
    }

    func loudness(for itemID: String) -> Double? {
        lock.withLockIfAvailable { $0[itemID]?.loudnessDb } ?? nil
    }

    /// YouTube's figure per video id, whichever copy plays: an add-on's FLAC carries none of its
    /// own, and a track replayed from disk after a relaunch resolves nothing. Kept on disk.
    private struct TrackBook {
        var figures: [String: Double]
        /// Holds figures the disk doesn't have yet.
        var dirty = false
    }

    private let tracks: OSAllocatedUnfairLock<TrackBook>
    /// Writes the book when it is dirty; nil for one kept in memory only.
    private let save: (@Sendable () -> Void)?
    private let writer = DispatchQueue(label: "com.music.bitchord.loudness", qos: .utility)
    static let tracksKey = "loudness_db_by_track"
    static let trackLimit = 5_000

    init(defaults: UserDefaults? = nil) {
        let saved = defaults?.dictionary(forKey: Self.tracksKey) as? [String: Double] ?? [:]
        let tracks = OSAllocatedUnfairLock(initialState: TrackBook(figures: saved))
        self.tracks = tracks
        guard let defaults else {
            save = nil
            return
        }
        // Holds the lock's state, not the book, so a save still waiting never keeps the book alive.
        nonisolated(unsafe) let store = defaults
        save = {
            let figures: [String: Double]? = tracks.withLock { book in
                guard book.dirty else { return nil }
                book.dirty = false
                return book.figures
            }
            if let figures { store.set(figures, forKey: Self.tracksKey) }
        }
    }

    deinit { flushLoudness() }

    /// Writes any figure still waiting for its save, before the app may be suspended.
    func flushLoudness() {
        guard let save else { return }
        writer.sync(execute: save)
    }

    /// Records YouTube's figure for `videoId`. True when it's news, so a deck already playing the
    /// track without one can take it up.
    ///
    /// Saved a second later, off the caller's thread, with whatever else arrived meanwhile: the
    /// whole book (up to ``trackLimit`` figures) used to be written on the way to every new song
    /// (from K007-K/BitChord 1eda116).
    @discardableResult
    func noteLoudness(_ db: Double, forTrack videoId: String) -> Bool {
        let (isNews, needsSave) = tracks.withLock { book -> (Bool, Bool) in
            guard book.figures[videoId] != db else { return (false, false) }
            // ponytail: past the bound one arbitrary figure goes, not the oldest; an LRU if the
            // wrong one being forgotten ever matters.
            if book.figures.count >= Self.trackLimit, book.figures[videoId] == nil, let victim = book.figures.keys.first {
                book.figures.removeValue(forKey: victim)
            }
            book.figures[videoId] = db
            let wasDirty = book.dirty
            book.dirty = true
            return (true, !wasDirty)
        }
        if needsSave, let save { writer.asyncAfter(deadline: .now() + 1, execute: save) }
        return isNews
    }

    /// Render-thread safe: never blocks.
    func trackLoudness(_ videoId: String) -> Double? {
        tracks.withLockIfAvailable { $0.figures[videoId] } ?? nil
    }

    /// The figure for `item`: its own stream's, else its recording's.
    func loudness(for item: PlayableItem) -> Double? {
        loudness(for: item.id) ?? trackLoudness(item.trackID)
    }

    func stream(for itemID: String) -> ResolvedStream? {
        lock.withLock { $0[itemID]?.stream }
    }

    /// Keeps the book to the items still in play.
    func retain(only itemIDs: Set<String>) {
        lock.withLock { book in
            guard book.count > 16 else { return }
            book = book.filter { itemIDs.contains($0.key) }
        }
    }
}

extension AudioDSPSettings {
    /// The chain's settings from the listener's: EQ, stereo widening and loudness normalization.
    /// Skip silence is left to the engine's own live detector and look-ahead scan, so the chain's
    /// detector stays off rather than doing the same work twice.
    @MainActor
    static func from(_ settings: AppSettings) -> AudioDSPSettings {
        AudioDSPSettings(
            equalizer: EqualizerSettings(
                isEnabled: settings.equalizerEnabled,
                mode: EqualizerSettings.Mode(rawValue: settings.equalizerMode.rawValue) ?? .dynamic,
                toneX: settings.equalizerToneX,
                toneY: settings.equalizerToneY,
                isFocused: settings.equalizerFocused,
                balance: settings.equalizerBalance,
                bandsDb: settings.equalizerBands
            ),
            spatialAudio: settings.spatialAudio,
            loudnessNormalization: settings.loudnessNormalization,
            skipSilence: false,
            karaoke: settings.karaoke
        )
    }
}

/// One deck's DSP: the AudioDSP chain behind Playback's processor protocol.
final class AudioDSPProcessor: PlaybackAudioProcessor, @unchecked Sendable {
    let chain: DSPChain
    private let facts: StreamFactsBook
    /// Settings as last applied, read on the main actor to answer ``altersSignal(for:loudnessDb:)``.
    private let state = OSAllocatedUnfairLock(initialState: (settings: AudioDSPSettings(), automix: false))

    init(chain: DSPChain = DSPChain(), facts: StreamFactsBook) {
        self.chain = chain
        self.facts = facts
    }

    /// Any thread. Pushes the listener's settings onto the chain.
    func apply(_ settings: AudioDSPSettings, automix: Bool) {
        state.withLock { $0 = (settings, automix) }
        chain.apply(settings)
    }

    // MARK: PlaybackAudioProcessor

    func prepare(format: AudioTapFormat, maximumFrames: Int) {
        chain.configure(sampleRate: format.sampleRate, channelCount: format.channelCount)
    }

    func beginItem(_ item: PlayableItem, loudnessDb: Double?) {
        let figure = loudnessDb ?? facts.loudness(for: item)
        _ = began.withLockIfAvailable { $0 = (item.trackID, figure != nil) }
        chain.loudness.setTrackLoudness(figure)
        // A karaoke stem was made for one item's audio; this one waits for its own.
        chain.vocals.detachStem()
    }

    /// The track this chain last began, and whether it had a figure then.
    private let began = OSAllocatedUnfairLock<(trackID: String, hadFigure: Bool)?>(initialState: nil)

    /// Main actor. YouTube's figure for `videoId` arrived after its item began (an add-on's copy
    /// won the race, or the track played from disk): applied now if this chain is on that track
    /// and began without one (Android's `LOUDNESS_RETRY_MS`), rather than the whole track playing
    /// un-normalised.
    func loudnessArrived(forTrack videoId: String) {
        let waiting = began.withLock { state -> Bool in
            guard let current = state, current.trackID == videoId, !current.hadFigure else { return false }
            state = (videoId, true)
            return true
        }
        guard waiting, let figure = facts.trackLoudness(videoId) else { return }
        chain.loudness.setTrackLoudness(figure)
    }

    func process(_ buffers: UnsafeMutableAudioBufferListPointer, frameCount: Int, format: AudioTapFormat, timing: AudioTapTiming) {
        chain.process(bufferList: buffers.unsafeMutablePointer, frameCount: frameCount,
                      sourceFramePosition: timing.sourceFramePosition, sourceFrameCount: timing.sourceFrameCount)
        if timing.isEndOfStream { chain.finish() }
    }

    func setTransitionFilter(_ cutoffs: TransitionFilterCutoffs) {
        if cutoffs.isOpen {
            chain.transition.open()
        } else {
            chain.transition.setCutoffs(lowPassHz: cutoffs.lowPassHz, highPassHz: cutoffs.highPassHz)
        }
    }

    func reset() {
        chain.reset()
    }

    /// Whether the chain would change `item`'s samples: EQ, widening, a normalization gain other
    /// than 0 dB, or Automix (whose transition filter may ride the item). A lossless item for which
    /// this is false plays with no tap, so the pipeline dialog can honestly say "unaltered".
    func altersSignal(for item: PlayableItem, loudnessDb: Double?) -> Bool {
        let (settings, automix) = state.withLock { $0 }
        if karaokeEngaged.withLock({ $0 }) { return true }
        return Self.alters(settings: settings, automix: automix, loudnessDb: loudnessDb ?? facts.loudness(for: item))
    }

    /// Set once the karaoke slider leaves the centre, cleared when the next song starts it back
    /// there: items opened in between keep their tap, so dragging the slider through the centre
    /// never swaps a playing item's audio path.
    private let karaokeEngaged = OSAllocatedUnfairLock(initialState: false)

    /// Main actor. The karaoke slider (``VocalReducer/balance``), ramped on the audio thread.
    func setKaraokeBalance(_ balance: Float) {
        chain.vocals.balance = balance
        if balance != 0 { karaokeEngaged.withLock { $0 = true } }
    }

    /// Main actor. A new song: the slider back at the centre, and items opened from now on play
    /// as the other settings say (lossless with no tap again).
    func releaseKaraoke() {
        chain.vocals.balance = 0
        karaokeEngaged.withLock { $0 = false }
    }

    /// Main actor. The separated voice of `trackID` for the karaoke slider's "Rapido" engine; only
    /// the chain playing that track takes it, the other lets go of any it had. Nil lets go.
    func setKaraokeStem(_ stem: VocalStemBuffer?, forTrack trackID: String?) {
        let playing = began.withLock { $0?.trackID }
        let mine = stem != nil && trackID != nil && playing == trackID
        let current = chain.vocals.stem
        if mine {
            // Handed over again only when it changed or a new item detached it.
            if current !== stem || chain.vocals.isStemDetached { chain.vocals.setStem(stem) }
        } else if current != nil {
            chain.vocals.setStem(nil)
        } else {
            chain.vocals.releaseRetiredStems()
        }
    }

    /// Main actor. Whether this chain began `trackID` last with its stem attached and is reading it,
    /// and when it last ran.
    func karaokeStemState(forTrack trackID: String) -> (attached: Bool, fallback: VocalReducer.StemFallback, lastBlock: UInt64)? {
        guard began.withLock({ $0?.trackID }) == trackID else { return nil }
        let attached = chain.vocals.stem != nil && !chain.vocals.isStemDetached
        return (attached, chain.vocals.stemFallback, chain.vocals.lastBlockTime)
    }

    /// Main actor. Frames played off centre on the separated voice and on the instant estimate
    /// since the last call.
    func takeKaraokeEngineFrames() -> (stem: Int64, estimate: Int64) {
        chain.vocals.takeEngineFrames()
    }

    static func alters(settings: AudioDSPSettings, automix: Bool, loudnessDb: Double?) -> Bool {
        if settings.equalizer.isEnabled || settings.spatialAudio || settings.karaoke || automix { return true }
        let readout = LoudnessNormalizer.readout(enabled: settings.loudnessNormalization, loudnessDb: loudnessDb)
        if let gain = readout.gainDb, gain != 0 { return true }
        return false
    }

    /// The normalization readout for the pipeline sheet's Gain and Measured rows: the gain that
    /// would apply, and the figure it came from. Nil when normalization is off or the track's
    /// figure isn't known — the same test ``altersSignal(for:loudnessDb:)`` makes.
    func loudnessReadout(for item: PlayableItem, loudnessDb: Double?) -> LoudnessReadout? {
        let (settings, _) = state.withLock { $0 }
        guard settings.loudnessNormalization else { return nil }
        let readout = LoudnessNormalizer.readout(enabled: true, loudnessDb: loudnessDb ?? facts.loudness(for: item))
        return readout.isActive ? readout : nil
    }
}

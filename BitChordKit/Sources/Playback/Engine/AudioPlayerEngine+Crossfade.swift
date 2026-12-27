import AudioCache
import AudioDSP
import AVFoundation
import BitChordCore

extension AudioPlayerEngine: CrossfadeHost {
    var activeTransitionDeck: TransitionDeck { active }
    var standbyTransitionDeck: TransitionDeck { standby }

    /// The current item, once its entry is on the session deck.
    var transitionCurrentItem: PlayableItem? {
        guard let entry = active.current, entry.item.id == currentItem?.id else { return nil }
        return entry.item
    }

    var transitionUpcomingItem: PlayableItem? { upcomingItem }

    var transitionCurrentEnd: TimeInterval? { active.current?.effectiveEnd }

    var transitionUpcomingDuration: TimeInterval? {
        if let queued = active.queued, queued.item.id == upcomingItem?.id, let length = queued.duration { return length }
        return upcomingItem?.duration
    }

    var crossfadeSeconds: TimeInterval { crossfadeDuration }
    var automixActive: Bool { automixEnabled }
    var sleepsAfterCurrentTrack: Bool { sleepTimer?.afterTrack == true }
    var playbackSpeed: Float { rate }
    var now: TimeInterval { clock.now }

    func armIncoming(_ item: PlayableItem, cue: TimeInterval, rate: Float) {
        armIncoming(item, cue: cue, rate: rate, splice: nil)
    }

    func armIncoming(_ item: PlayableItem, cue: TimeInterval, rate: Float, splice: LoopMixSplice?) {
        let deck = standby
        armTask?.cancel()
        deck.retire(rate: rate)
        deck.volume = 0
        armTask = Task { [weak self] in
            guard let self else { return }
            do {
                let entry = try await self.makeEntry(for: item, on: deck, preciselyTimed: cue > 0.05, cue: cue)
                guard self.crossfade.armedIncomingID == item.id, deck === self.standby else { return }
                var at = cue
                if self.skipSilence, cue <= 0.05, let lead = await self.leadingSkipTarget(for: item.id) { at = lead }
                guard self.crossfade.armedIncomingID == item.id, deck === self.standby else { return }
                // On the tap before the item is prerolled: the first buffers it renders are
                // already the loop mix's silence.
                if let splice { entry.tap?.setLoopSplice(splice) }
                deck.pause()
                deck.volume = 0
                deck.rate = rate
                deck.setCurrent(entry, at: at)
                deck.preroll()
                try await Task.sleep(for: Self.armedReadyLimit)
                guard self.crossfade.armedIncomingID == item.id, deck === self.standby, deck.current === entry, deck.isFindingItsCue else { return }
                PlaybackLog.warning("\(item.id) was given to the player \(Self.armedReadyLimit) ago and is still finding its cue; "
                    + "taking it back: \(self.describe(deck))", about: item.trackID)
                self.crossfade.onArmFailed(itemID: item.id)
            } catch is CancellationError {
                return
            } catch {
                PlaybackLog.warning("arming \(item.id) failed: \(error)", about: item.trackID, error: error)
                self.crossfade.onArmFailed(itemID: item.id)
            }
        }
    }

    /// How long the player gets to find a cue whose audio is on disk. iOS's player service
    /// answers a stuck item by ending itself about 10 s in, and every player in the app goes with it.
    static let armedReadyLimit: Duration = .seconds(7)

    /// How much of a song, of `length` seconds, is on disk before the player is asked to open it at
    /// `cue`: room for a few seconds past it, and for an opening that takes more bytes than the average.
    nonisolated static func fraction(before cue: TimeInterval, of length: TimeInterval) -> Double {
        guard length > 0 else { return 1 }
        return min(1, (cue * 1.25 + 5) / length)
    }

    /// Returns once the audio up to `cue` is on disk. The player looks for the sample at the cue as soon
    /// as it has the item, in a call that holds up iOS's player service until the bytes are there: five
    /// times on 2026-12-25 it waited past the service's own limit, and every player in the app was lost
    /// for up to 8 s. So the wait happens here, where nothing else waits behind it.
    func waitForCue(_ cue: TimeInterval, of item: PlayableItem, in asset: AVURLAsset) async throws {
        let queued = active.queued.flatMap { $0.item.id == item.id ? $0.duration : nil }
        guard let length = queued ?? item.duration, length > 0 else { return }
        let fraction = Self.fraction(before: cue, of: length)
        let missing = await AudioStreamCache.bytesMissing(of: asset, before: fraction)
        guard missing != 0 else { return }
        let started = ContinuousClock.now
        try await AudioStreamCache.fetchOpening(of: asset, fraction)
        guard let missing else { return }
        PlaybackLog.debug("\(item.id): \(missing) bytes before the cue at \(String(format: "%.1f", cue))s weren't on disk; "
            + "there after \(TrackLog.ms(since: started))ms", about: item.trackID)
    }

    /// Starts on the audio up to `cue` before the transition is due. Asked on every tick; once per copy
    /// and cue is enough.
    func prepareIncoming(_ item: PlayableItem, cue: TimeInterval) {
        guard cue > 0.05, let asset = openedAudio[item.id]?.asset else { return }
        if let preparedCue, preparedCue.asset === asset, abs(preparedCue.cue - cue) < 1 { return }
        preparedCue = (asset, cue)
        cueTask?.cancel()
        // A failure here is the arm's to report, if it is still one by then.
        cueTask = Task { [weak self] in try? await self?.waitForCue(cue, of: item, in: asset) }
    }

    func handOffToStandby() {
        let outgoing = active
        let incoming = standby
        active = incoming
        standby = outgoing
        let before = HandoffTrace.Before(hadQueued: outgoing.queued != nil, action: outgoing.player.actionAtItemEnd)
        // The outgoing deck runs up to its track's natural end, where the queue player would advance
        // into the next track — the one now playing on the other deck — a second time, on top of
        // itself. With nothing queued it stops there instead, which the controller reads as the tail
        // being spent.
        outgoing.stopAdvancingToQueued()
        updateAdvancePolicy()
        guard let entry = incoming.current else { return }
        PlaybackLog.debug("handoff at cue=\(incoming.position)s out=\(outgoing.position)s", about: entry.item.trackID)
        HandoffTrace.start(outgoing: outgoing, incoming: incoming, before: before, about: entry.item.trackID)
        itemBecameCurrent(entry.item, reason: .crossfade)
        entryBecameCurrent(entry)
    }

    func describe(_ deck: TransitionDeck) -> String {
        guard let deck = deck as? PlaybackDeck else { return "" }
        return deck.current.map(deck.bufferReport) ?? "still being opened"
    }

    func retire(_ deck: TransitionDeck) {
        guard let deck = deck as? PlaybackDeck else { return }
        if deck === standby { armTask?.cancel() }
        deck.retire(rate: rate)
    }

    /// Undoes an Automix blend's tempo match in one change. It was eased back over four seconds in
    /// sixteen steps, but every rate change on a playing deck stops the song for a moment (about
    /// 50 ms on the phone, 1.11.137's log): the song stuttered, its seconds standing still, after
    /// every blend played off tempo.
    func setRate(_ rate: Float, on deck: TransitionDeck) {
        guard let deck = deck as? PlaybackDeck else { return }
        let from = deck.rate
        deck.rate = rate
        if deck === active, from != rate { measureTempoReturn(on: deck, from: from, to: rate) }
    }

    /// One line a second after the tempo went back: how much of the song the change cost.
    private func measureTempoReturn(on deck: PlaybackDeck, from: Float, to rate: Float) {
        guard let entry = deck.current else { return }
        let wall = ProcessInfo.processInfo.systemUptime
        let media = deck.player.currentTime().seconds
        Task { @MainActor [weak deck] in
            try? await Task.sleep(for: .seconds(1))
            // A pause, a seek, another song or another speed since: nothing to compare.
            guard let deck, deck.current === entry, deck.isPlaying, deck.player.rate == rate else { return }
            let moved = deck.player.currentTime().seconds - media
            let lost = (ProcessInfo.processInfo.systemUptime - wall) * Double(rate) - moved
            guard lost.isFinite, abs(lost) < 1 else { return }
            PlaybackLog.debug("tempo back from \(String(format: "%.3f", from)) to \(String(format: "%.3f", rate)) in one change: "
                + "\(Int((lost * 1_000).rounded())) ms of the song lost", about: entry.item.trackID)
        }
    }

    func finishSleepFade(on deck: TransitionDeck) {
        deck.playWhenReady = false
        deck.volume = 1
        if (deck as? PlaybackDeck) === active {
            setPlayWhenReady(false)
            updatePlayingState()
            publishNowPlaying()
            checkpoint()
        }
        cancelSleepTimer()
    }

    func transitionStateChanged(isTransitioning: Bool) {
        self.isTransitioning = isTransitioning
        // A speed change that arrived mid-transition lands now.
        if !isTransitioning {
            active.rate = rate
            standby.rate = rate
        }
    }

    func mixInProgressChanged(_ inProgress: Bool) {
        if isSmartMixInProgress != inProgress { isSmartMixInProgress = inProgress }
    }

    func transitionWindowChanged(_ window: TransitionWindow?) {
        if transitionWindow != window { transitionWindow = window }
    }

    // MARK: Loop mix

    var loopMixAllowed: Bool { rate == 1 && !skipSilence }

    func loopMixInfo(of deck: TransitionDeck) -> LoopMixDeckInfo? {
        guard let deck = deck as? PlaybackDeck, let entry = deck.current, let tap = entry.tap else { return nil }
        let gainDb = deck.binding.processor?.loudnessReadout(for: entry.item, loudnessDb: entry.loudnessDb)?.gainDb
        let gain = gainDb.map { powf(10, $0 / 20) } ?? 1
        return LoopMixDeckInfo(sampleRate: tap.currentFormat?.sampleRate ?? entry.trackFormat.sampleRate, gain: gain)
    }

    @discardableResult
    func setLoopSplice(_ splice: LoopMixSplice?, on deck: TransitionDeck) -> Bool {
        guard let deck = deck as? PlaybackDeck, let tap = deck.current?.tap else { return false }
        tap.setLoopSplice(splice)
        return true
    }

    func startInStep(_ deck: TransitionDeck, with other: TransitionDeck, at otherTime: TimeInterval) -> Bool {
        guard let deck = deck as? PlaybackDeck, let other = other as? PlaybackDeck else { return false }
        return deck.start(inStepWith: other, at: otherTime, margin: 0.05)
    }

    func settleSession(at position: TimeInterval) {
        seek(to: position)
    }
}

/// Both decks in the second and a half after a crossfade's handoff, as one log line.
///
/// The 1.11.82 log showed the outgoing track losing about half a second of audio just after most
/// handoffs (`Glitch` hiccups on the outgoing deck, Bluetooth). Which player stopped, for how long,
/// and whether the handoff had just changed the outgoing player's queue is what tells the causes
/// apart; this reads it off the players at fixed moments. Main thread only, a handful of property
/// reads per moment, nothing on the audio thread.
@MainActor
enum HandoffTrace {
    struct Before {
        /// The outgoing deck still held the next track queued (the handoff then stops it advancing).
        var hadQueued: Bool
        var action: AVPlayer.ActionAtItemEnd
    }

    /// Milliseconds after the handoff at which both decks are read.
    static let moments: [Int] = [0, 250, 500, 750, 1_000, 1_500]

    static func start(outgoing: PlaybackDeck, incoming: PlaybackDeck, before: Before, about track: String) {
        let after = outgoing.player.actionAtItemEnd
        Task { @MainActor [weak outgoing, weak incoming] in
            let start = ContinuousClock.now
            var readings: [String] = []
            for moment in moments {
                try? await Task.sleep(until: start + .milliseconds(moment), clock: .continuous)
                guard let outgoing, let incoming else { return }
                readings.append("+\(moment) out \(describe(outgoing)) in \(describe(incoming))")
            }
            guard let outgoing else { return }
            PlaybackLog.debug("handoff trace, outgoing deck \(outgoing.id.rawValue) "
                + "(queued item: \(before.hadQueued ? "yes" : "no"), at item end: \(name(before.action)) → \(name(after))): "
                + readings.joined(separator: " | "), about: track)
        }
    }

    /// `244.180s r1.00 tb1.00 playing`: position, player rate, the item's timebase rate, status.
    static func describe(_ deck: PlaybackDeck) -> String {
        let time = deck.player.currentTime()
        let position = time.isNumeric && time.seconds.isFinite ? String(format: "%.3f", time.seconds) : "-"
        let timebase = deck.player.currentItem?.timebase.map { String(format: "%.2f", CMTimebaseGetRate($0)) } ?? "-"
        let status = switch deck.player.timeControlStatus {
        case .playing: "playing"
        case .paused: "paused"
        default: "waiting"
        }
        return "\(position)s r\(String(format: "%.2f", deck.player.rate)) tb\(timebase) \(status) g\(String(format: "%.2f", deck.volume))"
    }

    static func name(_ action: AVPlayer.ActionAtItemEnd) -> String {
        switch action {
        case .advance: "advance"
        case .pause: "pause"
        case .none: "none"
        @unknown default: "other"
        }
    }
}

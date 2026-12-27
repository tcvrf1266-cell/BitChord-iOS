import AVFoundation
import BitChordCore

/// What ``AudioPlayerEngine/replaceCurrent(with:ifNotReady:)`` does when the copy isn't ready to
/// cross over in time while the track plays.
public enum SwapFallback: Sendable {
    /// Cut over to it, as a load does: the copy has to replace the playing one (a revert the
    /// listener asked for, a reopen).
    case cut
    /// Keep playing the copy that plays now and let this one go (``AudioPlayerEngine/abandonedSwap``
    /// names it): a quality upgrade isn't worth a gap. Paused, the cut is silent, so it's still made.
    case keepPlaying
}

extension AudioPlayerEngine {
    /// How far ahead of the playhead a copy being swapped in is cued: room to open it and buffer
    /// there while the playing copy carries on. Doubled each time the playhead gets there first.
    static let swapLead: TimeInterval = 2
    /// The longest a swap holds the standby deck before it falls back to a cut.
    static let swapDeadline: Duration = .seconds(8)
    /// The crossover between the two copies once both are sounding: short enough to hide nothing,
    /// long enough not to click. 80 ms in eight steps was heard as a small jolt at swaps that
    /// lined up to the millisecond (2026-12-12); 200 ms in twenty is smoother and, with the copies
    /// in step, hides no more of the music.
    static let swapFade: TimeInterval = 0.2
    static let swapFadeSteps = 20
    /// How late past its cue the copy may still start: the two then sound this far apart for the
    /// crossover, where any more would be heard as a repeat.
    static let swapSlack: TimeInterval = 0.05
    /// How far ahead of the cue the handover begins at least, so its synchronized start has time to
    /// be scheduled.
    static let swapSyncLead: TimeInterval = 0.25
    /// The least time ahead a synchronized start is scheduled in; with less, the copy starts plainly.
    static let swapSyncMargin: TimeInterval = 0.1

    /// Moves the current track onto `item`, another copy of the same recording on the same
    /// timeline (a quality upgrade, a revert to YouTube's own), with no gap in the audio.
    ///
    /// ``load(_:startingAt:playWhenReady:)`` cuts first: it empties the session deck, then opens
    /// the copy and buffers at the playhead in silence, which for a remote lossless copy was a
    /// second or two. Here the copy opens on the standby deck, cued ``swapLead`` ahead of
    /// the playhead and prerolled there while the current copy plays on. When the playhead reaches
    /// the cue the standby starts, the two cross over in ``swapFade``, and the session moves onto
    /// it. Transitions are held meanwhile (``transitionsSuspended``), so a crossfade can't take
    /// the standby deck from under it.
    ///
    /// Paused, or mid-transition, it reopens as `load` does: there is nothing to hear, or the
    /// standby deck is the blend's. A copy that isn't ready within ``swapDeadline`` (a dead server,
    /// a playhead stuck buffering) is cut over to the same way with ``SwapFallback/cut``; with
    /// ``SwapFallback/keepPlaying`` the track plays on where it is and the copy is let go. If the
    /// queue moves on first, the copy is dropped.
    ///
    /// `contentOffset` is where the copy's audio sits against the playing one's (copy time =
    /// playing time + offset): two uploads of one recording rarely start on the same sample, and
    /// crossing over on the same timestamp of both was heard as a hiccup, a sliver skipped or
    /// repeated. The copy is cued and started that far along its own timeline instead.
    public func replaceCurrent(with item: PlayableItem, ifNotReady fallback: SwapFallback = .cut,
                               contentOffset: TimeInterval = 0) {
        cancelSwap()
        lastSwap = nil
        abandonedSwap = nil
        guard let replacing = currentItem?.id, isPlaying, active.current?.item.id == replacing, !crossfade.isTransitioning else {
            // Meant to be playing but not sounding right now (a moment's buffering) or mid-blend:
            // a load here is a cut mid-song, which an upgrade isn't worth either. It's let go like
            // a copy that wasn't ready (04pril/BitChord-iOS 1feebcb9). Paused, the cut is silent.
            if fallback == .keepPlaying, playWhenReady, currentItem != nil {
                PlaybackLog.info("\(item.id) not swapped in: the playing copy can't cross over now, so it plays on",
                                 about: item.trackID)
                abandonedSwap = item.id
                return
            }
            load(item, startingAt: max(position + contentOffset, 0), playWhenReady: nil)
            return
        }
        swapGeneration += 1
        let generation = swapGeneration
        let deck = standby
        swapTask = Task { [weak self] in
            // Dropped before it began: the standby deck may already be somebody else's.
            guard !Task.isCancelled, let self else { return }
            let started = ContinuousClock.now
            let crossed = await self.crossOver(to: item, on: deck, replacing: replacing, offset: contentOffset)
            guard !Task.isCancelled, self.swapGeneration == generation else { return }
            self.swapTask = nil
            if crossed {
                PlaybackLog.info("swapped \(replacing) for \(item.id) with no gap, \(TrackLog.ms(since: started))ms after it was asked for",
                                 about: item.trackID)
                return
            }
            if deck === self.standby { deck.retire(rate: self.rate) }
            guard self.currentItem?.id == replacing else { return }
            // Still playing: a cut now is heard as silence mid-song (4.2 s on a 172 MB FLAC that
            // wasn't whole on disk), which an upgrade isn't worth. The copy plays on instead.
            if fallback == .keepPlaying, self.playWhenReady {
                PlaybackLog.warning("\(item.id) wasn't ready to swap in after \(TrackLog.ms(since: started))ms; "
                    + "\(replacing) plays on rather than cut over mid-song", about: item.trackID)
                self.abandonedSwap = item.id
                return
            }
            PlaybackLog.warning("\(item.id) wasn't ready to swap in after \(TrackLog.ms(since: started))ms; cutting over", about: item.trackID)
            self.load(item, startingAt: max(self.position + contentOffset, 0), playWhenReady: nil)
        }
    }

    /// Drops a swap in flight (for a new one, a load, a stop): the standby deck it held is emptied
    /// and the session deck back at full volume, whatever point the crossover had reached. All of the
    /// clearing up is here: the dropped swap itself resumes later, when either deck may be playing
    /// something else, and leaves them alone (the case found in K007-K/BitChord 8722bf0).
    func cancelSwap() {
        guard let task = swapTask else { return }
        task.cancel()
        swapTask = nil
        standby.player.automaticallyWaitsToMinimizeStalling = true
        standby.retire(rate: rate)
        active.volume = 1
    }

    /// Opens `item` on `deck`, cues it ahead of the playhead until it's ready there in time, then
    /// starts it and hands the session over. False when it never got there, or the session left
    /// `replacing` (a skip, a stop) on the way.
    private func crossOver(to item: PlayableItem, on deck: PlaybackDeck, replacing: String, offset: TimeInterval) async -> Bool {
        let deadline = ContinuousClock.now + Self.swapDeadline
        deck.retire(rate: rate)
        deck.volume = 0
        // Precisely timed: the copy is cued mid-song, and the two have to meet on the same moment.
        // The open counts against the deadline: a stalled source must not hold the standby deck, and
        // every transition with it, for as long as its server takes to give up.
        let opened = await openWithin(deadline) { [weak self] in
            try await self?.makeEntry(for: item, on: deck, preciselyTimed: true)
        }
        guard let entry = opened else { return false }
        var lead = Self.swapLead
        var cue: TimeInterval?
        while ContinuousClock.now < deadline {
            guard !Task.isCancelled, currentItem?.id == replacing, deck === standby else { return false }
            // Paused (nothing to hear: the cut is as good), or the copy failed to load: no point
            // waiting out the deadline.
            if !playWhenReady || (cue != nil && deck.isIdle) { return false }
            let session = active
            let at = session.position
            // A deck told to play is heard this long after, in the track's own seconds; and no less
            // than the time a synchronized start needs to be scheduled in (see `handOver`).
            let latency = max(crossfade.startLatency, Self.swapSyncLead) * Double(rate)
            // How far past the playhead the copy is cued. A copy with less lead-in than the playing
            // one (a negative offset) can't be cued before its own beginning: further, then.
            let ahead = max(lead, -offset + lead - at)
            if let target = cue, deck.current === entry, target - at <= ahead + 1 {
                let late = at - (target - latency)
                if late >= Self.swapSlack || (late >= 0 && !deck.isReadyToPlay) {
                    // The playhead got there first: cue further ahead.
                    lead = min(lead * 2, 6)
                    cue = nil
                    continue
                }
                if late >= 0, playWhenReady {
                    return await handOver(to: entry, on: deck, at: target, from: session, replacing: replacing, offset: offset)
                }
            } else {
                // Not cued yet, or a seek moved the playhead away from the cue.
                let next = at + ahead
                // Too near the end to cue ahead of the playhead: the cut, now, rather than a cue
                // past the end that never gets ready while transitions are held.
                if let end = entry.effectiveEnd, next + offset >= end - 1 { return false }
                cue = next
                deck.pause()
                deck.volume = 0
                deck.rate = rate
                if deck.current === entry { deck.seek(to: next + offset) } else { deck.setCurrent(entry, at: next + offset) }
                deck.preroll()
            }
            guard (try? await Task.sleep(for: .milliseconds(10))) != nil else { return false }
        }
        return false
    }

    /// `open`'s entry; nil if it failed or hadn't finished by `deadline`. Returns at the deadline even
    /// when the open ignores cancellation (an AVFoundation load can): the open is cancelled and
    /// whatever it hands back later is dropped (maanya145/BitChord-iOS 1.3).
    private func openWithin(_ deadline: ContinuousClock.Instant,
                            _ open: @escaping @MainActor () async throws -> DeckEntry?) async -> DeckEntry? {
        let result = SwapOpen()
        let opening = Task { @MainActor in
            result.entry = try? await open()
            result.done = true
        }
        while !result.done {
            guard ContinuousClock.now < deadline, (try? await Task.sleep(for: .milliseconds(10))) != nil else {
                opening.cancel()
                return nil
            }
        }
        return result.entry
    }

    /// Starts `deck` (silent), waits for it to be heard at `cue`, crosses the two over and moves the
    /// session onto it.
    private func handOver(to entry: DeckEntry, on deck: PlaybackDeck, at cue: TimeInterval, from session: PlaybackDeck,
                          replacing: String, offset: TimeInterval) async -> Bool {
        // Still the swap it began as: playing, on the same item and decks, and the two copies
        // still at the same point. They differ by at most the start latency plus the crossover;
        // more is a seek that moved only the session deck, and the fallback cut then lands where
        // the listener sought.
        let agreement = max(crossfade.startLatency, Self.swapSyncLead) * Double(rate) + Self.swapFade + 0.15
        func stillOn() -> Bool {
            !Task.isCancelled && playWhenReady && currentItem?.id == replacing && active === session && standby === deck
                && abs(session.position + offset - deck.position) < agreement
        }
        // In step with the session deck by the host clock, so the copy is heard at the cue exactly
        // when the session is, whatever each deck's or the route's latency. Timed off the measured
        // latency instead, a copy that took longer to sound (a Bluetooth route) came in behind the
        // playhead and a moment was heard twice. A playlist starts the old way.
        // Stall-waiting, which a synchronized start has to switch off, is back on however this ends
        // (`cancelSwap` sees to it for a dropped swap, which must not touch the decks any more).
        defer { if !Task.isCancelled { deck.player.automaticallyWaitsToMinimizeStalling = true } }
        let inStep = deck.start(inStepWith: session, at: cue, margin: Self.swapSyncMargin)
        if !inStep {
            // Timed off the measured latency, as before, not the scheduling lead the trigger allows.
            let measured = crossfade.startLatency * Double(rate)
            let due = ContinuousClock.now + .seconds(1) + .seconds(max(cue - session.position, 0) / Double(rate))
            while session.position < cue - measured {
                guard ContinuousClock.now < due, stillOn(), (try? await Task.sleep(for: .milliseconds(5))) != nil else { return false }
            }
            deck.play()
        }
        let sounding = ContinuousClock.now + .seconds(1) + .seconds(max(cue - session.position, 0) / Double(rate))
        while !(deck.isPlaying && deck.position > cue + offset) {
            guard ContinuousClock.now < sounding, stillOn(), (try? await Task.sleep(for: .milliseconds(5))) != nil else {
                if !Task.isCancelled { deck.pause() }
                return false
            }
        }
        // Sounding: stall-waiting back on now, not only once the handover returns.
        deck.player.automaticallyWaitsToMinimizeStalling = true
        // Where the copy stands against the playing one as the fade begins: the swap's position,
        // pinned by the tests and the first thing to read in the log when a swap is heard to repeat.
        let skew = deck.position - offset - session.position
        PlaybackLog.info("swap crossover: the copy is \(Int((abs(skew) * 1_000).rounded()))ms \(skew < 0 ? "behind" : "ahead of") the playing one, "
            + (inStep ? "started in step by the host clock" : "started by the measured latency")
            + (offset != 0 ? ", its audio \(Int((offset * 1_000).rounded()))ms along its own timeline" : ""), about: entry.item.trackID)
        logClock("the swap's crossover", on: deck)
        // Equal gain, not equal power: the two copies are the same recording in step, so their
        // signals add coherently. Equal power (0.71 + 0.71 at the middle) made the middle of the
        // crossover about 3 dB louder than either copy, a bump heard as a jolt; equal gain keeps
        // the level flat.
        let steps = Self.swapFadeSteps
        for step in 1...steps {
            let progress = Float(step) / Float(steps)
            deck.volume = progress
            session.volume = 1 - progress
            guard (try? await Task.sleep(for: .seconds(Self.swapFade / Double(steps)))) != nil, stillOn() else {
                // Paused, or sought: the copy goes quiet and the session deck back to full volume. A
                // dropped swap leaves both as `cancelSwap`, and whoever has them now, set them.
                if !Task.isCancelled {
                    deck.pause()
                    session.volume = 1
                }
                return false
            }
        }
        active = deck
        standby = session
        lastSwap = (skew, inStep)
        deck.volume = 1
        session.retire(rate: rate)
        session.volume = 1
        updateAdvancePolicy()
        itemBecameCurrent(entry.item, reason: .requested)
        recovery.itemBecameAudible(entry.item.id)
        entryBecameCurrent(entry)
        return true
    }
}

/// The open a swap is waiting on, filled in when it finishes.
@MainActor
private final class SwapOpen {
    var entry: DeckEntry?
    var done = false
}

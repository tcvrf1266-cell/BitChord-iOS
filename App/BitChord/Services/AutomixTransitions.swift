import Automix
import BitChordCore
import Foundation
import Lyrics
import Observation
import Playback
import Sources

// Ports the Automix half of playback/CrossfadeController.kt (`considerSmartTransition`,
// `requestAnalysisAround`, `publishAnalysisState`) and PlaybackService.kt's analyzer wiring: the
// engine asks for a transition every idle tick, this answers with Automix's plan as the engine's
// plain-data TransitionSpec, and asks the analyzer for both sides of the pair as it goes.

/// What the planner reads from the analyzer. ``TrackAnalyzer`` in the app; recorded analyses in
/// tests.
@MainActor
protocol AutomixAnalysisProviding: AnyObject {
    func analysis(for trackId: String) -> TrackAnalysis
    func state(of trackId: String) -> AutomixAnalysisState
    func request(trackId: String, uri: URL, durationSeconds: Double)
    /// When the transition the analyses are for can begin, in seconds from now, for the automatic
    /// performance mode.
    func noteTransition(in seconds: TimeInterval?)
    /// The file a loop mix decodes the track from, while the player plays the analysed copy.
    func loopMixSource(trackId: String, uri: URL) -> URL?
}

extension AutomixAnalysisProviding {
    func noteTransition(in seconds: TimeInterval?) {}
    func loopMixSource(trackId: String, uri: URL) -> URL? { nil }
}

extension TrackAnalyzer: AutomixAnalysisProviding {}

/// Where the current Automix pair stands, for stats for nerds and the scrubber.
struct AutomixPairStatus: Hashable {
    var currentId: String
    var nextId: String
    var current: AutomixAnalysisState
    var next: AutomixAnalysisState
    /// The planner's last verdict ("before-smart-duration", "smart-analysis-fallback", …).
    var reason: String
    var style: TransitionStyle
    var isRealMix: Bool
}

/// Automix's planner behind Playback's ``TransitionPlanning``.
///
/// Before analysis lands, or when the evidence supports nothing better, the planner answers with
/// the plain equal-power fade of the fallback length — the crossfade stays the floor. A pair
/// involving a video row never reaches here (the engine keeps those to the plain crossfade).
@MainActor
@Observable
final class AutomixTransitionPlanner: TransitionPlanning {
    /// The analyzer, created on first use: its model sessions are only worth loading once Automix
    /// is actually asked for a transition.
    @ObservationIgnored private let makeAnalyzer: @MainActor () -> AutomixAnalysisProviding
    @ObservationIgnored private var analyzerStorage: AutomixAnalysisProviding?
    /// True while nothing should be measured (a Listen Together party, Automix off).
    @ObservationIgnored private let isStopped: @MainActor () -> Bool

    /// The pair the engine last asked about, published only when it changes.
    private(set) var pairStatus: AutomixPairStatus?
    @ObservationIgnored private var lastVerdict = ""
    @ObservationIgnored private var lastGuardNote = ""
    @ObservationIgnored private var lastAuditLine = ""

    /// Whether the listener asked for lyric-safe Automix (``VocalGuard/lyricSafe(_:outgoing:incoming:outgoingSung:incomingSung:outgoingLength:playbackTime:)``).
    /// Off, the planner's mix plays as planned: on the music alone, as Automix always mixed.
    @ObservationIgnored var lyricSafe: @MainActor () -> Bool = { false }
    /// Whether the songs of an album played in order get a mix too, as Automix always did here.
    /// Off, they run straight into each other, as on PC and TV.
    @ObservationIgnored var mixesAlbums: @MainActor () -> Bool = { true }
    /// Whether the queue is shuffled: two songs of one album side by side are then a coincidence.
    @ObservationIgnored var isShuffled: @MainActor () -> Bool = { false }
    @ObservationIgnored private var lastAlbumPair = ""
    /// Whether the listener picked the newer Automix, the one of PC and TV (``AutomixNewerMix``).
    @ObservationIgnored var mixesLikeComputers: @MainActor () -> Bool = { false }
    /// The listener's longest blend for it, in bars.
    @ObservationIgnored var mixBars: @MainActor () -> Int = { 8 }
    @ObservationIgnored let newerMix = AutomixNewerMix()
    /// The listener's delay for a track's lyrics from a source (``LyricsDelay``: the one for every
    /// song plus the song's own), so the words are placed where the listener hears them. Set by the
    /// app model.
    @ObservationIgnored var lyricsDelayMs: @MainActor (_ trackId: String, _ source: Lyrics.LyricsSource?) -> Int = { _, _ in 0 }
    /// Each track's lyric shift against its vocal model (``LyricTiming``), with what it was worked
    /// out from, so it is estimated once rather than every tick.
    @ObservationIgnored private var lyricShifts: [String: (key: String, shift: LyricTiming.Shift?)] = [:]
    /// A track's synced lyric lines, for the loop mix (nil: none). Set by the app model.
    @ObservationIgnored var loopMixLyrics: (@MainActor (Song, Double) async -> LyricsResult?)?
    /// Each track's sung stretches once its lyrics have been asked for: `.some(nil)` when it has
    /// no synced lines (the vocal model decides alone), absent while the answer is on its way.
    @ObservationIgnored private var lyricSpans: [String: [LoopMix.Span]?] = [:]
    /// The database each track's stretches came from: its delay goes with it.
    @ObservationIgnored private var lyricSources: [String: Lyrics.LyricsSource] = [:]
    @ObservationIgnored private var lyricsAsked: Set<String> = []
    /// The pair, analyses and playhead the cached loop plan belongs to, and that plan (nil: none).
    @ObservationIgnored private var loopKey: String?
    @ObservationIgnored private var loopCached: LoopMixProposal??
    /// Pairs whose loop mix failed at run time, and why: they get the blend from then on.
    @ObservationIgnored private var loopRefused: [String: String] = [:]
    @ObservationIgnored private var lastLoopVerdict = ""

    init(isStopped: @escaping @MainActor () -> Bool = { false }, analyzer: @escaping @MainActor () -> AutomixAnalysisProviding) {
        self.isStopped = isStopped
        makeAnalyzer = analyzer
    }

    var analyzer: AutomixAnalysisProviding {
        if let analyzerStorage { return analyzerStorage }
        let made = makeAnalyzer()
        analyzerStorage = made
        return made
    }

    /// Whether the analyzer has been created (tests; the app releases nothing before that).
    var hasAnalyzer: Bool { analyzerStorage != nil }

    /// An album being played through, which the listener wants as it was made: nil from both
    /// questions below means "the tracks change gaplessly". The album is told by its id, as on PC
    /// and TV; a radio, AutoPlay's songs and a song repeated into itself are never one.
    private func runsOnAsAlbum(_ outgoing: Song, _ incoming: Song) -> Bool {
        guard !mixesAlbums(), !isShuffled(), outgoing.videoId != incoming.videoId,
              let album = outgoing.albumId, !album.isEmpty, album == incoming.albumId else { return false }
        return [outgoing, incoming].allSatisfy { !$0.fromAutoplay && $0.radioName == nil }
    }

    // MARK: TransitionPlanning

    func transitionSpec(for context: TransitionContext) -> TransitionSpec? {
        guard let outgoing = context.outgoing.song, let incoming = context.incoming.song else {
            return Self.fallbackSpec(context)
        }
        let analyzer = self.analyzer
        let incomingDuration = context.incomingDuration ?? Self.catalogueSeconds(incoming)
        if !isStopped() {
            // Every tick: a no-op once analysed or in flight, and how a track that finishes
            // caching mid-song gets picked up.
            analyzer.request(trackId: outgoing.videoId, uri: Self.analysisURI(for: outgoing), durationSeconds: context.duration)
            analyzer.request(trackId: incoming.videoId, uri: Self.analysisURI(for: incoming), durationSeconds: incomingDuration ?? 0)
            // What the automatic performance mode sizes each pass against.
            analyzer.noteTransition(in: AutomixAutoBudget.secondsUntilTransition(position: context.position, duration: context.duration))
        }
        // Asked after the analyses, which the next pair may still need.
        if runsOnAsAlbum(outgoing, incoming) {
            pairStatus = nil
            let pair = "\(outgoing.videoId)->\(incoming.videoId)"
            if pair != lastAlbumPair {
                lastAlbumPair = pair
                DebugLog.d("Automix", "album played through \(pair): no mix")
            }
            return nil
        }
        let current = analyzer.analysis(for: outgoing.videoId)
        let next = analyzer.analysis(for: incoming.videoId)
        if mixesLikeComputers() {
            return newerSpec(outgoing, incoming, current: current, next: next, incomingDuration: incomingDuration, context: context)
        }
        let planned = TransitionPlanner.plan(
            analysis: current,
            nextAnalysis: next,
            currentTrack: Self.info(outgoing, durationSeconds: context.duration),
            nextTrack: Self.info(incoming, durationSeconds: incomingDuration ?? 0),
            currentTime: context.position,
            duration: context.duration,
            fadeSeconds: context.fallbackOverlap,
            mode: .smart
        )
        var plan = planned
        // Both modes ask for the lyrics: lyric-safe mixes around them, and plain Automix is
        // measured against them (the audit line), so the two can be compared on the same songs.
        askLyrics(outgoing, seconds: context.duration)
        askLyrics(incoming, seconds: incomingDuration ?? next.duration)
        let outgoingSung = sungSpans(for: outgoing.videoId, analysis: current)
        let incomingSung = sungSpans(for: incoming.videoId, analysis: next)
        let audit: TransitionAudit
        let mode: String
        if lyricSafe() {
            // No words lost to the mix: the incoming song isn't cued past its first sung line nor
            // brought in under it, the outgoing one isn't faded out while it still sings (synced
            // lyrics and the vocal model together), and the result is measured: a mix that still
            // loses a word gives way to the same mix unfiltered, then to a back-to-back join.
            let checked = VocalGuard.keepingTheWords(
                planned,
                outgoing: current,
                incoming: next,
                outgoingSung: outgoingSung,
                incomingSung: incomingSung,
                outgoingLength: context.duration,
                incomingLength: incomingDuration,
                playbackTime: context.position
            )
            plan = checked.plan
            audit = checked.audit
            mode = "lyric-safe \(checked.choice)"
            let note = "\(checked.choice)" + (checked.note.map { ": \($0)" } ?? "")
            if checked.note != nil || checked.choice != "guarded", note != lastGuardNote {
                lastGuardNote = note
                DebugLog.d("Automix", "vocal guard \(outgoing.videoId)->\(incoming.videoId): \(note)")
            }
        } else {
            audit = VocalGuard.audit(
                planned, outgoing: current, incoming: next, outgoingSung: outgoingSung, incomingSung: incomingSung,
                outgoingLength: context.duration, incomingLength: incomingDuration
            )
            mode = "plain"
        }
        logAudit(audit, plan: plan, mode: mode, from: outgoing.videoId, to: incoming.videoId)
        let currentState = analyzer.state(of: outgoing.videoId)
        let nextState = analyzer.state(of: incoming.videoId)
        publish(AutomixPairStatus(
            currentId: outgoing.videoId, nextId: incoming.videoId, current: currentState, next: nextState,
            reason: plan.reason, style: plan.transitionStyle, isRealMix: plan.isRealMix
        ))
        log(plan, from: outgoing.videoId, to: incoming.videoId, current: current, next: next)
        return Self.spec(for: plan, currentState: currentState, nextState: nextState)
    }

    /// The pair's mix by the newer planner, with its lines in the log once per plan.
    private func newerSpec(
        _ outgoing: Song, _ incoming: Song, current: TrackAnalysis, next: TrackAnalysis,
        incomingDuration: Double?, context: TransitionContext
    ) -> TransitionSpec? {
        askLyrics(outgoing, seconds: context.duration)
        askLyrics(incoming, seconds: incomingDuration ?? next.duration)
        let answer = newerMix.answer(AutomixNewerMix.Request(
            pair: "\(outgoing.videoId)->\(incoming.videoId)",
            outgoing: Self.info(outgoing, durationSeconds: context.duration),
            incoming: Self.info(incoming, durationSeconds: incomingDuration ?? 0),
            outAnalysis: current, inAnalysis: next,
            position: context.position, duration: context.duration, incomingDuration: incomingDuration,
            maxBars: mixBars(), keepsWords: lyricSafe(),
            outLyrics: sungSpans(for: outgoing.videoId, analysis: current),
            inLyrics: sungSpans(for: incoming.videoId, analysis: next)
        ))
        for note in answer.notes { DebugLog.i("Automix", note) }
        let currentState = analyzer.state(of: outgoing.videoId)
        let nextState = analyzer.state(of: incoming.videoId)
        publish(AutomixPairStatus(
            currentId: outgoing.videoId, nextId: incoming.videoId, current: currentState, next: nextState,
            reason: answer.reason, style: AutomixNewerMix.style(of: answer.spec), isRealMix: answer.spec?.isRealMix ?? false
        ))
        guard var spec = answer.spec else { return nil }
        spec.markerVisible = current.isUsable && next.isUsable && Self.markable(currentState, nextState)
        return spec
    }

    /// Whether both songs are measured enough for the scrubber to show the mix where it will stay.
    private static func markable(_ current: AutomixAnalysisState, _ next: AutomixAnalysisState) -> Bool {
        current == .analysed && (next == .analysed || next == .refining)
    }

    /// The engine's spec for an Automix plan, or nil for "no transition here" (blocked: a speech or
    /// live track, too short to mix).
    ///
    /// The scrubber marker waits for the outgoing track's whole-track pass (a head-only result has
    /// no mix-out anchors, so the window would slide once it lands) but only for the incoming
    /// track's head — its tempo and cue are exactly what a head pass measures.
    static func spec(for plan: TransitionPlan, currentState: AutomixAnalysisState, nextState: AutomixAnalysisState) -> TransitionSpec? {
        guard !plan.blocked, plan.fadeSeconds > 0 else { return nil }
        let markable = plan.markerVisible && markable(currentState, nextState)
        return TransitionSpec(
            startTime: plan.transitionStart,
            overlap: plan.fadeSeconds,
            incomingCueTime: plan.incomingCueTime,
            incomingRate: plan.incomingPlaybackRate,
            outgoingGain: .equalPowerFall,
            // Lyric-safe's last-resort join: the next song sings from its first instant, so it
            // starts at full level and only the outgoing one fades (VocalGuard.joined).
            incomingGain: plan.incomingAtFullLevel ? .keyframes([TransitionGainKeyframe(progress: 0, gain: 1)]) : .equalPowerRise,
            filters: .ride(TransitionFilterRide(
                style: rideStyle(plan.transitionStyle),
                bassSwap: plan.bassSwap,
                bassSwapFraction: plan.bassSwapFraction,
                filterSweep: plan.filterSweep,
                vocalOverlap: plan.vocalOverlap
            )),
            markerVisible: markable
        )
    }

    static func rideStyle(_ style: TransitionStyle) -> TransitionFilterRide.Style {
        switch style {
        case .equalPower: return .equalPower
        case .gapless: return .gapless
        case .djBlend: return .djBlend
        case .djFilter: return .djFilter
        }
    }

    /// A row without a song (never the case for queue items): the plain fade.
    private static func fallbackSpec(_ context: TransitionContext) -> TransitionSpec? {
        let fade = min(context.fallbackOverlap, context.duration / 3)
        return fade > 0 ? .crossfade(endingAt: context.duration, overlap: fade) : nil
    }

    // MARK: Loop mix

    /// How far ahead of the playhead the outgoing loop may start: enough to load the incoming
    /// track and render the mix (Android's `LOOP_SETUP_SECONDS`).
    static let loopSetupSeconds = 15.0
    /// A cached plan whose loop is closer than this is planned again from the playhead
    /// (`LOOP_MIN_LEAD_MS`, the engine's own floor).
    static let loopMinLead = 9.0
    /// The incoming player starts, silent, this long before the switch.
    static let loopIncomingLead = 2.5
    /// The outgoing item has to have this much left after the switch.
    static let loopOutgoingTail = 1.0

    func loopMix(for context: TransitionContext) -> LoopMixProposal? {
        guard let outgoing = context.outgoing.song, let incoming = context.incoming.song else { return nil }
        // Repeat-one mixes the song into its own start as a blend; a loop mix of a song into itself
        // would only repeat the bar it loops on.
        // The newer planner has no loop mix, on any device.
        guard !mixesLikeComputers(), outgoing.videoId != incoming.videoId, !runsOnAsAlbum(outgoing, incoming) else { return nil }
        let pair = "\(outgoing.videoId)->\(incoming.videoId)"
        if let refusal = loopRefused[pair] { return noteLoop(pair, refused: refusal) }
        let analyzer = self.analyzer
        guard analyzer.state(of: outgoing.videoId) == .analysed, analyzer.state(of: incoming.videoId) == .analysed else {
            return noteLoop(pair, refused: "waiting on analysis")
        }
        let outURI = Self.analysisURI(for: outgoing)
        let inURI = Self.analysisURI(for: incoming)
        guard analyzer.loopMixSource(trackId: outgoing.videoId, uri: outURI) != nil,
              analyzer.loopMixSource(trackId: incoming.videoId, uri: inURI) != nil else {
            return noteLoop(pair, refused: "not playing the analysed copy")
        }
        let current = analyzer.analysis(for: outgoing.videoId)
        let next = analyzer.analysis(for: incoming.videoId)
        guard current.isUsable, next.isUsable else { return noteLoop(pair, refused: "no usable analysis") }
        let incomingDuration = context.incomingDuration ?? Self.catalogueSeconds(incoming) ?? next.duration
        askLyrics(outgoing, seconds: context.duration)
        askLyrics(incoming, seconds: incomingDuration)
        guard let outLyrics = lyricSpans[outgoing.videoId], let inLyrics = lyricSpans[incoming.videoId] else {
            return noteLoop(pair, refused: "waiting on lyrics")
        }

        // Each song's words both as they come and where the listener has put them. The loop mix has
        // no check on where the voice is really heard, and a delay may only make up for Bluetooth
        // headphones: a bar has to be clear at both places to be looped.
        let outDelay = lyricsDelay(outgoing.videoId)
        let inDelay = lyricsDelay(incoming.videoId)
        let key = "\(pair)|\(Self.fingerprint(current))|\(Self.fingerprint(next))|\(outLyrics != nil)\(inLyrics != nil)|\(outDelay)|\(inDelay)"
        // Kept while its loop is still far enough ahead to set up; a seek past that plans again
        // from the new playhead.
        if key == loopKey, let cached = loopCached {
            guard let proposal = cached else { return nil }
            if proposal.cue.outOrigin - context.position >= Self.loopMinLead { return proposal }
        }
        var why = ""
        let plan = LoopMix.plan(
            out: current,
            outDuration: context.duration,
            incoming: next,
            inDuration: incomingDuration,
            earliestOutSec: context.position + Self.loopSetupSeconds,
            sungOut: outLyrics.map { LyricTiming.widened($0, by: Double(outDelay) / 1000) },
            sungIn: inLyrics.map { LyricTiming.widened($0, by: Double(inDelay) / 1000) },
            why: { why = $0 }
        )
        let lyricsNote = "lyrics \(outLyrics != nil ? "out" : "-")/\(inLyrics != nil ? "in" : "-")"
            + (outDelay == 0 && inDelay == 0 ? "" : ", delays \(outDelay)/\(inDelay) ms")
        loopKey = key
        guard let plan else {
            loopCached = .some(nil)
            return noteLoop(pair, refused: "\(why); \(lyricsNote)")
        }
        guard let proposal = proposal(for: plan, pair: pair, outgoing: outgoing, incoming: incoming,
                                      outURI: outURI, inURI: inURI, outDuration: context.duration) else {
            loopCached = .some(nil)
            return noteLoop(pair, refused: "the outgoing song ends before the incoming one can be started; \(lyricsNote)")
        }
        loopCached = .some(proposal)
        noteLoop(pair, verdict: "loop mix at \(String(format: "%.2f", plan.out.loopStart))s · \(proposal.cue.summary); \(lyricsNote)")
        return proposal
    }

    func loopMixFailed(_ cue: LoopMixCue, reason: String) {
        if loopRefused.count > 32 { loopRefused.removeAll() }
        loopRefused[cue.pair] = reason
        loopCached = nil
        loopKey = nil
    }

    /// Lays `plan` out on the two items' timelines, or nil when the outgoing song would end before
    /// the incoming player could take the mix over.
    private func proposal(
        for plan: LoopMix.Plan, pair: String, outgoing: Song, incoming: Song,
        outURI: URL, inURI: URL, outDuration: Double
    ) -> LoopMixProposal? {
        let clock = LoopMix.Clock(plan: plan)
        let outOrigin = plan.out.loopStart
        let inOrigin = clock.elementTrackTime - clock.elementAt
        // The incoming player has to be able to start (at or after its item's beginning) a lead
        // before the switch; the outgoing one has to still be playing a little past it.
        let earliest = max(1.0, Self.loopIncomingLead - inOrigin + 0.1)
        let latest = min(outDuration - outOrigin - Self.loopOutgoingTail, clock.elementAt - 0.5)
        guard earliest <= latest else { return nil }
        let switchAt = min(max(clock.handoffAt, earliest), latest)
        let cue = LoopMixCue(
            pair: pair,
            outOrigin: outOrigin,
            inOrigin: inOrigin,
            incomingStart: max(0, inOrigin + switchAt - Self.loopIncomingLead),
            switchAt: switchAt,
            latestSwitch: latest,
            elementAt: clock.elementAt,
            handover: LoopMix.handoverSec,
            summary: Self.describe(plan)
        )
        let outId = outgoing.videoId
        let inId = incoming.videoId
        // Asked again when the render starts: by then the incoming track is open, and its playing
        // copy known for certain.
        let files: @MainActor () -> (URL, URL)? = { [weak self] in
            guard let analyzer = self?.analyzer,
                  let out = analyzer.loopMixSource(trackId: outId, uri: outURI),
                  let into = analyzer.loopMixSource(trackId: inId, uri: inURI) else { return nil }
            return (out, into)
        }
        return LoopMixProposal(
            cue: cue,
            render: { level in
                guard let sources = await files() else {
                    DebugLog.d("Automix", "loop \(pair): no longer playing the analysed copies")
                    return nil
                }
                let began = Date()
                guard let audio = await LoopMixRender.render(
                    plan: plan, outgoing: sources.0, incoming: sources.1, incomingLevel: level, abort: { Task.isCancelled }
                ) else {
                    DebugLog.d("Automix", "loop \(pair): the mix would not render")
                    return nil
                }
                DebugLog.d("Automix", "loop \(pair): rendered \(audio.left.count) frames in \(Int(Date().timeIntervalSince(began) * 1000))ms")
                return RenderedLoopMix(sampleRate: audio.sampleRate, firstFrame: audio.firstFrame, left: audio.left, right: audio.right)
            },
            position: { incoming, t in LoopMix.positionAt(clock, side: incoming ? .incoming : .out, t: t) }
        )
    }

    /// Asks for `song`'s synced lyrics once; a loop they vouch for needs no vocal mask.
    private func askLyrics(_ song: Song, seconds: Double) {
        let id = song.videoId
        guard lyricsAsked.insert(id).inserted else { return }
        if lyricsAsked.count > 64 {
            lyricsAsked = [id]
            lyricSpans = [:]
            lyricSources = [:]
        }
        // Lyrics are timed on the release; a video of it can start with a scene. The vocal model
        // listens to the audio that plays.
        guard let lookup = loopMixLyrics, !song.isVideo else {
            lyricSpans[id] = .some(nil)
            return
        }
        Task { [weak self] in
            let found = await lookup(song, seconds)
            self?.lyricSources[id] = found?.source
            self?.lyricSpans[id] = .some(Self.spans(found?.lines))
        }
    }

    private func lyricsDelay(_ trackId: String) -> Int { lyricsDelayMs(trackId, lyricSources[trackId]) }

    /// A track's sung stretches for lyric-safe mixing and the audit: its synced lines placed by the
    /// listener's lyrics delay and, when the vocal model clearly hears them elsewhere, added again
    /// at that shift too (``LyricTiming``). Nil while the lyrics are unknown or there are none.
    func sungSpans(for trackId: String, analysis: TrackAnalysis) -> [LoopMix.Span]? {
        guard let raw = lyricSpans[trackId] ?? nil else { return nil }
        let delay = lyricsDelay(trackId)
        let placed = LyricTiming.shifted(raw, by: Double(delay) / 1000)
        let key = "\(Self.fingerprint(analysis))|\(raw.count)|\(delay)"
        let shift: LyricTiming.Shift?
        if let cached = lyricShifts[trackId], cached.key == key {
            shift = cached.shift
        } else {
            shift = analysis.vocalWindows.isEmpty ? nil : LyricTiming.estimateShift(placed, windows: analysis.vocalWindows)
            if lyricShifts.count > 64 { lyricShifts.removeAll() }
            lyricShifts[trackId] = (key, shift)
            if let shift { DebugLog.i("Automix", "lyrics timing \(trackId): voice heard \(shift.summary)") }
        }
        return shift.map { LyricTiming.widened(placed, by: $0.seconds) } ?? placed
    }

    /// One line per distinct measurement of the pair's plan; the last one before the transition
    /// arms is the one that plays (`scripts/analyze-log.py` reads it so).
    private func logAudit(_ audit: TransitionAudit, plan: TransitionPlan, mode: String, from: String, to: String) {
        guard !plan.blocked, plan.fadeSeconds > 0 else { return }
        let line = "audit \(from)->\(to): \(mode) · \(audit.summary) · start \(String(format: "%.1f", plan.transitionStart)) s"
            + " fade \(String(format: "%.1f", plan.fadeSeconds)) s cue \(String(format: "%.1f", plan.incomingCueTime)) s"
            + " rate \(String(format: "%.3f", plan.incomingPlaybackRate)) \(plan.transitionStyle.rawValue)"
        guard line != lastAuditLine else { return }
        lastAuditLine = line
        DebugLog.i("Automix", line)
    }

    /// Only line-synced lyrics say where a voice is: plain text says nothing about time.
    static func spans(_ lines: [LyricLine]?) -> [LoopMix.Span]? {
        guard let lines, lines.filter({ $0.timeMs > 0 }).count >= 4 else { return nil }
        return LoopMix.sungSpans(lines.map { line in
            LoopMix.Line(
                timeMs: line.timeMs,
                endMs: line.sungUntilMs ?? line.words.last?.endMs,
                blank: line.isGap || line.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            )
        })
    }

    /// What identifies an analysis for the plan cache, cheaply (the planner runs every tick).
    static func fingerprint(_ analysis: TrackAnalysis) -> String {
        "\(analysis.duration)/\(analysis.bpm)/\(analysis.downbeats.count)/\(analysis.headBeats?.downbeats.count ?? -1)/"
            + "\(analysis.tailBeats?.downbeats.count ?? -1)/\(analysis.vocalWindows.count)/\(analysis.levelWindows.count)"
    }

    /// "out 4-bar, clear by lyrics · in 2-bar, clear by mask · 111 → 85 BPM over 11 bars".
    static func describe(_ plan: LoopMix.Plan) -> String {
        let from = Int(plan.out.bpm.rounded())
        let to = Int(plan.targetBpm.rounded())
        let tempo = from == to ? "\(from) BPM" : "\(from) → \(to) BPM over \(plan.rampBars) bars"
        let fold = plan.fold > 1 ? " (next in double time)" : plan.fold < 1 ? " (next in half time)" : ""
        func side(_ pick: LoopMix.Pick) -> String {
            let by: String
            switch pick.checkedBy {
            case .lyrics: by = "lyrics"
            case .mask: by = "mask"
            case .lyricsAndMask: by = "lyrics + mask"
            }
            return "\(pick.bars)-bar, clear by \(by)"
        }
        return "out \(side(plan.out)) · in \(side(plan.incoming)) · \(tempo)\(fold)"
    }

    /// One log line per distinct verdict. Returns nil, for the refusal paths.
    @discardableResult
    private func noteLoop(_ pair: String, refused reason: String? = nil, verdict: String? = nil) -> LoopMixProposal? {
        let line = "\(pair): " + (verdict ?? "no loop mix (\(reason ?? "?"))")
        if line != lastLoopVerdict {
            lastLoopVerdict = line
            DebugLog.d("Automix", "loop \(line)")
        }
        return nil
    }

    // MARK: Identity

    /// The URI the analyzer reads a row by: a device file as itself; a source-backed row as a
    /// `bitchord://source?…` URI carrying what the catalogue match needs (the analyzer resolves it
    /// to YouTube's copy, since analysis always reads YouTube's own rendition); anything else as
    /// YouTube's watch URI.
    static func analysisURI(for song: Song) -> URL {
        if let local = PlaybackSourceFactory.localFileURL(of: song) { return local }
        if SourceRegistry.parseTrackKey(song.videoId) != nil {
            var components = URLComponents()
            components.scheme = "bitchord"
            components.host = "source"
            components.queryItems = [
                URLQueryItem(name: "id", value: song.videoId),
                URLQueryItem(name: "title", value: song.title),
                URLQueryItem(name: "artist", value: song.artist),
                URLQueryItem(name: "d", value: song.durationMillis > 0 ? String(song.durationMillis / 1_000) : nil),
            ]
            if let url = components.url { return url }
        }
        return URL(string: "bitchord://watch?v=\(song.videoId)")!
    }

    static func info(_ song: Song, durationSeconds: Double) -> TransitionTrackInfo {
        let ms = durationSeconds > 0 ? Int64(durationSeconds * 1_000) : Int64(song.durationMillis)
        return TransitionTrackInfo(id: song.videoId, durationMs: ms, title: song.title, artist: song.artist,
                                   album: song.albumName ?? "", albumId: song.albumId ?? "")
    }

    static func catalogueSeconds(_ song: Song) -> Double? {
        song.durationMillis > 0 ? Double(song.durationMillis) / 1_000 : nil
    }

    // MARK: Publishing

    private func publish(_ status: AutomixPairStatus) {
        if pairStatus != status { pairStatus = status }
    }

    /// One line per distinct verdict rather than one per tick (as Android logged it).
    private func log(_ plan: TransitionPlan, from: String, to: String, current: TrackAnalysis, next: TrackAnalysis) {
        let verdict = "\(plan.reason)|\(plan.transitionStyle.rawValue)|fade=\(plan.fadeMs)|cue=\(plan.incomingCueTime)"
            + "|rate=\(plan.incomingPlaybackRate)|blocked=\(plan.blocked)|policy=\(plan.policyReasons.joined(separator: ","))"
        guard verdict != lastVerdict else { return }
        lastVerdict = verdict
        DebugLog.d("Automix", "plan \(from)->\(to): \(verdict) bpm=\(current.bpm)/\(next.bpm) conf=\(current.beatConfidence)/\(next.beatConfidence)")
    }
}

/// A source-backed row's YouTube twin, so its analysis reads YouTube's copy (Android's
/// `TrackAnalyzer.youtubeVideoIdFor`, over the same search and matcher AutoPlay's seed uses).
struct AutomixYouTubeMatcher: AutomixCatalogMatcher {
    let search: @Sendable (String) async throws -> [Song]

    func youTubeVideoId(forSourceURI sourceURI: URL) async -> String? {
        let items = URLComponents(url: sourceURI, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard let title = value("title"), !title.isEmpty else { return nil }
        let artist = value("artist") ?? ""
        let seconds = value("d").flatMap(Int.init)
        let song = Song(videoId: value("id") ?? "", title: title, artist: artist,
                        durationText: seconds.map { DurationText.format(seconds: $0) })
        let candidates = (try? await search("\(title) \(artist)")) ?? []
        return TrackMatcher.best(candidates, TrackMatcher.targetOf(song))?.videoId
    }
}

extension AutomixBudgetSetting {
    /// The listener's Automix performance setting as the analyzer's CPU budget.
    init(_ mode: AutomixPerformanceMode) {
        switch mode {
        case .automatic: self = .automatic
        case .efficient: self = .fixed(.efficient)
        case .balanced: self = .fixed(.balanced)
        case .performance: self = .fixed(.performance)
        }
    }
}

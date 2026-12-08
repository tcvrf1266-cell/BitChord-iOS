import BitChordCore
import Foundation
import Lyrics
import SwiftUI

// Ports Android 1.10's Best Part: ui/replay/year/BestPart.kt (the pure maths), BestParts.kt (the heat
// curves, fetched and kept on disk) and PlayerControls.kt's BestPartPill (the button on the sleeve).

/// YouTube's "Most replayed" curve for a video: how much each `segmentMs` stretch of it gets
/// replayed, 0…1, start to end.
struct Heatmap: Codable, Hashable, Sendable {
    let segmentMs: Int64
    let intensity: [Float]

    var durationMs: Int64 { segmentMs * Int64(intensity.count) }
}

/// Where a song's best part starts, and what said so.
struct BestPartStart: Hashable, Sendable {
    enum Source: Hashable, Sendable {
        /// The bump in YouTube's "Most replayed" curve.
        case heatmap
        /// The first time the chorus comes round in the synced lyrics.
        case lyrics
        /// Neither had anything to say: a fixed point a way into the song.
        case fallback
    }

    let startMs: Int64
    let source: Source
}

/// Where a song's best part starts, worked out from what other people do with it and from its
/// words, never from its audio. Everything here is pure, so the thresholds can be pinned by tests.
enum BestPart {
    /// Nothing in a song's opening seconds counts: everyone "replays" the start.
    static let skipHeadMs: Int64 = 5_000
    /// A best part needs some song left after it to be a clip at all.
    static let skipTailMs: Int64 = 30_000
    /// Interludes and skits have no best part to skip to.
    static let minSongMs: Int64 = 60_000

    /// Fewer markers than this is a video YouTube has too few views on to chart.
    private static let minMarkers = 10
    /// How far, as a share, the peak has to stand above the trend around it.
    private static let minRise: Float = 0.08
    /// And at least this much in absolute terms, since curves are 0…1.
    private static let minLift: Float = 0.03
    /// The smoothing either side of a moment: one hot second shouldn't beat a hot chorus.
    private static let smoothHalfMs = 4_500.0
    /// The trend around a moment is the median of the curve this far either side.
    private static let trendHalfMs = 45_000.0
    /// A trend this low is treated as this, so a near-silent stretch can't make any bump look huge.
    private static let trendFloor: Float = 0.05
    /// The last resort starts this far in, as a share of the song…
    private static let fallbackShare = 0.30
    /// …but never earlier than this, which is past almost every intro.
    private static let fallbackMinMs: Int64 = 20_000
    /// The last resort for a song whose length nobody knows.
    private static let fallbackUnknownMs: Int64 = 45_000

    // MARK: The heat curve

    private struct Marker {
        let start: Int64
        let length: Int64
        let heat: Float
    }

    /// The heat markers in a youtube.com `next` answer, or nil when the video has none. They sit in
    /// a `macroMarkersListEntity` whose path has moved more than once, so it is looked for anywhere.
    static func parseHeatmap(_ answer: Any) -> Heatmap? {
        let entity = findAll(answer, key: "macroMarkersListEntity")
            .compactMap { $0 as? [String: Any] }
            .first { (($0["markersList"] as? [String: Any])?["markerType"] as? String) == "MARKER_TYPE_HEATMAP" }
        guard let list = entity?["markersList"] as? [String: Any], let raw = list["markers"] as? [Any] else { return nil }
        var markers: [Marker] = []
        for element in raw {
            guard let marker = element as? [String: Any],
                  let start = int64(marker["startMillis"]),
                  let length = int64(marker["durationMillis"]),
                  let heat = float(marker["intensityScoreNormalized"]) else { continue }
            markers.append(Marker(start: start, length: length, heat: min(max(heat, 0), 1)))
        }
        markers.sort { $0.start < $1.start }
        guard markers.count >= minMarkers else { return nil }
        // The segments are equal (a hundredth of the video each). The median rather than the first,
        // in case the last one is cut short.
        let segment = markers.map { $0.length }.sorted()[markers.count / 2]
        guard segment > 0 else { return nil }
        return Heatmap(segmentMs: segment, intensity: markers.map { $0.heat })
    }

    /// Where the most replayed stretch begins, in ms, for a song `durationMs` long (the curve's own
    /// length if 0). Nil when nothing stands out or the song is too short to have a best part.
    ///
    /// A curve mostly falls from start to end, so its maximum is nearly always the first seconds.
    /// What marks the best part is a bump above that falling trend: every moment is measured
    /// against the median of the curve around it, and the biggest rise wins.
    static func peakMs(_ heat: Heatmap, durationMs: Int64 = 0) -> Int64? {
        let duration = durationMs > 0 ? durationMs : heat.durationMs
        let n = heat.intensity.count
        guard duration >= minSongMs, n >= minMarkers else { return nil }
        let seg = heat.segmentMs

        let half = max(Int((smoothHalfMs / Double(seg)).rounded()), 1)
        var smooth = [Float](repeating: 0, count: n)
        for i in 0..<n {
            let lo = max(i - half, 0), hi = min(i + half, n - 1)
            var sum: Float = 0
            for j in lo...hi { sum += heat.intensity[j] }
            smooth[i] = sum / Float(hi - lo + 1)
        }
        let wide = max(Int((trendHalfMs / Double(seg)).rounded()), 3)
        var trend = [Float](repeating: 0, count: n)
        for i in 0..<n {
            // The opening segment is left out: its heat is everyone pressing play.
            let from = max(i - wide, 1), to = min(i + wide, n - 1)
            let window = from <= to ? smooth[from...to].sorted() : [smooth[i]]
            trend[i] = window[window.count / 2]
        }

        func rise(_ i: Int) -> Float { smooth[i] / max(trend[i], trendFloor) - 1 }

        let head = max(skipHeadMs, 2 * seg)
        let candidates = (0..<n).filter { Int64($0) * seg >= head && Int64($0) * seg <= duration - skipTailMs }
        guard let peak = candidates.max(by: { rise($0) < rise($1) }) else { return nil }
        guard rise(peak) >= minRise, smooth[peak] - trend[peak] >= minLift else { return nil }

        // Back from the peak to where the heat starts climbing towards it: half the peak's rise.
        // That is where the chorus starts, not where it's hottest.
        let floor = rise(peak) * 0.5
        let allowed = Set(candidates)
        var start = peak
        while allowed.contains(start - 1), rise(start - 1) >= floor { start -= 1 }
        // The smoothed curve climbs gradually; the raw segments say where it jumps.
        var jump = start
        for i in start...peak where heat.intensity[i] / max(trend[i], trendFloor) - 1 >= floor {
            jump = i
            break
        }
        return Int64(jump) * seg
    }

    // MARK: The words

    /// The first time the chorus comes round, from time-synced `lines`: the earliest line of the
    /// most repeated lyric, walked back over the lines of its block that come before it.
    static func chorusMs(_ lines: [LyricLine], durationMs: Int64) -> Int64? {
        if durationMs > 0, durationMs < minSongMs { return nil }
        let timed = lines.filter { $0.timeMs >= 0 && !$0.isGap && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard timed.count >= 4 else { return nil }
        let keys = timed.map { normalize($0.text) }
        var counts: [String: Int] = [:]
        for key in keys where key.count >= 4 { counts[key, default: 0] += 1 }
        guard let most = counts.values.max(), most >= 2 else { return nil }
        let limit = durationMs > 0 ? durationMs - skipTailMs : Int64.max
        guard let first = keys.indices.first(where: { i in
            counts[keys[i]] == most && Int64(timed[i].timeMs) >= skipHeadMs && Int64(timed[i].timeMs) <= limit
        }) else { return nil }
        // Walk back over lines that repeat about as often: they are the same block, and a chorus is
        // heard from its first line, not its hook line.
        var start = first
        while start - 1 >= 0 {
            let count = counts[keys[start - 1]] ?? 0
            if count < 2 || count < most - 1 { break }
            if Int64(timed[start - 1].timeMs) < skipHeadMs || first - start >= 4 { break }
            start -= 1
        }
        return Int64(timed[start].timeMs)
    }

    /// Pulls `targetMs` back to a natural start: a lyric line beginning near it (just before, or a
    /// moment after), else a second before it, so a clip doesn't open mid-word.
    static func snap(_ targetMs: Int64, lineStarts: [Int64]) -> Int64 {
        let near = lineStarts
            .filter { $0 >= targetMs - 4_000 && $0 <= targetMs + 1_500 }
            .min { score($0, targetMs) < score($1, targetMs) }
        if let near { return max(near - 250, 0) }
        return max(targetMs - 1_000, 0)
    }

    private static func score(_ start: Int64, _ target: Int64) -> Int64 {
        abs(start - target) + (start > target ? 1_500 : 0)
    }

    /// Somewhere past the intro for a song nothing else could place.
    static func fallbackMs(_ durationMs: Int64) -> Int64 {
        if durationMs <= 0 { return fallbackUnknownMs }
        if durationMs < minSongMs { return 0 }
        return min(max(fallbackMinMs, Int64(Double(durationMs) * fallbackShare)), durationMs - skipTailMs)
    }

    /// The best part of a song `durationMs` long, from its heat curve if it has one, else the
    /// chorus in its synced lines, else ``fallbackMs(_:)``.
    static func pick(_ heat: Heatmap?, lines: [LyricLine], durationMs: Int64) -> BestPartStart {
        let lineStarts = lines.filter { $0.timeMs >= 0 && !$0.isGap }.map { Int64($0.timeMs) }
        if let heat, let peak = peakMs(heat, durationMs: durationMs) {
            return BestPartStart(startMs: snap(peak, lineStarts: lineStarts), source: .heatmap)
        }
        if let chorus = chorusMs(lines, durationMs: durationMs) {
            return BestPartStart(startMs: snap(chorus, lineStarts: lineStarts), source: .lyrics)
        }
        return BestPartStart(startMs: fallbackMs(durationMs), source: .fallback)
    }

    private static func normalize(_ text: String) -> String {
        String(text.lowercased().filter { $0.isLetter || $0.isNumber })
    }

    // MARK: JSON

    private static func findAll(_ element: Any, key: String) -> [Any] {
        var found: [Any] = []
        func walk(_ e: Any) {
            if let object = e as? [String: Any] {
                for (k, v) in object {
                    if k == key { found.append(v) } else { walk(v) }
                }
            } else if let array = e as? [Any] {
                array.forEach(walk)
            }
        }
        walk(element)
        return found
    }

    /// YouTube sends the times as strings and the heat as a number; either is accepted for both.
    private static func int64(_ value: Any?) -> Int64? {
        if let text = value as? String { return Int64(text) }
        return (value as? NSNumber)?.int64Value
    }

    private static func float(_ value: Any?) -> Float? {
        if let text = value as? String { return Float(text) }
        return (value as? NSNumber)?.floatValue
    }

    /// Whether `id` is a YouTube video id rather than a file or an add-on's key.
    static func isYouTubeId(_ id: String) -> Bool {
        id.count == 11 && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
    }
}

// MARK: - The curves, fetched and kept

/// Heat curves from youtube.com, kept in memory and on disk (BestParts.kt). Only the curves, never
/// the starts: a start depends on the lyrics too. A curve keeps for a month, "this video has none"
/// for a week, and a failed request nowhere — offline is not an answer about the video.
actor BestPartStore {
    static let shared = BestPartStore()

    private struct StoredHeat: Codable {
        var segmentMs: Int64
        var intensity: [Float]
        var fetchedAt: Date

        var heatmap: Heatmap? { intensity.isEmpty ? nil : Heatmap(segmentMs: segmentMs, intensity: intensity) }
    }

    private static let month: TimeInterval = 30 * 24 * 3600
    private static let week: TimeInterval = 7 * 24 * 3600
    private static let timeout: TimeInterval = 8
    /// The WEB client the Android app's `Innertube.webNext` speaks as.
    private static let webClientVersion = "2.20260708.00.00"
    private static let webUserAgent =
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/141.0.0.0 Safari/537.36"

    private var stored: [String: StoredHeat]?
    private var inFlight: [String: Task<Heatmap?, Never>] = [:]

    private var file: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("best-part-heat.json")
    }

    /// The heat curve for `videoId`, from disk when fresh, else from youtube.com.
    func heatmap(for videoId: String) async -> Heatmap? {
        guard BestPart.isYouTubeId(videoId) else { return nil }
        loadIfNeeded()
        if let kept = stored?[videoId] {
            let heat = kept.heatmap
            if Date().timeIntervalSince(kept.fetchedAt) < (heat != nil ? Self.month : Self.week) { return heat }
        }
        if let running = inFlight[videoId] { return await running.value }
        let task = Task<Heatmap?, Never> { await Self.fetch(videoId) }
        inFlight[videoId] = task
        let answer = await task.value
        inFlight[videoId] = nil
        return answer
    }

    /// Called back by ``fetch(_:)`` through ``heatmap(for:)``: a fetched answer, or nil for "no answer".
    private static func fetch(_ videoId: String) async -> Heatmap? {
        await shared.fetchAndStore(videoId)
    }

    private func fetchAndStore(_ videoId: String) async -> Heatmap? {
        guard let answer = await Self.request(videoId) else {
            // Stale beats nothing when the network won't answer.
            return stored?[videoId]?.heatmap
        }
        let heat = BestPart.parseHeatmap(answer)
        stored?[videoId] = StoredHeat(segmentMs: heat?.segmentMs ?? 0, intensity: heat?.intensity ?? [], fetchedAt: Date())
        save()
        return heat
    }

    private static func request(_ videoId: String) async -> Any? {
        guard var components = URLComponents(string: "https://www.youtube.com/youtubei/v1/next") else { return nil }
        components.queryItems = [URLQueryItem(name: "prettyPrint", value: "false")]
        guard let url = components.url else { return nil }
        let language = Locale.current.language.languageCode?.identifier ?? "en"
        let region = Locale.current.region?.identifier ?? "US"
        let body: [String: Any] = [
            "context": ["client": ["clientName": "WEB", "clientVersion": webClientVersion, "hl": language, "gl": region]],
            "videoId": videoId,
        ]
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(webUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("https://www.youtube.com", forHTTPHeaderField: "Origin")
        request.setValue("https://www.youtube.com/", forHTTPHeaderField: "Referer")
        request.setValue("1", forHTTPHeaderField: "X-YouTube-Client-Name")
        request.setValue(webClientVersion, forHTTPHeaderField: "X-YouTube-Client-Version")
        for attempt in 0..<2 {
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { continue }
                return try JSONSerialization.jsonObject(with: data)
            } catch {
                if Task.isCancelled || attempt == 1 { return nil }
            }
        }
        return nil
    }

    private func loadIfNeeded() {
        guard stored == nil else { return }
        guard let file, let data = try? Data(contentsOf: file),
              let decoded = try? JSONDecoder().decode([String: StoredHeat].self, from: data) else {
            stored = [:]
            return
        }
        stored = decoded
    }

    private func save() {
        guard let file, let stored else { return }
        // Bounded: the newest few hundred curves are plenty for a player that asks one at a time.
        let kept = stored.count > 400
            ? Dictionary(uniqueKeysWithValues: stored.sorted { $0.value.fetchedAt > $1.value.fetchedAt }.prefix(300).map { ($0.key, $0.value) })
            : stored
        self.stored = kept
        if let data = try? JSONEncoder().encode(kept) { try? data.write(to: file, options: .atomic) }
    }
}

// MARK: - The button

/// "Best Part" in the sleeve's top corner: shown while the playhead is before the song's most
/// replayed stretch, gone once that stretch has been heard (or skipped to), and never for a song
/// whose best part is only a guess. Tapping seeks there.
struct BestPartPill: View {
    let song: Song

    @Environment(PlayerController.self) private var player
    @Environment(AppModel.self) private var app
    @Environment(AppSettings.self) private var settings

    @State private var heat: Heatmap?
    @State private var heard = false

    /// Just short of the best part already counts as there, so the pill doesn't flash back on a late reading.
    private static let aheadSlackMs: Int64 = 400
    /// How far into the best part a playhead still counts as having heard it.
    private static let heardWindowMs: Int64 = 20_000

    var body: some View {
        let start = startMs
        let positionMs = Int64(player.position * 1000)
        let ahead = start.map { positionMs < $0 - Self.aheadSlackMs } ?? false
        let reaching = start.map { positionMs >= $0 - Self.aheadSlackMs && positionMs <= $0 + Self.heardWindowMs } ?? false
        let visible = settings.showBestPart && start != nil && ahead && !heard && !player.engine.isSmartMixInProgress
        ZStack {
            if visible, let start {
                Button {
                    Haptics.shared.play(.select)
                    heard = true
                    player.seek(to: TimeInterval(start) / 1000)
                } label: {
                    // A small chip in the sleeve's corner: the flame of YouTube's "most replayed",
                    // the name, and where it jumps to.
                    HStack(spacing: 5) {
                        Image(systemName: "flame.fill")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(LinearGradient(colors: [Color(red: 1, green: 0.84, blue: 0.3), Color(red: 1, green: 0.45, blue: 0.2)],
                                                            startPoint: .top, endPoint: .bottom))
                        Text(L10n.bestPart)
                            .font(.footnote.weight(.semibold))
                            .lineLimit(1)
                        Text(Self.clock(start))
                            .font(.caption2.weight(.medium).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.6))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay(Capsule().strokeBorder(.white.opacity(0.22), lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.25), radius: 6, y: 2)
                    .environment(\.colorScheme, .dark)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.bestPartDescription)
                .accessibilityIdentifier("nowPlaying.bestPart")
                .transition(.opacity.combined(with: .scale(scale: 0.92)))
            }
        }
        .animation(.easeInOut(duration: 0.28), value: visible)
        .onChange(of: reaching) { _, now in if now { heard = true } }
        .task(id: song.videoId) {
            heard = false
            heat = nil
            guard settings.showBestPart, song.localUri == nil else { return }
            heat = await BestPartStore.shared.heatmap(for: song.videoId)
        }
    }

    /// "1:23" for a position in milliseconds.
    static func clock(_ ms: Int64) -> String {
        let seconds = max(Int(ms / 1_000), 0)
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    /// Where to seek, or nil when nothing better than a fixed guess is known (Android's
    /// `bestPartMs`, which drops the fallback).
    private var startMs: Int64? {
        let durationMs = Int64(max(player.duration, 0) * 1000)
        let lines = app.currentLyrics.trackId == song.videoId ? (app.currentLyrics.session.lines ?? []) : []
        let pick = BestPart.pick(heat, lines: lines, durationMs: durationMs)
        return pick.source == .fallback ? nil : pick.startMs
    }
}

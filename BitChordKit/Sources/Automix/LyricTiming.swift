import Foundation

/// Checks a song's synced lyrics against where its voice actually is.
///
/// Lyrics are timed for one release of a song, and the copy that plays can start a little earlier
/// or later (another master, a version with a longer intro, a provider's own offset). Lyric-safe
/// Automix trusts those times to the quarter second, so a shift of a second is enough to cut a
/// word. This compares the surely-sung part of each line with the vocal model's sung runs, over the
/// windows the model measured, and finds the shift that makes them agree best.
///
/// Used conservatively: the lyrics are kept where they are *and* added again at the shift, so a
/// wrong estimate can only make a mix more careful, never cut a word the plain lyrics protected.
public enum LyricTiming {
    /// The furthest shift looked for, either way, seconds.
    public static let searchRange = 3.0
    /// Step of the search, seconds.
    public static let searchStep = 0.05
    /// Lines that must fall inside the measured windows for an estimate to count.
    public static let minLines = 3
    /// Agreement (sung time in common over sung time in either) the best shift has to reach.
    public static let minAgreement = 0.5
    /// How much better than no shift at all it has to be.
    public static let minImprovement = 0.15
    /// Shifts smaller than this are left alone: within the lyrics' own lead and tail padding.
    public static let minShift = 0.2

    public struct Shift: Sendable, Equatable {
        /// Add this to the lyric times to land on the voice.
        public var seconds: Double
        public var agreement: Double
        public var agreementUnshifted: Double
        public var lines: Int

        public var summary: String {
            String(format: "%+.2f s (agreement %.2f → %.2f over %d lines)", seconds, agreementUnshifted, agreement, lines)
        }
    }

    /// The shift that lines `spans` up with the vocal model in `windows`, or nil when there is too
    /// little to go on or no shift is clearly better than none.
    public static func estimateShift(_ spans: [LoopMix.Span], windows: [CurveWindow]) -> Shift? {
        let coverage = merge(windows.filter { $0.frameRate > 0 && !$0.values.isEmpty }.map { $0.startTime...$0.endTime })
        let runs = merge(VocalGuard.maskRuns(windows))
        guard !coverage.isEmpty, !runs.isEmpty else { return nil }
        // The part of each line that is surely sung: without the padding sungSpans adds around it.
        let sure: [ClosedRange<Double>] = spans.compactMap { span in
            let from = span.start + LoopMix.lyricLeadSec
            let to = span.certainUntil - LoopMix.lyricTailSec
            return to > from ? from...to : nil
        }
        guard sure.count >= minLines else { return nil }

        func score(_ shift: Double) -> (agreement: Double, lines: Int) {
            let moved = sure.map { ($0.lowerBound + shift)...($0.upperBound + shift) }
            let inside = moved.filter { line in coverage.contains { $0.lowerBound <= line.lowerBound && line.upperBound <= $0.upperBound } }
            guard inside.count >= minLines else { return (0, inside.count) }
            let lyric = merge(inside)
            let voice = clip(runs, to: coverage)
            let common = length(intersect(lyric, voice))
            let either = length(lyric) + length(voice) - common
            return (either > 0 ? common / either : 0, inside.count)
        }

        let unshifted = score(0)
        var best = (shift: 0.0, agreement: unshifted.agreement, lines: unshifted.lines)
        let steps = Int((searchRange / searchStep).rounded())
        for index in -steps...steps where index != 0 {
            let shift = Double(index) * searchStep
            let scored = score(shift)
            if scored.agreement > best.agreement + 1e-9 || (abs(scored.agreement - best.agreement) <= 1e-9 && abs(shift) < abs(best.shift)) {
                best = (shift, scored.agreement, scored.lines)
            }
        }
        guard abs(best.shift) >= minShift, best.lines >= minLines, best.agreement >= minAgreement,
              best.agreement - unshifted.agreement >= minImprovement else { return nil }
        return Shift(seconds: best.shift, agreement: best.agreement, agreementUnshifted: unshifted.agreement, lines: best.lines)
    }

    /// `spans` together with the same lines moved by `shift`: covers the voice wherever it is.
    public static func widened(_ spans: [LoopMix.Span], by shift: Double) -> [LoopMix.Span] {
        guard shift != 0 else { return spans }
        return spans + spans.map { LoopMix.Span(start: $0.start + shift, end: $0.end + shift, certainUntil: $0.certainUntil + shift) }
    }

    /// `spans` moved by `seconds` (the listener's own lyrics offset).
    public static func shifted(_ spans: [LoopMix.Span], by seconds: Double) -> [LoopMix.Span] {
        guard seconds != 0 else { return spans }
        return spans.map { LoopMix.Span(start: $0.start + seconds, end: $0.end + seconds, certainUntil: $0.certainUntil + seconds) }
    }

    // MARK: - Interval arithmetic

    static func merge(_ ranges: [ClosedRange<Double>]) -> [ClosedRange<Double>] {
        var merged: [ClosedRange<Double>] = []
        for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = merged.last, range.lowerBound <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound...max(last.upperBound, range.upperBound)
            } else {
                merged.append(range)
            }
        }
        return merged
    }

    /// Both inputs sorted and non-overlapping.
    static func intersect(_ a: [ClosedRange<Double>], _ b: [ClosedRange<Double>]) -> [ClosedRange<Double>] {
        var out: [ClosedRange<Double>] = []
        var i = 0, j = 0
        while i < a.count && j < b.count {
            let from = max(a[i].lowerBound, b[j].lowerBound)
            let to = min(a[i].upperBound, b[j].upperBound)
            if to > from { out.append(from...to) }
            if a[i].upperBound < b[j].upperBound { i += 1 } else { j += 1 }
        }
        return out
    }

    static func clip(_ ranges: [ClosedRange<Double>], to coverage: [ClosedRange<Double>]) -> [ClosedRange<Double>] {
        intersect(merge(ranges), coverage)
    }

    static func length(_ ranges: [ClosedRange<Double>]) -> Double {
        ranges.reduce(0) { $0 + ($1.upperBound - $1.lowerBound) }
    }
}

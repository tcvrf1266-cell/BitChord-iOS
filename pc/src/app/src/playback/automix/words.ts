// BitChord: where a song is sung, for Automix that respects the lyrics (engine/wordGuard.ts): its
// synced lyrics and the vocal model together, since either alone misses words. The iPhone's
// VocalGuard.sungRanges, LoopMix.sungSpans and LyricTiming.

import { endMs, hasKnownEnd, isGap, type LyricLine } from '@/lyrics/model';
import type { TrackAnalysis, VocalWindow } from './analysis/types';
import { merged, type Span } from './engine/wordGuard';

/** A word starts a little before its stamp and rings a little past its end. */
const LEAD_SEC = 0.15;
const TAIL_SEC = 0.35;
/** A line that doesn't say when it ends: sung for its opening at least, and at most this much. */
const OPEN_CERTAIN_SEC = 2;
const OPEN_GUESS_SEC = 5;
/** The vocal model's level above which a frame counts as sung; runs this close are one, shorter ones are blips. */
const SUNG_LEVEL = 0.5;
const BRIDGE_SEC = 0.6;
const MIN_RUN_SEC = 0.6;

interface Line extends Span {
  /** Until when it is surely sung. */
  certain: number;
}

/** The sung stretches of synced [lines], or none when they carry no times. */
export function lyricLines(lines: readonly LyricLine[], offsetSec = 0): Line[] {
  const all = lines.flatMap((l) => (l.background ? [l, l.background] : [l]));
  if (!all.some(({ timeMs }) => timeMs > 0)) return [];
  const starts = [...new Set(lines.map(({ timeMs }) => timeMs))].sort((a, b) => a - b);
  return all
    .filter((l) => !isGap(l))
    .map((l) => {
      const from = l.timeMs / 1000;
      const stated = hasKnownEnd(l) && endMs(l) > l.timeMs ? endMs(l) / 1000 : null;
      const next = (starts.find((t) => t > l.timeMs) ?? l.timeMs + 10_000) / 1000;
      const to = stated ?? Math.min(next, from + OPEN_GUESS_SEC);
      const certain = stated ?? Math.min(to, from + OPEN_CERTAIN_SEC);
      return { from: from - LEAD_SEC + offsetSec, to: to + TAIL_SEC + offsetSec, certain: certain + offsetSec };
    });
}

/** Where the vocal model hears singing. */
export function maskRuns(windows: readonly VocalWindow[]): Span[] {
  const runs: Span[] = [];
  for (const { startSec, fps, curve } of windows) {
    if (fps <= 0) continue;
    let from: number | null = null;
    for (let i = 0; i <= curve.length; i++) {
      const at = startSec + i / fps;
      if (i < curve.length && curve[i]! > SUNG_LEVEL) from ??= at;
      else if (from !== null) {
        runs.push({ from, to: at });
        from = null;
      }
    }
  }
  const bridged = merged(runs.map(({ from, to }) => ({ from, to: to + BRIDGE_SEC }))).map(({ from, to }) => ({ from, to: to - BRIDGE_SEC }));
  return bridged.filter(({ from, to }) => to - from >= MIN_RUN_SEC - 1e-9);
}

const SHIFT_RANGE_SEC = 3;
const SHIFT_STEP_SEC = 0.05;

/**
 * How far the lyrics sit from the voice of this copy of the song (another master, a longer intro),
 * or 0 when there is too little to tell by, or no shift is clearly better than none.
 */
export function lyricShift(lines: readonly Line[], windows: readonly VocalWindow[]): number {
  const heardIn = merged(windows.map(({ startSec, fps, curve }) => ({ from: startSec, to: startSec + curve.length / (fps || 1) })));
  const voice = maskRuns(windows);
  const sure = lines.map(({ from, certain }) => ({ from: from + LEAD_SEC, to: certain })).filter(({ from, to }) => to > from);
  if (!voice.length || sure.length < 3) return 0;
  const length = (spans: readonly Span[]) => spans.reduce((sum, { from, to }) => sum + to - from, 0);
  const voiceSec = length(voice);
  const agreement = (shift: number) => {
    const inside = sure
      .map(({ from, to }) => ({ from: from + shift, to: to + shift }))
      .filter(({ from, to }) => heardIn.some((w) => w.from <= from && to <= w.to));
    if (inside.length < 3) return 0;
    const sung = merged(inside);
    const common = sung.reduce((sum, a) => sum + voice.reduce((s, b) => s + Math.max(0, Math.min(a.to, b.to) - Math.max(a.from, b.from)), 0), 0);
    return common / (length(sung) + voiceSec - common);
  };
  const unshifted = agreement(0);
  let best = { shift: 0, score: unshifted };
  for (let k = 1; k <= SHIFT_RANGE_SEC / SHIFT_STEP_SEC; k++) {
    for (const shift of [k * SHIFT_STEP_SEC, -k * SHIFT_STEP_SEC]) {
      const score = agreement(shift);
      if (score > best.score + 1e-9) best = { shift, score };
    }
  }
  return Math.abs(best.shift) >= 0.2 && best.score >= 0.5 && best.score - unshifted >= 0.15 ? best.shift : 0;
}

/**
 * Every stretch [analysis]'s song is known to sing: its synced lines, the same lines where the
 * model hears the voice when that is clearly elsewhere, and the model's own runs. A music video's
 * lyrics are timed for the song, so only the model speaks for it.
 */
export function sungSpans(analysis: TrackAnalysis, lyrics: readonly LyricLine[] | null, offsetMs = 0): Span[] {
  const windows = analysis.vocals ?? [];
  const lines = lyrics && !analysis.musicVideo ? lyricLines(lyrics, offsetMs / 1000) : [];
  const shift = lyricShift(lines, windows);
  return merged([...lines, ...(shift ? lines.map(({ from, to }) => ({ from: from + shift, to: to + shift })) : []), ...maskRuns(windows)].map(({ from, to }) => ({ from, to })));
}

/** How the player says where a song is sung; null while the listener hasn't asked Automix to mind the words. */
type SungSource = (analysis: TrackAnalysis) => Span[] | null;
let source: SungSource = () => null;
export function setSungSource(next: SungSource): void {
  source = next;
}

/** Both songs' sung stretches for the planner, or nothing when it is to mix on the music alone. */
export function sungPair(out: TrackAnalysis, inn: TrackAnalysis): { sung?: { out: Span[]; in: Span[] } } {
  const [a, b] = [source(out), source(inn)];
  return a && b ? { sung: { out: a, in: b } } : {};
}

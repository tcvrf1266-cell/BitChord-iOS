import { isGap, type LyricLine } from '@/lyrics/model';

/**
 * Where a song's best part starts, worked out from what other people do with it and from its
 * words, never from its audio (the phones' BestPart).
 */

/** YouTube's "Most replayed" curve for a video: how much each [segmentMs] of it is replayed, 0 to 1. */
export interface Heatmap {
  segmentMs: number;
  intensity: number[];
}

/** Nothing in a song's opening seconds counts: everyone "replays" the start. */
const SKIP_HEAD_MS = 5_000;
/** A best part needs some song left after it. */
const SKIP_TAIL_MS = 30_000;
/** Interludes and skits have no best part to skip to. */
const MIN_SONG_MS = 60_000;
/** Fewer markers than this is a video YouTube has too few views on to chart. */
const MIN_MARKERS = 10;
/** How far, as a share, the peak has to stand above the trend around it, and by how much at least. */
const MIN_RISE = 0.08;
const MIN_LIFT = 0.03;
/** The smoothing either side of a moment: one hot second shouldn't beat a hot chorus. */
const SMOOTH_HALF_MS = 4_500;
/** The trend around a moment is the median of the curve this far either side. */
const TREND_HALF_MS = 45_000;
/** A trend this low is treated as this, so a near-silent stretch can't make any bump look huge. */
const TREND_FLOOR = 0.05;

/** Just short of the best part already counts as there, so the button doesn't flash back. */
export const AHEAD_SLACK_MS = 400;
/** How far into the best part a playhead still counts as having heard it. */
export const HEARD_WINDOW_MS = 20_000;

function findAll(value: unknown, key: string, found: unknown[] = []): unknown[] {
  if (value && typeof value === 'object') {
    for (const [name, held] of Object.entries(value)) {
      if (name === key) found.push(held);
      else findAll(held, key, found);
    }
  }
  return found;
}

interface Markers {
  markersList?: { markerType?: string; markers?: Record<string, unknown>[] };
}

/**
 * The heat markers in a youtube.com `next` answer, or null when the video has none. They sit in a
 * `macroMarkersListEntity` whose path has moved more than once, so it is looked for anywhere.
 */
export function parseHeatmap(answer: unknown): Heatmap | null {
  const list = (findAll(answer, 'macroMarkersListEntity') as Markers[]).find((entity) => entity?.markersList?.markerType === 'MARKER_TYPE_HEATMAP');
  const markers = (list?.markersList?.markers ?? [])
    .map((marker) => ({ start: Number(marker.startMillis ?? NaN), length: Number(marker.durationMillis ?? NaN), heat: Number(marker.intensityScoreNormalized ?? NaN) }))
    .filter(({ start, length, heat }) => Number.isFinite(start) && Number.isFinite(length) && Number.isFinite(heat))
    .sort((a, b) => a.start - b.start);
  if (markers.length < MIN_MARKERS) return null;
  // The segments are equal (a hundredth of the video each); the last one can be cut short.
  const segmentMs = median(markers.map(({ length }) => length));
  return segmentMs > 0 ? { segmentMs, intensity: markers.map(({ heat }) => Math.min(1, Math.max(0, heat))) } : null;
}

const median = (values: number[]) => values.sort((a, b) => a - b)[values.length >> 1]!;

/**
 * Where the most replayed stretch begins, in ms, or null when nothing stands out. A curve mostly
 * falls from start to end, so its maximum is nearly always the first seconds: every moment is
 * measured against the median of the curve around it, and the biggest rise wins.
 */
export function peakMs({ segmentMs, intensity }: Heatmap, durationMs: number): number | null {
  const count = intensity.length;
  const duration = durationMs > 0 ? durationMs : segmentMs * count;
  if (duration < MIN_SONG_MS || count < MIN_MARKERS) return null;

  const half = Math.max(1, Math.round(SMOOTH_HALF_MS / segmentMs));
  const smooth = intensity.map((_, at) => {
    const near = intensity.slice(Math.max(0, at - half), at + half + 1);
    return near.reduce((sum, heat) => sum + heat, 0) / near.length;
  });
  const wide = Math.max(3, Math.round(TREND_HALF_MS / segmentMs));
  // The opening segment is left out: its heat is everyone pressing play.
  const trend = smooth.map((heat, at) => median(smooth.slice(Math.max(1, at - wide), at + wide + 1)) ?? heat);
  const rise = (heat: number, at: number) => heat / Math.max(trend[at]!, TREND_FLOOR) - 1;

  const head = Math.max(SKIP_HEAD_MS, 2 * segmentMs);
  const counts = (at: number) => at >= 0 && at < count && at * segmentMs >= head && at * segmentMs <= duration - SKIP_TAIL_MS;
  let peak = -1;
  smooth.forEach((heat, at) => {
    if (counts(at) && (peak < 0 || rise(heat, at) > rise(smooth[peak]!, peak))) peak = at;
  });
  if (peak < 0 || rise(smooth[peak]!, peak) < MIN_RISE || smooth[peak]! - trend[peak]! < MIN_LIFT) return null;

  // Back from the peak to where the heat starts climbing towards it, which is where the chorus
  // starts; the smoothed curve climbs gradually, and the raw segments say where it jumps.
  const floor = rise(smooth[peak]!, peak) * 0.5;
  let start = peak;
  while (counts(start - 1) && rise(smooth[start - 1]!, start - 1) >= floor) start--;
  for (let at = start; at <= peak; at++) if (rise(intensity[at]!, at) >= floor) return at * segmentMs;
  return start * segmentMs;
}

const words = (text: string) => text.toLowerCase().replace(/[^\p{L}\p{N}]/gu, '');

/** The first time the chorus comes round: the earliest line of the most repeated lyric, walked back over the lines of its block. */
export function chorusMs(lines: LyricLine[], durationMs: number): number | null {
  if (durationMs > 0 && durationMs < MIN_SONG_MS) return null;
  const timed = lines.filter((line) => line.timeMs >= 0 && !isGap(line) && line.text.trim());
  if (timed.length < 4) return null;
  const keys = timed.map((line) => words(line.text));
  const counts = new Map<string, number>();
  for (const key of keys) if (key.length >= 4) counts.set(key, (counts.get(key) ?? 0) + 1);
  const most = Math.max(0, ...counts.values());
  if (most < 2) return null;
  const limit = durationMs > 0 ? durationMs - SKIP_TAIL_MS : Infinity;
  const first = timed.findIndex((line, at) => counts.get(keys[at]!) === most && line.timeMs >= SKIP_HEAD_MS && line.timeMs <= limit);
  if (first < 0) return null;
  let start = first;
  while (start > 0) {
    const count = counts.get(keys[start - 1]!) ?? 0;
    if (count < 2 || count < most - 1 || timed[start - 1]!.timeMs < SKIP_HEAD_MS || first - start >= 4) break;
    start--;
  }
  return timed[start]!.timeMs;
}

/** Pulls [target] back to a line beginning near it, or else a second, so it doesn't open mid-word. */
export function snap(target: number, starts: number[]): number {
  const score = (start: number) => Math.abs(start - target) + (start > target ? 1_500 : 0);
  const near = starts.filter((start) => start >= target - 4_000 && start <= target + 1_500).sort((a, b) => score(a) - score(b))[0];
  return Math.max(0, near !== undefined ? near - 250 : target - 1_000);
}

/**
 * Where the best part starts, from the heat curve or else the chorus; null when it would be a
 * guess. [delayMs] is the listener's delay for these lyrics, so a line's start is where it is sung.
 */
export function bestPartMs(heat: Heatmap | null, lines: LyricLine[], durationMs: number, delayMs = 0): number | null {
  const sung = (ms: number) => Math.max(0, ms + delayMs);
  const chorus = chorusMs(lines, durationMs);
  const at = (heat && peakMs(heat, durationMs)) ?? (chorus === null ? null : sung(chorus));
  return at === null ? null : snap(at, lines.filter((line) => line.timeMs >= 0 && !isGap(line)).map((line) => sung(line.timeMs)));
}

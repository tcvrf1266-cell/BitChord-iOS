// BitChord: Automix that respects the lyrics, the iPhone's VocalGuard for the desktop's styles.
// The planner mixes on the music, so a blend can fade a line that is still being sung, or bring
// the next song in past its first words. This measures what a plan does to the words of both
// songs and, when it loses any, looks for the nearest one that doesn't: the same style moved by
// bars and shortened, then a quick swap or a short crossfade, and last the next song at full
// level as soon as this one has sung its last word. Pure, like the planner.

import { downbeatAtOrAfter, type Grid } from './grid';
import type { MixPlan } from './planner';
import { laneValue, STYLES, type Style, type StyleId } from './styles';

/** A sung stretch, in a song's own seconds. */
export interface Span {
  from: number;
  to: number;
}

/** -1 dB: a word this loud reads as untouched. */
const AUDIBLE_GAIN = 0.89;
/** Under this low-pass the consonants go, over this high-pass the body of the voice does. */
const CLEAR_LOW_PASS_HZ = 3000;
const CLEAR_HIGH_PASS_HZ = 300;
/** -10 dB: under it a second voice is no longer heard as singing over the first. */
const HEARD_GAIN = 0.316;
/** What a plan may lose and still count as losing nothing. */
const SLACK_SEC = 0.05;
/** The most a plan is moved earlier than the music asked for, in bars. */
const EARLIER_BARS = 16;
/** Kept clear at the outgoing song's audible end, as in the planner. */
const END_GUARD_SEC = 0.3;
const BAR_STEPS = [16, 8, 4, 2, 1] as const;
const LENGTHS = [1, 0.75, 0.5, 0.35, 0.25, 0.15] as const;
/** What leaving the planned style costs, in the scale of [cost]. */
const PENALTY: Partial<Record<StyleId, number>> = { 'quick-swap': 0.3, crossfade: 0.6, 'word-join': 2 };

/** Where in a blend (0..1) each side of a style can be followed, and where it is heard at all. */
interface Edges {
  outClearUntil: number;
  outHeardUntil: number;
  inClearFrom: number;
  inHeardFrom: number;
}

const edges = new Map<StyleId, Edges>();

function edgesOf(style: Style): Edges {
  const known = edges.get(style.id);
  if (known) return known;
  const steps = 400;
  const at = Array.from({ length: steps + 1 }, (_, i) => i / steps);
  const clear = (lanes: Style['out'], x: number) =>
    laneValue('gain', lanes.gain, x) >= AUDIBLE_GAIN &&
    laneValue('lp', lanes.lp, x) >= CLEAR_LOW_PASS_HZ &&
    laneValue('hp', lanes.hp, x) <= CLEAR_HIGH_PASS_HZ;
  const heard = (lanes: Style['out'], x: number) => laneValue('gain', lanes.gain, x) >= HEARD_GAIN;
  const found: Edges = {
    outClearUntil: at[at.findIndex((x) => !clear(style.out, x)) - 1] ?? (clear(style.out, 0) ? 1 : 0),
    outHeardUntil: at.findLast((x) => heard(style.out, x)) ?? 0,
    inClearFrom: at[at.findLastIndex((x) => !clear(style.in, x)) + 1] ?? 1,
    inHeardFrom: Math.max(style.inStartsAt, at.find((x) => heard(style.in, x)) ?? 1),
  };
  edges.set(style.id, found);
  return found;
}

/** [spans] in order, those that touch joined. */
export function merged(spans: readonly Span[]): Span[] {
  const out: Span[] = [];
  for (const span of [...spans].sort((a, b) => a.from - b.from)) {
    const last = out.at(-1);
    if (last && span.from <= last.to) last.to = Math.max(last.to, span.to);
    else if (span.to > span.from) out.push({ ...span });
  }
  return out;
}

const sungBetween = (spans: readonly Span[], from: number, to: number) =>
  spans.reduce((sum, span) => sum + Math.max(0, Math.min(span.to, to) - Math.max(span.from, from)), 0);

type Shape = Pick<MixPlan, 'mixOutTrackTime' | 'mixInTrackTime' | 'durationSec' | 'rate'> & { style: Style };

/** Seconds of singing a plan loses on each side, and the seconds both songs sing at once. */
export function wordsLost(shape: Shape, outSung: readonly Span[], inSung: readonly Span[], outRate = 1): { out: number; in: number; overlap: number } {
  const e = edgesOf(shape.style);
  const { mixOutTrackTime: x, mixInTrackTime: y, durationSec: dur, rate } = shape;
  const delay = shape.style.inStartsAt * dur;
  const from = x + e.inHeardFrom * dur * outRate;
  const to = x + e.outHeardUntil * dur * outRate;
  let overlap = 0;
  if (to > from) {
    for (const span of inSung) {
      const onOut = (t: number) => x + (delay + (t - y) / rate) * outRate;
      overlap += sungBetween(outSung, Math.max(from, onOut(Math.max(span.from, y))), Math.min(to, onOut(span.to)));
    }
  }
  return {
    out: sungBetween(outSung, x + e.outClearUntil * dur * outRate, Infinity),
    in: sungBetween(inSung, 0, y + Math.max(0, e.inClearFrom * dur - delay) * rate),
    overlap,
  };
}

export interface GuardInput {
  plan: MixPlan;
  outSung: readonly Span[];
  inSung: readonly Span[];
  outGrid: Grid | null;
  inGrid: Grid | null;
  outRate: number;
  /** The earliest outgoing position a blend can start at. */
  earliest: number;
  /** Where the outgoing song's sound ends, and the incoming one's starts. */
  audibleEnd: number;
  inStart: number;
}

export function keepTheWords(input: GuardInput): MixPlan {
  const { plan, outGrid, inGrid, outRate, earliest, audibleEnd, inStart } = input;
  const inSung = merged(input.inSung);
  // Lyrics can guess a last line past the end of the sound.
  const outSung = merged(input.outSung.map(({ from, to }) => ({ from, to: Math.min(to, audibleEnd) })));
  if (plan.style === 'seam' || (!outSung.length && !inSung.length)) return plan;

  const planned = STYLES[plan.style];
  const badness = (shape: Shape) => {
    const lost = wordsLost(shape, outSung, inSung, outRate);
    const total = 2 * (lost.out + lost.in) + lost.overlap;
    return total <= SLACK_SEC ? 0 : total;
  };
  const asPlanned = badness({ ...plan, style: planned });
  if (asPlanned === 0) return plan;

  let best: { shape: Shape; bars: number | null; bad: number; cost: number } | null = null;
  const consider = (style: Style, durationSec: number, bars: number | null, xs: number[], ys: number[]) => {
    const rate = style.beatMatched ? plan.rate : 1;
    for (const x of xs) {
      if (x < earliest - 1e-6 || x < 0 || x + durationSec * outRate > audibleEnd + 1e-6) continue;
      for (const y of ys) {
        if (y < 0 || y > plan.mixInTrackTime + 1e-6) continue;
        const shape = { style, durationSec, rate, mixOutTrackTime: x, mixInTrackTime: y };
        const bad = badness(shape);
        const cost =
          (style === planned ? 0 : (PENALTY[style.id] ?? 0)) +
          (0.3 * (Math.abs(x - plan.mixOutTrackTime) + Math.abs(y - plan.mixInTrackTime))) / 15 +
          0.5 * Math.max(0, 1 - durationSec / plan.durationSec);
        if (!best || bad < best.bad - 1e-6 || (bad < best.bad + 1e-6 && cost < best.cost - 1e-9)) best = { shape, bars, bad, cost };
      }
    }
  };

  const downbeats: number[] = [];
  if (outGrid) {
    const from = Math.max(earliest, plan.mixOutTrackTime - EARLIER_BARS * outGrid.barSec, 0);
    for (let x = downbeatAtOrAfter(outGrid, from); x < audibleEnd; x += outGrid.barSec) downbeats.push(x);
  }
  const entries: number[] = [];
  if (inGrid) for (let y = plan.mixInTrackTime; y >= inGrid.downbeatSec - 1e-6 && y >= 0; y -= inGrid.barSec) entries.push(y);
  /** The last downbeat of the incoming song at or before [t], or [t] itself. */
  const onItsBeat = (t: number) => {
    if (!inGrid || t < inGrid.downbeatSec) return Math.max(0, t);
    return inGrid.downbeatSec + Math.floor((t - inGrid.downbeatSec + 1e-6) / inGrid.barSec) * inGrid.barSec;
  };

  // --- on the bars, while the plan is ---
  if (planned.onGrid && outGrid && plan.bars) {
    const styles = planned.beatMatched ? new Set([planned, STYLES['quick-swap']]) : [planned];
    for (const style of styles) {
      for (const bars of BAR_STEPS) {
        if (bars > plan.bars || bars < style.minBars || (style.bars !== null && bars > style.bars)) continue;
        consider(style, (bars * outGrid.barSec) / outRate, bars, downbeats, style.beatMatched && entries.length ? entries : [plan.mixInTrackTime, inStart]);
      }
    }
  }

  // --- a crossfade in seconds, around the words themselves ---
  const firstWord = inSung.find(({ to }) => to > 0)?.from ?? Infinity;
  for (const style of new Set([planned.onGrid ? STYLES.crossfade : planned, STYLES.crossfade])) {
    const e = edgesOf(style);
    const longest = Math.min(plan.durationSec, style.seconds ?? 8);
    for (const share of LENGTHS) {
      const dur = Math.max(0.5, longest * share);
      const clearOut = e.outClearUntil * dur * outRate;
      const xs = [audibleEnd - END_GUARD_SEC - dur * outRate, plan.mixOutTrackTime, ...outSung.map(({ to }) => to - clearOut), ...downbeats];
      consider(style, dur, null, xs, [plan.mixInTrackTime, inStart, onItsBeat(firstWord - e.inClearFrom * dur), 0]);
    }
  }

  // --- the last resort: this song sings its last word, and the next one is there ---
  const lastWord = Math.min(outSung.at(-1)?.to ?? audibleEnd - 1, audibleEnd - 0.1);
  const x = Math.max(earliest, lastWord);
  const joinSec = Math.min(1, (audibleEnd - x) / outRate);
  if (joinSec > 0) consider(STYLES['word-join'], joinSec, null, [x], [plan.mixInTrackTime, onItsBeat(firstWord), Math.max(0, firstWord)]);

  // Assigned inside consider(), which the compiler doesn't follow.
  const found = best as { shape: Shape; bars: number | null; bad: number; cost: number } | null;
  if (!found || found.bad >= asPlanned) return plan;
  const { style, ...where } = found.shape;
  const note = `for the words: ${style === planned ? 'moved' : `${plan.style} → ${style.id}`}`;
  return {
    ...plan,
    ...where,
    style: style.id,
    decision: { ...plan.decision, style, substitute: [plan.decision.substitute, note].filter(Boolean).join('; ') },
    inStartDelaySec: style.inStartsAt * where.durationSec,
    bars: found.bars,
    beatSec: style.onGrid ? plan.beatSec : null,
    bassSwapAt: style.bassSwapAt,
  };
}

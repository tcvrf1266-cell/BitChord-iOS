/**
 * Where another copy of a song sits against the one playing, from their sound alone, as the iPhone
 * measures it (UpgradeCopyAligner.swift): [a] and [b] are the two heard over the same stretch of
 * time, and the answer says how much later (in samples) the same music comes in [b].
 *
 * Two passes. Onset envelopes (10 ms frames) find the candidate places, whatever the copies'
 * mastering; the waveforms then pin the right one to a fraction of a millisecond. Only an answer
 * the waveforms confirm, and that no other place comes close to, is given: music made of repeated
 * bars matches itself a bar along almost as well as at the true one.
 */
export interface Alignment {
  /** Samples: the music at a[i] is at b[i + lag]. */
  lag: number;
  /** The waveforms' normalized correlation, 0…1. */
  confidence: number;
}

/** The widest difference looked for between the two. */
export const MAX_SHIFT_SEC = 3;
/** How far the fine pass looks either side of the envelopes' answer. */
const FINE_REACH_SEC = 0.02;
/** What the two must share for a lag to count. */
const MIN_OVERLAP_SEC = 4;
const MIN_ENVELOPE = 0.45;
/** Two encodings of one master agree almost perfectly; another master, or the wrong bar, comes well below this. */
const MIN_WAVE = 0.8;
/** How far below the best an answer elsewhere must score for the best to stand. */
const AMBIGUITY_MARGIN = 0.08;
const CANDIDATE_PEAKS = 6;
/** Answers closer than this are the same one. */
const SAME_ANSWER_SEC = 0.015;

/** Rise of log frame energy: where notes and beats begin, the part two masterings of one recording share most. */
function onsets(samples: Float32Array, hop: number): Float64Array {
  const frames = Math.floor(samples.length / hop);
  const rises = new Float64Array(frames);
  let before = 0;
  for (let frame = 0; frame < frames; frame++) {
    let sum = 0;
    for (let i = frame * hop; i < (frame + 1) * hop; i++) sum += samples[i]! * samples[i]!;
    const energy = Math.log(1e-7 + sum / hop);
    if (frame) rises[frame] = Math.max(0, energy - before);
    before = energy;
  }
  return rises;
}

function pearson(a: Float64Array, b: Float64Array, lag: number, minOverlap: number): number | null {
  const from = Math.max(0, -lag);
  const to = Math.min(a.length, b.length - lag);
  const n = to - from;
  if (n < minOverlap) return null;
  let sumA = 0;
  let sumB = 0;
  for (let k = from; k < to; k++) {
    sumA += a[k]!;
    sumB += b[k + lag]!;
  }
  let cross = 0;
  let varA = 0;
  let varB = 0;
  for (let k = from; k < to; k++) {
    const x = a[k]! - sumA / n;
    const y = b[k + lag]! - sumB / n;
    cross += x * y;
    varA += x * x;
    varB += y * y;
  }
  return varA > 1e-12 && varB > 1e-12 ? cross / Math.sqrt(varA * varB) : null;
}

/** Where a parabola through three scores around a peak tops out, relative to the middle one. */
function peakOf(left: number | null, middle: number, right: number | null): number {
  if (left === null || right === null) return 0;
  const curve = left - 2 * middle + right;
  return curve < 0 ? Math.min(0.5, Math.max(-0.5, (0.5 * (left - right)) / curve)) : 0;
}

function squaresOf(samples: Float32Array): Float64Array {
  const sums = new Float64Array(samples.length + 1);
  for (let i = 0; i < samples.length; i++) sums[i + 1] = sums[i]! + samples[i]! * samples[i]!;
  return sums;
}

const breathe = () => new Promise<void>((resolve) => setTimeout(resolve, 0));

/** The offset between two takes at [rate] samples a second, or null when nothing is certain. Gives way between steps, so the page stays fluid. */
export async function alignCopies(a: Float32Array, b: Float32Array, rate: number): Promise<Alignment | null> {
  const hop = Math.round(rate / 100);
  const minFrames = MIN_OVERLAP_SEC * 100;
  const onsetsA = onsets(a, hop);
  const onsetsB = onsets(b, hop);
  const reach = MAX_SHIFT_SEC * 100;
  const scores: (number | null)[] = [];
  for (let lag = -reach; lag <= reach; lag++) scores.push(pearson(onsetsA, onsetsB, lag, minFrames));
  const peaks = scores
    .map((score, i) => ({ i, score: score ?? -2 }))
    .filter(({ i, score }) => score >= MIN_ENVELOPE && (scores[i - 1] ?? -2) <= score && (scores[i + 1] ?? -2) < score)
    .sort((x, y) => y.score - x.score)
    .slice(0, CANDIDATE_PEAKS);

  const squaresA = squaresOf(a);
  const squaresB = squaresOf(b);
  const wave = (lag: number): number | null => {
    const from = Math.max(0, -lag);
    const to = Math.min(a.length, b.length - lag);
    if (to - from < MIN_OVERLAP_SEC * rate) return null;
    let dot = 0;
    for (let i = from; i < to; i++) dot += a[i]! * b[i + lag]!;
    const energy = (squaresA[to]! - squaresA[from]!) * (squaresB[to + lag]! - squaresB[from + lag]!);
    return energy > 1e-9 ? dot / Math.sqrt(energy) : null;
  };
  const fine = Math.round(FINE_REACH_SEC * rate);
  const answers: Alignment[] = [];
  for (const { i, score } of peaks) {
    const center = Math.round((i - reach + peakOf(scores[i - 1] ?? null, score, scores[i + 1] ?? null)) * hop);
    let best = { lag: center, confidence: -2 };
    for (let lag = center - fine; lag <= center + fine; lag++) {
      if ((lag - center) % 32 === 0) await breathe();
      const r = wave(lag);
      if (r !== null && r > best.confidence) best = { lag, confidence: r };
    }
    if (best.confidence > -2) answers.push({ ...best, lag: best.lag + peakOf(wave(best.lag - 1), best.confidence, wave(best.lag + 1)) });
  }
  const best = answers.reduce<Alignment | null>((top, answer) => (top && top.confidence >= answer.confidence ? top : answer), null);
  if (!best || best.confidence < MIN_WAVE) return null;
  // Another place nearly as good: the music repeats itself here, and no answer is safe.
  const rival = answers.some(({ lag, confidence }) => Math.abs(lag - best.lag) > SAME_ANSWER_SEC * rate && confidence >= best.confidence - AMBIGUITY_MARGIN);
  return rival ? null : best;
}

/**
 * The equaliser's curves, the same as the iPhone's (AudioDSP's EqualizerCurve and
 * EqualizerPreset): seven manual bands or a tone pad over ten filters, with an automatic
 * preamp that takes back whatever the curve boosts so nothing clips.
 * No imports, for the worklet.
 */
export type FilterKind = 'bell' | 'lowShelf' | 'highShelf';
export interface FilterSlot {
  kind: FilterKind;
  hz: number;
}

export const BANDS_HZ = [60, 150, 400, 1000, 2500, 6000, 14000] as const;
export const RANGE_DB = 12;
export const TONE_STEPS = 5;
const TONE_DB_PER_STEP = 1.2;
export const MANUAL_Q = 1;
const RESTING_Q = 0.707;

/** The seven manual filters, then the pad's three. */
export const SLOTS: readonly FilterSlot[] = [
  ...BANDS_HZ.map(
    (hz, i): FilterSlot => ({ kind: i === 0 ? 'lowShelf' : i === BANDS_HZ.length - 1 ? 'highShelf' : 'bell', hz }),
  ),
  { kind: 'lowShelf', hz: 250 },
  { kind: 'bell', hz: 1000 },
  { kind: 'highShelf', hz: 4000 },
];
const TONE_LOW = 7;
const TONE_MID = 8;
const TONE_HIGH = 9;

export interface Curve {
  gainsDb: number[];
  qs: number[];
  preampDb: number;
}

const clamp = (value: number, limit: number) => Math.min(limit, Math.max(-limit, Number.isFinite(value) ? value : 0));

export const normalizedBands = (bands: readonly number[]) => BANDS_HZ.map((_, i) => clamp(bands[i] ?? 0, RANGE_DB));

/** One filter's gain at [hz], in decibels, on the analog prototype. */
function sectionDb(slot: FilterSlot, gainDb: number, q: number, hz: number): number {
  if (Math.abs(gainDb) < 0.01) return 0;
  const a = 10 ** (gainDb / 40);
  const x2 = (hz / slot.hz) ** 2;
  const qq = q * q;
  if (slot.kind === 'bell') {
    const flat = (1 - x2) ** 2;
    return 10 * Math.log10((flat + (x2 * a * a) / qq) / (flat + x2 / (a * a * qq)));
  }
  const common = (x2 * a) / qq;
  const near = (a - x2) ** 2 + common;
  const far = (1 - a * x2) ** 2 + common;
  return 20 * Math.log10(a) + 10 * Math.log10(slot.kind === 'lowShelf' ? near / far : far / near);
}

export const responseDb = (gainsDb: readonly number[], qs: readonly number[], hz: number) =>
  SLOTS.reduce((sum, slot, i) => sum + sectionDb(slot, gainsDb[i]!, qs[i]!, hz), 0);

const RESPONSE_POINTS = 96;

function curveOf(gainsDb: number[], qs: number[]): Curve {
  let peak = 0;
  for (let i = 0; i < RESPONSE_POINTS; i++) {
    peak = Math.max(peak, responseDb(gainsDb, qs, 20 * 1000 ** (i / (RESPONSE_POINTS - 1))));
  }
  return { gainsDb, qs, preampDb: peak > 0 ? -peak : 0 };
}

export const flatCurve = (): Curve => curveOf(SLOTS.map(() => 0), SLOTS.map(() => RESTING_Q));

export function manualCurve(bands: readonly number[]): Curve {
  const own = normalizedBands(bands);
  return curveOf(SLOTS.map((_, i) => own[i] ?? 0), SLOTS.map((_, i) => (i < own.length ? MANUAL_Q : RESTING_Q)));
}

/** [x] tilts the spectrum (left warmer, right brighter), [y] moves its middle. */
export function toneCurve(x: number, y: number, focused: boolean): Curve {
  const gains = SLOTS.map(() => 0);
  const qs = SLOTS.map(() => RESTING_Q);
  const tilt = clamp(x, TONE_STEPS) * TONE_DB_PER_STEP;
  gains[TONE_LOW] = -tilt;
  gains[TONE_HIGH] = tilt;
  gains[TONE_MID] = clamp(y, TONE_STEPS) * TONE_DB_PER_STEP;
  qs[TONE_LOW] = qs[TONE_HIGH] = focused ? 0.9 : 0.5;
  qs[TONE_MID] = focused ? 2.2 : 0.7;
  return curveOf(gains, qs);
}

/** The manual tab's starting points, named as on the phones. */
export const PRESETS = {
  FLAT: [0, 0, 0, 0, 0, 0, 0],
  ACOUSTIC: [3, 1.5, 0, 1.5, 2.5, 2, 1],
  BASS_BOOST: [6, 4, 1.5, 0, 0, 0, 0],
  BASS_CUT: [-6, -4, -1.5, 0, 0, 0, 0],
  VOCAL: [-3, -1.5, 1, 3.5, 3, 1, -1],
  TREBLE_BOOST: [0, 0, 0, 0, 1.5, 3.5, 5],
  TREBLE_CUT: [0, 0, 0, 0, -1.5, -3.5, -5],
  LOUDNESS: [6, 3.5, 0, -1.5, -1, 2, 5],
  SPOKEN_WORD: [-5, -2.5, 1.5, 4, 3.5, 1.5, -2],
  ELECTRONIC: [5, 3, -1, 0, 1, 3, 4],
  ROCK: [4, 2.5, -1, -1.5, 1, 3, 3.5],
  HIP_HOP: [6, 4, 0.5, -1, 0.5, 2, 2.5],
  JAZZ: [3, 1.5, 0, 1, 1.5, 2, 2.5],
  CLASSICAL: [3, 2, 0, 0, 1, 2.5, 3],
  SMALL_SPEAKERS: [5, 4, 2, 0.5, 0, -1, -2],
  LATE_NIGHT: [3, 1, 0, 1.5, 1, -1, -3],
} as const satisfies Record<string, readonly number[]>;
export type Preset = keyof typeof PRESETS;

const sameBands = (a: readonly number[], b: readonly number[]) =>
  a.length === b.length && a.every((value, i) => Math.abs(value - b[i]!) < 0.05);

/** The preset whose curve these bands are, or CUSTOM when they are nobody's. */
export const presetOf = (bands: readonly number[]): Preset | 'CUSTOM' =>
  (Object.keys(PRESETS) as Preset[]).find((name) => sameBands(PRESETS[name], bands)) ?? 'CUSTOM';

/** Half-decibel steps, with a wider one at zero. */
export function snapGain(raw: number): number {
  if (Math.abs(raw) < 0.6) return 0;
  return clamp(Math.round(raw * 2) / 2, RANGE_DB);
}

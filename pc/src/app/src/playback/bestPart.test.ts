import { describe, expect, it } from 'vitest';
import { line } from '@/lyrics/model';
import { bestPartMs, chorusMs, parseHeatmap, peakMs, snap, type Heatmap } from './bestPart';

// The phones' own cases (ReplayBestPartTest), so all of them jump to the same place.
const SEGMENT = 2_400;
const curve = (from = -1, to = -2): Heatmap => ({
  segmentMs: SEGMENT,
  intensity: Array.from({ length: 100 }, (_, at) => (at === 0 ? 1 : 0.6 - 0.003 * at) + (at >= from && at <= to ? 0.25 : 0)),
});
const flat: Heatmap = { segmentMs: SEGMENT, intensity: Array<number>(100).fill(0.4) };
const answer = (heats: number[], markerType = 'MARKER_TYPE_HEATMAP') => {
  const entity = (type: string, markers: unknown[]) => ({ payload: { macroMarkersListEntity: { markersList: { markerType: type, markers } } } });
  const markers = heats.map((heat, at) => ({ startMillis: String(at * SEGMENT), durationMillis: String(SEGMENT), intensityScoreNormalized: heat }));
  return { frameworkUpdates: { entityBatchUpdate: { mutations: [entity('MARKER_TYPE_CHAPTERS', []), entity(markerType, markers)] } } };
};
const lyrics = (
  [
    [10, 'Woke up early in the morning'],
    [14, 'Coffee on the window sill'],
    [18, 'Every road is getting longer'],
    [22, ''],
    [30, 'Hold on to me'],
    [34, 'Never let go'],
    [50, 'Streetlights humming out of tune'],
    [54, 'Somebody singing on the bus'],
    [70, 'Hold on to me'],
    [74, 'Never let go'],
    [110, 'Hold on, to me!'],
    [114, 'Never let go'],
  ] as [number, string][]
).map(([sec, text]) => line(sec * 1_000, text));

describe('the heat curve', () => {
  it('is read out of the answer, wherever it sits', () => {
    expect(parseHeatmap(answer(curve(40, 50).intensity))).toEqual({ segmentMs: SEGMENT, intensity: curve(40, 50).intensity.map((heat) => Math.min(1, heat)) });
    expect(parseHeatmap(answer(curve().intensity, 'MARKER_TYPE_CHAPTERS'))).toBeNull();
    expect(parseHeatmap(answer([0.5, 0.5, 0.5]))).toBeNull();
    expect(parseHeatmap({ contents: 'nothing' })).toBeNull();
  });

  it('gives where the chorus bump starts climbing, not the hot opening', () => {
    const start = peakMs(curve(40, 50), 240_000);
    expect(start).toBeGreaterThanOrEqual(38 * SEGMENT);
    expect(start).toBeLessThanOrEqual(41 * SEGMENT);
  });

  it('has nothing to say when flat, on a short song, or for a bump in the last half minute', () => {
    expect(peakMs(flat, 240_000)).toBeNull();
    expect(peakMs(curve(40, 50), 50_000)).toBeNull();
    expect(peakMs(curve(97, 99), 240_000)).toBeNull();
  });
});

describe('the words', () => {
  it('place the chorus where its lines first come', () => {
    expect(chorusMs(lyrics, 180_000)).toBe(30_000);
    expect(chorusMs(lyrics.filter(({ text }) => !/Hold|Never/.test(text)), 180_000)).toBeNull();
  });

  it('pull the start back to a line beginning', () => {
    expect(snap(96_000, [95_200, 96_500])).toBe(94_950);
    expect(snap(96_000, [10_000, 200_000])).toBe(95_000);
  });
});

it('trusts the curve before the words, and never guesses', () => {
  expect(bestPartMs(curve(40, 50), lyrics, 240_000)).toBeGreaterThan(80_000);
  expect(bestPartMs(null, lyrics, 240_000)).toBe(29_750);
  expect(bestPartMs(flat, lyrics, 240_000)).toBe(29_750);
  expect(bestPartMs(null, [], 200_000)).toBeNull();
});

import { describe, expect, it } from 'vitest';
import { line } from '@/lyrics/model';
import type { TrackAnalysis, VocalWindow } from '../analysis/types';
import { lyricLines, lyricShift, maskRuns, sungSpans } from '../words';
import { planTransition, type MixPlan } from './planner';
import { STYLES } from './styles';
import { wordsLost, type Span } from './wordGuard';

function analysis(id: string, overrides: Partial<TrackAnalysis> = {}): TrackAnalysis {
  const bpm = overrides.bpm ?? 120;
  return {
    fileKey: id, path: '', tags: { title: id, artist: '' }, durationSec: 240, bpm, beatIntervalSec: 60 / bpm, firstDownbeatSec: 0.5,
    gridConfidence: 0.9, camelot: null, keyName: null, keyConfidence: 0, energy: 0.6, energyCurve: [], introEndSec: 16, outroStartSec: 216,
    analysisVersion: 8, ...overrides,
  };
}
const spans = (...pairs: [number, number][]): Span[] => pairs.map(([from, to]) => ({ from, to }));
function mix(out: TrackAnalysis, inn: TrackAnalysis, outSung: Span[], inSung: Span[], earliestOutSec = 0): { plan: MixPlan; before: MixPlan; lost: number } {
  const input = { out, in: inn, haveAnalysis: true, earliestOutSec, outRate: 1, maxBars: 16 };
  const plan = planTransition({ ...input, sung: { out: outSung, in: inSung } });
  const lost = wordsLost({ ...plan, style: STYLES[plan.style] }, outSung, inSung);
  return { plan, before: planTransition(input), lost: lost.out + lost.in + lost.overlap };
}

describe('a mix that respects the words', () => {
  it('leaves alone a mix that loses nothing, and one nothing is known about', () => {
    const quiet = mix(analysis('a'), analysis('b'), spans([20, 190]), spans([40, 200]));
    expect(quiet.plan).toEqual(quiet.before);
    const unknown = mix(analysis('a'), analysis('b'), [], []);
    expect(unknown.plan).toEqual(unknown.before);
  });

  it('waits for the last line, still on the bar and on one tempo', () => {
    const { plan, before, lost } = mix(analysis('a'), analysis('b', { bpm: 118 }), spans([20, 215]), spans([60, 200]));
    expect(lost).toBeLessThanOrEqual(0.05);
    expect(plan.mixOutTrackTime).toBeGreaterThan(before.mixOutTrackTime);
    expect(STYLES[plan.style].beatMatched).toBe(true);
    expect(((plan.mixOutTrackTime - 0.5) / 2) % 1).toBeCloseTo(0, 6);
    expect(plan.rate).toBeCloseTo(120 / 118, 6);
    expect(plan.decision.substitute).toMatch(/for the words/);
  });

  it('brings the next song in before its first words, on a downbeat of its own', () => {
    const inn = analysis('b', { introEndSec: 48 });
    const { plan, before, lost } = mix(analysis('a'), inn, spans([20, 190]), spans([22, 200]));
    expect(before.mixInTrackTime).toBeGreaterThan(20);
    expect(lost).toBeLessThanOrEqual(0.05);
    expect(plan.mixInTrackTime).toBeLessThan(22);
    expect(((plan.mixInTrackTime - 0.5) / 2) % 1).toBeCloseTo(0, 6);
  });

  it('for two songs sung to the edge, the next one starts whole on the last word', () => {
    const { plan, lost } = mix(analysis('a'), analysis('b'), spans([20, 239]), spans([0, 200]));
    expect(plan.style).toBe('word-join');
    expect(plan.mixOutTrackTime).toBeCloseTo(239, 6);
    expect(plan.mixInTrackTime).toBe(0);
    expect(lost).toBeLessThanOrEqual(0.05);
  });

  it('never plans before the playhead, and stays inside the song', () => {
    for (const earliest of [0, 200, 225, 236]) {
      const { plan } = mix(analysis('a'), analysis('b', { bpm: 90 }), spans([20, 230]), spans([3, 200]), earliest);
      expect(plan.mixOutTrackTime).toBeGreaterThanOrEqual(earliest);
      expect(plan.mixOutTrackTime + plan.durationSec).toBeLessThanOrEqual(240.001);
    }
  });

  it('keeps every word of any pair that leaves room for them', () => {
    let seed = 7;
    const random = () => (seed = (seed * 16807) % 2147483647) / 2147483647;
    for (let i = 0; i < 300; i++) {
      const lastWord = 180 + random() * 55;
      const firstWord = 2 + random() * 40;
      const { lost, plan } = mix(
        analysis('a', { bpm: 80 + random() * 80, outroStartSec: 200 + random() * 35, tailGrid: random() < 0.2 ? null : undefined }),
        analysis(`b${i}`, { bpm: 80 + random() * 80, introEndSec: random() * 60 }),
        spans([20, lastWord - 12], [lastWord - 9, lastWord]),
        spans([firstWord, firstWord + 6], [firstWord + 8, 200]),
      );
      expect(lost, `${i}: ${plan.style} ${plan.decision.substitute}`).toBeLessThanOrEqual(0.05);
    }
  });
});

describe('where a song is sung', () => {
  const window = (startSec: number, ...levels: [sec: number, level: number][]): VocalWindow => ({
    startSec, fps: 10, curve: levels.flatMap(([sec, level]) => Array.from({ length: sec * 10 }, () => level)),
  });

  it('reads synced lines, with the answering voice, and guesses the end of a line that states none', () => {
    const lines = [line(10_000, 'one', { sungUntilMs: 12_000, background: line(12_000, 'ooh', { sungUntilMs: 14_000 }) }), line(20_000, 'two'), line(23_000, ''), line(40_000, 'three')];
    expect(lyricLines(lines).map(({ from, to }) => [from, to].map((t) => Math.round(t * 100) / 100))).toEqual([[9.85, 14.35], [11.85, 14.35], [19.85, 23.35], [39.85, 45.35]]);
    expect(lyricLines([line(0, 'plain'), line(0, 'words')])).toEqual([]);
  });

  it('joins the model’s runs over a breath and drops a blip', () => {
    expect(maskRuns([window(100, [2, 0.7], [0.5, 0.1], [2, 0.7], [5, 0.1], [0.3, 0.9], [2, 0.1])])).toEqual([{ from: 100, to: 104.5 }]);
  });

  it('finds lyrics timed for another cut, and trusts only the model for a music video', () => {
    const voice = window(0, [10, 0.1], [3, 0.8], [4, 0.1], [3, 0.8], [6, 0.1], [3, 0.8], [11, 0.1]);
    const early = [line(8_500, 'a', { sungUntilMs: 11_500 }), line(15_500, 'b', { sungUntilMs: 18_500 }), line(24_500, 'c', { sungUntilMs: 27_500 })];
    expect(lyricShift(lyricLines(early), [voice])).toBeCloseTo(1.5, 1);
    expect(sungSpans(analysis('a', { vocals: [voice], musicVideo: true }), early)).toHaveLength(3);
    expect(sungSpans(analysis('a', { vocals: [voice] }), early)[0]!.from).toBeCloseTo(8.35, 6);
  });
});

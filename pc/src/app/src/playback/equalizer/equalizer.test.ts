import { beforeEach, describe, expect, it, vi } from 'vitest';
import { fitBands, parseGraphicEq, parseIndex, searchHeadphones, type Point } from './autoEq';
import { BANDS_HZ, flatCurve, manualCurve, PRESETS, presetOf, responseDb, snapGain, toneCurve, type Curve } from './curve';
import { EqualizerFilters } from './filters';
import { correctedFor, readSettings, setEqualizer, useEqualizer } from './store';

const RATE = 48_000;

/** What the filters do to a tone at [hz], in decibels, once they have settled. */
function measuredDb(curve: Curve, hz: number, balance = 0): [left: number, right: number] {
  const filters = new EqualizerFilters(RATE);
  filters.set(curve, balance);
  const sums = [0, 0, 0];
  for (let block = 0; block < 400; block++) {
    const left = Float32Array.from({ length: 128 }, (_, i) => 0.1 * Math.sin((2 * Math.PI * hz * (block * 128 + i)) / RATE));
    const right = left.slice();
    const plain = left.slice();
    filters.process(left, right);
    if (block < 200) continue;
    [plain, left, right].forEach((samples, n) => samples.forEach((s) => (sums[n]! += s * s)));
  }
  return [10 * Math.log10(sums[1]! / sums[0]!), 10 * Math.log10(sums[2]! / sums[0]!)];
}

describe('equaliser curves', () => {
  it('takes back what a curve boosts, so nothing clips', () => {
    expect(flatCurve().preampDb).toBe(0);
    expect(manualCurve(PRESETS.BASS_CUT).preampDb).toBeCloseTo(0, 1);
    for (const curve of [manualCurve(PRESETS.LOUDNESS), manualCurve(BANDS_HZ.map(() => 12)), toneCurve(5, 5, true)]) {
      for (let hz = 20; hz < 20_000; hz *= 1.05) expect(responseDb(curve.gainsDb, curve.qs, hz) + curve.preampDb).toBeLessThan(0.1);
    }
  });

  it('names a preset by its bands and calls the rest custom', () => {
    expect(presetOf([...PRESETS.ROCK])).toBe('ROCK');
    expect(presetOf([1, 2, 3, 4, 5, 6, 7])).toBe('CUSTOM');
  });

  it('snaps a fader to half decibels, and to zero when close', () => {
    expect([0.4, 0.7, 5.26, 40].map(snapGain)).toEqual([0, 0.5, 5.5, 12]);
  });
});

describe('equaliser filters', () => {
  it('sound as the curve says', () => {
    for (const curve of [manualCurve(PRESETS.LOUDNESS), toneCurve(-4, 3, false), toneCurve(5, -5, true)]) {
      for (const hz of [60, 250, 1000, 4000]) {
        const wanted = responseDb(curve.gainsDb, curve.qs, hz) + curve.preampDb;
        expect(measuredDb(curve, hz)[0]).toBeCloseTo(wanted, 0);
      }
    }
  });

  it('leave a flat sound bit for bit as it came', () => {
    const filters = new EqualizerFilters(RATE);
    filters.set(flatCurve(), 0);
    const samples = Float32Array.from({ length: 128 }, (_, i) => Math.sin(i));
    const left = samples.slice();
    filters.process(left, samples.slice());
    expect(left).toEqual(samples);
  });

  it('quieten only the other side for the balance', () => {
    const [left, right] = measuredDb(flatCurve(), 1000, 0.5);
    expect(left).toBeCloseTo(-6.02, 1);
    expect(right).toBeCloseTo(0, 1);
  });

  it('glide to a new setting instead of jumping', () => {
    const filters = new EqualizerFilters(RATE);
    filters.set(manualCurve(BANDS_HZ.map(() => -12)), 0);
    const left = new Float32Array(128).fill(0.5);
    filters.process(left, left.slice());
    let jump = 0;
    for (let i = 1; i < left.length; i++) jump = Math.max(jump, Math.abs(left[i]! - left[i - 1]!));
    expect(left[0]).toBeGreaterThan(0.4);
    expect(jump).toBeLessThan(0.05);
  });
});

describe('headphone correction', () => {
  const index = parseIndex(
    [
      '# Index',
      '- [Sennheiser HD 600](./crinacle/GRAS%2043AG-7%20over-ear/Sennheiser%20HD%20600) by crinacle on GRAS 43AG-7',
      '- [Sennheiser HD 600](./oratory1990/over-ear/Sennheiser%20HD%20600) by oratory1990',
      '- [Beyerdynamic DT 990 (600 Ohm)](./rtings/over-ear/DT%20990) by Rtings',
      '- [Béyond Buds](./x/in-ear/Buds) by Someone',
    ].join('\n'),
  );

  it('reads AutoEq’s index', () => {
    expect(index).toHaveLength(4);
    expect(index[0]).toMatchObject({ path: 'crinacle/GRAS 43AG-7 over-ear/Sennheiser HD 600', measuredBy: 'crinacle · GRAS 43AG-7' });
  });

  it('finds every word, the best measured first, accents aside', () => {
    expect(searchHeadphones('hd 600', index).map((h) => h.measuredBy)).toEqual(['oratory1990', 'crinacle · GRAS 43AG-7']);
    expect(searchHeadphones('beyond', index)).toHaveLength(1);
    expect(searchHeadphones('  ', index)).toEqual([]);
  });

  it('fits a curve the seven bands can make', () => {
    const bands = [4, -2, 0, 3, -5, 2, -3];
    const { gainsDb, qs } = manualCurve(bands);
    const points = Array.from({ length: 120 }, (_, i): Point => {
      const hz = 20 * 1000 ** (i / 119);
      return [hz, responseDb(gainsDb, qs, hz) - 6];
    });
    const fitted = fitBands(points);
    // The highest shelf sits near the end of the range, where the digital filter bends.
    fitted.slice(0, 6).forEach((db, i) => expect(Math.abs(db - bands[i]!)).toBeLessThanOrEqual(1));
    expect(parseGraphicEq('GraphicEQ: 20 -9.9; 21 -10.0; nonsense')).toEqual([[20, -9.9], [21, -10]]);
  });
});

describe('equaliser settings', () => {
  beforeEach(() => vi.stubGlobal('localStorage', { getItem: () => null, setItem: () => {} }));

  it('read back only what makes sense', () => {
    const read = readSettings('{"enabled":true,"mode":"X","toneX":99,"bands":[50,"a"],"balance":null}');
    expect(read).toMatchObject({ enabled: true, mode: 'DYNAMIC', toneX: 5, balance: 0, bands: [12, 0, 0, 0, 0, 0, 0] });
    expect(readSettings('oops').enabled).toBe(false);
  });

  it('name the headphones until a band is moved', () => {
    const bands = [1, 2, 3, 4, 5, 6, 7];
    setEqualizer({ mode: 'MANUAL', bands, headphones: { name: 'HD 600', bands } });
    expect(correctedFor(useEqualizer.getState())).toBe('HD 600');
    setEqualizer({ bands: [0, 2, 3, 4, 5, 6, 7] });
    expect(correctedFor(useEqualizer.getState())).toBeNull();
  });
});

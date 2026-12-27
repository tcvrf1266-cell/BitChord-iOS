import { describe, expect, it } from 'vitest';
import { MAX_CURVE_BYTES, parseCurve, readCurveFile, type CurveFile } from './curveFile';

const near = (file: CurveFile | null, hz: number) =>
  file!.points.reduce((best, point) => (Math.abs(Math.log(point[0] / hz)) < Math.abs(Math.log(best[0] / hz)) ? point : best))[1];
const within = (value: number, expected: number, slack: number) => expect(Math.abs(value - expected), `${value}`).toBeLessThanOrEqual(slack);

describe('a headphone correction in a file', () => {
  it('reads AutoEq’s parametric file', () => {
    const file = parseCurve(
      ['Preamp: -6.1 dB', 'Filter 1: ON LSC Fc 105 Hz Gain -4.2 dB Q 0.70', 'Filter 2: ON PK Fc 143 Hz Gain -5.2 dB Q 1.10', 'Filter 3: ON PK Fc 2289 Hz Gain 6.1 dB Q 1.57'].join('\n'),
    );
    expect(file?.name).toBeNull();
    within(near(file, 20), -4.2, 0.3);
    within(near(file, 2_289), 6.1, 0.2);
    expect(near(file, 143)).toBeLessThan(-6);
    within(near(file, 20_000), 0, 0.3);
  });

  it('reads what other programs write differently', () => {
    const file = parseCurve(
      '\uFEFF# Name: Demo IEM\r\nFilter: ON PEQ Fc 3,2 kHz Gain 3,4 dB Q 2,5\r\nFilter 2: OFF PK Fc 500 Hz Gain 8 dB Q 2\r\nFilter 3: ON LP Fc 90 Hz\r\n',
    );
    expect(file?.name).toBe('Demo IEM');
    within(near(file, 3_200), 3.4, 0.1);
    within(near(file, 500), 0, 0.2);
  });

  it('reads a graphic line', () => {
    expect(parseCurve('GraphicEQ: 20 -9.9; 1000 0.5; 200 -3')?.points).toEqual([[20, -9.9], [200, -3], [1_000, 0.5]]);
  });

  it('reads a Poweramp preset', () => {
    const file = parseCurve(
      JSON.stringify([{ name: 'Harman', preamp: -4.5, bands: [{ type: 0, frequency: 12_000, q: 0.7, gain: 9 }, { type: 4, frequency: 90, q: 0.71, gain: 4 }, { type: 3, frequency: 1_500, q: 1.8, gain: -1.5 }] }]),
    );
    expect(file?.name).toBe('Harman');
    within(near(file, 20), 4, 0.3);
    within(near(file, 1_500), -1.5, 0.1);
    within(near(file, 12_000), 0, 0.1);
  });

  it('refuses a file without a curve', async () => {
    for (const text of [
      '', 'just words', '{ broken', '[]', '[null]', '{"bands":[]}', 'Preamp: -6 dB', 'Filter 1: ON PK Fc 100 Hz Gain 0 dB Q 1',
      'Filter 1: ON PK Fc nan Hz Gain inf dB Q 1', 'GraphicEQ: 20 0; 200 0', 'frequency,raw\n20,70.1\n',
    ]) {
      expect(parseCurve(text), text).toBeNull();
    }
    expect(await readCurveFile(new File([new Uint8Array(MAX_CURVE_BYTES + 1)], 'film.mkv'))).toBeNull();
  });

  it('reads a file saved as Unicode by Notepad', async () => {
    const text = '\uFEFFGraphicEQ: 20 -3; 1000 2';
    const bytes = new Uint8Array(new Uint16Array([...text].map((c) => c.charCodeAt(0))).buffer);
    expect((await readCurveFile(new File([bytes], 'eq.txt')))?.points).toEqual([[20, -3], [1_000, 2]]);
  });
});

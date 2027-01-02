import { describe, expect, it, vi } from 'vitest';

vi.hoisted(() => vi.stubGlobal('self', globalThis));
vi.mock('onnxruntime-web/wasm', () => ({ env: { wasm: {} } }));
vi.mock('onnxruntime-web/ort-wasm-simd-threaded.wasm?url', () => ({ default: '' }));

import { complexMask, forward, inverse } from './voice';

const PLANE = 2049 * 338;
const planes = () => ({ re: new Float32Array(PLANE), im: new Float32Array(PLANE) });
const tone = (hz: number, turn = 0, length = 44100) =>
  Float32Array.from({ length }, (_, i) => 0.4 * Math.sin((2 * Math.PI * hz * i) / 44100 + turn) + 0.1 * Math.sin(i * i));

describe("the high-quality voice's spectrum", () => {
  it('comes back as the song it was made from', () => {
    const song = tone(440, 0, 343_980);
    const spectrum = planes();
    forward(song, spectrum);
    const back = inverse(spectrum, song.length);
    let worst = 0;
    for (let i = 0; i < song.length; i++) worst = Math.max(worst, Math.abs(back[i]! - song[i]!));
    expect(worst).toBeLessThan(1e-4);
  });

  it('is scaled as the model was trained: a constant of 1 is 64 in the lowest bin', () => {
    const spectrum = planes();
    forward(new Float32Array(343_980).fill(1), spectrum);
    expect(spectrum.re[100]).toBeCloseTo(64, 3);
    expect(spectrum.re[338 + 100]).toBeCloseTo(0, 3);
  });

  it('says how much of each note is voice, and how far its phase is turned', () => {
    const song = tone(1000);
    const sides = [song, song];
    const all = complexMask(sides, sides);
    expect(all.frames).toBe(44);
    const at = (mask: Int8Array, channel: number, bin: number, frame: number) => {
      const cell = (channel * 2049 + bin) * 44 + frame;
      return [mask[cell], mask[2 * 2049 * 44 + cell]];
    };
    expect(at(all.values, 1, 93, 20)).toEqual([127, 0]);
    const none = complexMask(sides, [song.map(() => 0), song.map((v) => v / 2)]);
    expect(at(none.values, 0, 93, 20)).toEqual([0, 0]);
    expect(at(none.values, 1, 93, 20)).toEqual([64, 0]);
    // A quarter of a turn: all of it imaginary.
    const pure = (turn: number) => Float32Array.from({ length: 44100 }, (_, i) => Math.sin((2 * Math.PI * 1000 * i) / 44100 + turn));
    const quarter = complexMask([pure(0), pure(0)], [pure(Math.PI / 2), pure(0)]);
    expect(at(quarter.values, 0, 93, 20)).toEqual([0, 127]);
  });
});

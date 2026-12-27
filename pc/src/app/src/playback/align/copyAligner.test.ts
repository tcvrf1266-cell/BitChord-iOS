import { describe, expect, it } from 'vitest';
import { alignCopies } from './copyAligner';

const RATE = 12_000;

/** Music enough: notes of different lengths and pitches, never the same bar twice. */
function song(sec: number, seed = 1): Float32Array {
  const out = new Float32Array(sec * RATE);
  let state = seed;
  const random = () => ((state = (state * 16807) % 2147483647) / 2147483647);
  for (let at = 0; at < out.length; ) {
    const length = Math.round((0.1 + 0.3 * random()) * RATE);
    const [pitch, loud] = [150 + 900 * random(), 0.2 + 0.6 * random()];
    for (let i = 0; i < length && at + i < out.length; i++) out[at + i] = loud * Math.exp((-6 * i) / length) * Math.sin((2 * Math.PI * pitch * i) / RATE);
    at += length;
  }
  return out;
}
/** Another encoding: quieter, a little noise. */
const recoded = (take: Float32Array) => take.map((x, i) => 0.6 * x + 0.01 * Math.sin(i * i));
const heard = (all: Float32Array, fromSec: number) => all.slice(Math.round(fromSec * RATE), Math.round((fromSec + 8) * RATE));

describe('lining up two copies of a song', () => {
  const all = song(16);

  it.each([0, 0.029, -0.12, 1.75, -2.9])('finds the same music %s s later in the other copy', async (shift) => {
    const found = await alignCopies(heard(all, 4), recoded(heard(all, 4 - shift)), RATE);
    expect(found!.lag / RATE).toBeCloseTo(shift, 3);
    expect(found!.confidence).toBeGreaterThan(0.95);
  });

  it('gives no answer for another recording, for silence or for a copy too far along', async () => {
    expect(await alignCopies(heard(all, 4), heard(song(16, 7), 4), RATE)).toBeNull();
    expect(await alignCopies(heard(all, 4), new Float32Array(8 * RATE), RATE)).toBeNull();
    expect(await alignCopies(heard(all, 0), heard(all, 6), RATE)).toBeNull();
  });

  it('gives no answer when the same bar comes again and again', async () => {
    const bar = song(1);
    const loop = Float32Array.from({ length: 16 * RATE }, (_, i) => bar[i % bar.length]!);
    expect(await alignCopies(heard(loop, 4), recoded(heard(loop, 4.3)), RATE)).toBeNull();
  });
});

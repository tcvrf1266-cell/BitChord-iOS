import { describe, expect, it, vi } from 'vitest';

vi.hoisted(() => vi.stubGlobal('self', globalThis));
vi.mock('onnxruntime-web/jspi', () => ({ env: { wasm: {} } }));
vi.mock('onnxruntime-web/ort-wasm-simd-threaded.jspi.wasm?url', () => ({ default: '' }));
vi.mock('onnxruntime-web/wasm', () => ({ env: { wasm: {} } }));
vi.mock('onnxruntime-web/ort-wasm-simd-threaded.wasm?url', () => ({ default: '' }));

import { MODEL_RATE, PLANS, TOP_SAMPLES } from './masks';
import { sides, spectra } from './topVoice';

const BINS = 1025;
const FRAMES = 801;

const tone = (hz: number, count: number, level = 0.5) => Float32Array.from({ length: count }, (_, i) => level * Math.sin((2 * Math.PI * hz * i) / MODEL_RATE));

describe("the graphics card model's two ends", () => {
  it('give back both sides as they were', () => {
    const left = tone(440, TOP_SAMPLES);
    const right = tone(3000, TOP_SAMPLES, 0.2);
    const back = sides(spectra(left, right), TOP_SAMPLES);
    let worst = 0;
    for (let i = 0; i < TOP_SAMPLES; i++) worst = Math.max(worst, Math.abs(back[0][i]! - left[i]!), Math.abs(back[1][i]! - right[i]!));
    expect(worst).toBeLessThan(1e-5);
  });

  it('hand it each side on its own, bins by frames, unscaled', () => {
    const planes = spectra(tone(40 * (MODEL_RATE / 2048), TOP_SAMPLES), new Float32Array(TOP_SAMPLES));
    expect(planes.length).toBe(4 * BINS * FRAMES);
    const at = (plane: number, bin: number) => planes[(plane * BINS + bin) * FRAMES + 400]!;
    // A sine of 0.5 under a Hann window of 2048: 0.5 · 2048 / 4.
    expect(Math.hypot(at(0, 40), at(1, 40))).toBeCloseTo(256, 1);
    expect(Math.hypot(at(0, 90), at(1, 90))).toBeLessThan(0.01);
    expect(Math.hypot(at(2, 40), at(3, 40))).toBeLessThan(0.01);
  });

  it('take the end of a song, shorter than a window', () => {
    const left = tone(440, 30_000);
    const [back] = sides(spectra(left, left), left.length);
    expect(back.length).toBe(30_000);
    expect(Math.max(...back.map((v, i) => Math.abs(v - left[i]!)).subarray(0, 28_000))).toBeLessThan(1e-4);
  });

  it('leave no gap between one window and the next', () => {
    const { stepSec, edgeSec, samples } = PLANS.top;
    expect(stepSec + 2 * edgeSec).toBe(samples / MODEL_RATE);
  });
});

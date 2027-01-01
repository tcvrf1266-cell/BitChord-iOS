/**
 * BitChord: the iPhone's "High-quality voice" on the computer: SCNet (MIT, github.com/starrytong/SCNet;
 * the 8-bit ONNX build of the Android release), which Settings downloads. On MUSDB18's test songs the
 * voice comes out about 3.5 dB cleaner than with the built-in model (HighQualityVoice.swift).
 *
 * The iPhone plays the voice the model answers with. Here the song playing may be an add-on's copy, a
 * few milliseconds from the one separated, and a voice taken away that much late doesn't cancel. So
 * the answer becomes what Karaoke's cut already plays: a mask, but a complex one, which keeps the
 * model's own phase (10.0 dB against the voice's 10.1; a plain mask of the same answer, 8.7).
 */
import * as ort from 'onnxruntime-web/wasm';
import { fft, hann, openModel, reflectPad } from '@/playback/automix/analysis/models';
import { HIGH_SAMPLES } from './masks';

export const HIGH_MODEL = 'stems_scnet_q8.onnx';
const SIZE = 4096;
const HOP = 1024;
const BINS = SIZE / 2 + 1;
/** The model's frames: its samples plus zeros up to a whole number of hops. */
const FRAMES = 338;
const PLANE = BINS * FRAMES;
const PADDED = (FRAMES - 1) * HOP;
/** It answers with drums, bass, other and vocals; each left then right, real then imaginary. */
const VOCALS = 3;

/** A spectrum of the model's: [bin][frame], no window function, scaled by 1/√4096. */
interface Planes {
  re: Float32Array;
  im: Float32Array;
}

/** One channel (at most HIGH_SAMPLES, zeros after) as the model takes it. */
export function forward(samples: Float32Array, { re: outRe, im: outIm }: Planes) {
  const whole = new Float32Array(PADDED);
  whole.set(samples.subarray(0, HIGH_SAMPLES));
  const padded = reflectPad(whole, SIZE / 2);
  const re = new Float64Array(SIZE);
  const im = new Float64Array(SIZE);
  for (let f = 0; f < FRAMES; f++) {
    for (let i = 0; i < SIZE; i++) re[i] = padded[f * HOP + i]! / 64;
    im.fill(0);
    fft(re, im);
    for (let b = 0; b < BINS; b++) {
      outRe[b * FRAMES + f] = re[b]!;
      outIm[b * FRAMES + f] = im[b]!;
    }
  }
}

/** The first `count` samples a channel's planes stand for. */
export function inverse({ re: inRe, im: inIm }: Planes, count: number): Float32Array {
  const sum = new Float64Array(PADDED + SIZE);
  const re = new Float64Array(SIZE);
  const im = new Float64Array(SIZE);
  for (let f = 0; f < FRAMES; f++) {
    // The forward transform of the conjugate is the conjugate of the inverse, SIZE times over.
    for (let b = 0; b < BINS; b++) {
      re[b] = inRe[b * FRAMES + f]!;
      im[b] = b === 0 || b === SIZE / 2 ? 0 : -inIm[b * FRAMES + f]!;
      if (b > 0 && b < SIZE / 2) {
        re[SIZE - b] = re[b]!;
        im[SIZE - b] = -im[b]!;
      }
    }
    fft(re, im);
    for (let i = 0; i < SIZE; i++) sum[f * HOP + i]! += re[i]! / 64;
  }
  // How many frames cover a sample: four, but for the ends.
  return Float32Array.from({ length: count }, (_, i) => {
    const at = i + SIZE / 2;
    const covering = Math.min(FRAMES - 1, Math.floor(at / HOP)) - Math.max(0, Math.ceil((at - SIZE + 1) / HOP)) + 1;
    return sum[at]! / covering;
  });
}

/**
 * The voice as a share of the song, bin for bin and with its phase: [real, imaginary][channel][bin][frame],
 * 127 for the whole of it, on the frames the cut uses (FFT points every HOP, Hann).
 */
export function complexMask(song: Float32Array[], voice: Float32Array[]): { values: Int8Array; frames: number } {
  const frames = Math.floor(song[0]!.length / HOP) + 1;
  const values = new Int8Array(2 * 2 * BINS * frames);
  const window = hann(SIZE);
  const re = new Float64Array(SIZE);
  const im = new Float64Array(SIZE);
  for (let c = 0; c < 2; c++) {
    const mix = reflectPad(song[c]!, SIZE / 2);
    const sung = reflectPad(voice[c]!, SIZE / 2);
    for (let f = 0; f < frames; f++) {
      // Both are real, so one transform does for the two.
      for (let i = 0; i < SIZE; i++) {
        re[i] = mix[f * HOP + i]! * window[i]!;
        im[i] = sung[f * HOP + i]! * window[i]!;
      }
      fft(re, im);
      for (let b = 0; b < BINS; b++) {
        const o = (SIZE - b) % SIZE;
        const mixRe = (re[b]! + re[o]!) / 2;
        const mixIm = (im[b]! - im[o]!) / 2;
        const sungRe = (im[b]! + im[o]!) / 2;
        const sungIm = (re[o]! - re[b]!) / 2;
        const power = mixRe * mixRe + mixIm * mixIm;
        if (power < 1e-10) continue;
        let shareRe = (sungRe * mixRe + sungIm * mixIm) / power;
        let shareIm = (sungIm * mixRe - sungRe * mixIm) / power;
        const size = Math.hypot(shareRe, shareIm);
        if (size > 1) {
          shareRe /= size;
          shareIm /= size;
        }
        const at = (c * BINS + b) * frames + f;
        values[at] = Math.round(shareRe * 127);
        values[2 * BINS * frames + at] = Math.round(shareIm * 127);
      }
    }
  }
  return { values, frames };
}

let opened: Promise<ort.InferenceSession | null> | null = null;

/** The mask of one window of song (at most HIGH_SAMPLES a side, at 44.1 kHz); null when the model can't run. */
export async function highQualityMask(left: Float32Array, right: Float32Array): Promise<{ values: Int8Array; frames: number } | null> {
  const count = left.length;
  if (count <= SIZE || count !== right.length || count > HIGH_SAMPLES) return null;
  opened ??= openModel(HIGH_MODEL);
  const session = await opened;
  if (!session) return null;

  // Scaled by the mean and the deviation of the middle of the stereo image.
  let sum = 0;
  let squares = 0;
  for (let i = 0; i < count; i++) {
    const centre = (left[i]! + right[i]!) / 2;
    sum += centre;
    squares += centre * centre;
  }
  const mean = sum / count;
  const deviation = Math.sqrt(Math.max(0, squares / count - mean * mean));
  // Silence: no voice, and nothing to scale by.
  if (deviation < 1e-5) {
    const frames = Math.floor(count / HOP) + 1;
    return { values: new Int8Array(2 * 2 * BINS * frames), frames };
  }
  const input = new Float32Array(4 * PLANE);
  const planes = (all: Float32Array, from: number): Planes => ({
    re: all.subarray(from, from + PLANE),
    im: all.subarray(from + PLANE, from + 2 * PLANE),
  });
  [left, right].forEach((side, c) => forward(side.map((v) => (v - mean) / deviation), planes(input, 2 * c * PLANE)));
  const out = await session.run({ [session.inputNames[0]!]: new ort.Tensor('float32', input, [1, 4, BINS, FRAMES]) });
  const answer = out[session.outputNames[0]!]!.data as Float32Array;
  if (answer.length !== 16 * PLANE) return null;
  const voice = [0, 1].map((c) => inverse(planes(answer, (VOCALS * 4 + 2 * c) * PLANE), count).map((v) => v * deviation));
  return complexMask([left, right], voice);
}

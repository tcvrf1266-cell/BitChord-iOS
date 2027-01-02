/**
 * BitChord: Karaoke's best voice, on the graphics card: Kimberley Jensen's Mel-Band RoFormer (MIT,
 * huggingface.co/KimberleyJSN/melbandroformer), in audiojs' ONNX build made for WebGPU, which Settings
 * downloads. On MUSDB18's test songs the voice comes out about 2.5 dB cleaner than SCNet's (voice.ts).
 *
 * It runs on ONNX Runtime's other build, the one that knows WebGPU, in a worker of its own: a card
 * that gives up takes nothing else down, and ending the worker gives back all of its memory.
 */
import * as ort from 'onnxruntime-web/jspi';
import ortWasmUrl from 'onnxruntime-web/ort-wasm-simd-threaded.jspi.wasm?url';
import { fft, hann, reflectPad } from '@/playback/automix/analysis/models';
import { TOP_SAMPLES } from './masks';
import { complexMask } from './voice';

ort.env.wasm.wasmPaths = { wasm: ortWasmUrl };
// The card does the work; the processor's cores stay with the model that plays meanwhile.
ort.env.wasm.numThreads = 1;

export const TOP_MODEL = 'vocals_kim_fp16.onnx';
const SIZE = 2048;
const HOP = 441;
const BINS = SIZE / 2 + 1;
const FRAMES = TOP_SAMPLES / HOP + 1;
const PLANE = BINS * FRAMES;
/** The model's own window, and squared over the frames that cover a sample. */
const WINDOW = hann(SIZE);

/** Two sides (zeros after their end) as the model takes them: [left re, left im, right re, right im][bin][frame]. */
export function spectra(left: Float32Array, right: Float32Array): Float32Array {
  const [l, r] = [left, right].map((side) => {
    const whole = new Float32Array(TOP_SAMPLES);
    whole.set(side.subarray(0, TOP_SAMPLES));
    return reflectPad(whole, SIZE / 2);
  }) as [Float32Array, Float32Array];
  const out = new Float32Array(4 * PLANE);
  const re = new Float64Array(SIZE);
  const im = new Float64Array(SIZE);
  for (let f = 0; f < FRAMES; f++) {
    // Both sides are real, so one transform does for the two.
    for (let i = 0; i < SIZE; i++) {
      re[i] = l[f * HOP + i]! * WINDOW[i]!;
      im[i] = r[f * HOP + i]! * WINDOW[i]!;
    }
    fft(re, im);
    for (let b = 0; b < BINS; b++) {
      const o = (SIZE - b) % SIZE;
      const at = b * FRAMES + f;
      out[at] = (re[b]! + re[o]!) / 2;
      out[PLANE + at] = (im[b]! - im[o]!) / 2;
      out[2 * PLANE + at] = (im[b]! + im[o]!) / 2;
      out[3 * PLANE + at] = (re[o]! - re[b]!) / 2;
    }
  }
  return out;
}

/** The first `count` samples of the two sides those planes stand for. */
export function sides(planes: Float32Array, count: number): [Float32Array, Float32Array] {
  const length = TOP_SAMPLES + SIZE;
  const left = new Float64Array(length);
  const right = new Float64Array(length);
  const weight = new Float64Array(length);
  const re = new Float64Array(SIZE);
  const im = new Float64Array(SIZE);
  for (let f = 0; f < FRAMES; f++) {
    // left + i·right, conjugated: the forward transform then undoes it, SIZE times over.
    for (let b = 0; b < BINS; b++) {
      const at = b * FRAMES + f;
      const edge = b === 0 || b === SIZE / 2;
      const lRe = planes[at]!;
      const lIm = edge ? 0 : planes[PLANE + at]!;
      const rRe = planes[2 * PLANE + at]!;
      const rIm = edge ? 0 : planes[3 * PLANE + at]!;
      re[b] = lRe - rIm;
      im[b] = -(lIm + rRe);
      if (!edge) {
        re[SIZE - b] = lRe + rIm;
        im[SIZE - b] = lIm - rRe;
      }
    }
    fft(re, im);
    for (let i = 0; i < SIZE; i++) {
      const at = f * HOP + i;
      left[at]! += (re[i]! / SIZE) * WINDOW[i]!;
      right[at]! -= (im[i]! / SIZE) * WINDOW[i]!;
      weight[at]! += WINDOW[i]! * WINDOW[i]!;
    }
  }
  const side = (sum: Float64Array) =>
    Float32Array.from({ length: count }, (_, i) => sum[i + SIZE / 2]! / Math.max(weight[i + SIZE / 2]!, 1e-8));
  return [side(left), side(right)];
}

/** What the separation says of the card it runs on. */
export interface Card {
  session: ort.InferenceSession;
  /** For the log: its maker and family. */
  name: string;
}

/**
 * Opens the model at `url` on the graphics card; `lost` hears about a card that goes away later, or
 * runs out of memory. `imitation`: for tests, on the processor too, minutes a window.
 */
export async function openCard(url: string, lost: (why: string) => void, imitation = false): Promise<Card> {
  const adapter = await navigator.gpu?.requestAdapter({ powerPreference: 'high-performance' });
  if (!adapter) throw new Error('no graphics card to run it on');
  const { info } = adapter;
  const name = [info.vendor, info.architecture, info.description].filter(Boolean).join(' ') || 'unnamed card';
  if (info.isFallbackAdapter && !imitation) throw new Error('no graphics card, only its imitation on the processor');
  // All the card allows: ONNX Runtime fits its programs and its buffers to these.
  const requiredLimits = Object.fromEntries(
    (
      [
        'maxBufferSize',
        'maxStorageBufferBindingSize',
        'maxComputeInvocationsPerWorkgroup',
        'maxComputeWorkgroupSizeX',
        'maxComputeWorkgroupSizeY',
        'maxComputeWorkgroupSizeZ',
        'maxComputeWorkgroupStorageSize',
        'maxStorageBuffersPerShaderStage',
      ] as const
    ).map((limit) => [limit, adapter.limits[limit]]),
  );
  const device = await adapter.requestDevice({
    requiredFeatures: (['shader-f16', 'subgroups'] as GPUFeatureName[]).filter((f) => adapter.features.has(f)),
    requiredLimits,
  });
  void device.lost.then((why) => lost(`the graphics card was lost: ${why.message || why.reason}`));
  // Out of memory, above all: the answers after it would be wrong, not missing.
  device.addEventListener('uncapturederror', ({ error }) => lost(`the graphics card: ${error.message.slice(0, 200)}`));
  const session = await ort.InferenceSession.create(url, { executionProviders: [{ name: 'webgpu', device }], graphOptimizationLevel: 'all' });
  return { session, name };
}

/** The voice of one window of song (at most TOP_SAMPLES a side, at 44.1 kHz). */
export async function topVoice({ session }: Card, left: Float32Array, right: Float32Array): Promise<[Float32Array, Float32Array]> {
  const input = new ort.Tensor('float32', spectra(left, right), [1, 4, BINS, FRAMES]);
  const out = (await session.run({ [session.inputNames[0]!]: input }))[session.outputNames[0]!]!;
  const answer = (await out.getData()) as Float32Array;
  out.dispose();
  if (answer.length !== 4 * PLANE) throw new Error(`an answer of ${answer.length} numbers`);
  const voice = sides(answer, left.length);
  // A card that failed without saying so: a model's silence is never perfectly silent.
  if (!voice.every((side) => side.every(Number.isFinite)) || !answer.some((v) => v !== 0)) throw new Error('an empty answer');
  return voice;
}

/** Its mask, as Karaoke's cut plays it (voice.ts). */
export async function topMask(card: Card, left: Float32Array, right: Float32Array) {
  const silent = [left, right].every((side) => side.every((v) => Math.abs(v) < 1e-5));
  return complexMask([left, right], silent ? [left, right].map((side) => new Float32Array(side.length)) : await topVoice(card, left, right));
}

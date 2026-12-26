/**
 * The equaliser's filters: the iPhone's EqualizerProcessor (AudioDSP) line for line, ten
 * state-variable sections whose gains glide to a new setting so a slider never clicks.
 * Web Audio's own BiquadFilterNode is not used because its shelves ignore Q, which the
 * tone pad's Broad and Focused turn on. No imports beyond curve.ts, for the worklet.
 */
import { flatCurve, SLOTS, type Curve } from './curve';

/** Frames between coefficient updates, about 1.5 ms. */
const GLIDE_FRAMES = 64;
/** The share of the way covered at each: about an 18 ms time constant. */
const GLIDE_RATE = 0.08;
const SETTLED_DB = 0.01;
const SETTLED_BALANCE = 0.0005;
const DENORMAL_FLOOR = 1e-12;

export class EqualizerFilters {
  private readonly count = SLOTS.length;
  private readonly gains = new Float64Array(SLOTS.length);
  private readonly qs = new Float64Array(SLOTS.length);
  private readonly a1 = new Float64Array(SLOTS.length);
  private readonly a2 = new Float64Array(SLOTS.length);
  private readonly a3 = new Float64Array(SLOTS.length);
  private readonly mixInput = new Float64Array(SLOTS.length);
  private readonly mixBand = new Float64Array(SLOTS.length);
  private readonly mixLow = new Float64Array(SLOTS.length);
  private readonly active = new Int32Array(SLOTS.length);
  private readonly running = new Uint8Array(SLOTS.length);
  /** Two integrators per section and channel. */
  private readonly state = new Float64Array(SLOTS.length * 4);
  private preampDb = 0;
  private balance = 0;
  private target: Curve = flatCurve();
  private targetBalance = 0;

  constructor(private readonly sampleRate: number) {
    this.qs.set(this.target.qs);
  }

  set(curve: Curve, balance: number) {
    this.target = curve;
    this.targetBalance = Math.min(1, Math.max(-1, balance || 0));
  }

  /** Filters [left] and [right] in place. */
  process(left: Float32Array, right: Float32Array) {
    if (this.settledFlat()) return;
    for (let from = 0; from < left.length; from += GLIDE_FRAMES) {
      const to = Math.min(left.length, from + GLIDE_FRAMES);
      this.glide();
      const active = this.prepare();
      const preamp = 10 ** (this.preampDb / 20);
      this.run(left, from, to, 0, active, preamp * Math.min(1, 1 - this.balance));
      this.run(right, from, to, this.count * 2, active, preamp * Math.min(1, 1 + this.balance));
    }
  }

  private run(samples: Float32Array, from: number, to: number, base: number, active: number, gain: number) {
    const { state, a1, a2, a3, mixInput, mixBand, mixLow } = this;
    for (let i = from; i < to; i++) {
      let sample = samples[i]!;
      for (let n = 0; n < active; n++) {
        const slot = this.active[n]!;
        const at = base + slot * 2;
        const ic1 = state[at]!;
        const ic2 = state[at + 1]!;
        const v3 = sample - ic2;
        const v1 = a1[slot]! * ic1 + a2[slot]! * v3;
        const v2 = ic2 + a2[slot]! * ic1 + a3[slot]! * v3;
        state[at] = 2 * v1 - ic1;
        state[at + 1] = 2 * v2 - ic2;
        sample = mixInput[slot]! * sample + mixBand[slot]! * v1 + mixLow[slot]! * v2;
      }
      samples[i] = sample * gain;
    }
    // A filter fading out would otherwise end in denormal arithmetic, many times slower.
    for (let at = base; at < base + this.count * 2; at++) if (Math.abs(state[at]!) < DENORMAL_FLOOR) state[at] = 0;
  }

  private settledFlat(): boolean {
    const flat = (db: number) => Math.abs(db) < SETTLED_DB;
    return (
      flat(this.target.preampDb) &&
      flat(this.preampDb) &&
      Math.abs(this.targetBalance) < SETTLED_BALANCE &&
      Math.abs(this.balance) < SETTLED_BALANCE &&
      this.target.gainsDb.every(flat) &&
      this.gains.every(flat)
    );
  }

  private glide() {
    for (let i = 0; i < this.count; i++) {
      this.gains[i]! += (this.target.gainsDb[i]! - this.gains[i]!) * GLIDE_RATE;
      this.qs[i]! *= (this.target.qs[i]! / this.qs[i]!) ** GLIDE_RATE;
    }
    this.preampDb += (this.target.preampDb - this.preampDb) * GLIDE_RATE;
    this.balance += (this.targetBalance - this.balance) * GLIDE_RATE;
  }

  /** Works out the sections that do something; the rest are left out of the loop. */
  private prepare(): number {
    let active = 0;
    for (let i = 0; i < this.count; i++) {
      if (Math.abs(this.gains[i]!) >= SETTLED_DB) {
        this.coefficients(i);
        this.active[active++] = i;
        this.running[i] = 1;
      } else if (this.running[i]) {
        const second = this.count * 2;
        this.state.fill(0, i * 2, i * 2 + 2);
        this.state.fill(0, second + i * 2, second + i * 2 + 2);
        this.running[i] = 0;
      }
    }
    return active;
  }

  private coefficients(i: number) {
    const slot = SLOTS[i]!;
    const a = 10 ** (this.gains[i]! / 40);
    const q = this.qs[i]!;
    const base = Math.tan((Math.PI * Math.min(slot.hz, this.sampleRate * 0.45)) / this.sampleRate);
    let g = base;
    let k = 1 / q;
    this.mixInput[i] = 1;
    if (slot.kind === 'bell') {
      k = 1 / (q * a);
      this.mixBand[i] = k * (a * a - 1);
      this.mixLow[i] = 0;
    } else if (slot.kind === 'lowShelf') {
      g = base / Math.sqrt(a);
      this.mixBand[i] = k * (a - 1);
      this.mixLow[i] = a * a - 1;
    } else {
      g = base * Math.sqrt(a);
      this.mixInput[i] = a * a;
      this.mixBand[i] = k * (1 - a) * a;
      this.mixLow[i] = 1 - a * a;
    }
    const d = 1 / (1 + g * (g + k));
    this.a1[i] = d;
    this.a2[i] = g * d;
    this.a3[i] = g * g * d;
  }
}

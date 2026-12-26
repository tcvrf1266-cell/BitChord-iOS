/**
 * How fast an add-on's audio has really been arriving, told to the page, which decides what
 * quality the connection carries (app/src/playback/adaptiveQuality.ts).
 *
 * Only the time spent waiting for bytes counts: the player reads a song no faster than it needs
 * it, and that pause says nothing about the connection. YouTube's own servers never pass through
 * here, and they pace what they send on purpose, so they are left out as on the iPhone.
 */
export interface SpeedSample {
  kbps: number;
  /** When it was taken, in ms. */
  at: number;
}

/** Smaller pieces are mostly the connection's ramp-up, not its speed. */
export const MIN_SAMPLE_BYTES = 256 * 1024;
/** A long song says something every so often, without waiting for its end. */
export const SAMPLE_BYTES = 2 * 1024 * 1024;
/** Anything quicker is timed too coarsely, and is fast enough for everything anyway. */
const MIN_SAMPLE_MS = 50;

let tell: (sample: SpeedSample) => void = () => {};

export function onSpeedSample(listener: (sample: SpeedSample) => void): void {
  tell = listener;
}

/** Adds up one response's reads. */
export class SpeedMeter {
  private bytes = 0;
  private waitedMs = 0;

  constructor(private readonly now: () => number = () => performance.now()) {}

  async read<T extends { value?: Uint8Array }>(next: () => Promise<T>): Promise<T> {
    const from = this.now();
    const result = await next();
    this.waitedMs += this.now() - from;
    this.bytes += result.value?.byteLength ?? 0;
    if (this.bytes >= SAMPLE_BYTES) this.done();
    return result;
  }

  /** The end of the response, or of a stretch of it. */
  done(): void {
    if (this.bytes >= MIN_SAMPLE_BYTES) tell({ kbps: (this.bytes * 8) / Math.max(this.waitedMs, MIN_SAMPLE_MS), at: Date.now() });
    this.bytes = 0;
    this.waitedMs = 0;
  }
}

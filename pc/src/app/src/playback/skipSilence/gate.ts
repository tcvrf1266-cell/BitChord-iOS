/**
 * Hears where a song falls silent and where it sounds again. The levels are the iPhone's: below
 * 1024 on the 16-bit scale is silence, and only a second of it is a gap, which leaves a song its
 * breaths and rests.
 */
export const SILENT_BELOW = 1024.5 / 32768;
export const GAP_SEC = 1;
/** Silence shorter than this isn't worth a message. */
const HUSH_SEC = 0.1;

/** `hush` a silence began, `gap` it has lasted long enough to skip, `sound` it is over. */
export type GateEvent = 'hush' | 'gap' | 'sound';

export class SilenceGate {
  private silent = 0;

  constructor(private readonly rate: number) {}

  /** Starts counting afresh: what was silent before was no part of the song. */
  reset(): void {
    this.silent = 0;
  }

  /** One block of sound; what it changes, if anything. */
  hear(channels: Float32Array[], frames: number): GateEvent | null {
    const before = this.silent;
    if (channels.some((samples) => samples.some((sample) => sample > SILENT_BELOW || sample < -SILENT_BELOW))) {
      this.silent = 0;
      return before >= HUSH_SEC * this.rate ? 'sound' : null;
    }
    this.silent += frames;
    const passed = (sec: number) => before < sec * this.rate && this.silent >= sec * this.rate;
    return passed(GAP_SEC) ? 'gap' : passed(HUSH_SEC) ? 'hush' : null;
  }
}

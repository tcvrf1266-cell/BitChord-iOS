/** Lines a deck playing in silence up with the one in front, by ear: see copyAligner.ts. */
import { alignCopies } from './copyAligner';
import type { TapMessage } from './tap.worklet';
import workletUrl from './tap.worklet.ts?worker&url';

/** As tap.worklet.ts averages them; its own module can't be loaded outside a worklet. */
const STEP = 4;
const LISTEN_SEC = 8;
/** How often the two clocks are read while listening. */
const READ_EVERY_MS = 50;
/** Close enough: under this a crossover is heard as one sound. */
const CLOSE_SEC = 0.006;
/** Past this the silent deck jumps; under it, it runs a little faster or slower until it is there. */
const JUMP_SEC = 0.25;
const MAX_NUDGE = 0.12;
const SETTLE_MS = 6_000;

export interface HeardDeck {
  audio: HTMLAudioElement;
  /** The deck's sound, before anything is done to it. */
  source: AudioNode;
}

export interface CopyOffset {
  /** Seconds: the back copy's time = the front's + this. */
  sec: number;
  confidence: number;
}

const sleep = (ms: number) => new Promise<void>((resolve) => setTimeout(resolve, ms));
const median = (values: number[]) => values.sort((a, b) => a - b)[values.length >> 1] ?? 0;

/**
 * How far apart the two copies are, both decks playing at the same speed, the back one unheard.
 * Null when it can't be told with certainty; [stop] ends it early, with null.
 */
export async function measureOffset(ctx: AudioContext, front: HeardDeck, back: HeardDeck, stop: () => boolean): Promise<CopyOffset | null> {
  await ctx.audioWorklet.addModule(workletUrl);
  if (stop()) return null;
  const rate = ctx.sampleRate / STEP;
  const wanted = Math.round(LISTEN_SEC * rate);
  const takes = [new Float32Array(wanted), new Float32Array(wanted)] as const;
  let heard = 0;
  const tap = new AudioWorkletNode(ctx, 'copy-tap', { numberOfInputs: 2, numberOfOutputs: 0 });
  tap.port.onmessage = ({ data }: MessageEvent<TapMessage>) => {
    if (heard >= wanted) return;
    data.forEach((batch, n) => takes[n]!.set(batch.subarray(0, wanted - heard), heard));
    heard += data[0].length;
  };
  // Each element's clock moves in steps of its own: the middle of many readings is where it really is.
  const apart: number[] = [];
  front.source.connect(tap, 0, 0);
  back.source.connect(tap, 0, 1);
  try {
    const until = performance.now() + (LISTEN_SEC + 4) * 1_000;
    while (heard < wanted) {
      if (stop() || front.audio.paused || back.audio.paused || performance.now() > until) return null;
      apart.push(back.audio.currentTime - front.audio.currentTime);
      await sleep(READ_EVERY_MS);
    }
  } finally {
    front.source.disconnect(tap);
    back.source.disconnect(tap);
    tap.port.close();
  }
  // One of them stood still or jumped while it was heard: the readings don't speak of one distance.
  const middle = median(apart);
  if (apart.filter((value) => Math.abs(value - middle) > 0.04).length > apart.length / 10) return null;
  const found = await alignCopies(takes[0], takes[1], rate);
  return found && { sec: middle + found.lag / rate, confidence: found.confidence };
}

/** Brings the unheard back deck to the front one's time + [offsetSec]; says how far off it stayed (null: it never got close). */
export async function bringTogether(front: HTMLAudioElement, back: HTMLAudioElement, offsetSec: number, stop: () => boolean): Promise<number | null> {
  const speed = front.playbackRate;
  const until = performance.now() + SETTLE_MS;
  try {
    while (performance.now() < until && !stop() && !front.paused) {
      const readings: number[] = [];
      for (let i = 0; i < 7; i++) {
        readings.push(back.currentTime - front.currentTime - offsetSec);
        await sleep(20);
      }
      const off = median(readings);
      if (Math.abs(off) <= CLOSE_SEC && back.playbackRate === speed) return off;
      if (Math.abs(off) > JUMP_SEC && !back.seeking) {
        // It takes a moment to start again, during which the other plays on.
        back.currentTime = Math.max(0, front.currentTime + offsetSec + 0.05);
        await sleep(400);
      } else if (Math.abs(off) <= CLOSE_SEC) back.playbackRate = speed;
      else back.playbackRate = speed * (1 - Math.max(-MAX_NUDGE, Math.min(MAX_NUDGE, off * 2)));
    }
    return null;
  } finally {
    back.playbackRate = speed;
  }
}

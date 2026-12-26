import { create } from 'zustand';
import { desktop } from '@/desktop';
import type { QualityStep as Step } from '@/playback/quality';
import { trackLog } from '@/playback/trackLog';
import { usePreferences } from '@/state/preferences';

/**
 * "Adapt to the connection", the iPhone's (AdaptiveQuality.swift and ConnectionSpeed.swift): the
 * highest quality the connection carries, measured on what the add-ons send. It only ever lowers
 * what was chosen, for the songs that start while the connection is slow, and lets it go again.
 */
const ORDER: readonly Step[] = ['LOW', 'MEDIUM', 'HIGH', 'LOSSLESS'];

/** The least speed (kbps) each step needs, about three times what its songs run at. */
const FLOORS: readonly (readonly [Step, number])[] = [
  ['LOSSLESS', 3000],
  ['HIGH', 900],
  ['MEDIUM', 300],
];
/** How much faster than a floor it takes to climb back to it, so a speed close to one doesn't flip at every song. */
const CLIMB = 1.5;
/** How long a measurement speaks for the connection. */
export const WINDOW_MS = 90_000;
/** One transfer is too easily a fluke. */
const MIN_SAMPLES = 2;
const KEPT = 16;
/** A limit stops the big downloads that would measure the connection again: after this long they are tried once more. */
export const HOLD_MS = 300_000;

export const lowerStep = (one: Step, other: Step): Step => (ORDER.indexOf(one) <= ORDER.indexOf(other) ? one : other);

/** The step [kbps] carries, coming from [current]: straight down, back up only well past a floor. */
export function capForSpeed(kbps: number, current: Step | null): Step {
  const standing = ORDER.indexOf(current ?? 'LOSSLESS');
  return FLOORS.find(([step, floor]) => kbps >= (ORDER.indexOf(step) > standing ? floor * CLIMB : floor))?.[0] ?? 'LOW';
}

interface ConnectionState {
  /** Measured lately; null before enough of it. */
  kbps: number | null;
  /** The step it allows; null while nothing says there is a limit. */
  cap: Step | null;
}
export const useConnection = create<ConnectionState>()(() => ({ kbps: null, cap: null }));

let samples: { kbps: number; at: number }[] = [];
let measuredAt = 0;
let again: ReturnType<typeof setTimeout> | undefined;

function look(): void {
  clearTimeout(again);
  const now = Date.now();
  samples = samples.filter((sample) => now - sample.at <= WINDOW_MS);
  const before = useConnection.getState();
  // The fastest of them: one slow server doesn't speak for the connection.
  const kbps = samples.length >= MIN_SAMPLES ? Math.max(...samples.map((sample) => sample.kbps)) : null;
  const held = now - measuredAt < HOLD_MS ? before.cap : null;
  const cap = kbps === null ? held : capForSpeed(kbps, held);
  if (kbps !== null) measuredAt = now;
  if (kbps !== before.kbps || cap !== before.cap) useConnection.setState({ kbps, cap });
  if (cap !== before.cap && (cap ?? 'LOSSLESS') !== (before.cap ?? 'LOSSLESS')) {
    trackLog.i(`the connection now carries ${cap ?? 'LOSSLESS'} (${kbps === null ? 'nothing measured lately' : `${Math.round(kbps)} kbps`})`);
  }
  if (samples.length || cap) again = setTimeout(look, samples.length ? WINDOW_MS + 1 : Math.max(0, HOLD_MS - (now - measuredAt)) + 1);
}

export function takeSpeed(sample: { kbps: number; at: number }): void {
  samples = [...samples, sample].slice(-KEPT);
  look();
}

/** Another network says nothing of the one before. */
export function forgetSpeed(): void {
  clearTimeout(again);
  samples = [];
  measuredAt = 0;
  useConnection.setState({ kbps: null, cap: null });
}

/** The limit in force; null when there is none or the setting is off. */
export const adaptiveCap = (): Step | null => (usePreferences.getState().adaptiveQuality ? useConnection.getState().cap : null);

/** "850 kbit/s", "4.2 Mbit/s", "45 Mbit/s". */
export function speedText(kbps: number): string {
  if (kbps < 1000) return `${Math.round(kbps)} kbit/s`;
  return `${(kbps / 1000).toFixed(kbps < 10_000 ? 1 : 0)} Mbit/s`;
}

if (typeof window !== 'undefined') {
  desktop?.connection?.onSpeed(takeSpeed);
  window.addEventListener('offline', forgetSpeed);
}

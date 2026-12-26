/** Playback speed, 0.5× to 2× with the pitch kept, as on the iPhone. Kept across visits. */
import { create } from 'zustand';

export const SPEEDS = [0.5, 0.75, 1, 1.25, 1.5, 2] as const;
export const MIN_SPEED = 0.5;
export const MAX_SPEED = 2;
export const SPEED_STEP = 0.05;

const KEY = 'bitchord:speed';

/** On the 0.05 grid, within the range; 1 for anything that isn't a speed. */
export function validSpeed(value: unknown): number {
  const speed = typeof value === 'string' && value.trim() ? Number(value) : value;
  if (typeof speed !== 'number' || !Number.isFinite(speed)) return 1;
  return Math.min(MAX_SPEED, Math.max(MIN_SPEED, Math.round(speed * 20) / 20));
}

function stored(): number {
  try {
    return validSpeed(localStorage.getItem(KEY));
  } catch {
    return 1;
  }
}

export const useSpeed = create<{ speed: number }>()(() => ({ speed: stored() }));

export function setSpeed(value: number) {
  const speed = validSpeed(value);
  try {
    localStorage.setItem(KEY, String(speed));
  } catch {
    // Storage full or blocked: the speed lasts for this visit.
  }
  useSpeed.setState({ speed });
}

/** "1.25×", with the reader's decimal mark. */
export const speedLabel = (speed: number, locale?: string) =>
  `${speed.toLocaleString(locale, { maximumFractionDigits: 2 })}×`;

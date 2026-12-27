/**
 * The equaliser's settings, kept on this computer: they belong to its speakers and
 * headphones, so they don't travel with the profile (nor do the iPhone's).
 * No imports beyond zustand and the curves, so the player can read it for free.
 */
import { create } from 'zustand';
import { manualCurve, normalizedBands, PRESETS, TONE_STEPS, toneCurve, type Curve } from './curve';

export type EqualizerMode = 'DYNAMIC' | 'MANUAL';

export interface EqualizerSettings {
  enabled: boolean;
  mode: EqualizerMode;
  toneX: number;
  toneY: number;
  focused: boolean;
  /** -1 all left, 1 all right. */
  balance: number;
  bands: number[];
  /** The headphone correction last applied, named while the bands are still its own. */
  headphones: { name: string; bands: number[] } | null;
}

interface EqualizerState extends EqualizerSettings {
  /** The filters couldn't be loaded: the sound goes on without them, and the page says so. */
  failed: boolean;
}

const KEY = 'bitchord:equalizer';

export function readSettings(raw: string | null): EqualizerSettings {
  let kept: Partial<EqualizerSettings> = {};
  try {
    kept = (JSON.parse(raw ?? '{}') as Partial<EqualizerSettings> | null) ?? {};
  } catch {
    // Unreadable: starts from the defaults.
  }
  const within = (value: unknown, limit: number) =>
    typeof value === 'number' && Number.isFinite(value) ? Math.min(limit, Math.max(-limit, value)) : 0;
  const { headphones } = kept;
  return {
    enabled: kept.enabled === true,
    mode: kept.mode === 'MANUAL' ? 'MANUAL' : 'DYNAMIC',
    toneX: Math.round(within(kept.toneX, TONE_STEPS)),
    toneY: Math.round(within(kept.toneY, TONE_STEPS)),
    focused: kept.focused === true,
    balance: within(kept.balance, 1),
    bands: normalizedBands(Array.isArray(kept.bands) ? kept.bands : PRESETS.FLAT),
    headphones:
      headphones && typeof headphones.name === 'string' && Array.isArray(headphones.bands)
        ? { name: headphones.name, bands: normalizedBands(headphones.bands) }
        : null,
  };
}

function stored(): string | null {
  try {
    return localStorage.getItem(KEY);
  } catch {
    return null;
  }
}

export const useEqualizer = create<EqualizerState>()(() => ({ ...readSettings(stored()), failed: false }));

export function setEqualizer(change: Partial<EqualizerSettings>) {
  useEqualizer.setState(change);
  const { failed: _failed, ...settings } = useEqualizer.getState();
  try {
    localStorage.setItem(KEY, JSON.stringify(settings));
  } catch {
    // Storage full or blocked: the setting lasts for this visit.
  }
}

export const curveOf = (s: EqualizerSettings): Curve =>
  s.mode === 'MANUAL' ? manualCurve(s.bands) : toneCurve(s.toneX, s.toneY, s.focused);

/** The headphone whose correction is in force. */
export const correctedFor = (s: EqualizerSettings): string | null =>
  s.mode === 'MANUAL' && s.headphones?.bands.every((db, i) => Math.abs(db - s.bands[i]!) < 0.01) ? s.headphones.name : null;

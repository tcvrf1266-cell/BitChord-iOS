import { create } from 'zustand';
import type { StreamFormat } from '@/addons/format';
import { isDolbyAtmos, isLossless } from '@/addons/format';
import { adaptiveCap, lowerStep } from '@/playback/adaptiveQuality';

/**
 * The iPhone app's Audio quality: how good a copy a song is looked for.
 * Lossless asks the addons for their best and High for their compressed copy;
 * Medium and Low play YouTube Music alone.
 */
export const QUALITY_STEPS = ['LOSSLESS', 'HIGH', 'MEDIUM', 'LOW'] as const;
export type QualityStep = (typeof QUALITY_STEPS)[number];

/** What an addon is asked for. */
export type AddonTier = 'LOSSLESS' | 'HIGH';

const KEY = 'bitchord:audio-quality';
/** The most a YouTube copy may weigh on each step: Opus 251 is about 130 to 160 kbps, 250 about 70. */
const YOUTUBE_MAX_KBPS: Record<QualityStep, number | null> = { LOSSLESS: null, HIGH: null, MEDIUM: 170, LOW: 90 };

interface QualityState {
  step: QualityStep;
  setStep: (step: QualityStep) => void;
}

function loadStep(): QualityStep {
  try {
    const saved = localStorage.getItem(KEY) as QualityStep | null;
    return saved && QUALITY_STEPS.includes(saved) ? saved : 'LOSSLESS';
  } catch {
    return 'LOSSLESS';
  }
}

export const useQuality = create<QualityState>()((set) => ({
  step: loadStep(),
  setStep: (step) => {
    localStorage.setItem(KEY, step);
    set({ step });
  },
}));

/** The step songs are looked for on now: the one chosen, or what the connection carries when that is less. */
export function qualityStep(): QualityStep {
  const { step } = useQuality.getState();
  const cap = adaptiveCap();
  return cap ? lowerStep(step, cap) : step;
}

/** What the addons are asked for on this step; null when they aren't asked at all. */
export function addonTier(step: QualityStep = qualityStep()): AddonTier | null {
  return step === 'LOSSLESS' || step === 'HIGH' ? step : null;
}

export const youtubeMaxKbps = (step: QualityStep = qualityStep()) => YOUTUBE_MAX_KBPS[step];

/** Whether an addon's copy is no bigger than [tier] pays for: under High, one that answers with a FLAC anyway is passed over. */
export const withinBudget = (format: StreamFormat, tier: AddonTier) =>
  tier === 'LOSSLESS' || (isLossless(format) !== true && !isDolbyAtmos(format));

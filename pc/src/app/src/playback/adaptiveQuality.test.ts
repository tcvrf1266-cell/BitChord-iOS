// @vitest-environment happy-dom
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { usePreferences } from '@/state/preferences';
import { capForSpeed, forgetSpeed, HOLD_MS, lowerStep, speedText, takeSpeed, useConnection, WINDOW_MS } from './adaptiveQuality';
import { addonTier, qualityStep, useQuality, youtubeMaxKbps } from './quality';

const measure = (...speeds: number[]) => speeds.forEach((kbps) => takeSpeed({ kbps, at: Date.now() }));

describe('the quality the connection carries', () => {
  beforeEach(() => {
    vi.useFakeTimers();
    forgetSpeed();
    useQuality.getState().setStep('LOSSLESS');
    usePreferences.getState().change({ adaptiveQuality: true });
  });
  afterEach(() => vi.useRealTimers());

  it('goes straight down, and back up only well past a floor', () => {
    expect(capForSpeed(3000, null)).toBe('LOSSLESS');
    expect(capForSpeed(2900, null)).toBe('HIGH');
    expect(capForSpeed(500, 'LOSSLESS')).toBe('MEDIUM');
    expect(capForSpeed(100, 'LOSSLESS')).toBe('LOW');
    expect(capForSpeed(4400, 'HIGH')).toBe('HIGH');
    expect(capForSpeed(4500, 'HIGH')).toBe('LOSSLESS');
  });

  it('one slow transfer changes nothing, two do, and the fastest of them counts', () => {
    measure(1000);
    expect(qualityStep()).toBe('LOSSLESS');
    measure(800);
    expect(qualityStep()).toBe('HIGH');
    expect(addonTier()).toBe('HIGH');
    measure(20_000);
    expect(qualityStep()).toBe('LOSSLESS');
  });

  it('never goes above the choice', () => {
    useQuality.getState().setStep('MEDIUM');
    measure(50_000, 50_000);
    expect(qualityStep()).toBe('MEDIUM');
    expect(lowerStep('LOW', 'HIGH')).toBe('LOW');
  });

  it('on a crawl only YouTube’s smallest copy is asked for', () => {
    measure(120, 90);
    expect(addonTier()).toBeNull();
    expect(youtubeMaxKbps()).toBe(90);
  });

  it('switched off, the choice stands', () => {
    measure(800, 800);
    usePreferences.getState().change({ adaptiveQuality: false });
    expect(qualityStep()).toBe('LOSSLESS');
  });

  it('a limit with nothing new to measure is lifted after a while, not at once', () => {
    measure(1000, 1000);
    vi.advanceTimersByTime(WINDOW_MS + 10);
    expect(useConnection.getState()).toEqual({ kbps: null, cap: 'HIGH' });
    vi.advanceTimersByTime(HOLD_MS);
    expect(useConnection.getState()).toEqual({ kbps: null, cap: null });
    expect(qualityStep()).toBe('LOSSLESS');
  });

  it('says a speed the way the phones do', () => {
    expect([850, 4200, 45_300].map(speedText)).toEqual(['850 kbit/s', '4.2 Mbit/s', '45 Mbit/s']);
  });
});

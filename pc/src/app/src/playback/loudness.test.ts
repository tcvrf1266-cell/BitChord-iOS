import { beforeEach, describe, expect, it } from 'vitest';
import { loudnessFactor, loudnessGainDb, noteLoudness, useLoudness } from './loudness';

beforeEach(() => useLoudness.setState({ on: true, figures: new Map() }));

describe('loudness normalisation', () => {
  it('turns a loud song down and a quiet one up, within the iPhone’s limits', () => {
    noteLoudness('loud', 6);
    noteLoudness('quiet', -2);
    noteLoudness('huge', 40);
    noteLoudness('whisper', -20);
    expect(loudnessGainDb('loud')).toBe(-6);
    expect(loudnessGainDb('quiet')).toBe(2);
    expect(loudnessGainDb('huge')).toBe(-15);
    expect(loudnessGainDb('whisper')).toBe(3);
  });

  it('leaves a song alone without a figure or with the setting off', () => {
    expect(loudnessGainDb('unknown')).toBeNull();
    expect(loudnessFactor('unknown', 1)).toBe(1);
    noteLoudness('loud', 6);
    useLoudness.setState({ on: false });
    expect(loudnessFactor('loud', 1)).toBe(1);
  });

  it('never takes the volume past full', () => {
    noteLoudness('quiet', -3);
    expect(loudnessFactor('quiet', 1)).toBe(1);
    expect(loudnessFactor('quiet', 0.8)).toBeCloseTo(1.25);
    expect(loudnessFactor('quiet', 0.2)).toBeCloseTo(10 ** (3 / 20));
  });

  it('ignores what isn’t a figure and forgets the oldest', () => {
    noteLoudness('a', null);
    noteLoudness('b', Number.NaN);
    expect(useLoudness.getState().figures.size).toBe(0);
    for (let i = 0; i <= 500; i++) noteLoudness(`v${i}`, 1);
    expect(useLoudness.getState().figures.size).toBe(500);
    expect(loudnessGainDb('v0')).toBeNull();
    expect(loudnessGainDb('v500')).toBe(-1);
  });
});

import { beforeEach, describe, expect, it } from 'vitest';
import { MIN_SAMPLE_BYTES, onSpeedSample, SAMPLE_BYTES, SpeedMeter, type SpeedSample } from './connectionSpeed';

describe('the speed of an add-on’s audio', () => {
  let heard: SpeedSample[];
  let clock: number;
  let meter: SpeedMeter;
  const piece = (bytes: number, ms: number) =>
    meter.read(async () => {
      clock += ms;
      return { value: new Uint8Array(bytes) };
    });

  beforeEach(() => {
    heard = [];
    clock = 0;
    onSpeedSample((sample) => heard.push(sample));
    meter = new SpeedMeter(() => clock);
  });

  it('counts the wait for the bytes, not the player’s pauses between reads', async () => {
    await piece(MIN_SAMPLE_BYTES / 2, 500);
    clock += 60_000;
    await piece(MIN_SAMPLE_BYTES / 2, 500);
    meter.done();
    expect(heard.map((sample) => Math.round(sample.kbps))).toEqual([2097]);
  });

  it('says nothing of a small piece', async () => {
    await piece(MIN_SAMPLE_BYTES - 1, 5000);
    meter.done();
    expect(heard).toEqual([]);
  });

  it('speaks up along a long song, and starts over each time', async () => {
    await piece(SAMPLE_BYTES, 1000);
    await piece(SAMPLE_BYTES, 4000);
    meter.done();
    expect(heard.map((sample) => Math.round(sample.kbps))).toEqual([16777, 4194]);
  });

  it('a piece that was already here counts as fast, never as a division by nothing', async () => {
    await piece(SAMPLE_BYTES, 0);
    expect(heard[0]!.kbps).toBeGreaterThan(100_000);
    expect(Number.isFinite(heard[0]!.kbps)).toBe(true);
  });
});

import { describe, expect, it } from 'vitest';
import { GAP_SEC, SilenceGate, type GateEvent } from './gate';
import { createSkipper, LEAD_IN_SEC, SKIP_RATE } from './skipper';

const RATE = 48_000;
const BLOCK = 128;

describe('the gate', () => {
  function listen(song: [sec: number, level: number][]) {
    const gate = new SilenceGate(RATE);
    const heard: [GateEvent, number][] = [];
    let frame = 0;
    for (const [sec, level] of song) {
      for (const end = frame + sec * RATE; frame < end; frame += BLOCK) {
        const event = gate.hear([new Float32Array(BLOCK).fill(level)], BLOCK);
        if (event) heard.push([event, frame / RATE]);
      }
    }
    return heard;
  }

  it('calls a second of silence a gap, and says when it is over', () => {
    const heard = listen([[1, 0.5], [3, 0.01], [1, -0.5]]);
    expect(heard.map(([event]) => event)).toEqual(['hush', 'gap', 'sound']);
    expect(heard[1]![1]).toBeCloseTo(1 + GAP_SEC, 1);
    expect(heard[2]![1]).toBeCloseTo(4, 1);
  });

  it('leaves the rests inside a song alone', () => {
    expect(listen([[1, 0.5], [0.9, 0], [1, 0.5]]).map(([event]) => event)).toEqual(['hush', 'sound']);
    expect(listen([[1, 0.5], [0.05, 0], [1, 0.5]])).toEqual([]);
  });

  it('leaves a quiet passage alone', () => {
    expect(listen([[1, 0.5], [3, 0.05], [1, 0.5]])).toEqual([]);
  });

  it('hears nothing plugged in as silence', () => {
    const gate = new SilenceGate(RATE);
    const events = Array.from({ length: 400 }, () => gate.hear([], BLOCK)).filter(Boolean);
    expect(events).toEqual(['hush', 'gap']);
  });
});

describe('the skipper', () => {
  function player(over: Partial<{ allowed: boolean; paused: boolean; speed: number }> = {}) {
    const audio = { currentTime: 10, playbackRate: 1, paused: over.paused ?? false, seeking: false, readyState: 4 };
    const mutes: boolean[] = [];
    const skipper = createSkipper({
      audio,
      allowed: () => over.allowed ?? true,
      speed: () => over.speed ?? 1,
      mute: (on) => mutes.push(on),
      log: () => {},
    });
    const gapAfter = (moved: number) => {
      skipper.hear('hush', 0);
      audio.currentTime += moved;
      skipper.hear('gap', 0);
    };
    return { audio, mutes, skipper, gapAfter };
  }

  it('runs through a gap unheard and lands just before the sound', () => {
    const { audio, mutes, skipper, gapAfter } = player();
    gapAfter(0.9);
    expect(audio.playbackRate).toBe(SKIP_RATE);
    audio.currentTime = 20;
    skipper.hear('sound', 0.1);
    expect(audio.currentTime).toBeCloseTo(20 - 0.1 * SKIP_RATE - LEAD_IN_SEC);
    expect(audio.playbackRate).toBe(1);
    expect(mutes).toEqual([true, false]);
  });

  it('never goes back past where the skip began', () => {
    const { audio, skipper, gapAfter } = player();
    gapAfter(0.9);
    audio.currentTime += 0.1;
    skipper.hear('sound', 0.05);
    expect(audio.currentTime).toBeCloseTo(10.9);
  });

  it('takes a pause, a stall or a blend for what they are', () => {
    for (const [state, moved] of [[{ paused: true }, 0.9], [{}, 0], [{ allowed: false }, 0.9]] as const) {
      const { audio, mutes, gapAfter } = player(state);
      gapAfter(moved);
      expect(audio.playbackRate).toBe(1);
      expect(mutes).toEqual([]);
    }
  });

  it('gives the listener their own speed back when it is stopped', () => {
    const { audio, mutes, skipper, gapAfter } = player({ speed: 1.5 });
    gapAfter(1.3);
    skipper.stop();
    skipper.stop();
    expect(audio.playbackRate).toBe(1.5);
    expect(skipper.skipping).toBe(false);
    expect(mutes).toEqual([true, false]);
  });
});

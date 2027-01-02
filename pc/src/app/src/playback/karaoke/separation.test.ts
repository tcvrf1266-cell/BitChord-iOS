import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import type { MaskRequest } from './karaoke.worker';
import { MODEL_RATE, PLANS, type VoiceQuality } from './masks';
import { Separation } from './separation';

/** A model that answers after `takes` ms a window, or as `says` has it. */
class Model {
  static all: Model[] = [];
  static takes: Record<VoiceQuality, number> = { top: 4000, high: 3000, fast: 200 };
  static says: Partial<Record<VoiceQuality, (m: MaskRequest) => object | null>> = {};
  onmessage: ((e: { data: unknown }) => void) | null = null;
  onerror: ((e: { message: string }) => void) | null = null;
  ended = false;
  asked: string[] = [];
  private free = 0;
  constructor(readonly quality: VoiceQuality) {
    Model.all.push(this);
  }
  postMessage(m: MaskRequest) {
    this.asked.push(`${m.id} ${m.index}`);
    this.free = Math.max(this.free, performance.now()) + Model.takes[this.quality];
    setTimeout(() => {
      const say = Model.says[this.quality];
      const data = say ? say(m) : { id: m.id, index: m.index, values: new Int8Array(1), frames: 1 };
      if (data && !this.ended) this.onmessage?.({ data });
    }, this.free - performance.now());
  }
  terminate() {
    this.ended = true;
  }
}
const at = (q: VoiceQuality) => Model.all.filter((m) => m.quality === q && !m.ended);

function start(rungs: VoiceQuality[], { seconds = 300, available = true } = {}) {
  const log: string[] = [];
  const gaveUp: VoiceQuality[] = [];
  const cut = { id: '', step: 0, windows: new Set<number>() };
  const side = { length: seconds * MODEL_RATE, slice: () => new Float32Array(9000) } as unknown as Float32Array;
  const song = { samples: Promise.resolve({ left: side, right: side }), read: true, failed: false };
  const separation = new Separation(rungs, {
    song: () => song,
    worker: (q) => new Model(q) as unknown as Worker,
    prepare: async () => available,
    modelBase: '',
    begin: (id, plan) => Object.assign(cut, { id, step: plan.stepSec, windows: new Set() }),
    window: (_, index) => cut.windows.add(index),
    log: (_, message) => log.push(message),
    gaveUp: (q) => gaveUp.push(q),
  });
  let id = 'a';
  let sec = 0;
  /** Seconds in which the original played for want of a mask, once anything was cut. */
  const play = async (forSec: number) => {
    let holes = 0;
    for (let t = 0; t < forSec * 4; t++) {
      separation.follow(id, sec, seconds - sec < 40 ? 'b' : null);
      await vi.advanceTimersByTimeAsync(250);
      sec += 0.25;
      if (separation.status !== 'singing') holes += 0.25;
    }
    return holes;
  };
  return {
    separation, log, gaveUp, cut, play,
    jump: (to: number) => (sec = to),
    song: (name: string) => ([id, sec] = [name, 0]),
  };
}

beforeEach(() => {
  vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout', 'performance'] });
  Model.all = [];
  Model.takes = { top: 4000, high: 3000, fast: 200 };
  Model.says = {};
});
afterEach(() => vi.useRealTimers());

describe("the graphics card's voice", () => {
  it('lets the high-quality one play until it is ahead of the song, then takes over without a hole', async () => {
    const s = start(['top', 'high', 'fast']);
    expect(await s.play(4)).toBeLessThan(4);
    expect([s.separation.quality, s.separation.better, s.separation.status]).toEqual(['high', 'top', 'singing']);
    expect(await s.play(30)).toBe(0);
    expect([s.separation.quality, s.separation.better]).toEqual(['top', null]);
    expect(s.cut.step).toBe(PLANS.top.stepSec);
    expect([at('top').length, at('high').length]).toEqual([1, 0]);
  });

  it('plays over the built-in one when the high-quality one was never downloaded', async () => {
    const s = start(['top', 'fast']);
    await s.play(2);
    expect(s.separation.quality).toBe('fast');
    expect(await s.play(40)).toBe(0);
    expect(s.separation.quality).toBe('top');
  });

  it('is left alone when there is no card: the high-quality one never stops', async () => {
    Model.says.top = () => ({ gone: 'no graphics card to run it on' });
    const s = start(['top', 'high', 'fast']);
    await s.play(5);
    expect(await s.play(60)).toBe(0);
    expect([s.separation.quality, s.separation.better]).toEqual(['high', null]);
    expect(s.gaveUp).toEqual(['top']);
    expect(s.log).toContain("karaoke: the graphics card's model: no graphics card to run it on; the high-quality model goes on");
  });

  it('never takes over if it is slower than the music', async () => {
    Model.takes.top = 9000;
    const s = start(['top', 'high', 'fast']);
    await s.play(5);
    expect(await s.play(60)).toBe(0);
    expect(s.separation.quality).toBe('high');
    expect(s.log.join()).toMatch(/can't keep up, 9\.0s for 7s of song; the high-quality model goes on/);
  });

  it.each<[string, () => void]>([
    ['is lost', () => at('top')[0]!.onmessage!({ data: { gone: 'the graphics card was lost: destroyed' } })],
    ['crashes', () => at('top')[0]!.onerror!({ message: 'out of memory' })],
    ['slows down for a game', () => (Model.takes.top = 12_000)],
    ['stops answering', () => (Model.says.top = () => null)],
  ])('falls to the high-quality one without a hole when it %s', async (_, happens) => {
    const s = start(['top', 'high', 'fast']);
    await s.play(40);
    expect(s.separation.quality).toBe('top');
    happens();
    expect(await s.play(90)).toBe(0);
    expect([s.separation.quality, s.separation.better]).toEqual(['high', null]);
    expect([at('top').length, at('high').length]).toEqual([0, 1]);
    expect(s.gaveUp).toEqual(['top']);
  });

  it('falls all the way to the built-in one', async () => {
    const s = start(['top', 'high', 'fast']);
    await s.play(40);
    Model.says.high = () => ({ id: 'a', index: 0, error: 'the vocal model could not run' });
    at('top')[0]!.onerror!({ message: 'gone' });
    expect(await s.play(30)).toBe(0);
    expect(s.separation.quality).toBe('fast');
  });

  it('still arrives if the one that plays meanwhile fails first', async () => {
    Model.says.high = () => ({ id: 'a', index: 0, error: 'no' });
    const s = start(['top', 'high', 'fast']);
    await s.play(5);
    expect(s.separation.quality).toBe('fast');
    expect(await s.play(40)).toBe(0);
    expect(s.separation.quality).toBe('top');
  });
});

describe('the lanes', () => {
  it('start the next song already cut', async () => {
    const s = start(['top', 'high', 'fast'], { seconds: 60 });
    await s.play(59);
    expect(at('top')[0]!.asked).toContain('b 1');
    s.song('b');
    expect(await s.play(1)).toBe(0);
    expect(s.cut).toMatchObject({ id: 'b', step: 7 });
  });

  it('separate again what was left behind, when the song goes back', async () => {
    const s = start(['high', 'fast']);
    await s.play(60);
    s.jump(0);
    await s.play(4);
    expect(s.separation.status).toBe('singing');
  });

  it('tell a new cut everything it needs', async () => {
    const s = start(['high', 'fast']);
    await s.play(10);
    const had = [...s.cut.windows].filter((k) => k >= 1);
    s.cut.windows.clear();
    s.separation.again();
    expect([...s.cut.windows]).toEqual(expect.arrayContaining(had));
  });

  it('say so when not even the built-in one can be had', async () => {
    const s = start(['fast'], { available: false });
    await s.play(1);
    expect(s.separation.status).toBe('failed');
    s.song('b');
    await s.play(1);
    expect(s.separation.status).toBe('failed');
  });

  it("try the next song after one the built-in one couldn't do", async () => {
    Model.says.fast = (m) => (m.id === 'a' ? { id: m.id, index: m.index, error: 'no' } : { id: m.id, index: m.index, values: new Uint8Array(1), frames: 1 });
    const s = start(['fast']);
    await s.play(1);
    expect(s.separation.status).toBe('failed');
    s.song('b');
    await s.play(1);
    expect(s.separation.status).toBe('singing');
  });
});

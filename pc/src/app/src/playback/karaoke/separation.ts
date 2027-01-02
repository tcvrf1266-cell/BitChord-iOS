/**
 * BitChord: who separates the voice. Up to three models can (masks.ts, PLANS): the one on the
 * graphics card, the high-quality one and the built-in one. Each works in a lane of its own, a
 * window at a time ahead of the playhead, and the listener hears one lane.
 *
 * The best one is never waited for, and never missed when it gives up. While the card gets ready
 * the next model down plays; the card takes over once it is ahead of the song. When it fails, or
 * falls behind because a game wants the card, the next model down starts while what is already
 * separated still plays. Each fall is in the log with its reason.
 */
import type { MaskRequest, MaskResponse } from './karaoke.worker';
import { FFT } from './dsp';
import { MODEL_RATE, type MaskPlan, type MaskWindow, neededWindows, PLANS, type VoiceQuality } from './masks';

/** A window takes a few seconds: past this the separation is stuck. */
const SILENT_MS = 30_000;
/** The card's first one, which reads 464 MB and builds its programs while another model plays. */
const TOP_OPENS_MS = 90_000;
/** How far ahead of the playhead the models that take one window at a time work. */
const AHEAD_SEC = 30;
/** Samples the models need at the least: two frames of theirs. */
const SHORTEST = 2 * FFT;
const UNAVAILABLE = 'the model is not available';

export const MODEL_NAMES: Record<VoiceQuality, string> = {
  top: "the graphics card's model",
  high: 'the high-quality model',
  fast: 'the built-in model',
};

/** A song to separate, as the session reads it. */
export interface SongAudio {
  samples: Promise<{ left: Float32Array; right: Float32Array } | null>;
  /** Its samples are here. */
  read: boolean;
  /** They never will be. */
  failed: boolean;
}

export interface SeparationHost {
  song(id: string): SongAudio;
  worker(quality: VoiceQuality): Worker;
  /** Whether the model can be used; the built-in one may have to be downloaded first. */
  prepare(quality: VoiceQuality): Promise<boolean>;
  modelBase: string;
  /** The cut starts again with this song and this plan. */
  begin(id: string, plan: MaskPlan): void;
  /** A window of the song and the plan it began with. */
  window(id: string, index: number, window: MaskWindow): void;
  log(level: 'd' | 'i' | 'w', message: string, id?: string): void;
  /** A model gave up: it isn't tried again for a while. */
  gaveUp(quality: VoiceQuality): void;
}

/** One model at work. */
class Lane {
  readonly plan: MaskPlan;
  alive = true;
  readonly windows = new Map<string, Map<number, MaskWindow>>();
  private readonly asked = new Map<string, Set<number>>();
  /** The windows it is busy with, and when each was asked for (0: its song is still being read). */
  private readonly waiting = new Map<string, number>();
  private worker: Worker | null = null;
  private ready = false;
  private silent: ReturnType<typeof setTimeout> | undefined;
  private answers = 0;
  private logged = 0;
  private slow = 0;

  constructor(
    readonly quality: VoiceQuality,
    private readonly host: SeparationHost,
    private readonly on: {
      answered(lane: Lane, id: string, index: number, window: MaskWindow): void;
      /** It can't go on at all. */
      failed(lane: Lane, why: string): void;
      /** Seconds from the playhead to the end of what it has separated; null for another song. */
      ahead(lane: Lane, id: string): number | null;
    },
  ) {
    this.plan = PLANS[quality];
    void host.prepare(quality).then((ok) => {
      if (!this.alive) return;
      if (!ok) return this.fail(UNAVAILABLE);
      this.ready = true;
      this.worker = host.worker(quality);
      this.worker.onmessage = (e: MessageEvent<MaskResponse>) => this.answer(e.data);
      this.worker.onerror = (e) => this.fail(`the separation stopped: ${e.message}`);
    });
  }

  stop() {
    this.alive = false;
    clearTimeout(this.silent);
    this.waiting.clear();
    this.worker?.terminate();
    this.worker = null;
  }

  /** Keeps to one song, once it plays. */
  only(id: string) {
    for (const held of [this.windows, this.asked]) for (const key of held.keys()) if (key !== id) held.delete(key);
  }

  has = (id: string, index: number) => !!this.windows.get(id)?.has(index);

  /** Seconds of `id` separated without a gap from `sec` on. */
  reserve(id: string, sec: number): number {
    let k = neededWindows(sec, this.plan)[0];
    while (this.has(id, k)) k++;
    return Math.max(0, k * this.plan.stepSec - sec);
  }

  /** Lets go of what is behind; no longer asked for either, so that going back separates it again. */
  forgetBefore(id: string, sec: number) {
    const [first] = neededWindows(sec, this.plan);
    const asked = this.asked.get(id);
    for (const k of asked ?? []) if (k < first && !this.waiting.has(`${id} ${k}`)) asked!.delete(k);
    const windows = this.windows.get(id);
    for (const k of windows?.keys() ?? []) if (k < first) windows!.delete(k);
  }

  /** Asks for what `id` still needs from `sec` on, in the order it is heard. */
  async work(id: string, sec: number) {
    if (!this.ready || !this.alive) return;
    const [first, second] = neededWindows(sec, this.plan);
    if (this.quality === 'fast') {
      await this.ask(id, first);
      return this.ask(id, second);
    }
    // One at a time, so a jump in the song never waits behind windows nobody will hear.
    if (this.waiting.size > 0) return;
    const asked = this.asked.get(id);
    for (let k = first; k * this.plan.stepSec < sec + AHEAD_SEC; k++) if (!asked?.has(k)) return this.ask(id, k);
  }

  /** The next song's beginning, so that it starts already cut. */
  async workAhead(id: string) {
    if (!this.ready || !this.alive) return;
    if (this.quality === 'fast') {
      await this.ask(id, 0);
      return this.ask(id, 1);
    }
    // Only once it is read: until then this song's own windows would wait behind it.
    if (this.host.song(id).read && this.waiting.size === 0) return this.ask(id, this.asked.get(id)?.has(0) ? 1 : 0);
  }

  /** Whether a window is taking so long that what is left would run out. */
  stuck(reserve: number): boolean {
    const step = this.plan.stepSec;
    const since = Math.min(...[...this.waiting.values()].filter((at) => at > 0));
    return this.answers > 0 && performance.now() - since > 2000 * step && reserve < 1.5 * step;
  }

  private async ask(id: string, index: number) {
    let asked = this.asked.get(id);
    if (!asked) this.asked.set(id, (asked = new Set()));
    if (asked.has(index)) return;
    asked.add(index);
    const key = `${id} ${index}`;
    this.waiting.set(key, 0);
    const samples = await this.host.song(id).samples;
    if (!this.alive) return;
    const from = Math.round(index * this.plan.stepSec * MODEL_RATE);
    if (!samples || from >= samples.left.length) {
      this.waiting.delete(key);
      return;
    }
    const piece = (side: Float32Array) => {
      const cut = side.slice(from, from + this.plan.samples);
      if (cut.length >= SHORTEST) return cut;
      // The song's last instant: too short for the models, which would call it a failure.
      const padded = new Float32Array(SHORTEST);
      padded.set(cut);
      return padded;
    };
    const left = piece(samples.left);
    const right = piece(samples.right);
    const patience = this.quality === 'top' && this.answers === 0 ? TOP_OPENS_MS : SILENT_MS;
    this.silent ??= setTimeout(() => this.fail(`the separation hasn't answered in ${patience / 1000}s`), patience);
    this.waiting.set(key, performance.now());
    const { quality, host } = this;
    this.worker?.postMessage({ id, index, left, right, modelBase: host.modelBase, quality } satisfies MaskRequest, [
      left.buffer as ArrayBuffer,
      right.buffer as ArrayBuffer,
    ]);
  }

  private fail(why: string) {
    clearTimeout(this.silent);
    this.silent = undefined;
    if (this.alive) this.on.failed(this, why);
  }

  private answer(m: MaskResponse) {
    if (!this.alive) return;
    if ('note' in m) return this.host.log('i', `karaoke: ${m.note}`);
    if ('gone' in m) return this.fail(m.gone);
    clearTimeout(this.silent);
    this.silent = undefined;
    const key = `${m.id} ${m.index}`;
    const took = performance.now() - (this.waiting.get(key) ?? performance.now());
    this.waiting.delete(key);
    if ('error' in m) return this.fail(`window ${m.index} failed: ${m.error}`);

    const step = this.plan.stepSec;
    const window: MaskWindow = { start: m.index * step, values: m.values, frames: m.frames };
    let windows = this.windows.get(m.id);
    if (!windows) this.windows.set(m.id, (windows = new Map()));
    windows.set(m.index, window);
    const opening = this.answers++ === 0;
    this.on.answered(this, m.id, m.index, window);
    const ahead = this.alive ? this.on.ahead(this, m.id) : null;
    if (ahead === null) return;
    // What counts is the song each window adds, not how much of it the model reads.
    const slow = took > step * 900;
    // The first ones, which load the model, and any that runs slower than the music.
    if (this.logged < 3 || slow) {
      this.logged++;
      const who = this.quality === 'top' ? 'window on the graphics card' : 'window';
      this.host.log('d', `karaoke: ${who} at ${window.start}s in ${(took / 1000).toFixed(1)}s, ${ahead.toFixed(0)}s ahead`, m.id);
    }
    // Opening the card's model is no measure of its pace: another one plays meanwhile.
    this.slow = slow && !(opening && this.quality === 'top') ? this.slow + 1 : 0;
    if (this.quality !== 'fast' && this.slow >= 2 && ahead < 2 * step) this.fail(`it can't keep up, ${(took / 1000).toFixed(1)}s for ${step}s of song`);
  }
}

export class Separation {
  /** The lane the listener hears; it may have stopped, while its last windows still play. */
  private heard: Lane;
  /** The ones getting ready to take its place, the best first. */
  private coming: Lane[] = [];
  /** The models still to be counted on, the best first. */
  private rungs: VoiceQuality[];
  private song = '';
  private sec = 0;
  /** The last model failed too: on this song, or for good. */
  private hopeless: 'song' | 'all' | null = null;
  private stopped = false;

  /** `rungs`: the models this computer has, the best first; the built-in one always ends them. */
  constructor(rungs: VoiceQuality[], private readonly host: SeparationHost) {
    this.rungs = [...rungs];
    const top = rungs[0] === 'top' && rungs.length > 1;
    this.heard = this.open(rungs[top ? 1 : 0]!);
    if (top) this.coming = [this.open('top')];
    host.log('i', `karaoke on, ${top ? `${MODEL_NAMES[this.heard.quality]} while the graphics card's gets ready` : MODEL_NAMES[this.heard.quality]}`);
  }

  get quality(): VoiceQuality {
    return this.heard.alive || this.covers(this.heard) ? this.heard.quality : (this.coming.at(-1) ?? this.heard).quality;
  }

  /** A better model that will take over when it is ready. */
  get better(): VoiceQuality | null {
    return this.coming[0]?.quality === 'top' && this.quality !== 'top' ? 'top' : null;
  }

  get status(): 'preparing' | 'singing' | 'failed' {
    if (this.song && this.covers(this.heard)) return 'singing';
    return this.hopeless || (this.song && this.host.song(this.song).failed) ? 'failed' : 'preparing';
  }

  /** Called as the song goes on: `sec` is the playhead, `next` the song after it once it is near. */
  follow(id: string, sec: number, next: string | null) {
    if (this.stopped) return;
    this.sec = sec;
    if (id !== this.song) {
      this.song = id;
      for (const lane of this.lanes()) lane.only(id);
      this.begin();
      if (this.hopeless === 'song') this.hopeless = null;
    }
    for (const lane of this.lanes()) {
      lane.forgetBefore(id, sec);
      void lane.work(id, sec);
      if (next && next !== id) void lane.workAhead(next);
    }
    this.promote();
    const { heard } = this;
    if (heard.alive && heard.quality !== 'fast' && heard.stuck(heard.reserve(id, sec))) this.failed(heard, 'a window is taking too long');
  }

  /** The cut is a new one (another deck): it is told again what is playing. */
  again() {
    if (this.song) this.begin();
  }

  stop() {
    this.stopped = true;
    for (const lane of this.lanes()) lane.stop();
  }

  private lanes = () => [this.heard, ...this.coming];
  private covers = (lane: Lane) => lane.has(this.song, neededWindows(this.sec, lane.plan)[0]);

  private open(quality: VoiceQuality): Lane {
    return new Lane(quality, this.host, {
      answered: (lane, id, index, window) => {
        this.hopeless = null;
        if (id !== this.song) return;
        if (lane === this.heard) this.host.window(id, index, window);
        else this.promote();
        void lane.work(id, this.sec);
      },
      failed: (lane, why) => this.failed(lane, why),
      ahead: (lane, id) => (id === this.song ? lane.reserve(id, this.sec) : null),
    });
  }

  /** The cut takes the heard lane's windows from the start. */
  private begin() {
    this.host.begin(this.song, this.heard.plan);
    for (const [index, window] of this.heard.windows.get(this.song) ?? []) this.host.window(this.song, index, window);
  }

  /** Changes lane when a coming one can play from here without leaving a hole. */
  private promote() {
    if (!this.song) return;
    const playing = this.covers(this.heard);
    const lane = this.coming.find((l) => this.covers(l) && (!playing || l.reserve(this.song, this.sec) >= l.plan.stepSec));
    if (!lane) return;
    const before = this.heard;
    before.stop();
    this.heard = lane;
    this.coming = this.coming.filter((l) => {
      if (this.rungs.indexOf(l.quality) < this.rungs.indexOf(lane.quality)) return true;
      if (l !== lane) l.stop();
      return false;
    });
    this.begin();
    this.host.log('i', `karaoke: ${MODEL_NAMES[lane.quality]} plays from ${this.sec.toFixed(1)}s, ${lane.reserve(this.song, this.sec).toFixed(0)}s ahead`, this.song);
  }

  private failed(lane: Lane, why: string) {
    if (this.stopped || !lane.alive) return;
    const below = this.rungs[this.rungs.indexOf(lane.quality) + 1];
    const safe = this.heard !== lane && this.heard.alive;
    if (!below) {
      // The last one: nothing is under it, and it may still do the next song.
      this.hopeless = why === UNAVAILABLE ? 'all' : 'song';
      this.host.log('w', `karaoke: ${MODEL_NAMES[lane.quality]}: ${why}`, this.song || undefined);
      return;
    }
    const goesOn = safe ? this.heard.quality : below;
    this.host.log('w', `karaoke: ${MODEL_NAMES[lane.quality]}: ${why}; ${MODEL_NAMES[goesOn]} goes on`, this.song || undefined);
    this.host.gaveUp(lane.quality);
    this.rungs = this.rungs.filter((q) => q !== lane.quality);
    lane.stop();
    this.coming = this.coming.filter((l) => l !== lane);
    if (!safe && !this.coming.some((l) => l.quality === below)) {
      this.coming.push(this.open(below));
      void this.coming.at(-1)!.work(this.song, this.sec);
    }
  }
}

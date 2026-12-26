import type { Track } from '@/data/music/types';
import { trackLog } from '@/playback/trackLog';
import { AiClient, type AnswerListener } from './client';
import {
  AiError,
  attemptLabel,
  fit,
  keyOf,
  nextAfter,
  songsToAsk,
  songsWanted,
  stillNeeded,
  type Answer,
  type Attempt,
  type Problem,
  type ProviderId,
  type Size,
  type Suggestion,
  type Taste,
} from './models';
import { firstAsk, moreAsk, PER_ROUND } from './prompt';

/** Where a request stands, as the page shows it. */
export interface Progress {
  /** The try under way, and its place among those planned, from 1. */
  attempt: Attempt;
  number: number;
  planned: number;
  asked: number;
  wanted: number;
  named: number;
  writing: boolean;
  /** Suggestions looked up on YouTube Music so far, and how many were there. */
  checked: number;
  found: number;
  /** Earlier tries that failed, oldest first. */
  failures: { attempt: Attempt; problem: Problem }[];
}

/** Writing is half of it and finding the songs the rest, which stops once there are enough. */
export function fraction({ writing, named, asked, found, wanted }: Progress): number {
  const written = writing ? Math.min(1, named / Math.max(1, asked)) : 1;
  return Math.min(1, 0.05 + 0.5 * written + 0.45 * Math.min(1, found / Math.max(1, wanted)));
}

export interface Outcome {
  answer: Answer;
  songs: Track[];
  missed: number;
  attempt: Attempt;
}

/** Finds one suggestion on YouTube Music, null when it isn't there. */
export type Match = (track: Suggestion) => Promise<Track | null>;

const unique = (songs: Track[]) => [...new Map(songs.map((song) => [song.videoId, song])).values()];

const AT_ONCE = 6;
/** One that hangs must not hold the playlist. */
const LOOKUP_MS = 20_000;

/**
 * Looks the AI's suggestions up as they arrive: a few at a time, in the AI's order, each song once.
 * It stops as soon as those answered so far, in order, fill the playlist.
 */
export class MatchQueue {
  // The entries keep the AI's order.
  private readonly entries = new Map<string, { track: Suggestion; answered: boolean; song: Track | null }>();
  private readonly waiting: { track: Suggestion; answered: boolean; song: Track | null }[] = [];
  private running = 0;
  private closed = false;
  private settled: (() => void)[] = [];
  isFull = false;

  constructor(
    private readonly size: Size,
    private readonly match: Match,
    private readonly onChange: (checked: number, found: number) => void,
  ) {}

  add(track: Suggestion): void {
    const key = keyOf(track);
    if (this.isFull || this.closed || !track.title.trim() || this.entries.has(key)) return;
    const entry = { track, answered: false, song: null };
    this.entries.set(key, entry);
    this.waiting.push(entry);
    this.pump();
  }

  private pump(): void {
    while (!this.isFull && !this.closed && this.running < AT_ONCE) {
      const entry = this.waiting.shift();
      if (!entry) return;
      this.running++;
      let timer: ReturnType<typeof setTimeout> | undefined;
      const late = new Promise<null>((done) => (timer = setTimeout(() => done(null), LOOKUP_MS)));
      void Promise.race([this.match(entry.track).catch(() => null), late]).then((song) => {
        clearTimeout(timer);
        this.running--;
        // One that answers after there were enough says nothing about its song.
        if (this.isFull || this.closed) return;
        entry.answered = true;
        entry.song = song;
        const inOrder: Track[] = [];
        for (const one of this.entries.values()) {
          if (!one.answered) break;
          if (one.song) inOrder.push(one.song);
        }
        if (stillNeeded(this.size, unique(inOrder)) === 0) this.isFull = true;
        this.pump();
        this.onChange(this.checked, this.found);
        this.wake();
      });
    }
  }

  private get isSettled(): boolean {
    return this.isFull || this.closed || (!this.running && !this.waiting.length);
  }

  private wake(): void {
    if (!this.isSettled) return;
    for (const done of this.settled.splice(0)) done();
  }

  /** Returns once every suggestion so far is answered, or there are enough. */
  settle(): Promise<void> {
    return this.isSettled ? Promise.resolve() : new Promise((done) => this.settled.push(done));
  }

  /** Nothing more is looked up, and whoever waits is let go. */
  close(): void {
    this.closed = true;
    this.wake();
  }

  private get all() {
    return [...this.entries.values()];
  }
  get checked(): number {
    return this.all.filter((entry) => entry.answered).length;
  }
  get found(): number {
    return this.all.filter((entry) => entry.song).length;
  }
  songs(): Track[] {
    return unique(this.all.flatMap((entry) => entry.song ?? []));
  }
  missed(): Suggestion[] {
    return this.all.filter((entry) => entry.answered && !entry.song).map((entry) => entry.track);
  }
}

/** 200 songs at 60 a round, with some not found, take five or six. */
const MAX_ROUNDS = 10;

/** The wait a limit names, in ms: "Please try again in 7.48s", "retry in 1m2.5s". */
export function waitHintMs(message: string): number | null {
  const hint = /(?:try again|retry) in (?:(\d+)m)?(\d+(?:\.\d+)?)s/i.exec(message);
  return hint ? Math.ceil((Number(hint[1] ?? 0) * 60 + Number(hint[2])) * 1000) || null : null;
}

const pause = (ms: number, signal: AbortSignal) =>
  new Promise<void>((done) => {
    const timer = setTimeout(done, ms);
    signal.addEventListener('abort', () => (clearTimeout(timer), done()), { once: true });
  });

export interface Order {
  prompt: string;
  size: Size;
  taste: Taste | null;
  /** The tries, best first; those whose AI has no key are skipped. */
  plan: Attempt[];
  connected: ReadonlySet<ProviderId>;
  fast: boolean;
  signal: AbortSignal;
  onProgress(progress: Progress): void;
}

/**
 * Turns a request into YouTube Music songs: asks the AI, looks each suggestion up while the AI is
 * still writing, and keeps as many as the size asks for. A try that fails goes on to the next model
 * or AI in the plan.
 */
export class PlaylistBuilder {
  constructor(
    private readonly match: Match,
    private readonly client = new AiClient(),
  ) {}

  async build(order: Order): Promise<Outcome> {
    const { plan, connected, size } = order;
    const failures: Progress['failures'] = [];
    const skipped = new Set<ProviderId>();
    const usable = (attempt: Attempt) => connected.has(attempt.provider) && !skipped.has(attempt.provider);
    for (const [index, attempt] of plan.entries()) {
      let fast = order.fast;
      while (usable(attempt)) {
        const start: Progress = {
          attempt,
          number: index + 1,
          planned: plan.length,
          asked: songsToAsk(size),
          wanted: songsWanted(size),
          named: 0,
          writing: true,
          checked: 0,
          found: 0,
          failures: [...failures],
        };
        try {
          return await this.round({ ...order, fast }, start, plan.slice(index + 1).filter(usable));
        } catch (error) {
          order.signal.throwIfAborted();
          if (!(error instanceof AiError)) throw error;
          const { problem } = error;
          if (fast && problem.kind === 'http' && problem.status === 400) {
            // Most likely the quick-thinking setting, which not every model takes.
            trackLog.w(`AIPlaylist: ${attemptLabel(attempt)} refused the request (${error.message}); asking without quick thinking`);
            fast = false;
            continue;
          }
          failures.push({ attempt, problem });
          const next = nextAfter(problem, attempt.provider);
          trackLog.w(`AIPlaylist: ${attemptLabel(attempt)} failed (${error.message}); next: ${next}`);
          if (next === 'stop') throw error;
          if (next === 'provider') skipped.add(attempt.provider);
        }
        break;
      }
    }
    throw new AiError(failures.at(-1)?.problem ?? { kind: 'no-key', provider: plan[0]?.provider ?? 'gemini', detail: '' });
  }

  private async round(order: Order, start: Progress, later: Attempt[]): Promise<Outcome> {
    const { prompt, size, taste, fast, signal, onProgress } = order;
    const { attempt } = start;
    let progress = start;
    const update = (change: Partial<Progress>) => {
      if (!signal.aborted) onProgress((progress = { ...progress, ...change }));
    };
    update({});
    const queue = new MatchQueue(size, this.match, (checked, found) => update({ checked, found }));
    const close = () => queue.close();
    signal.addEventListener('abort', close);
    try {
      const answer = await this.client.draft(
        attempt,
        firstAsk(prompt, size, taste),
        songsWanted(size),
        fast,
        { onNamed: (named) => update({ named }), onTrack: (track) => queue.add(track), hasEnough: () => queue.isFull },
        signal,
      );
      answer.tracks.forEach((track) => queue.add(track));
      update({ writing: false, named: Math.max(progress.named, answer.tracks.length) });
      await queue.settle();
      const tracks = [...answer.tracks, ...(await this.topUp(queue, answer.tracks, order, attempt, later))];
      signal.throwIfAborted();
      const songs = fit(size, queue.songs());
      const missed = queue.missed();
      trackLog.i(
        `AIPlaylist: found ${queue.found} of ${queue.checked} looked up (${tracks.length} suggested); kept ${songs.length} of ` +
          `${songsWanted(size)} wanted; missed: ${missed.slice(0, 5).map((one) => `${one.title} — ${one.artist}`).join('; ')}`,
      );
      if (!songs.length) throw new AiError({ kind: 'nothing-found' });
      return { answer: { ...answer, tracks }, songs, missed: missed.length, attempt };
    } finally {
      signal.removeEventListener('abort', close);
      queue.close();
    }
  }

  /**
   * An answer can stop short of the size (asked for 200, it named 10): the same AI is asked for the
   * rest, a batch at a time, and then the later tries, until it is full or two rounds bring nothing
   * new. What was found before a failure is kept.
   */
  private async topUp(queue: MatchQueue, first: Suggestion[], order: Order, attempt: Attempt, later: Attempt[]): Promise<Suggestion[]> {
    const { prompt, size, taste, fast, signal } = order;
    const named: Suggestion[] = [];
    const askers = [attempt, ...later];
    let round = 1;
    let waits = 0;
    let barren = 0;
    while (round < MAX_ROUNDS && barren < 2 && !queue.isFull && !signal.aborted) {
      const asker = askers[0];
      if (!asker) break;
      const before = queue.songs();
      const needed = stillNeeded(size, before);
      if (needed <= 0) break;
      const ask = Math.min(needed + Math.max(3, Math.floor(needed / 4)), PER_ROUND);
      trackLog.i(`AIPlaylist: round ${round + 1}: ${before.length} songs so far, asking ${attemptLabel(asker)} for ${ask} more`);
      const listener: AnswerListener = { onTrack: (track) => queue.add(track), hasEnough: () => queue.isFull };
      try {
        const words = moreAsk(prompt, ask, [...first, ...named], taste);
        const more = await this.client.draft(asker, words, ask, fast && asker.provider === attempt.provider, listener, signal);
        more.tracks.forEach((track) => queue.add(track));
        named.push(...more.tracks);
        await queue.settle();
      } catch (error) {
        signal.throwIfAborted();
        if (!(error instanceof AiError)) throw error;
        // Busy is usually a spike of seconds, and a limit per minute says how long.
        const { problem } = error;
        const hint = problem.kind === 'limit' ? waitHintMs(problem.detail) : null;
        const wait = problem.kind === 'busy' && waits < 1 ? 4_000 : hint && waits < 3 && hint <= 30_000 ? hint + 1_000 : null;
        if (wait) {
          waits++;
          await pause(wait, signal);
        } else {
          waits = 0;
          askers.shift();
        }
        trackLog.w(`AIPlaylist: round ${round + 1} failed (${error.message}); next: ${askers[0] ? attemptLabel(askers[0]) : 'nobody left'}`);
        continue;
      }
      waits = 0;
      round++;
      if (queue.songs().length <= before.length) {
        // Out of ideas: the next one may still have some.
        barren++;
        askers.shift();
      }
    }
    return named;
  }
}

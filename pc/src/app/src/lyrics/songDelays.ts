import { create } from 'zustand';
import { usePlayer } from '@/state/player';
import type { LyricsResultSource } from './repository';
import { MAX_LYRICS_OFFSET_MS, MIN_LYRICS_OFFSET_MS, normalizeLyricsOffsetMs, useLyricsSettings } from './settings';

/**
 * The lyrics delay the listener gave single songs, on top of the one for every
 * song: the iPhone's SongLyricDelays.swift, in the same text, which the
 * profile carries (`song_lyrics_offsets`).
 *
 * A delay belongs to a song *and* the database its lyrics came from: another
 * database's times are other times. One song can also play from two recordings,
 * YouTube's upload and an add-on's file, whose music starts a little apart. The
 * copy a delay was set on is kept with it, and how far apart the two are once
 * a device measured that, so the delay moves with the copy.
 */

/** Which recording of a song is playing. */
export type Copy = 'youtube' | 'addon';

export interface SongDelay {
  /** As the listener set it, on `copy`: positive shows the lyrics later. */
  ms: number;
  copy?: Copy;
  /** How much later the same music comes on the add-on's copy than on YouTube's. */
  shift?: number;
  /** When it was last set, seconds since 1970: the oldest go first when there are too many. */
  at: number;
}
export type SongDelays = Readonly<Record<string, SongDelay>>;

/** A delay is a small thing to keep, but not without end: it travels with the profile. */
export const MAX_SONG_DELAYS = 500;
/** What the − and + buttons move by: a word lit 100 ms off can still be seen to be off. */
export const SONG_DELAY_STEP_MS = 50;

const KEY = 'bitchord:song-lyrics-delays';
const whole = (value: unknown): number | undefined => (typeof value === 'number' && Math.abs(value) < 1e12 ? Math.trunc(value) : undefined);

/** The iPhone's name of a lyrics source. */
function sourceName(source: LyricsResultSource): string {
  if (source === 'local') return 'FILE';
  if (source === 'bini') return 'BINI_LYRICS';
  if (source === 'youtube-captions') return 'YOUTUBE_TRANSCRIPT';
  return source.toUpperCase().replaceAll('-', '_');
}
const keyOf = (videoId: string, source: LyricsResultSource) => `${videoId}|${sourceName(source)}`;

/** The delays in [text]; an entry that can't be read is left out and the others stand. */
export function readDelays(text: string): SongDelays {
  let held: unknown;
  try {
    held = JSON.parse(text);
  } catch {
    return {};
  }
  if (!held || typeof held !== 'object' || Array.isArray(held)) return {};
  return Object.fromEntries(
    Object.entries(held).flatMap(([key, value]: [string, unknown]) => {
      const entry = (value ?? {}) as Partial<Record<keyof SongDelay, unknown>>;
      const ms = whole(entry.ms);
      if (ms === undefined || ms < MIN_LYRICS_OFFSET_MS || ms > MAX_LYRICS_OFFSET_MS) return [];
      const shift = whole(entry.shift);
      return [
        [
          key,
          {
            ms,
            ...((entry.copy === 'youtube' || entry.copy === 'addon') && { copy: entry.copy }),
            ...(shift !== undefined && { shift }),
            at: whole(entry.at) ?? 0,
          },
        ],
      ];
    }),
  );
}

/** Empty for no delays, so an untouched profile stays as it was; names in order, as the iPhone writes them. */
export function writeDelays(delays: SongDelays): string {
  const keys = Object.keys(delays).sort();
  if (!keys.length) return '';
  return JSON.stringify(
    Object.fromEntries(
      keys.map((key) => {
        const { at, copy, ms, shift } = delays[key]!;
        return [key, { at, copy, ms, shift }];
      }),
    ),
  );
}

/** The delay while [copy] plays: moved by the distance between the two copies when it was set on the other one, as it was set when that isn't known. */
export function delayOn(entry: SongDelay | undefined, copy: Copy | null): number {
  if (!entry) return 0;
  if (!copy || !entry.copy || copy === entry.copy || entry.shift === undefined) return entry.ms;
  return entry.ms + (copy === 'addon' ? entry.shift : -entry.shift);
}

/** [delays] with one set as heard on [copy]; 0 takes the song off the list. */
export function withDelay(delays: SongDelays, key: string, ms: number, copy: Copy | null, at: number, measured?: number): SongDelays {
  const { [key]: before, ...others } = delays;
  const kept = normalizeLyricsOffsetMs(ms);
  if (!kept) return others;
  const shift = measured ?? before?.shift;
  const all = { ...others, [key]: { ms: kept, ...(copy && { copy }), ...(shift !== undefined && { shift }), at } };
  const extra = Object.keys(all).length - MAX_SONG_DELAYS;
  if (extra <= 0) return all;
  const newest = Object.entries(all).sort(([a, x], [b, y]) => x.at - y.at || (a < b ? -1 : 1));
  return Object.fromEntries(newest.slice(extra));
}

/**
 * [delays] with the distance just measured between [videoId]'s two copies kept beside every delay it
 * has. Another distance than the one kept means another file of the add-on's: a delay set on that
 * copy was heard on the earlier one, and moves by the difference.
 */
export function withShift(delays: SongDelays, videoId: string, shift: number): SongDelays {
  return Object.fromEntries(
    Object.entries(delays).map(([key, entry]) => {
      if (!key.startsWith(`${videoId}|`)) return [key, entry];
      const moved = entry.copy === 'addon' && entry.shift !== undefined ? entry.ms + shift - entry.shift : entry.ms;
      return [key, { ...entry, ms: normalizeLyricsOffsetMs(moved), shift }];
    }),
  );
}

/** One step from [ms], on the grid of [step]: a delay moved to the other copy (+132 ms) lands on a whole step first. */
export function steppedDelay(ms: number, step: number, later: boolean): number {
  const steps = ms / step;
  return normalizeLyricsOffsetMs((later ? Math.floor(steps) + 1 : Math.ceil(steps) - 1) * step);
}

interface SongDelaysState {
  delays: SongDelays;
  /** The list as written, here or on another device: handed back to the profile as it came. */
  text: string;
  set: (videoId: string, source: LyricsResultSource, ms: number) => void;
  /** The add-on's copy of [videoId] was found to hold the same music [shiftMs] later than YouTube's. */
  measured: (videoId: string, shiftMs: number) => void;
  /** The list another device wrote. */
  take: (text: string) => void;
}

function stored(): string {
  try {
    return localStorage.getItem(KEY) ?? '';
  } catch {
    return '';
  }
}

export const useSongDelays = create<SongDelaysState>()((set, get) => {
  const take = (text: string) => {
    try {
      localStorage.setItem(KEY, text);
    } catch {
      // Storage full or blocked: the delay lasts for this visit.
    }
    set({ text, delays: readDelays(text) });
  };
  const text = stored();
  /** The distances measured on this visit: a delay set after one keeps it too. */
  const shifts = new Map<string, number>();
  return {
    text,
    delays: readDelays(text),
    set: (videoId, source, ms) =>
      take(writeDelays(withDelay(get().delays, keyOf(videoId, source), ms, playingCopy(videoId), Math.floor(Date.now() / 1_000), shifts.get(videoId)))),
    measured: (videoId, shiftMs) => {
      shifts.set(videoId, shiftMs);
      const text = writeDelays(withShift(get().delays, videoId, shiftMs));
      if (text !== writeDelays(get().delays)) take(text);
    },
    take,
  };
});

/** Which copy of [videoId] plays, or null when nothing says: not loaded yet, a download, another device. */
function playingCopy(videoId: string, { nowPlaying } = usePlayer.getState()): Copy | null {
  const mode = nowPlaying?.videoId === videoId ? nowPlaying.stream?.mode : undefined;
  return mode === 'addon' ? 'addon' : mode === 'direct' || mode === 'SABR' ? 'youtube' : null;
}

/** The song's own delay with these lyrics. */
export const songDelayMs = (videoId: string, source: LyricsResultSource, delays = useSongDelays.getState().delays): number =>
  delayOn(delays[keyOf(videoId, source)], playingCopy(videoId));

/** Both delays together: what everything that places lyric times on the song's clock goes by. */
export const lyricsDelayMs = (videoId: string, source: LyricsResultSource | null | undefined): number =>
  useLyricsSettings.getState().offsetMs + (source ? songDelayMs(videoId, source) : 0);

export function useSongDelayMs(videoId: string, source: LyricsResultSource | null | undefined): number {
  const entry = useSongDelays((s) => (source ? s.delays[keyOf(videoId, source)] : undefined));
  const copy = usePlayer((s) => playingCopy(videoId, s));
  return delayOn(entry, copy);
}

export function useLyricsDelayMs(videoId: string, source: LyricsResultSource | null | undefined): number {
  return useLyricsSettings((s) => s.offsetMs) + useSongDelayMs(videoId, source);
}

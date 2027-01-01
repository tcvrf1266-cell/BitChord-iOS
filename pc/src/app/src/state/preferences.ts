import { create } from 'zustand';
import type { MusicItem, Shelf, Track } from '@/data/music/types';
import { isPalette, paintAccent, type Palette } from '@/lib/accentPalette';

/**
 * The iPhone's choices that official BitChord for PC doesn't have: pure black, what Home leaves
 * out, a queue without duplicates and the hidden songs. Off until asked for, kept across visits,
 * and carried by the profile under the iPhone's own names (profile.ts).
 */
export interface Preferences {
  /** Black instead of dark grey in the dark theme. */
  pureBlack: boolean;
  /** With [pureBlack], the full-screen player stands on black too, instead of the cover's colours. */
  pureBlackPlayer: boolean;
  hideRecents: boolean;
  hideHomeVideos: boolean;
  hideTopPicks: boolean;
  /** Find Your Mood. */
  hideHomeMoods: boolean;
  /** A song that is queued again moves there instead of playing twice. */
  noDuplicates: boolean;
  /** Play with nothing queued shuffles the downloads, or else Liked Music. */
  shuffleWhenEmpty: boolean;
  /** The player's button to the most replayed part of a song. */
  bestPart: boolean;
  /** A lighter copy while the connection is too slow for the chosen quality. */
  adaptiveQuality: boolean;
  /** Automix never fades a line being sung nor lays one voice over another. */
  automixLyricSafe: boolean;
  /** AutoPlay leaves out what was already played or suggested since the app opened. */
  dontRepeat: boolean;
  /** Up to 25 songs already played, above what comes next. */
  queueHistory: boolean;
  /** The song's length at the end of the seek line, instead of the time left. */
  totalDuration: boolean;
  /** The full-screen player's colours stand still. */
  reduceAnimation: boolean;
  /** The player bar takes a wash of the cover's colour. */
  tintedPlayer: boolean;
  /** The lines around the one being sung are out of focus. */
  lyricsBlur: boolean;
  /** "Mix Album Tracks" was chosen, here or on another device: until then each keeps its own start. */
  albumMixChosen: boolean;
  /** New, which only computers have, is left out of the sidebar. */
  hideNew: boolean;
  /** The listening quiz was answered or skipped, here or on another device of the account. */
  onboardingDone: boolean;
  palette: Palette;
  /** The colour of the custom palette, "#rrggbb"; '' until one is chosen. */
  customAccent: string;
}

const DEFAULTS: Preferences = {
  pureBlack: false,
  pureBlackPlayer: true,
  hideRecents: false,
  hideHomeVideos: false,
  hideTopPicks: false,
  hideHomeMoods: false,
  noDuplicates: false,
  shuffleWhenEmpty: false,
  bestPart: true,
  adaptiveQuality: true,
  automixLyricSafe: false,
  dontRepeat: false,
  queueHistory: false,
  totalDuration: false,
  reduceAnimation: false,
  tintedPlayer: false,
  lyricsBlur: true,
  albumMixChosen: false,
  hideNew: false,
  onboardingDone: false,
  palette: 'apple_music',
  customAccent: '',
};

const KEY = 'bitchord:preferences';
const HIDDEN_KEY = 'bitchord:hidden-songs';

function read(key: string): string {
  try {
    return localStorage.getItem(key) ?? '';
  } catch {
    return '';
  }
}

function write(key: string, value: string): void {
  try {
    localStorage.setItem(key, value);
  } catch {
    // Storage full or blocked: the choice lasts for this visit.
  }
}

function parse(text: string): unknown {
  try {
    return JSON.parse(text);
  } catch {
    return null;
  }
}

function storedPreferences(): Preferences {
  const saved = (parse(read(KEY)) ?? {}) as Partial<Record<keyof Preferences, unknown>>;
  const kept = Object.entries(DEFAULTS).map(([name, value]) => {
    const was = saved[name as keyof Preferences];
    return [name, typeof was === typeof value ? was : value];
  });
  const out = Object.fromEntries(kept) as Preferences;
  return isPalette(out.palette) ? out : { ...out, palette: DEFAULTS.palette };
}

export const usePreferences = create<Preferences & { change: (changes: Partial<Preferences>) => void }>()((set, get) => ({
  ...storedPreferences(),
  change: (changes) => {
    set(changes);
    const { change: _, ...kept } = get();
    write(KEY, JSON.stringify(kept));
  },
}));

/** tokens.css paints the dark theme black under the mark; the palette goes over its accent. */
function paint({ pureBlack, palette, customAccent }: Preferences): void {
  document.documentElement.toggleAttribute('data-black', pureBlack);
  paintAccent(palette, customAccent);
}
if (typeof document !== 'undefined') {
  paint(usePreferences.getState());
  usePreferences.subscribe(paint);
  // Each palette has a colour for the light theme and one for the dark.
  new MutationObserver(() => paint(usePreferences.getState())).observe(document.documentElement, { attributes: true, attributeFilter: ['data-theme'] });
}

/** A hidden song as the iPhone keeps it (HiddenSongs.swift): the id, and what the list shows. */
export interface HiddenSong {
  videoId: string;
  title: string;
  artist: string;
  thumbnailUrl?: string;
  isVideo: boolean;
  /** Seconds since 2001, Apple's reference date. */
  hiddenAt: number;
}

const APPLE_EPOCH_SEC = 978_307_200;
/** The most kept; past it the oldest go. */
export const HIDDEN_LIMIT = 2_000;

export function hiddenFrom(text: string): HiddenSong[] {
  const list = parse(text);
  if (!Array.isArray(list)) return [];
  return list.filter((entry): entry is HiddenSong => {
    const { videoId, title, artist, isVideo, hiddenAt } = (entry ?? {}) as Partial<Record<keyof HiddenSong, unknown>>;
    return typeof videoId === 'string' && !!videoId && typeof title === 'string' && typeof artist === 'string' && typeof isVideo === 'boolean' && typeof hiddenAt === 'number';
  });
}

interface HiddenState {
  /** Newest first. */
  entries: HiddenSong[];
  ids: ReadonlySet<string>;
  /** The list as written, by this computer or by another device: handed back to the profile as it came. */
  text: string;
  hide: (track: Track) => void;
  unhide: (videoId: string) => void;
  unhideAll: () => void;
  /** The list another device wrote. */
  take: (text: string) => void;
}

const heldAs = (text: string) => {
  const entries = hiddenFrom(text);
  return { text, entries, ids: new Set(entries.map((entry) => entry.videoId)) };
};

export const useHidden = create<HiddenState>()((set, get) => {
  const take = (text: string) => {
    write(HIDDEN_KEY, text);
    set(heldAs(text));
  };
  const keep = (entries: HiddenSong[]) => take(JSON.stringify(entries.slice(0, HIDDEN_LIMIT)));
  return {
    ...heldAs(read(HIDDEN_KEY)),
    hide: (track) => {
      if (!track.videoId || get().ids.has(track.videoId)) return;
      const entry: HiddenSong = {
        videoId: track.videoId,
        title: track.title,
        artist: track.artists.map((artist) => artist.name).join(', '),
        ...(track.thumbnail && { thumbnailUrl: track.thumbnail }),
        isVideo: track.video ?? false,
        hiddenAt: Date.now() / 1_000 - APPLE_EPOCH_SEC,
      };
      keep([entry, ...get().entries]);
    },
    unhide: (videoId) => get().ids.has(videoId) && keep(get().entries.filter((entry) => entry.videoId !== videoId)),
    unhideAll: () => keep([]),
    take,
  };
});

const isSong = (item: MusicItem) => item.kind === 'song' || item.kind === 'video';

export const visibleItems = (items: MusicItem[], hidden: ReadonlySet<string>): MusicItem[] =>
  hidden.size ? items.filter((item) => !isSong(item) || !hidden.has(item.id)) : items;

/**
 * Home's shelves without the hidden songs and, when asked, without music videos: a shelf left with
 * nothing goes too.
 */
export function visibleShelves(shelves: Shelf[], hidden: ReadonlySet<string>, hideVideos = false): Shelf[] {
  if (!hidden.size && !hideVideos) return shelves;
  return shelves.flatMap((shelf) => {
    const items = visibleItems(shelf.items, hidden).filter((item) => !hideVideos || item.kind !== 'video');
    if (items.length === shelf.items.length) return [shelf];
    return items.length ? [{ ...shelf, items }] : [];
  });
}

import { create } from 'zustand';
import type { MusicItem, Track } from '@/data/music/types';

/**
 * What is pinned to the top of Home (the iPhone's HomePins.swift): albums, playlists, artists, songs
 * and videos, in the order they were pinned. The profile carries the list as the iPhone writes it,
 * so a pin this app can't open is kept as it came.
 */

/** A page to open, or something to play, as Swift writes the two cases of an enum. */
type StoredPin =
  | { page: { _0: { browseId: string; title: string; subtitle: string; thumbnailUrl?: string; type: 'ALBUM' | 'ARTIST' | 'PLAYLIST' | 'OTHER' } } }
  | { track: { _0: { videoId: string; title: string; subtitle: string; thumbnailUrl?: string; isVideo?: boolean } } };

/** A shelf's worth, with room for every kind. */
export const PIN_LIMIT = 20;
const KEY = 'bitchord:home-pins';
const SPOTIFY = 'spotify:playlist:';

function parse(text: string): unknown[] {
  try {
    const list = JSON.parse(text) as unknown;
    return Array.isArray(list) ? list : [];
  } catch {
    return [];
  }
}

const words = (value: unknown): value is string => typeof value === 'string';

/** The card of a stored pin, or null for one this app has no page for. */
function cardOf(raw: unknown): MusicItem | null {
  const { page, track } = (raw ?? {}) as { page?: { _0?: Record<string, unknown> }; track?: { _0?: Record<string, unknown> } };
  const held = page?._0 ?? track?._0;
  if (!held || !words(held.title)) return null;
  const base = {
    title: held.title,
    subtitle: words(held.subtitle) ? held.subtitle : '',
    artists: [],
    album: null,
    thumbnail: words(held.thumbnailUrl) ? held.thumbnailUrl : null,
    wide: false,
    durationSec: null,
    explicit: false,
  };
  if (track) {
    if (!words(held.videoId) || !held.videoId) return null;
    const artists = base.subtitle ? [{ name: base.subtitle, id: null }] : [];
    return { ...base, artists, kind: held.isVideo === true ? 'video' : 'song', id: held.videoId, wide: held.isVideo === true };
  }
  const id = held.browseId;
  if (!words(id)) return null;
  if (id.startsWith('UC')) return { ...base, kind: 'artist', id };
  if (id.startsWith('MPREb')) return { ...base, kind: 'album', id };
  if (id.startsWith(SPOTIFY)) return { ...base, kind: 'spotify-playlist', id: id.slice(SPOTIFY.length) };
  if (id.startsWith('VL')) return { ...base, kind: 'playlist', id };
  if (id.startsWith('PL') || id.startsWith('OLAK')) return { ...base, kind: 'playlist', id: `VL${id}` };
  return null;
}

/** What makes two pins the same one, whichever way its id is written. */
export const pinKey = (item: Pick<MusicItem, 'kind' | 'id'>) =>
  item.kind === 'song' || item.kind === 'video' ? `track:${item.id}` : item.kind === 'playlist' ? item.id.replace(/^VL/, '') : item.id;

function storedOf(item: MusicItem): StoredPin {
  const shared = { title: item.title, subtitle: item.subtitle, ...(item.thumbnail && { thumbnailUrl: item.thumbnail }) };
  if (item.kind === 'song' || item.kind === 'video') {
    return { track: { _0: { ...shared, videoId: item.id, ...(item.kind === 'video' && { isVideo: true }) } } };
  }
  const type = item.kind === 'album' ? 'ALBUM' : item.kind === 'artist' ? 'ARTIST' : item.kind === 'unknown' ? 'OTHER' : 'PLAYLIST';
  return { page: { _0: { ...shared, browseId: item.kind === 'spotify-playlist' ? SPOTIFY + item.id : item.id, type } } };
}

/** A song as its pin's card, with its artists on the second line as on the phone. */
export const trackPin = (track: Track): MusicItem => ({
  kind: track.video ? 'video' : 'song',
  id: track.videoId,
  title: track.title,
  subtitle: track.artists.map((artist) => artist.name).join(', '),
  artists: track.artists,
  album: track.album,
  thumbnail: track.thumbnail,
  wide: track.video ?? false,
  durationSec: track.durationSec,
  explicit: track.explicit,
});

interface PinState {
  cards: MusicItem[];
  keys: ReadonlySet<string>;
  /** As written, by this computer or by another device. */
  text: string;
  /** Pins the item, or unpins it; 'full' when it was refused: a pin made on purpose is never pushed out. */
  toggle: (item: MusicItem) => 'pinned' | 'unpinned' | 'full';
  take: (text: string) => void;
}

const heldAs = (text: string) => {
  const cards = parse(text).flatMap((raw) => cardOf(raw) ?? []);
  return { text, cards, keys: new Set(cards.map(pinKey)) };
};

function saved(): string {
  try {
    return localStorage.getItem(KEY) ?? '';
  } catch {
    return '';
  }
}

export const usePins = create<PinState>()((set, get) => {
  const take = (text: string) => {
    try {
      localStorage.setItem(KEY, text);
    } catch {
      // Storage full or blocked: it lasts for this visit.
    }
    set(heldAs(text));
  };
  return {
    ...heldAs(saved()),
    take,
    toggle: (item) => {
      const list = parse(get().text);
      const key = pinKey(item);
      const others = list.filter((raw) => {
        const card = cardOf(raw);
        return !card || pinKey(card) !== key;
      });
      if (others.length < list.length) {
        take(JSON.stringify(others));
        return 'unpinned';
      }
      if (list.length >= PIN_LIMIT) return 'full';
      take(JSON.stringify([...list, storedOf(item)]));
      return 'pinned';
    },
  };
});

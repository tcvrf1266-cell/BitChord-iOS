import { create } from 'zustand';
import type { MusicItem, Shelf, Track } from '@/data/music/types';
import type { TopPick } from '@/data/music/topPicks';

/**
 * The artists the listener asked not to be recommended, and what counts as recommending them, as on
 * the iPhone (MutedArtists.swift), whose list the profile carries (`muted_artists_v1`).
 *
 * Out of Home, radio and AutoPlay go songs they are credited on, their releases and their own card.
 * Playlists stay, and so does everything the listener opens or searches for: this says "don't bring
 * them to me", not "hide them".
 */
export interface MutedArtist {
  name: string;
  /** The artist's page, when the song or page named one: right even where two share a name. */
  artistId?: string;
  thumbnailUrl?: string;
  /** Seconds since 2001, Apple's reference date. */
  mutedAt: number;
}

const KEY = 'bitchord:muted-artists';
const APPLE_EPOCH_SEC = 978_307_200;
/** The most kept; past it the oldest go. */
export const MUTED_LIMIT = 500;

/** A name as it is compared: no case, accents or punctuation, and without the " - Topic" and "VEVO" of YouTube's channels. */
export function artistKey(raw: string): string {
  let name = raw.trim().replace(/ - topic$/i, '');
  if (name.length > 4) name = name.replace(/VEVO$/, '');
  const folded = name
    .normalize('NFKD')
    .replace(/\p{M}/gu, '')
    .toLowerCase();
  // A name of signs alone ("!!!") is still a name.
  return folded.split(/[^\p{L}\p{N}]+/u).filter(Boolean).join(' ') || folded.trim();
}

/**
 * Every artist a credit or a card's subtitle names: each part between "•", whole, then split at the
 * commas and the "&"s, so "Simon & Garfunkel" is found both as it stands and as two.
 */
function keysOf(credit: string): string[] {
  return credit.split(/[•·]/).flatMap((part) => [part, ...part.split(',').flatMap((name) => [name, ...name.split(/[&＆]/)])].map(artistKey));
}

export class MutedArtists {
  private readonly names: ReadonlySet<string>;
  private readonly ids: ReadonlySet<string>;

  /** Newest first. */
  constructor(readonly entries: readonly MutedArtist[] = []) {
    this.names = new Set(entries.map(({ name }) => artistKey(name)));
    this.ids = new Set(entries.flatMap(({ artistId }) => artistId ?? []));
  }

  /** Whether this one artist is muted, by page or by name. */
  has(name: string, artistId?: string | null): boolean {
    return Boolean(artistId && this.ids.has(artistId)) || this.names.has(artistKey(name));
  }

  private inCredit(credit: string): boolean {
    return this.names.size > 0 && keysOf(credit).some((key) => key && this.names.has(key));
  }

  private credited(artists: Track['artists']): boolean {
    return artists.some(({ name, id }) => (id && this.ids.has(id)) || this.inCredit(name));
  }

  mutes(track: Track): boolean {
    return this.entries.length > 0 && this.credited(track.artists);
  }

  /** A card on Home: the artist's own, a song or a release with them on it. A playlist never is. */
  mutesItem(item: MusicItem): boolean {
    if (!this.entries.length || item.kind === 'playlist') return false;
    if (item.kind === 'artist') return this.has(item.title, item.id);
    return this.credited(item.artists) || this.inCredit(item.subtitle);
  }

  mutesPick(pick: TopPick): boolean {
    if (!this.entries.length) return false;
    if (pick.kind === 'release') return this.has(pick.artist) || this.mutesItem(pick.item);
    return (pick.kind === 'similar' || pick.kind === 'artist') && this.has(pick.artist, pick.artistId);
  }

  /** [songs] without theirs; all of them when nothing else would be left, since then the station was theirs to begin with. */
  without<T>(songs: T[], trackOf: (song: T) => Track): T[] {
    if (!this.entries.length) return songs;
    const kept = songs.filter((song) => !this.mutes(trackOf(song)));
    return kept.length ? kept : songs;
  }

  /** Shelves without their cards, and without a shelf left with none. */
  shelves(shelves: Shelf[]): Shelf[] {
    if (!this.entries.length) return shelves;
    return shelves.flatMap((shelf) => {
      const items = shelf.items.filter((item) => !this.mutesItem(item));
      if (items.length === shelf.items.length) return [shelf];
      return items.length ? [{ ...shelf, items }] : [];
    });
  }
}

export function mutedFrom(text: string): MutedArtist[] {
  let list: unknown;
  try {
    list = JSON.parse(text);
  } catch {
    return [];
  }
  if (!Array.isArray(list)) return [];
  return list.filter((entry): entry is MutedArtist => {
    const { name, mutedAt } = (entry ?? {}) as Partial<Record<keyof MutedArtist, unknown>>;
    return typeof name === 'string' && !!artistKey(name) && typeof mutedAt === 'number';
  });
}

interface MutedState {
  artists: MutedArtists;
  /** The list as written, here or on another device: handed back to the profile as it came. */
  text: string;
  mute: (artist: { name: string; artistId?: string | null; thumbnailUrl?: string | null }) => void;
  unmute: (name: string, artistId?: string | null) => void;
  unmuteAll: () => void;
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

export const useMuted = create<MutedState>()((set, get) => {
  const take = (text: string) => {
    try {
      localStorage.setItem(KEY, text);
    } catch {
      // Storage full or blocked: the list lasts for this visit.
    }
    set({ text, artists: new MutedArtists(mutedFrom(text)) });
  };
  const keep = (entries: MutedArtist[]) => take(JSON.stringify(entries.slice(0, MUTED_LIMIT)));
  const others = (name: string, artistId?: string | null) =>
    get().artists.entries.filter((entry) => artistKey(entry.name) !== artistKey(name) && !(artistId && entry.artistId === artistId));
  const text = stored();
  return {
    text,
    artists: new MutedArtists(mutedFrom(text)),
    mute: ({ name, artistId, thumbnailUrl }) => {
      if (!artistKey(name)) return;
      const entry = { name, ...(artistId && { artistId }), ...(thumbnailUrl && { thumbnailUrl }), mutedAt: Date.now() / 1_000 - APPLE_EPOCH_SEC };
      keep([entry, ...others(name, artistId)]);
    },
    unmute: (name, artistId) => keep(others(name, artistId)),
    unmuteAll: () => keep([]),
    take,
  };
});

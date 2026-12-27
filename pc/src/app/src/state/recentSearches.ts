import { create } from 'zustand';
import { hrefFor } from '@/components/music/links';
import type { MusicItem } from '@/data/music/types';

/**
 * What was opened or played from Search lately, newest first (the iPhone's SearchHistory.swift):
 * the things themselves and not the words typed, so one click goes straight back to them. Kept on
 * this computer only, as on the phones.
 */

/** Deep enough to be useful, short enough to be scanned. */
export const RECENT_LIMIT = 20;
const KEY = 'bitchord:recent-searches';
const KINDS: ReadonlySet<MusicItem['kind']> = new Set(['song', 'video', 'album', 'artist', 'playlist']);

const same = (a: MusicItem, b: MusicItem) => a.id.toLowerCase() === b.id.toLowerCase();

function read(): MusicItem[] {
  try {
    const list = JSON.parse(localStorage.getItem(KEY) ?? '[]') as MusicItem[];
    return Array.isArray(list)
      ? list.filter((item) => item && typeof item.id === 'string' && typeof item.title === 'string' && Array.isArray(item.artists) && KINDS.has(item.kind))
      : [];
  } catch {
    return [];
  }
}

interface RecentSearches {
  items: MusicItem[];
  record: (item: MusicItem) => void;
  remove: (item: MusicItem) => void;
  /** Empties the list and answers what was in it, for [restore]. */
  clear: () => MusicItem[];
  /** Puts a cleared list back, under whatever was opened since. */
  restore: (items: MusicItem[]) => void;
}

export const useRecentSearches = create<RecentSearches>()((set, get) => {
  const save = (items: MusicItem[]) => {
    const kept = items.slice(0, RECENT_LIMIT);
    set({ items: kept });
    try {
      localStorage.setItem(KEY, JSON.stringify(kept));
    } catch {
      // Storage full or blocked: the list lasts for this visit.
    }
  };
  return {
    items: read(),
    record: (item) => {
      if (KINDS.has(item.kind)) save([item, ...get().items.filter((other) => !same(other, item))]);
    },
    remove: (item) => save(get().items.filter((other) => !same(other, item))),
    clear: () => {
      const { items } = get();
      save([]);
      return items;
    },
    restore: (items) => save([...get().items, ...items.filter((item) => !get().items.some((other) => same(other, item)))]),
  };
});

/** The result a click on [link] opens, or null when the link goes elsewhere (an artist's name under a song). */
export function resultAt(link: string, results: MusicItem[]): MusicItem | null {
  return results.find((item) => hrefFor(item) === link) ?? null;
}

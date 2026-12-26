import { create } from 'zustand';

/**
 * "Tabs and sections" (the iPhone's TabLayout.swift): what the sidebar, Home, the Library and
 * Explore show, and in what order. The profile carries it as the iPhone writes it, so a list or an
 * entry this app has no use for is kept as it came, and nothing the iPhone doesn't know is added:
 * it reads the whole layout or none of it.
 */
export interface LayoutItem<Id> {
  id: Id;
  visible: boolean;
}

/** AppTab's numbers. */
export const TAB = { home: 0, explore: 1, library: 2, search: 3, radio: 4 } as const;

export interface Layout {
  tabs: LayoutItem<number>[];
  home: LayoutItem<string>[];
  library: LayoutItem<string>[];
  /** Explore's sections by title, as last seen: YouTube Music decides which there are. */
  explore: LayoutItem<string>[];
}

export type LayoutList = keyof Layout;

const TABS = [TAB.home, TAB.explore, TAB.radio, TAB.library, TAB.search];
const HOME = ['replay', 'pinned', 'recents', 'topPicks', 'moods', 'feed'];
const LIBRARY = ['replay', 'onDevice', 'account'];

function itemsOf<Id extends string | number>(raw: unknown, type: 'string' | 'number'): LayoutItem<Id>[] {
  if (!Array.isArray(raw)) return [];
  const seen = new Set<Id>();
  return raw.filter((item): item is LayoutItem<Id> => {
    const { id, visible } = (item ?? {}) as Partial<LayoutItem<Id>>;
    return typeof id === type && typeof visible === 'boolean' && !seen.has(id!) && !!seen.add(id!);
  });
}

/** What the list lacks goes back to its own place, shown. */
function completed<Id>(stored: LayoutItem<Id>[], all: Id[]): LayoutItem<Id>[] {
  const out = [...stored];
  all.forEach((id, at) => {
    if (!stored.some((item) => item.id === id)) out.splice(Math.min(at, out.length), 0, { id, visible: true });
  });
  return out;
}

export function layoutFrom(text: string): Layout {
  let raw: Partial<Record<LayoutList, unknown>> = {};
  try {
    raw = (JSON.parse(text) as typeof raw | null) ?? {};
  } catch {
    // Never made, or not one: the way it always was.
  }
  return {
    tabs: completed(itemsOf<number>(raw.tabs, 'number'), TABS),
    home: completed(itemsOf<string>(raw.home, 'string'), HOME),
    library: completed(itemsOf<string>(raw.library, 'string'), LIBRARY),
    explore: itemsOf<string>(raw.explore, 'string'),
  };
}

const KEY = 'bitchord:tab-layout';

function saved(): string {
  try {
    return localStorage.getItem(KEY) ?? '';
  } catch {
    return '';
  }
}

interface LayoutState extends Layout {
  /** As written, by this computer or by another device; '' until somebody changes something. */
  text: string;
  take: (text: string) => void;
  show: (list: LayoutList, id: string | number, visible: boolean) => void;
  /** Puts [id] where [before] is, or at the end; the rest keep their order. */
  move: (list: LayoutList, id: string | number, before: string | number | null) => void;
  /** Explore's titles as they loaded, so that the editor can list them. */
  noteExplore: (titles: string[]) => void;
  reset: () => void;
}

export const useLayout = create<LayoutState>()((set, get) => {
  const take = (text: string) => {
    try {
      localStorage.setItem(KEY, text);
    } catch {
      // Storage full or blocked: it lasts for this visit.
    }
    set({ text, ...layoutFrom(text) });
  };
  const write = (changes: Partial<Layout>) => {
    const { tabs, home, library, explore } = { ...get(), ...changes };
    take(JSON.stringify({ tabs, home, library, explore }));
  };
  const text = saved();
  return {
    text,
    ...layoutFrom(text),
    take,
    show: (list, id, visible) => write({ [list]: get()[list].map((item) => (item.id === id ? { ...item, visible } : item)) }),
    move: (list, id, before) => {
      const items: LayoutItem<string | number>[] = [...get()[list]];
      const from = items.findIndex((item) => item.id === id);
      if (from < 0 || id === before) return;
      const [moved] = items.splice(from, 1);
      const at = before === null ? -1 : items.findIndex((item) => item.id === before);
      items.splice(at < 0 ? items.length : at, 0, moved!);
      if (list === 'home') {
        // Nothing under the endless feed would ever scroll into view.
        const feed = items.findIndex((item) => item.id === 'feed');
        items.push(...items.splice(feed, 1));
      }
      write({ [list]: items });
    },
    noteExplore: (titles) => {
      const { explore } = get();
      const fresh = titles.filter((title) => !explore.some((item) => item.id === title));
      // Listed for the editor only: seeing a page isn't a change to share.
      if (fresh.length) set({ explore: [...explore, ...fresh.map((id) => ({ id, visible: true }))] });
    },
    reset: () => {
      const all = <Id>(ids: Id[]) => ids.map((id) => ({ id, visible: true }));
      write({ tabs: all(TABS), home: all(HOME), library: all(LIBRARY), explore: all(get().explore.map((item) => item.id)) });
    },
  };
});

export const shown = <Id>(list: LayoutItem<Id>[], id: Id) => list.find((item) => item.id === id)?.visible ?? true;

/** [things] in the listener's order without the hidden ones; one not seen before goes last, shown. */
export function arranged<T, Id>(things: T[], idOf: (thing: T) => Id, order: LayoutItem<Id>[]): T[] {
  const rank = new Map(order.map((item, at) => [item.id, at]));
  return things
    .filter((thing) => shown(order, idOf(thing)))
    .map((thing, at) => ({ thing, at, rank: rank.get(idOf(thing)) ?? Infinity }))
    .sort((a, b) => (a.rank === b.rank ? a.at - b.at : a.rank - b.rank))
    .map(({ thing }) => thing);
}

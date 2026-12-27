import type { MusicItem } from './types';

/** A "Mixed for you" card, with the title YouTube Music gives it in English. */
export interface KeyedMix {
  item: MusicItem;
  english: string;
}

export interface MixSections {
  /** The named mixes everyone gets, in a fixed order. */
  stations: MusicItem[];
  /** The listener's own My Mixes. */
  yours: MusicItem[];
  /** A mood's mixes under one heading, its Supermix first. */
  moods: { name: string; items: MusicItem[] }[];
}

const SIGNATURE = ['my supermix', 'discover mix', 'new release mix', 'replay mix', 'archive mix', 'liked music'];

/** What the shown titles of a mood's numbered mixes have in common, up to the number. */
function heading(english: string, members: { order: number; mix: KeyedMix }[]): string {
  if (members.every(({ mix }) => mix.item.title.trim() === mix.english.trim())) return english;
  const first = members[0]?.mix.item.title.trim() ?? english;
  const numbered = members.filter(({ order }) => order > 0).map(({ mix }) => mix.item.title.trim());
  let common = numbered[0] ?? first;
  for (const title of numbered) while (!title.startsWith(common)) common = common.slice(0, -1);
  common = common.replace(/[^\p{L}]+$/u, '');
  return common.length >= 2 ? common : first;
}

/**
 * Sorts the cards into the Radio page's three kinds by their English titles, which say what kind of
 * mix each is in every language (the phone's MixesScreen.groupMixes).
 */
export function groupMixes(mixes: readonly KeyedMix[]): MixSections {
  const seen = new Set<string>();
  const stations: { rank: number; item: MusicItem }[] = [];
  const yours: MusicItem[] = [];
  const moods = new Map<string, { english: string; members: { order: number; mix: KeyedMix }[] }>();
  const addMood = (english: string, order: number, mix: KeyedMix) => {
    const key = english.toLowerCase();
    if (!moods.has(key)) moods.set(key, { english, members: [] });
    moods.get(key)!.members.push({ order, mix });
  };
  for (const mix of mixes) {
    if (seen.has(mix.item.id)) continue;
    seen.add(mix.item.id);
    const title = mix.english.trim();
    const rank = SIGNATURE.indexOf(title.toLowerCase());
    const supermix = /^(.+) supermix$/i.exec(title)?.[1];
    const numbered = /^(.+?) mix ?(\d+)$/i.exec(title);
    if (rank >= 0) stations.push({ rank, item: mix.item });
    else if (supermix) addMood(supermix.trim(), 0, mix);
    else if (numbered && numbered[1]!.toLowerCase() !== 'my') addMood(numbered[1]!.trim(), Number(numbered[2]), mix);
    else yours.push(mix.item);
  }
  return {
    stations: stations.sort((a, b) => a.rank - b.rank).map((s) => s.item),
    yours,
    moods: [...moods.values()].map(({ english, members }) => {
      members.sort((a, b) => a.order - b.order);
      return { name: heading(english, members), items: members.map(({ mix }) => mix.item) };
    }),
  };
}

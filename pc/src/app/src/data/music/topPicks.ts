import { fetchArtist, fetchLibrary, fetchMixes, fetchMoodShelves, fetchPlaylist, fetchPlaylistSongs, fetchRadio } from './api';
import { moodId } from '../remoteValues';
import type { KeyedMix } from './mixes';
import type { ArtistPage, MusicItem, Shelf, Track } from './types';

/**
 * Home's "Top Picks for You" and "Find Your Mood", the iPhone's (TopPicks.swift): the row is built
 * from what the account already tells YouTube Music, and the queue behind a card is asked for only
 * when it is clicked.
 */
export type Mood = 'energy' | 'relax' | 'feelingBlue' | 'feelGood' | 'focus' | 'heartbreak' | 'love';
export const MOODS: readonly Mood[] = ['energy', 'relax', 'feelingBlue', 'feelGood', 'focus', 'heartbreak', 'love'];

/**
 * YouTube Music's mood category behind each and the words of the shelves inside that fit. A
 * category's id is the same in every language but YouTube changes it now and then (four of them in
 * December 2026), so its English name is there to find it again.
 */
const CATEGORY: Record<Mood, { name: string; params: string; words: string[] }> = {
  energy: { name: 'Energize', params: 'ggMPOg1uX2lRZUZiMnNrQnJW', words: [] },
  relax: { name: 'Chill', params: 'ggMPOg1uX1JOQWZFeDByc2Jm', words: ['unwind', 'peaceful', 'relaxing', 'laidback'] },
  feelingBlue: { name: 'Sad', params: 'ggMPOg1uX3NISTh4UmtWcFgz', words: ['sad', 'melanchol', 'lonely'] },
  feelGood: { name: 'Feel good', params: 'ggMPOg1uXzZQbDB5eThLRTQ3', words: [] },
  focus: { name: 'Focus', params: 'ggMPOg1uX0NvNGNhWThMYWRh', words: [] },
  heartbreak: { name: 'Sad', params: 'ggMPOg1uX3NISTh4UmtWcFgz', words: ['heartbreak', 'breakup', 'break-up', 'broken', 'heartache'] },
  love: { name: 'Romance', params: 'ggMPOg1uX1JCQnB2QXVYVEIz', words: [] },
};

export type TopPick = { images: string[] } & (
  | { kind: 'release'; artist: string; item: MusicItem }
  /** The account's own station: My Supermix, or a radio off the last song. */
  | { kind: 'station'; playlist?: string; seed?: string }
  | { kind: 'mood'; mood: Mood }
  /** An artist and the people their fans also play. */
  | { kind: 'similar'; artist: string; artistId: string; seed: string }
  /** One artist on their own, shuffled. */
  | { kind: 'artist'; artist: string; artistId: string; audience: string | null }
  | { kind: 'newReleases'; title: string; subtitle: string; playlist: string }
  /** What the listener hasn't played yet: Discover Mix, or a radio off their first artist without [heard]. */
  | { kind: 'discovery'; playlist?: string; seed?: string; artist?: string; heard?: string[] }
);

export const pickId = (pick: TopPick): string =>
  `${pick.kind}:${'mood' in pick ? pick.mood : 'item' in pick ? pick.item.id : 'artistId' in pick ? pick.artistId : ''}`;

const HOURS: readonly (readonly [from: number, moods: readonly Mood[]])[] = [
  [23, ['relax', 'feelingBlue', 'heartbreak', 'love']],
  [20, ['love', 'relax', 'heartbreak', 'feelGood']],
  [17, ['energy', 'feelGood', 'relax']],
  [12, ['feelGood', 'focus', 'energy', 'relax']],
  [9, ['focus', 'feelGood', 'energy']],
  [5, ['energy', 'feelGood', 'focus']],
  [0, ['relax', 'feelingBlue', 'heartbreak', 'love']],
];

const anyOf = <T>(list: readonly T[], random: () => number): T => list[Math.min(list.length - 1, Math.floor(random() * list.length))]!;

/** One suited to the hour most of the time, any of the seven otherwise. */
export function moodFor(hour: number, random = Math.random): Mood {
  return anyOf(random() < 0.7 ? HOURS.find(([from]) => hour >= from)![1] : MOODS, random);
}

export function shuffled<T>(list: readonly T[], random = Math.random): T[] {
  const out = [...list];
  for (let i = out.length - 1; i > 0; i--) {
    const j = Math.floor(random() * (i + 1));
    [out[i], out[j]] = [out[j]!, out[i]!];
  }
  return out;
}

/** The listener's artists by their history, the recent end weighing more. */
export function rankArtists(history: readonly Track[]): { id: string; name: string }[] {
  const scores = new Map<string, { name: string; score: number }>();
  history.forEach((track, i) => {
    const artist = track.artists.find(({ id }) => id?.startsWith('UC'));
    if (!artist || !artist.name || /^various artists$/i.test(artist.name)) return;
    const kept = scores.get(artist.id!) ?? { name: artist.name, score: 0 };
    kept.score += 1.5 - (0.5 * i) / history.length;
    scores.set(artist.id!, kept);
  });
  return [...scores].sort(([, a], [, b]) => b.score - a.score).map(([id, { name }]) => ({ id, name }));
}

/** [count] of [ranked] at random, the higher one sits the likelier. */
export function weightedSample<T>(ranked: readonly T[], count: number, random = Math.random): T[] {
  const pool = ranked.map((item, i) => ({ item, weight: ranked.length - i }));
  const out: T[] = [];
  while (out.length < count && pool.length) {
    let roll = random() * pool.reduce((sum, { weight }) => sum + weight, 0);
    const at = pool.findIndex(({ weight }) => (roll -= weight) <= 0);
    out.push(pool.splice(Math.max(at, 0), 1)[0]!.item);
  }
  return out;
}

const images = (...from: (string | null | undefined)[]) => from.filter((image): image is string => !!image);
const yearOf = (text: string) => Number([...text.matchAll(/\d{4}/g)].map(([year]) => Number(year)).filter((year) => year >= 1900 && year <= 2100).at(-1) ?? 0);

/** The newest release of these artists: each release shelf is newest first, so only its first card counts. */
export function latestRelease(pages: readonly ArtistPage[]): TopPick | null {
  const candidates = pages.flatMap((page, rank) =>
    page.shelves.flatMap(({ items: [item] }) =>
      item?.kind === 'album' && item.id.startsWith('MPRE')
        ? [{ rank, artist: page.name, item, year: yearOf(item.subtitle), single: /\b(single|singolo)\b/i.test(item.subtitle) ? 1 : 0 }]
        : [],
    ),
  );
  // Within a year a single wins: a bare "album" on a big artist's page is often one of YouTube's own compilations.
  const [best] = candidates.sort((a, b) => b.year - a.year || b.single - a.single || a.rank - b.rank);
  return best ? { kind: 'release', artist: best.artist, item: best.item, images: images(best.item.thumbnail) } : null;
}

function similar(page: ArtistPage | undefined): TopPick | null {
  const seed = page?.topSongs[0]?.videoId;
  if (!page || !seed) return null;
  const fans = page.shelves.find(({ items }) => items.length > 0 && items.every(({ kind }) => kind === 'artist'))?.items ?? [];
  const faces = fans.filter(({ id }) => id !== page.id).map(({ thumbnail }) => thumbnail);
  return { kind: 'similar', artist: page.name, artistId: page.id, seed, images: images(page.heroImage, ...images(...faces).slice(0, 2)) };
}

/** My Supermix, Discover Mix and New Release Mix, by their English titles. */
const mixCalled = (mixes: readonly KeyedMix[], word: string) =>
  mixes.find(({ item, english }) => item.id.replace(/^VL/, '').startsWith('RDTMAK') && english.toLowerCase().includes(word))?.item;

export async function buildTopPicks(now = new Date(), random = Math.random): Promise<TopPick[]> {
  const [history, mixes] = await Promise.all([
    fetchLibrary('recent').then(({ data }) => data.tracks, () => [] as Track[]),
    fetchMixes().catch(() => [] as KeyedMix[]),
  ]);
  const artists = weightedSample(rankArtists(history).slice(0, 10), 3, random);
  const pages = (await Promise.all(artists.map(({ id, name }) => fetchArtist(id).then((page) => ({ ...page, name: page.name || name }), () => null)))).filter(
    (page): page is ArtistPage => !!page,
  );
  const [supermix, discover, releases] = ['supermix', 'discover', 'new release'].map((word) => mixCalled(mixes, word));
  const [first, second, third] = pages;

  const rest: (TopPick | null)[] = [
    supermix
      ? { kind: 'station', playlist: supermix.id, images: images(supermix.thumbnail) }
      : history[0]
        ? { kind: 'station', seed: history[0].videoId, images: images(history[0].thumbnail) }
        : null,
    { kind: 'mood', mood: moodFor(now.getHours(), random), images: [] },
    similar(first),
    second?.topSongs.length ? { kind: 'artist', artist: second.name, artistId: second.id, audience: second.audience, images: images(second.heroImage) } : null,
    releases ? { kind: 'newReleases', title: releases.title, subtitle: releases.subtitle, playlist: releases.id, images: images(releases.thumbnail) } : null,
    similar(third),
    discover
      ? { kind: 'discovery', playlist: discover.id, images: images(discover.thumbnail) }
      : first?.topSongs[0]
        ? { kind: 'discovery', artist: first.name, seed: first.topSongs[0].videoId, heard: history.slice(0, 200).map(({ videoId }) => videoId), images: images(first.heroImage) }
        : null,
  ];
  const picks = [latestRelease(pages), ...shuffled(rest, random)].filter((pick): pick is TopPick => !!pick);
  // A mood alone, with nothing of the listener's around it, isn't a pick.
  return picks.length > 1 ? picks : [];
}

const once = (tracks: readonly Track[]) => [...new Map(tracks.map((track) => [track.videoId, track])).values()];

/** A playlist's songs: as a watch queue, or off its page when YouTube gives none. */
async function songsOf(id: string): Promise<Track[]> {
  const songs = await fetchPlaylistSongs(id).catch(() => []);
  return songs.length ? songs : (await fetchPlaylist(id)).page.tracks;
}

/** A mood's station: three playlists from the shelf of its category that fits it best, mixed. */
export async function moodQueue(mood: Mood, random = Math.random): Promise<Track[]> {
  const { words, ...category } = CATEGORY[mood];
  const playlists = (shelf: Shelf) => shelf.items.filter(({ kind, id }) => kind === 'playlist' && id.startsWith('VL'));
  const score = (shelf: Shelf) => words.filter((word) => shelf.title.toLowerCase().includes(word)).length;
  const known = { ...category, params: moodId(category.name, category.params) };
  const candidates = (await fetchMoodShelves(known)).filter((shelf) => playlists(shelf).length);
  if (!candidates.length) return [];
  const best = Math.max(...candidates.map(score));
  const shelf = anyOf(candidates.filter((candidate) => score(candidate) === best), random);
  const chosen = shuffled(playlists(shelf).slice(0, 6), random).slice(0, 3);
  const lists = await Promise.all(chosen.map(({ id }) => songsOf(id).catch(() => [])));
  return shuffled(once(lists.flat()), random).slice(0, 60);
}

/** Below this a station with the known songs taken out would be over before it got going. */
const FRESH_ENOUGH = 12;

/** The songs behind a card; a release opens its page instead. */
export async function pickQueue(pick: TopPick): Promise<Track[]> {
  switch (pick.kind) {
    case 'release':
      return [];
    case 'mood':
      return moodQueue(pick.mood);
    case 'artist': {
      const page = await fetchArtist(pick.artistId);
      const all = page.topSongsSeeAll?.browseId.startsWith('VL') ? await fetchPlaylist(page.topSongsSeeAll.browseId).catch(() => null) : null;
      return shuffled(all?.page.tracks.length ? all.page.tracks : page.topSongs).slice(0, 60);
    }
    case 'newReleases':
      return songsOf(pick.playlist);
    default: {
      const playlist = 'playlist' in pick ? pick.playlist : undefined;
      if (playlist) return shuffled(await songsOf(playlist));
      const songs = pick.seed ? (await fetchRadio(pick.seed)).candidates.map(({ track }) => track) : [];
      if (pick.kind !== 'discovery') return songs;
      const artist = pick.artist?.toLowerCase();
      const fresh = songs.filter((song) => !pick.heard?.includes(song.videoId) && !song.artists.some(({ name }) => artist && name.toLowerCase().includes(artist)));
      return fresh.length >= FRESH_ENOUGH ? shuffled(fresh) : songs;
    }
  }
}

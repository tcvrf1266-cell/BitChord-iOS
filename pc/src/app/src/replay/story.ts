import type { HeardSong, ReplayPeriod, ReplaySummary } from '@/desktop';
import { artistCount, clock, day, grouped, periodName, plays, songCount, time } from './words';

/**
 * The Replay as a run of cards, as on the iPhone (Replay/ReplayModel.swift):
 * which cards there are, what each says and which colours light it. The drawing
 * is poster.ts's, the same on the screen and in the picture that is shared.
 */

/** In the order they are shown. 'everything' is the whole Replay on one card. */
export const STORY_PAGES = ['intro', 'minutes', 'artists', 'songs', 'albums', 'genres', 'habits', 'summary', 'everything'] as const;
export type StoryPage = (typeof STORY_PAGES)[number];

/** A chart with nothing in it has no card: an empty one reads as something lost. */
export function storyPages(summary: ReplaySummary): StoryPage[] {
  return STORY_PAGES.filter((page) => {
    if (page === 'artists' || page === 'albums' || page === 'genres') return summary[page].length > 0;
    return true;
  });
}

/** One line of a chart. */
export interface StoryRow {
  title: string;
  subtitle: string | null;
  art: string | null;
  ms: number;
  plays: number;
}

const songRow = (song: HeardSong & { ms: number; plays: number }): StoryRow => ({ ...song, subtitle: song.artist || null });

export function rowsOf(summary: ReplaySummary, page: 'songs' | 'artists' | 'albums' | 'genres', length = 5): StoryRow[] {
  return page === 'songs' ? summary.songs.slice(0, length).map(songRow) : summary[page].slice(0, length);
}

/** Degrees around the colour wheel, so that no two cards in a run look alike. */
const HUES: Record<StoryPage, number> = { intro: 0, minutes: 40, songs: 95, artists: 145, albums: 195, genres: 240, habits: 285, summary: 325, everything: 0 };
export const storyHue = (page: StoryPage) => HUES[page];

/** The picture a card takes its colours from: its number one's, or one of the Replay's in turn. */
export function storyArt(summary: ReplaySummary, page: StoryPage): string | null {
  if (page === 'songs' || page === 'artists' || page === 'albums') {
    const own = summary[page][0]?.art;
    if (own) return own;
  }
  const all = [...summary.songs, ...summary.artists, ...summary.albums].flatMap((row) => row.art ?? []);
  const pool = [...new Set(all)];
  return pool[STORY_PAGES.indexOf(page) % STORY_PAGES.indexOf('everything') % pool.length] ?? null;
}

/** The pile of covers and faces on the opening cards. */
export function collage(summary: ReplaySummary): { covers: string[]; faces: string[] } {
  const covers = [...new Set(summary.songs.flatMap((song) => song.art ?? []))].slice(0, 3);
  const faces = [...new Set(summary.artists.flatMap((artist) => artist.art ?? []))].filter((art) => !covers.includes(art)).slice(0, 3);
  return { covers, faces };
}

/** "Replay'26" for a year; a month, a week and "All time" are spelt out. */
export function storyTitle(period: ReplayPeriod): string {
  const name = periodName(period);
  return period === 'year' ? `Replay’${name.slice(-2)}` : `Replay · ${name}`;
}

/** The card's sentence. What stands between asterisks is the loud part of it. */
export function headline(summary: ReplaySummary, page: StoryPage): string {
  switch (page) {
    case 'intro':
      return 'Your *Replay* is ready.';
    case 'minutes':
      return `You spent *${grouped(summary.totalMs / 60_000)} minutes* with music.`;
    case 'songs':
      return `In total, *${plays(summary.totalPlays)}* filled your days.`;
    case 'artists':
      return 'Among them all, *one artist* kept coming back.';
    case 'albums':
      return 'This time, *one album* held your attention.';
    case 'genres':
      return 'Together, *your genres* shaped your sound.';
    case 'habits':
      return `You explored *${songCount(summary.distinctSongs)}* and *${artistCount(summary.distinctArtists)}*.`;
    case 'summary':
      return 'All of it *in five lines*.';
    case 'everything':
      return '';
  }
}

export interface Run {
  text: string;
  loud: boolean;
}

/** A headline's words, each with its weight. */
export function wordsOf(sentence: string): Run[][] {
  // "*Replay*." is one word of two weights: the full stop is not loud.
  const words: Run[][] = [];
  let open = false;
  sentence.split('*').forEach((part, i) => {
    part.split(/\s+/).forEach((text, j) => {
      if (j > 0) open = false;
      if (!text) return;
      const run = { text, loud: i % 2 === 1 };
      if (open) words.at(-1)!.push(run);
      else words.push([run]);
      open = true;
    });
  });
  return words;
}

/** The habits card's figures. */
export function habits(summary: ReplaySummary): { value: string; label: string }[] {
  const figures = [];
  if (summary.distinctAlbums > 0) figures.push({ value: grouped(summary.distinctAlbums), label: 'Different albums' });
  if (summary.busiestDay) figures.push({ value: day(summary.busiestDay), label: `Your biggest day: ${time(summary.busiestDayMs)}` });
  if (summary.peakHour !== null) figures.push({ value: clock(summary.peakHour), label: 'When you listen most' });
  return figures;
}

export function recap(summary: ReplaySummary): { label: string; value: string }[] {
  const { songs, artists, albums, genres } = summary;
  return [
    { label: 'Minutes', value: grouped(summary.totalMs / 60_000) },
    ...(songs[0] ? [{ label: 'Top song', value: songs[0].title }] : []),
    ...(artists[0] ? [{ label: 'Top artist', value: artists[0].title }] : []),
    ...(albums[0] ? [{ label: 'Top album', value: albums[0].title }] : []),
    ...(genres[0] ? [{ label: 'Top genre', value: genres[0].title }] : []),
  ];
}

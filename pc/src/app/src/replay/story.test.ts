import { describe, expect, it } from 'vitest';
import type { ReplaySummary } from '@/desktop';
import { turned } from './poster';
import { collage, habits, headline, STORY_PAGES, storyArt, storyPages, storyTitle, wordsOf } from './story';

const song = (id: string, art: string | null) => ({ id, title: id, artist: 'A', artistId: null, album: null, albumId: null, art, ms: 60_000, plays: 1 });
const row = (title: string, art: string | null = null) => ({ title, subtitle: null, art, browseId: null, ms: 60_000, plays: 1 });

const summary = (parts: Partial<ReplaySummary> = {}): ReplaySummary => ({
  period: 'year',
  totalMs: 90 * 60_000,
  totalPlays: 30,
  songs: [song('one', 'cover1'), song('two', 'cover1'), song('three', 'cover2')],
  artists: [row('Mina', 'face1'), row('Celentano', 'cover2')],
  albums: [row('Studio Uno')],
  genres: [row('pop')],
  distinctSongs: 3,
  distinctArtists: 1,
  distinctAlbums: 1,
  peakHour: 21,
  busiestDay: '2026-12-03',
  busiestDayMs: 60_000,
  since: '2026-10',
  ...parts,
});

describe('the Replay’s cards', () => {
  it('leaves out a chart with nothing in it', () => {
    expect(storyPages(summary())).toEqual([...STORY_PAGES]);
    expect(storyPages(summary({ albums: [], genres: [] }))).toEqual(['intro', 'minutes', 'artists', 'songs', 'habits', 'summary', 'everything']);
  });

  it('lights a chart with its number one and the others with every picture in turn', () => {
    expect(storyArt(summary(), 'artists')).toBe('face1');
    expect(new Set(['intro', 'minutes', 'habits', 'summary'].map((page) => storyArt(summary(), page as 'intro')))).toEqual(new Set(['cover1', 'cover2']));
    expect(storyArt(summary({ songs: [song('one', null)], artists: [], albums: [] }), 'intro')).toBeNull();
  });

  it('shows no picture twice in the pile', () => {
    expect(collage(summary())).toEqual({ covers: ['cover1', 'cover2'], faces: ['face1'] });
  });

  it('counts one as one', () => {
    expect(headline(summary(), 'habits')).toBe('You explored *3 songs* and *1 artist*.');
  });

  it('keeps a full stop on the word before it, in its own weight', () => {
    expect(wordsOf('Your *Replay* is *ready now*.')).toEqual([
      [{ text: 'Your', loud: false }],
      [{ text: 'Replay', loud: true }],
      [{ text: 'is', loud: false }],
      [{ text: 'ready', loud: true }],
      [
        { text: 'now', loud: true },
        { text: '.', loud: false },
      ],
    ]);
  });

  it('says only the habits it knows', () => {
    expect(habits(summary({ distinctAlbums: 0, busiestDay: null })).map(({ label }) => label)).toEqual(['When you listen most']);
  });

  it('shortens a year in the title and spells out the rest', () => {
    expect(storyTitle('year')).toMatch(/^Replay’\d\d$/);
    expect(storyTitle('always')).toBe('Replay · All time');
  });

  it('turns a colour around the wheel and back', () => {
    const colour = [0.6, 0.2, 0.3] as [number, number, number];
    turned(colour, 0).forEach((part, i) => expect(part).toBeCloseTo(colour[i]!, 2));
    expect(turned(colour, 180)[0]).toBeLessThan(colour[0]);
  });
});

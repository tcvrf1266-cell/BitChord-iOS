import { beforeEach, describe, expect, it, vi } from 'vitest';
import type { MusicItem, Track } from '@/data/music/types';

const saved = new Map<string, string>();
vi.stubGlobal('localStorage', { getItem: (key: string) => saved.get(key) ?? null, setItem: (key: string, value: string) => void saved.set(key, value) });
const { MUTED_LIMIT, MutedArtists, mutedFrom, useMuted } = await import('./mutedArtists');

const drake = new MutedArtists([{ name: 'Drake', artistId: 'UCdrake', mutedAt: 1 }]);
const song = (artist: string, id: string | null = null) => ({ videoId: artist, title: 't', artists: [{ name: artist, id }] }) as Track;
const same = (track: Track) => track;

beforeEach(() => useMuted.getState().unmuteAll());

/** The iPhone's MutedArtistsTests. */
describe('artists not to recommend', () => {
  it('mute nobody until the listener says so', () => {
    const none = new MutedArtists();
    expect(none.mutes(song('Drake'))).toBe(false);
    expect(none.without([song('Drake')], same)).toHaveLength(1);
  });

  it('take away every song they are credited on', () => {
    for (const credit of ['Drake', 'drake', 'Future, Drake & Tems', 'Future & Drake', 'Drake - Topic', 'DrakeVEVO']) {
      expect(drake.mutes(song(credit)), credit).toBe(true);
    }
    expect(drake.mutes(song('Aubrey Graham', 'UCdrake'))).toBe(true);
    for (const credit of ['Nick Drake', 'Drake Bell', 'Future', '']) expect(drake.mutes(song(credit)), credit).toBe(false);
  });

  it('find a pair as it stands, accents aside', () => {
    const pair = new MutedArtists([{ name: 'Simon & Garfunkel', mutedAt: 1 }]);
    expect(pair.mutes(song('Simon & Garfunkel'))).toBe(true);
    expect(pair.mutes(song('Paul Simon'))).toBe(false);
    expect(new MutedArtists([{ name: 'Beyoncé', mutedAt: 1 }]).mutes(song('Beyonce'))).toBe(true);
  });

  it('leave Home without their cards, but with the playlists', () => {
    const card = (kind: MusicItem['kind'], id: string, title: string, subtitle: string) => ({ kind, id, title, subtitle, artists: [] }) as unknown as MusicItem;
    const shelf = (title: string, ...items: MusicItem[]) => ({ title, strapline: null, layout: 'square' as const, items, seeAll: null });
    const left = drake.shelves([
      shelf(
        'For you',
        card('song', 'v1', 'One Dance', 'Drake • 3 Mrd riproduzioni'),
        card('artist', 'UCsomethingelse', 'Drake', 'Artista'),
        card('album', 'MPREb_1', 'Views', 'Album • Drake'),
        card('playlist', 'VLRDTMAK1', 'Rap mix', 'Playlist • Drake, Future'),
        card('album', 'MPREb_2', 'Drake', 'Album • Nick Drake'),
      ),
      shelf('Drake', card('album', 'MPREb_1', 'Views', 'Album • Drake')),
    ]);
    expect(left.map(({ items }) => items.map(({ id }) => id))).toEqual([['VLRDTMAK1', 'MPREb_2']]);
  });

  it('still let a station of theirs alone play', () => {
    expect(drake.without([song('Drake'), song('Future')], same).map(({ videoId }) => videoId)).toEqual(['Future']);
    expect(drake.without([song('Drake')], same)).toHaveLength(1);
  });

  it('are kept once, in the shape the iPhone reads', () => {
    const { mute, unmute, take } = useMuted.getState();
    mute({ name: 'Drake', artistId: 'UCdrake' });
    mute({ name: 'DRAKE', thumbnailUrl: 'x' });
    mute({ name: '  ' });
    expect(JSON.parse(saved.get('bitchord:muted-artists')!)).toEqual([{ name: 'DRAKE', thumbnailUrl: 'x', mutedAt: expect.any(Number) }]);
    unmute('Drake');
    expect(useMuted.getState().artists.entries).toEqual([]);
    const text = '[{"mutedAt":788000000.5,"name":"A"}, {"name":7}]';
    take(text);
    expect(useMuted.getState().text).toBe(text);
    expect(useMuted.getState().artists.has('a')).toBe(true);
    expect(mutedFrom('nonsense')).toEqual([]);
    take(JSON.stringify(Array.from({ length: MUTED_LIMIT }, (_, i) => ({ name: `n${i}`, mutedAt: 0 }))));
    mute({ name: 'new' });
    expect(useMuted.getState().artists.entries).toHaveLength(MUTED_LIMIT);
  });
});

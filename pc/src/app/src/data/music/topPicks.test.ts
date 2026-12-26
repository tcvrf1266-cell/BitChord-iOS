import { beforeEach, describe, expect, it, vi } from 'vitest';
import type { ArtistPage, MusicItem, Shelf, Track } from './types';

const api = { fetchLibrary: vi.fn(), fetchMixes: vi.fn(), fetchArtist: vi.fn(), fetchPlaylist: vi.fn(), fetchPlaylistSongs: vi.fn(), fetchRadio: vi.fn(), fetchMoodShelves: vi.fn() };
vi.mock('./api', () => api);
const { buildTopPicks, latestRelease, moodFor, moodQueue, pickQueue, rankArtists, weightedSample } = await import('./topPicks');

const track = (videoId: string, artist = 'A', id: string | null = 'UCa'): Track =>
  ({ videoId, title: videoId, artists: [{ name: artist, id }], album: null, durationSec: 1, explicit: false, thumbnail: `t-${videoId}`, index: null, plays: null });
const item = (kind: MusicItem['kind'], id: string, subtitle = ''): MusicItem =>
  ({ kind, id, title: id, subtitle, artists: [], album: null, thumbnail: `i-${id}`, wide: false, durationSec: null, explicit: false });
const shelf = (title: string, ...items: MusicItem[]): Shelf => ({ title, strapline: null, layout: 'square', items, seeAll: null });
const artist = (id: string, ...shelves: Shelf[]): ArtistPage =>
  ({ id, name: `Name ${id}`, description: null, heroImage: `h-${id}`, audience: '1M', topSongs: [track(`top-${id}`, `Name ${id}`, id)], topSongsSeeAll: null, shelves });
const list = (...ids: string[]) => ({ page: { tracks: ids.map((id) => track(id)) }, more: null });

describe('top picks', () => {
  beforeEach(() => {
    Object.values(api).forEach((call) => call.mockReset());
    api.fetchPlaylistSongs.mockResolvedValue([]);
    api.fetchLibrary.mockResolvedValue({ data: { tracks: [track('1'), track('2', 'B', 'UCb'), track('3'), track('4', 'C', 'UCc')] } });
    api.fetchMixes.mockResolvedValue([
      { item: item('playlist', 'VLRDTMAK1'), english: 'My Supermix' },
      { item: item('playlist', 'VLRDTMAK2'), english: 'New Release Mix' },
      { item: item('playlist', 'VLPL9'), english: 'Discover weekly by a friend' },
    ]);
    api.fetchArtist.mockImplementation(async (id: string) =>
      artist(id, shelf('Singles', item('album', `MPREb_${id}`, id === 'UCb' ? 'Single • 2026' : 'Album • 2024')), shelf('Fans', item('artist', id), item('artist', 'UCx'), item('artist', 'UCy'), item('artist', 'UCz'))),
    );
  });

  it('ranks who was heard most, a row without a channel aside', () => {
    expect(rankArtists([track('1', 'B', 'UCb'), track('2'), track('3'), track('4', 'Someone', null), track('5', 'Various Artists', 'UCv')]).map(({ id }) => id)).toEqual(['UCa', 'UCb']);
  });

  it('draws without repeating, from the top when the dice say so', () => {
    expect(weightedSample(['a', 'b', 'c'], 2, () => 0)).toEqual(['a', 'b']);
    expect(weightedSample(['a', 'b'], 5, () => 0.99).sort()).toEqual(['a', 'b']);
  });

  it('leads with the newest release, a single before an album of its year', () => {
    const pages = [artist('UC1', shelf('Albums', item('album', 'MPREb_1', 'Album • 2026'))), artist('UC2', shelf('Singles', item('album', 'MPREb_2', 'Singolo • 2026'), item('album', 'MPREb_3', 'Single • 2030')))];
    expect(latestRelease(pages)).toMatchObject({ kind: 'release', artist: 'Name UC2', item: { id: 'MPREb_2' } });
    expect(latestRelease([artist('UC1')])).toBeNull();
  });

  it('makes the row the iPhone makes', async () => {
    const picks = await buildTopPicks(new Date(2026, 0, 1, 10), () => 0);
    expect(picks[0]).toMatchObject({ kind: 'release', item: { id: 'MPREb_UCb' } });
    expect(picks.map(({ kind }) => kind).sort()).toEqual(['artist', 'discovery', 'mood', 'newReleases', 'release', 'similar', 'similar', 'station']);
    expect(picks.find(({ kind }) => kind === 'station')).toMatchObject({ playlist: 'VLRDTMAK1' });
    // No Discover Mix: the first artist's radio, without what was already heard.
    expect(picks.find(({ kind }) => kind === 'discovery')).toMatchObject({ seed: 'top-UCa', heard: ['1', '2', '3', '4'] });
    expect(picks.find((pick) => pick.kind === 'similar' && pick.artistId === 'UCa')?.images).toEqual(['h-UCa', 'i-UCx', 'i-UCy']);
  });

  it('with nothing known of the listener there is no row', async () => {
    api.fetchLibrary.mockRejectedValue(new Error('no'));
    api.fetchMixes.mockRejectedValue(new Error('no'));
    expect(await buildTopPicks()).toEqual([]);
  });

  it('a discovery leaves out the known songs, unless too few are left', async () => {
    const pick = { kind: 'discovery', seed: 's', artist: 'Name', heard: ['r0'], images: [] } as const;
    const radio = (count: number) => ({ candidates: Array.from({ length: count }, (_, i) => ({ track: track(`r${i}`) })), seedIsVideo: false });
    api.fetchRadio.mockResolvedValue(radio(20));
    expect((await pickQueue({ ...pick, heard: [...pick.heard], images: [] })).map(({ videoId }) => videoId)).not.toContain('r0');
    api.fetchRadio.mockResolvedValue(radio(5));
    expect(await pickQueue({ ...pick, heard: [...pick.heard], images: [] })).toHaveLength(5);
  });

  it('a mood mixes three playlists of the shelf that says it best', async () => {
    api.fetchMoodShelves.mockResolvedValue([
      shelf('Sad pop', item('playlist', 'VLsad')),
      shelf('Breakup songs', item('playlist', 'VL1'), item('playlist', 'VL2'), item('album', 'MPREb_9')),
    ]);
    // The songs of one, and the other's page because its watch queue came back empty.
    api.fetchPlaylistSongs.mockImplementation(async (id: string) => (id === 'VL1' ? [track('a'), track('b')] : []));
    api.fetchPlaylist.mockResolvedValue(list('b', 'c'));
    expect((await moodQueue('heartbreak')).map(({ videoId }) => videoId).sort()).toEqual(['a', 'b', 'c']);
    api.fetchMoodShelves.mockResolvedValue([]);
    expect(await moodQueue('love')).toEqual([]);
  });

  it('suits the hour', () => {
    expect(moodFor(3, () => 0)).toBe('relax');
    expect(moodFor(10, () => 0)).toBe('focus');
    expect(moodFor(23, () => 0)).toBe('relax');
    expect(moodFor(23, () => 0.99)).toBe('love');
  });
});

import { beforeEach, expect, it, vi } from 'vitest';
import type { Track } from '@/data/music/types';

const mocks = vi.hoisted(() => ({ shuffleList: vi.fn(), fetchPlaylist: vi.fn(), toast: vi.fn(), nowPlaying: null as unknown, saved: {} as Record<string, unknown> }));
vi.mock('@/components/music/play', () => ({ shuffleList: mocks.shuffleList }));
vi.mock('@/data/music/api', () => ({ fetchPlaylist: mocks.fetchPlaylist }));
vi.mock('@/state/toast', () => ({ toast: mocks.toast }));
vi.mock('@/state/player', () => ({ setEmptyQueueHook: vi.fn(), usePlayer: { getState: () => ({ nowPlaying: mocks.nowPlaying }) } }));
vi.mock('@/playback/downloadedStore', () => ({
  useDownloads: { getState: () => ({ downloaded: Object.fromEntries(Object.keys(mocks.saved).map((id) => [id, 'x.flac'])), meta: mocks.saved }) },
}));

const { playLibraryWhenEmpty } = await import('./emptyQueue');
const { useHidden, usePreferences } = await import('@/state/preferences');

const song = (videoId: string) => ({ videoId, title: videoId, artists: [], thumbnail: null }) as unknown as Track;

beforeEach(() => {
  mocks.shuffleList.mockClear();
  mocks.toast.mockClear();
  mocks.nowPlaying = null;
  mocks.saved = {};
  mocks.fetchPlaylist.mockResolvedValue({ page: { title: 'Liked Music', tracks: [song('a'), song('b')] } });
  usePreferences.getState().change({ shuffleWhenEmpty: true });
  useHidden.getState().unhideAll();
});

it('does nothing until it is turned on', async () => {
  usePreferences.getState().change({ shuffleWhenEmpty: false });
  await playLibraryWhenEmpty();
  expect(mocks.shuffleList).not.toHaveBeenCalled();
});

it('shuffles the downloads before Liked Music', async () => {
  mocks.saved = { d: { track: song('d') } };
  await playLibraryWhenEmpty();
  expect(mocks.shuffleList).toHaveBeenCalledWith([song('d')], { source: { title: 'Downloads', type: 'other' } });
});

it('leaves out the hidden songs', async () => {
  useHidden.getState().hide(song('a'));
  await playLibraryWhenEmpty();
  expect(mocks.shuffleList.mock.calls[0]![0]).toEqual([song('b')]);
});

it('lets a song that started meanwhile win', async () => {
  mocks.fetchPlaylist.mockImplementation(async () => {
    mocks.nowPlaying = song('x');
    return { page: { title: 'Liked Music', tracks: [song('a')] } };
  });
  await playLibraryWhenEmpty();
  expect(mocks.shuffleList).not.toHaveBeenCalled();
});

it('says so when there is nothing to play', async () => {
  mocks.fetchPlaylist.mockRejectedValue(new Error('offline'));
  await playLibraryWhenEmpty();
  expect(mocks.toast).toHaveBeenCalledOnce();
  expect(mocks.shuffleList).not.toHaveBeenCalled();
});

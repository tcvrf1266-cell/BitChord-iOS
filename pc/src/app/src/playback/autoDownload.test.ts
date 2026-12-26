import { beforeEach, expect, it, vi } from 'vitest';
import type { Track } from '@/data/music/types';

const store = vi.hoisted(() => {
  const saved = new Map<string, string>();
  vi.stubGlobal('localStorage', { getItem: (key: string) => saved.get(key) ?? null, setItem: (key: string, value: string) => void saved.set(key, value), clear: () => saved.clear() });
  return { settings: { likedSongs: true, keepPlaylists: true }, downloaded: {} as Record<string, string>, online: {} as Record<string, unknown[][]>, signedIn: true, refuse: new Set<string>(), downloadAlbum: vi.fn() };
});
vi.mock('@/desktop', () => ({ desktop: undefined }));
vi.mock('@/extension/useYtAuth', () => ({ ytAuthSnapshot: () => ({ signedIn: store.signedIn }) }));
vi.mock('@/data/music/queries', () => ({ onLocalLike: vi.fn() }));
vi.mock('@/data/music/api', () => ({
  fetchPlaylist: async (id: string) => {
    const pages = store.online[id];
    if (!pages) throw new Error('gone');
    const from = (at: number): { data: unknown[]; next: unknown } => ({ data: pages[at]!, next: at + 1 < pages.length ? async () => from(at + 1) : null });
    return { page: { title: id, tracks: pages[0] }, more: from(0).next };
  },
}));
vi.mock('@/playback/download', () => ({
  downloadAlbum: store.downloadAlbum,
  useDownloads: { getState: () => ({ downloaded: store.downloaded, collections: {} }) },
  useDownloadSettings: { getState: () => store.settings, subscribe: vi.fn() },
}));

const { checkAutoDownloads, followPlaylist, unfollowPlaylist, CHECK_EVERY_MS, LARGE_GROWTH } = await import('./autoDownload');

const song = (videoId: string) => ({ videoId, title: videoId, artists: [] }) as unknown as Track;
const songs = (...ids: string[]) => ids.map(song);
const asked = () => store.downloadAlbum.mock.calls.map(([id, , tracks]) => [id, (tracks as Track[]).map((track) => track.videoId)]);
const later = () => Date.now() + CHECK_EVERY_MS + 1;

beforeEach(() => {
  localStorage.clear();
  Object.assign(store, { settings: { likedSongs: true, keepPlaylists: true }, downloaded: {}, online: { LM: [songs('a', 'b'), songs('c')] }, signedIn: true, refuse: new Set() });
  store.downloadAlbum.mockReset().mockImplementation(async (_id: string, _title: string, tracks: Track[]) => {
    for (const { videoId } of tracks) if (!store.refuse.has(videoId)) store.downloaded[videoId] = `${videoId}.flac`;
  });
});

it('downloads all of Liked Music, then only what is new, twice a day', async () => {
  await checkAutoDownloads();
  expect(asked()).toEqual([['LM', ['a', 'b', 'c']]]);
  store.online.LM = [songs('new', 'a', 'b'), songs('c')];
  await checkAutoDownloads();
  expect(asked()).toHaveLength(1);
  await checkAutoDownloads(later());
  expect(asked()[1]).toEqual(['LM', ['new']]);
});

it('leaves a deleted song deleted, and tries a failed one again', async () => {
  store.refuse.add('b');
  await checkAutoDownloads();
  delete store.downloaded.a;
  await checkAutoDownloads(later());
  expect(asked()[1]).toEqual(['LM', ['b']]);
});

it('does nothing when off or signed out, and looks again once signed in', async () => {
  store.settings = { likedSongs: false, keepPlaylists: false };
  await checkAutoDownloads();
  store.settings = { likedSongs: true, keepPlaylists: false };
  store.signedIn = false;
  await checkAutoDownloads();
  expect(asked()).toEqual([]);
  store.signedIn = true;
  await checkAutoDownloads();
  expect(asked()).toHaveLength(1);
});

it('fetches what a downloaded playlist gained, unless it gained a lot', async () => {
  store.settings.likedSongs = false;
  followPlaylist('VLPL1', 'Mix', songs('x'));
  followPlaylist('VLPL2', 'Big', songs('x'));
  followPlaylist('MPREalbum', 'Album', songs('x'));
  followPlaylist('spotify:1', 'Spotify', songs('x'));
  store.online = { VLPL1: [songs('x', 'y')], VLPL2: [songs(...Array.from({ length: LARGE_GROWTH + 1 }, (_, n) => `n${n}`))] };
  await checkAutoDownloads();
  expect(asked()).toEqual([['VLPL1', ['y']]]);
});

it('stops following a playlist whose downloads were removed', async () => {
  store.settings.likedSongs = false;
  followPlaylist('VLPL1', 'Mix', songs('x'));
  unfollowPlaylist('VLPL1');
  store.online = { VLPL1: [songs('x', 'y')] };
  await checkAutoDownloads();
  expect(asked()).toEqual([]);
});

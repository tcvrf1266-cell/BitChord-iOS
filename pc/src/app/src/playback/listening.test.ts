// @vitest-environment happy-dom
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import type { HeardSong } from '@/desktop';

vi.mock('@/extension/bridge', () => ({ getBridge: () => ({ call: async () => ({}) }) }));
const { api, links } = vi.hoisted(() => ({
  api: { heard: vi.fn(), pause: vi.fn(), genres: vi.fn(), summary: vi.fn(), onChange: vi.fn(() => () => {}), onLookUp: vi.fn(() => () => {}) },
  links: vi.fn(),
}));
vi.mock('@/desktop', () => ({ desktop: { listening: api } }));
vi.mock('@/shell/nowPlayingLinks', () => ({ trackLinks: links }));

const { playThresholdMs, startListening } = await import('./listening');
const { usePlayer } = await import('@/state/player');

const playing = (videoId: string, durationSec = 100) =>
  usePlayer.setState({ status: 'playing', nowPlaying: { videoId, title: videoId, artist: 'Mina', artworkUrl: null, durationSec } as never, queue: [], index: -1 });

/** What was reported of [id]: how long it sounded and how many plays it made. */
const heard = (id: string) => {
  const calls = (api.heard.mock.calls as [HeardSong, number, boolean][]).filter(([song]) => song.id === id);
  return { ms: Math.round(calls.reduce((sum, [, ms]) => sum + ms, 0)), plays: calls.filter(([, , play]) => play).length };
};

describe('what was listened to', () => {
  let stop: (() => void) | undefined;
  beforeEach(() => {
    vi.useFakeTimers();
    vi.clearAllMocks();
    links.mockResolvedValue({ album: { name: 'Album', id: 'MPREb_1' }, artists: [{ name: 'Mina', id: 'UCmina' }] });
    usePlayer.setState({ status: 'idle', nowPlaying: null, queue: [], index: -1 });
    stop = startListening();
  });
  afterEach(() => {
    stop?.();
    vi.useRealTimers();
  });

  it('a play is half the song, between half a minute and four', () => {
    expect([200, 40, 1_200, 0].map(playThresholdMs)).toEqual([100_000, 30_000, 240_000, 30_000]);
  });

  it('counts the time that sounds, to the moment of a pause, and one play', () => {
    playing('a');
    vi.advanceTimersByTime(62_300);
    usePlayer.setState({ status: 'paused' });
    vi.advanceTimersByTime(600_000);
    expect(heard('a')).toEqual({ ms: 62_300, plays: 1 });
    expect(api.pause).toHaveBeenCalledOnce();
  });

  it('gives each song its own time', () => {
    playing('a');
    vi.advanceTimersByTime(7_000);
    playing('b');
    vi.advanceTimersByTime(4_000);
    stop?.();
    stop = undefined;
    expect([heard('a'), heard('b')]).toEqual([{ ms: 7_000, plays: 0 }, { ms: 4_000, plays: 0 }]);
  });

  it('a song restored and never played counts nothing', () => {
    playing('a');
    usePlayer.setState({ status: 'paused' });
    vi.advanceTimersByTime(60_000);
    expect(heard('a')).toEqual({ ms: 0, plays: 0 });
  });

  it('takes the album and the artist’s page from the song’s own entry', async () => {
    playing('abcdefghijk');
    await vi.advanceTimersByTimeAsync(5_000);
    expect(links).toHaveBeenCalledExactlyOnceWith('abcdefghijk');
    expect(api.heard).toHaveBeenLastCalledWith(expect.objectContaining({ album: 'Album', albumId: 'MPREb_1', artistId: 'UCmina' }), expect.any(Number), false);
  });
});

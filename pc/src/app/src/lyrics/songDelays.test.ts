// @vitest-environment happy-dom
import { beforeEach, describe, expect, it } from 'vitest';
import { usePlayer, type NowPlaying } from '@/state/player';
import { useLyricsSettings } from './settings';
import { delayOn, lyricsDelayMs, MAX_SONG_DELAYS, readDelays, songDelayMs, steppedDelay, useSongDelays, withDelay, withShift, writeDelays, type SongDelays } from './songDelays';

/** The iPhone's SongLyricDelaysTests, on the same text. */
const KEY = 'a|LRCLIB';
const play = (videoId: string, mode: string) =>
  usePlayer.setState({ nowPlaying: { videoId, title: '', artist: '', artworkUrl: null, durationSec: 200, streamInfo: null, stream: { mode } } as unknown as NowPlaying });

beforeEach(() => {
  useSongDelays.getState().take('');
  useLyricsSettings.setState({ offsetMs: 0 });
  usePlayer.setState({ nowPlaying: null });
});

describe('song delays', () => {
  it('moves a delay with the copy that plays', () => {
    const onYouTube = { ms: 200, copy: 'youtube' as const, shift: 320, at: 1 };
    expect(delayOn(onYouTube, 'youtube')).toBe(200);
    expect(delayOn(onYouTube, 'addon')).toBe(520);
    expect(delayOn({ ...onYouTube, copy: 'addon' }, 'youtube')).toBe(-120);
    expect(delayOn(onYouTube, null)).toBe(200);
    expect(delayOn({ ms: 200, copy: 'youtube', at: 1 }, 'addon')).toBe(200);
    expect(delayOn({ ms: 200, shift: 320, at: 1 }, 'addon')).toBe(200);
  });

  it('keeps the measured distance when the delay is set again', () => {
    const kept = withDelay({ [KEY]: { ms: 200, copy: 'youtube', shift: -40, at: 1 } }, KEY, 300, 'addon', 2);
    expect(delayOn(kept[KEY], 'youtube')).toBe(340);
  });

  it('writes the text the iPhone and the TV read', () => {
    const text = '{"dQw4w9WgXcQ|LRCLIB":{"at":1766850000,"copy":"youtube","ms":-250,"shift":320}}';
    expect(writeDelays(readDelays(text))).toBe(text);
    expect(writeDelays(withDelay(readDelays(text), 'dQw4w9WgXcQ|LRCLIB', 0, null, 3))).toBe('');
  });

  it('leaves out what it cannot read', () => {
    for (const text of ['', '[]', 'nonsense', 'null']) expect(readDelays(text)).toEqual({});
    expect(readDelays('{"a|X":{"ms":100,"copy":"tape","new":true},"b|X":5,"c|X":{"ms":"9"},"d|X":{"ms":90000}}')).toEqual({ 'a|X': { ms: 100, at: 0 } });
  });

  it('lets the oldest go when there are too many', () => {
    let delays: SongDelays = {};
    for (let i = 0; i <= MAX_SONG_DELAYS; i++) delays = withDelay(delays, `v${i}|X`, 100, null, 1_000 + i);
    expect(Object.keys(delays)).toHaveLength(MAX_SONG_DELAYS);
    expect(delays['v0|X']).toBeUndefined();
    expect(delays['v1|X']).toBeDefined();
  });

  it('steps on the grid', () => {
    expect(steppedDelay(0, 50, true)).toBe(50);
    expect(steppedDelay(132, 50, true)).toBe(150);
    expect(steppedDelay(132, 50, false)).toBe(100);
    expect(steppedDelay(-132, 50, false)).toBe(-150);
    expect(steppedDelay(5_000, 50, true)).toBe(5_000);
  });

  it('adds the song’s own to everyone’s, for that song with those lyrics only', () => {
    useLyricsSettings.setState({ offsetMs: 300 });
    play('a', 'SABR');
    useSongDelays.getState().set('a', 'lrclib', -250);
    expect(readDelays(useSongDelays.getState().text)[KEY]).toMatchObject({ ms: -250, copy: 'youtube' });
    expect(lyricsDelayMs('a', 'lrclib')).toBe(50);
    expect(lyricsDelayMs('a', 'bini')).toBe(300);
    expect(lyricsDelayMs('b', 'lrclib')).toBe(300);
    play('a', 'addon');
    expect(songDelayMs('a', 'lrclib')).toBe(-250);
  });

  it('keep the distance measured between the copies, and follow another file of the add-on’s', () => {
    const entry = (copy: 'youtube' | 'addon', shift?: number) => ({ ms: 200, copy, at: 1, ...(shift !== undefined && { shift }) });
    const before: SongDelays = { 'a|LRCLIB': entry('youtube'), 'a|BINI': entry('addon', 100), 'ab|LRCLIB': entry('addon', 100) };
    const after = withShift(before, 'a', 130);
    expect(after['a|LRCLIB']).toEqual({ ...entry('youtube'), shift: 130 });
    expect(delayOn(after['a|LRCLIB'], 'addon')).toBe(330);
    expect(after['a|BINI']).toEqual({ ...entry('addon', 130), ms: 230 });
    expect(after['ab|LRCLIB']).toBe(before['ab|LRCLIB']);
    expect(withDelay({}, 'a|LRCLIB', 100, 'youtube', 2, 40)['a|LRCLIB']).toEqual({ ms: 100, copy: 'youtube', shift: 40, at: 2 });
  });
});

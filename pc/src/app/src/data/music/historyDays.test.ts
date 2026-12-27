import { describe, expect, it } from 'vitest';
import { historyQueue, matchingDays, type HistoryDay } from './historyDays';
import type { Track } from './types';

const song = (videoId: string, title = videoId, artist = 'artist') => ({ videoId, title, artists: [{ name: artist, id: null }] }) as Track;

const days: HistoryDay[] = [
  { title: 'Today', tracks: [song('a'), song('b')] },
  { title: 'Yesterday', tracks: [song('c'), song('a'), song('d', 'Così', 'Beyoncé')] },
];
const ids = (tracks: Track[]) => tracks.map((track) => track.videoId);

describe('the history by day', () => {
  it('plays every song once, from the one clicked', () => {
    const queue = historyQueue(days, days[0]!.tracks[1]!);
    expect(ids(queue.tracks)).toEqual(['a', 'b', 'c', 'd']);
    expect(queue.index).toBe(1);
  });

  it('keeps the listen that was clicked, not another of the same song', () => {
    const queue = historyQueue(days, days[1]!.tracks[1]!);
    expect(ids(queue.tracks)).toEqual(['b', 'c', 'a', 'd']);
    expect(queue.index).toBe(2);
  });

  it('finds every word in the title or the artist, whatever the accents, and drops empty days', () => {
    expect(matchingDays(days, 'beyonce cosi')).toEqual([{ title: 'Yesterday', tracks: [days[1]!.tracks[2]] }]);
    expect(matchingDays(days, 'beyonce a-word-not-there')).toEqual([]);
    expect(matchingDays(days, '  ')).toBe(days);
  });
});

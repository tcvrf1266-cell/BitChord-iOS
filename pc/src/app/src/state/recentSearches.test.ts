import { beforeEach, describe, expect, it } from 'vitest';
import type { MusicItem } from '@/data/music/types';
import { RECENT_LIMIT, resultAt, useRecentSearches } from './recentSearches';

const item = (id: string, kind: MusicItem['kind'] = 'song'): MusicItem => ({
  kind, id, title: id, subtitle: '', artists: [], album: null, thumbnail: null, wide: false, durationSec: null, explicit: false,
});
const { record, remove, clear, restore } = useRecentSearches.getState();
const ids = () => useRecentSearches.getState().items.map((i) => i.id);

describe('recent searches', () => {
  beforeEach(() => void clear());

  it('keeps the newest first, each once, and no more than it can show', () => {
    record(item('a'));
    record(item('b', 'album'));
    record(item('A'));
    expect(ids()).toEqual(['A', 'b']);
    for (let i = 0; i < 30; i++) record(item(`n${i}`));
    expect(ids()).toHaveLength(RECENT_LIMIT);
    expect(ids()[0]).toBe('n29');
  });

  it('leaves out what it could not open again', () => {
    record(item('p', 'podcast'));
    expect(ids()).toEqual([]);
  });

  it('takes one away, and puts a cleared list back under what came after', () => {
    record(item('a'));
    record(item('b'));
    record(item('c'));
    remove(item('b'));
    const cleared = clear();
    expect(ids()).toEqual([]);
    record(item('a'));
    record(item('d'));
    restore(cleared);
    expect(ids()).toEqual(['d', 'a', 'c']);
  });

  it('knows the result behind a link', () => {
    const results = [item('MPREb_1', 'album'), item('UC1', 'artist'), item('song')];
    expect(resultAt('/album/MPREb_1', results)?.id).toBe('MPREb_1');
    expect(resultAt('/artist/UC2', results)).toBeNull();
  });
});

import { beforeEach, describe, expect, it, vi } from 'vitest';
import type { MusicItem, Shelf, Track } from '@/data/music/types';

const saved = new Map<string, string>();
vi.stubGlobal('localStorage', { getItem: (key: string) => saved.get(key) ?? null, setItem: (key: string, value: string) => void saved.set(key, value) });
const { HIDDEN_LIMIT, hiddenFrom, useHidden, usePreferences, visibleShelves } = await import('./preferences');

const track = (videoId: string): Track => ({
  videoId,
  title: `Song ${videoId}`,
  artists: [{ name: 'One', id: null }, { name: 'Two', id: null }],
  album: null,
  durationSec: 200,
  explicit: false,
  thumbnail: null,
  index: null,
  plays: null,
});
const item = (id: string, kind: MusicItem['kind'] = 'song') => ({ kind, id, title: id }) as MusicItem;
const shelf = (title: string, ...items: MusicItem[]): Shelf => ({ title, strapline: null, layout: 'square', items, seeAll: null });

beforeEach(() => useHidden.getState().unhideAll());

describe('hidden songs', () => {
  it('are kept in the shape the iPhone reads, newest first', () => {
    const { hide } = useHidden.getState();
    hide(track('a'));
    hide(track('b'));
    hide(track('a'));
    const kept = JSON.parse(saved.get('bitchord:hidden-songs')!) as Record<string, unknown>[];
    expect(kept.map((entry) => entry.videoId)).toEqual(['b', 'a']);
    expect(kept[0]).toEqual({ videoId: 'b', title: 'Song b', artist: 'One, Two', isVideo: false, hiddenAt: expect.any(Number) });
    useHidden.getState().unhide('b');
    expect([...useHidden.getState().ids]).toEqual(['a']);
  });

  it('take another device’s list as it is written', () => {
    const text = '[{"title":"T","videoId":"x","isVideo":true,"artist":"A","hiddenAt":788000000.5}, {"videoId":7}]';
    useHidden.getState().take(text);
    expect(useHidden.getState().text).toBe(text);
    expect([...useHidden.getState().ids]).toEqual(['x']);
    expect(hiddenFrom('nonsense')).toEqual([]);
  });

  it('let the oldest go past the limit', () => {
    const many = Array.from({ length: HIDDEN_LIMIT }, (_, i) => ({ videoId: `v${i}`, title: '', artist: '', isVideo: false, hiddenAt: 0 }));
    useHidden.getState().take(JSON.stringify(many));
    useHidden.getState().hide(track('new'));
    expect(useHidden.getState().entries).toHaveLength(HIDDEN_LIMIT);
    expect(useHidden.getState().ids.has(`v${HIDDEN_LIMIT - 1}`)).toBe(false);
  });
});

describe('visibleShelves', () => {
  const shelves = [shelf('Mixed', item('a'), item('b', 'video'), item('a', 'album')), shelf('Videos', item('c', 'video')), shelf('Albums', item('d', 'album'))];
  const titles = (list: Shelf[]) => list.map((s) => [s.title, ...s.items.map((i) => `${i.kind} ${i.id}`)]);

  it('leaves everything as it is with nothing hidden', () => expect(visibleShelves(shelves, new Set())).toBe(shelves));
  it('takes a hidden song away, not an album with its id', () =>
    expect(titles(visibleShelves(shelves, new Set(['a'])))[0]).toEqual(['Mixed', 'video b', 'album a']));
  it('takes the videos away, and the shelf of only videos', () =>
    expect(titles(visibleShelves(shelves, new Set(), true))).toEqual([['Mixed', 'song a', 'album a'], ['Albums', 'album d']]));
});

it('the choices are written down', () => {
  usePreferences.getState().change({ pureBlack: true });
  expect(JSON.parse(saved.get('bitchord:preferences')!)).toEqual({ pureBlack: true, pureBlackPlayer: true, hideRecents: false, hideHomeVideos: false, hideTopPicks: false, hideHomeMoods: false, noDuplicates: false, shuffleWhenEmpty: false,
    bestPart: true, adaptiveQuality: true, automixLyricSafe: false, hideNew: false, onboardingDone: false, palette: 'apple_music', customAccent: '',
    dontRepeat: false, queueHistory: false, totalDuration: false, reduceAnimation: false, tintedPlayer: false, lyricsBlur: true, albumMixChosen: false });
});

import { describe, expect, it } from 'vitest';
import { groupMixes, type KeyedMix } from './mixes';

const mix = (english: string, title = english): KeyedMix => ({
  english,
  item: { kind: 'playlist', id: english, title, subtitle: '', artists: [], album: null, thumbnail: null, wide: false, durationSec: null, explicit: false },
});

describe('the Radio page', () => {
  it('puts the named mixes in their order, the moods together and the rest under the listener', () => {
    const page = groupMixes([
      mix('Discover Mix', 'Mix scoperte'),
      mix('My Supermix', 'Il mio supermix'),
      mix('Feel Good Mix 2', 'Mix buonumore 2'),
      mix('Feel Good Supermix', 'Supermix buonumore'),
      mix('Feel Good Mix 1', 'Mix buonumore 1'),
      mix('Feel Good Mix 1', 'Mix buonumore 1'),
      mix('My Mix 1', 'Il mio mix 1'),
      mix('Italian indie', 'Indie italiano'),
    ]);
    expect(page.stations.map((i) => i.title)).toEqual(['Il mio supermix', 'Mix scoperte']);
    expect(page.yours.map((i) => i.title)).toEqual(['Il mio mix 1', 'Indie italiano']);
    expect(page.moods).toHaveLength(1);
    expect(page.moods[0]!.name).toBe('Mix buonumore');
    expect(page.moods[0]!.items.map((i) => i.title)).toEqual(['Supermix buonumore', 'Mix buonumore 1', 'Mix buonumore 2']);
  });

  it('names a mood as YouTube does in English, and copes with one card', () => {
    expect(groupMixes([mix('Workout Supermix'), mix('Workout Mix 1')]).moods[0]!.name).toBe('Workout');
    expect(groupMixes([mix('Sleep Supermix', 'Supermix sonno')]).moods[0]!.name).toBe('Supermix sonno');
  });
});

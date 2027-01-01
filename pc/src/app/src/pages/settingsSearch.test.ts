import { beforeEach, describe, expect, it, vi } from 'vitest';
import italian from '@/i18n/it.json';

vi.mock('@/i18n/t', () => ({ t: (text: string) => (italian as Record<string, string>)[text] ?? text }));

import { answers, settingsFound, wordsOf, type PageId } from './settingsSearch';
import pages from './settingsSearch.json';

const ids = Object.keys(pages) as PageId[];
const found = (query: string) => ids.filter((id) => answers(id, wordsOf(query)));

describe('the search in Settings', () => {
  beforeEach(() => vi.clearAllMocks());

  it.each<[string, PageId]>([
    ['tema scuro', 'theme'],
    ['Nero OLED', 'theme'],
    ['barra laterale', 'theme'],
    ['traduzione', 'covers'],
    ['qualita audio', 'audio'],
    ['muzo', 'audio'],
    ['dissolvenza', 'playback'],
    ['crossfade', 'playback'],
    ['coda', 'playback'],
    ['lingua dell’app', 'desktop'],
    ['copia di sicurezza', 'yourData'],
    ['sincronizza', 'yourData'],
    ['spazio', 'downloads'],
    ['televisore', 'connect'],
    ['errori', 'advanced'],
    ['ritornello', 'advanced'],
  ])('%s finds %s', (query, id) => expect(found(query)).toContain(id));

  it('still finds a setting by the heading it used to stand under', () => {
    expect(found('aspetto')).toEqual(['theme', 'covers']);
  });

  it('says every setting in Italian', () => {
    const said = ids.flatMap((id) => [pages[id].title, ...pages[id].holds]);
    const same = ['Replay', 'Automix', 'Karaoke', 'Scrobbling', 'AutoPlay'];
    expect(said.filter((text) => !(text in italian) && !same.includes(text))).toEqual([]);
  });

  it('names the settings that answer', () => {
    expect(settingsFound('playback', wordsOf('dissolvenza'))).toEqual(['Dissolvenza', 'Dissolvenza prima della pausa']);
    expect(settingsFound('playback', wordsOf('crossfade'))).toHaveLength(1);
    expect(settingsFound('playback', wordsOf('casse'))).toEqual([]);
    expect(settingsFound('playback', [])).toEqual([]);
  });

  it('wants every word typed', () => {
    expect(found('tema muzo')).toEqual([]);
    expect(found('scuro tema')).toEqual(['theme']);
  });

  it('shows every row until something is typed, and none for a word nothing says', () => {
    expect(found('  ')).toHaveLength(ids.length);
    expect(found('xyzzy')).toEqual([]);
  });
});

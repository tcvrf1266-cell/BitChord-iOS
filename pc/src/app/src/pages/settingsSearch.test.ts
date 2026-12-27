import { beforeEach, describe, expect, it, vi } from 'vitest';
import italian from '@/i18n/it.json';

vi.mock('@/i18n/t', () => ({ t: (text: string) => (italian as Record<string, string>)[text] ?? text }));

import { answers, settingsFound, wordsOf } from './settingsSearch';
import rows from './settingsSearch.json';

const found = (query: string) => Object.keys(rows).filter((title) => answers(title, wordsOf(query)));

describe('the search in Settings', () => {
  beforeEach(() => vi.clearAllMocks());

  it.each([
    ['tema scuro', 'Appearance'],
    ['Nero OLED', 'Appearance'],
    ['qualita audio', 'Playback'],
    ['dissolvenza', 'Playback'],
    ['crossfade', 'Playback'],
    ['lingua dell’app', 'Desktop'],
    ['copia di sicurezza', 'Desktop'],
    ['spazio', 'Downloads'],
    ['muzo', 'Addons'],
    ['televisore', 'Connect to Phone'],
    ['errori', 'Diagnostic log'],
  ])('%s finds %s', (query, title) => expect(found(query)).toContain(title));

  it('names the settings that answer', () => {
    expect(settingsFound('Playback', wordsOf('dissolvenza'))).toEqual(['Dissolvenza']);
    expect(settingsFound('Playback', wordsOf('crossfade'))).toHaveLength(1);
    expect(settingsFound('Playback', wordsOf('casse'))).toEqual([]);
    expect(settingsFound('Playback', [])).toEqual([]);
  });

  it('wants every word typed', () => {
    expect(found('tema muzo')).toEqual([]);
    expect(found('scuro tema')).toEqual(['Appearance']);
  });

  it('shows every row until something is typed, and none for a word nothing says', () => {
    expect(found('  ')).toHaveLength(Object.keys(rows).length);
    expect(found('xyzzy')).toEqual([]);
  });
});

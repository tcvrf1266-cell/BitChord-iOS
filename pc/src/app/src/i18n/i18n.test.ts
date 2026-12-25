import { afterEach, describe, expect, it } from 'vitest';
import { italianPage, wrapTexts } from '../../i18n-plugin.mjs';
import words from './it.json';
import { t } from './t';

const holes = (text: string) => new Set(text.match(/\{\d\}/g));

afterEach(() => {
  globalThis.BITCHORD_LANGUAGE = undefined;
});

describe('the Italian words', () => {
  it('never ask for a value the English does not have', () => {
    for (const [english, italian] of Object.entries(words)) {
      for (const hole of holes(italian)) expect(holes(english), english).toContain(hole);
    }
  });

  it('have none that the code uses as a name: translated, a state would no longer match itself', () => {
    expect(Object.keys(words).filter((english) => /^[a-z][a-z-]*$/.test(english))).toEqual([]);
  });

  it('follow the system, one or many', () => {
    globalThis.BITCHORD_LANGUAGE = 'it-IT';
    expect(t('Removed {0} downloaded song{1}', 1, '')).toBe('Rimosso 1 brano scaricato');
    expect(t('Removed {0} downloaded song{1}', 3, 's')).toBe('Rimossi 3 brani scaricati');
    expect(t('Not in the list')).toBe('Not in the list');
    globalThis.BITCHORD_LANGUAGE = 'en-GB';
    expect(t('Removed {0} downloaded song{1}', 3, 's')).toBe('Removed 3 downloaded songs');
  });
});

describe('the build', () => {
  const wrap = (code: string) => wrapTexts('a.tsx', code)?.split('\nimport')[0];

  it('wraps what is read on the screen', () => {
    expect(wrap(`const a = <b title="Settings">Songs</b>;`)).toBe(`const a = <b title={__t("Settings")}>{__t("Songs")}</b>;`);
    expect(wrap('toast(`Added ${name}`);')).toBe('toast(__t("Added {0}", (name)));');
    expect(wrap(`const a = <b>{n} {n === 1 ? 'song' : 'songs'}</b>;`)).toBe(`const a = <b>{n} {__t("song|songs").split('|')[(n === 1) ? 0 : 1]}</b>;`);
    expect(wrap('const a = <b>{n} of {m}</b>;')).toBe('const a = <b>{n}{" " + __t("jsx:of") + " "}{m}</b>;');
  });

  it('leaves what programs read', () => {
    for (const code of [`if (kind === 'Songs') go();`, `const a = { Songs: 1 };`, `import x from 'Songs';`, `console.warn('Settings');`, `const a = <b className="Songs" />;`]) {
      expect(wrapTexts('a.tsx', code), code).toBeNull();
    }
  });

  it('gives the tray window its words', () => {
    const page = italianPage(`<body><b title="Play">Shuffle</b><script>x.title = on ? 'Pause' : 'btn';</script></body>`);
    expect(page).toContain(`x.title = on ? tr('Pause') : 'btn'`);
    expect(page).toContain('"Shuffle":"Casuale"');
  });
});

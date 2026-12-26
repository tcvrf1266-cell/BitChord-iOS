import { afterEach, describe, expect, it, vi } from 'vitest';
import { languageName, translationLanguages } from './languages';
import { batchesOf, slotsOf, translateLines } from './translate';

const MARK = /\u{E000}\d+\u{E001}/u;
const google = (translate: (line: string) => string, source: string) =>
  vi.fn(async (_url: string, init: { body: URLSearchParams }) => {
    const lines = init.body.get('q')!.split('\n').map((line) => (MARK.test(line) ? line : translate(line)));
    return Response.json([[[lines.join('\n'), init.body.get('q')]], null, source]);
  });

afterEach(() => vi.unstubAllGlobals());

describe('translateLines', () => {
  it('answers line for line, in the language asked for', async () => {
    const fetch = google((line) => `${line} (it)`, 'en');
    vi.stubGlobal('fetch', fetch);
    expect(await translateLines(['Hello', '', '[Chorus]', 'Goodbye'], 'it')).toEqual({
      kind: 'translated',
      lines: ['Hello (it)', '', '[Chorus (it)]', 'Goodbye (it)'],
    });
    expect(fetch.mock.calls[0]![1].body.get('tl')).toBe('it');
    await translateLines(['Hello', '', '[Chorus]', 'Goodbye'], 'it');
    expect(fetch).toHaveBeenCalledTimes(1);
  });

  it('leaves a song in that language alone', async () => {
    vi.stubGlobal('fetch', google((line) => line, 'it'));
    expect(await translateLines(['Ciao amore'], 'it')).toEqual({ kind: 'same' });
  });

  it('gives nothing rather than part of a song', async () => {
    vi.stubGlobal('fetch', vi.fn(async () => Response.json([[['Una riga sola', '']], null, 'en'])));
    expect(await translateLines(['One', 'Two'], 'it')).toEqual({ kind: 'unavailable' });
    vi.stubGlobal('fetch', vi.fn(async () => new Response('', { status: 429 })));
    expect(await translateLines(['One', 'Two'], 'it')).toEqual({ kind: 'unavailable' });
  });

  it('asks again in the native script when Latin-letter Hindi comes back as it was', async () => {
    const fetch = vi.fn(async (url: string, init: { body: URLSearchParams }) => {
      if (url.includes('inputtools')) return Response.json(['SUCCESS', [['', ['तेरा होने लगा हूँ']]]]);
      return Response.json([[[init.body.get('sl') === 'hi' ? 'Comincio a essere tuo' : init.body.get('q'), '']], null, 'hi']);
    });
    vi.stubGlobal('fetch', fetch);
    expect(await translateLines(['tera hone laga hoon'], 'it')).toEqual({ kind: 'translated', lines: ['Comincio a essere tuo'] });
  });

  it('splits a long song without losing a line', () => {
    const slots = slotsOf(Array.from({ length: 200 }, (_, index) => `line ${index} ${'la '.repeat(20)}`));
    const batches = batchesOf(slots);
    expect(batches.length).toBeGreaterThan(1);
    expect(batches.flat()).toEqual(slots);
  });
});

it('names the languages', () => {
  expect(languageName('ja')).toBe('Japanese');
  expect(languageName('zh-TW')).toBe('Chinese (Traditional)');
  expect(translationLanguages()).toHaveLength(133);
});

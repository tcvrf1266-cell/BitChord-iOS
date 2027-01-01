// @vitest-environment happy-dom
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { AddonNotFound, AddonUnavailable } from './client';
import { asksDirectly, noteKeyed, noteRefused, youTubeIdOf } from './directLookups';
import type { AddonTrack } from './models';
import type { AddonConfig } from './store';

const search = vi.fn();
const stream = vi.fn();
const source = { id: 'a1', baseUrl: 'https://addon.example', label: 'Muzo', enabled: true } as AddonConfig;

vi.mock('./store', () => ({
  ensureAddonsLoaded: async () => {},
  useAddons: { getState: () => ({ playFromAddons: true }) },
  activeAddons: () => [source],
  answeringFor: () => source,
  addonById: () => source,
  addonName: (s: AddonConfig) => s.label,
  clientFor: () => ({ manifest: async () => ({ downloadsAllowed: true }), search, stream }),
  lengthSlackSec: () => 5,
  recordPolicy: () => {},
}));

const { addonStreamFor } = await import('./resolve');

const ID = 'hTWKbfoikeg';
let song = 0;
/** A song of its own per test: what a file lasts is remembered by row. */
const target = (durationSec = 302) => ({ title: 'Smells Like Teen Spirit', artist: 'Nirvana', album: null, durationSec, youTubeId: ID });

function flacHead(seconds: number): Uint8Array<ArrayBuffer> {
  const head = new Uint8Array(42);
  head.set([0x66, 0x4c, 0x61, 0x43, 0, 0, 0, 34]);
  const view = new DataView(head.buffer);
  view.setUint32(18, ((44_100 << 12) | (1 << 9) | (15 << 4)) >>> 0);
  view.setUint32(22, 44_100 * seconds);
  return head;
}

const row = (id: string, durationSec: number | null): AddonTrack => ({
  id, title: 'Smells Like Teen Spirit', artist: 'Nirvana', album: '', durationSec, artwork: null,
  format: 'flac', audioQuality: 'LOSSLESS', streamURL: null, isDolbyAtmos: false, isHiRes: false,
});

const answer = {
  url: 'https://cdn.example/a.flac', urls: [], format: 'flac', qualityText: 'LOSSLESS', statedCodec: 'flac', statedContainer: null, mimeType: null,
  transport: null, isEncrypted: false, sampleRateHz: null, bits: null, kbps: null, isDolbyAtmos: false, error: null,
};

const fetched = vi.fn();
beforeEach(() => {
  song += 1;
  localStorage.clear();
  search.mockReset();
  stream.mockReset().mockResolvedValue(answer);
  fetched.mockReset().mockImplementation(async () => new Response(flacHead(301), { status: 206 }));
  vi.stubGlobal('fetch', fetched);
});
afterEach(() => vi.unstubAllGlobals());

describe('a row that states the length of the music video', () => {
  it('is believed by its file, which is the song', async () => {
    search.mockResolvedValue([row(`v${song}`, 279)]);
    expect(await addonStreamFor(target())).toMatchObject({ trackId: `v${song}`, durationSec: 301 });
  });

  it('is refused when the file is that long too, and not paid for twice', async () => {
    search.mockResolvedValue([row(`v${song}`, 279)]);
    fetched.mockImplementation(async () => new Response(flacHead(279), { status: 206 }));
    expect(await addonStreamFor(target())).toBeNull();
    const asked = stream.mock.calls.length;
    expect(await addonStreamFor(target())).toBeNull();
    expect(stream.mock.calls.length).toBe(asked);
  });

  it('costs one request at most, whatever the number of rows', async () => {
    search.mockResolvedValue([row(`v${song}`, 279), row(`w${song}`, 281), row(`x${song}`, 283)]);
    fetched.mockImplementation(async () => new Response(flacHead(279), { status: 206 }));
    await addonStreamFor(target());
    expect(new Set(stream.mock.calls.map(([id]) => id as string))).toEqual(new Set([`v${song}`]));
  });
});

describe('an addon that files its songs under YouTube ids', () => {
  it('is searched once, then asked by id', async () => {
    search.mockResolvedValue([row(ID, 302)]);
    await addonStreamFor(target());
    expect(asksDirectly('a1')).toBe(true);
    search.mockClear();
    expect(await addonStreamFor(target())).toMatchObject({ trackId: ID, durationSec: 301 });
    expect(search).not.toHaveBeenCalled();
  });

  it('is searched when it has nothing under the id, and when its file lasts otherwise', async () => {
    noteKeyed('a1', 'Muzo');
    search.mockResolvedValue([row(`v${song}`, 302)]);
    stream.mockImplementation(async (id: string) => {
      if (id === ID) throw new AddonNotFound();
      return answer;
    });
    expect(await addonStreamFor(target())).toMatchObject({ trackId: `v${song}` });
    stream.mockResolvedValue(answer);
    fetched.mockImplementation(async () => new Response(flacHead(279), { status: 206 }));
    expect(await addonStreamFor(target())).toMatchObject({ trackId: `v${song}` });
    expect(asksDirectly('a1')).toBe(true);
  });

  it('is not searched when it could not be reached by id', async () => {
    noteKeyed('a1', 'Muzo');
    stream.mockRejectedValue(new AddonUnavailable('HTTP 503'));
    expect(await addonStreamFor(target())).toBeNull();
    expect(search).not.toHaveBeenCalled();
    expect(asksDirectly('a1')).toBe(true);
  });

  it('goes back to searching first when only a search makes it answer', async () => {
    noteKeyed('a1', 'Muzo');
    search.mockResolvedValue([row(ID, 302)]);
    stream.mockRejectedValueOnce(new AddonNotFound());
    expect(await addonStreamFor(target())).toMatchObject({ trackId: ID });
    expect(asksDirectly('a1')).toBe(false);
    noteKeyed('a1', 'Muzo');
    expect(asksDirectly('a1')).toBe(false);
  });
});

it('only eleven characters of YouTube make an id', () => {
  expect(youTubeIdOf('-_aZ09-_aZ0')).toBe('-_aZ09-_aZ0');
  for (const id of ['short', 'hTWKbfoike/', 'src:a1::hTWKbfoikeg', '', null]) expect(youTubeIdOf(id)).toBeNull();
  noteRefused('b', 'B');
  expect(asksDirectly('b')).toBe(false);
});

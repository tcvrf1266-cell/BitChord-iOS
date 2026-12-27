import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { flacSeconds } from './flacLength';
import type { AddonTrack } from './models';
import type { AddonConfig } from './store';

const search = vi.fn();
const stream = vi.fn();
const source = { id: 'a1', baseUrl: 'https://addon.example', label: 'Lossless Addon', enabled: true } as AddonConfig;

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

const target = { title: 'Thriller', artist: 'Michael Jackson', album: null, durationSec: 358 };

/** A FLAC's first bytes: marker, then STREAMINFO with the rate in 20 bits and the samples in 36. */
function flacHead(rate: number, seconds: number): Uint8Array<ArrayBuffer> {
  const head = new Uint8Array(60);
  head.set([0x66, 0x4c, 0x61, 0x43, 0, 0, 0, 34]);
  const samples = rate * seconds;
  const view = new DataView(head.buffer);
  view.setUint32(18, ((rate << 12) | (1 << 9) | (15 << 4) | Math.floor(samples / 2 ** 32)) >>> 0);
  view.setUint32(22, samples % 2 ** 32);
  return head;
}

const row = (durationSec: number | null): AddonTrack => ({
  id: 't1', title: 'Thriller', artist: 'Michael Jackson', album: '', durationSec, artwork: null,
  format: 'flac', audioQuality: 'LOSSLESS', streamURL: null, isDolbyAtmos: false, isHiRes: false,
});

const answer = {
  url: 'https://cdn.example/a.flac', urls: [], format: 'flac', qualityText: 'LOSSLESS', statedCodec: 'flac', statedContainer: null, mimeType: null,
  transport: null, isEncrypted: false, sampleRateHz: null, bits: null, kbps: null, isDolbyAtmos: false, error: null,
};

describe('a FLAC header', () => {
  it('says how long the song lasts', () => {
    expect(flacSeconds(flacHead(44_100, 358))).toBe(358);
    expect(flacSeconds(flacHead(192_000, 30_000))).toBe(30_000);
    expect(flacSeconds(flacHead(44_100, 0))).toBeNull();
    expect(flacSeconds(new Uint8Array(60))).toBeNull();
    expect(flacSeconds(new Uint8Array(4))).toBeNull();
  });
});

describe('an addon that names a song and not its length', () => {
  const fetched = vi.fn();
  beforeEach(() => {
    search.mockReset().mockResolvedValue([row(null)]);
    stream.mockReset().mockResolvedValue(answer);
    fetched.mockReset().mockImplementation(async () => new Response(flacHead(44_100, 357), { status: 206 }));
    vi.stubGlobal('fetch', fetched);
  });
  afterEach(() => vi.unstubAllGlobals());

  it('is believed when its file lasts as long as the song', async () => {
    expect(await addonStreamFor(target)).toMatchObject({ url: answer.url, durationSec: 357 });
    expect(fetched.mock.calls[0]![1].headers).toEqual({ Range: 'bytes=0-41' });
  });

  it('is refused when the file is another recording, or no FLAC, or gone', async () => {
    for (const reply of [new Response(flacHead(44_100, 30)), new Response('x'.repeat(60)), new Response(null, { status: 403 })]) {
      fetched.mockResolvedValue(reply);
      expect(await addonStreamFor(target)).toBeNull();
    }
    stream.mockResolvedValue({ ...answer, format: 'mp3', statedCodec: 'mp3', qualityText: 'HIGH' });
    fetched.mockClear();
    expect(await addonStreamFor(target)).toBeNull();
    expect(fetched).not.toHaveBeenCalled();
  });

  it('gives way to a row that states the right one', async () => {
    search.mockResolvedValue([row(null), { ...row(358), id: 't2' }]);
    expect(await addonStreamFor(target)).toMatchObject({ trackId: 't2', durationSec: 358 });
    expect(fetched).not.toHaveBeenCalled();
  });
});

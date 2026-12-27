import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

vi.mock('./media', () => ({ proxied: (url: string) => url }));
vi.mock('@/playback/trackLog', () => ({ trackLog: { d: vi.fn(), i: vi.fn(), w: vi.fn() } }));

import { trackLog } from '@/playback/trackLog';
import { firstOpen, place, shouldAsk } from './file';

describe('a file an addon names', () => {
  const fetched = vi.fn();
  const a = 'https://a.example/cnd/2/flac/song1?exp=1&sig=secret';
  const b = 'https://b.example/cnd/2/flac/song1?exp=1&sig=secret';
  const refusal = () => new Response('{"error":"Missing bearer token"}', { status: 401, headers: { 'content-type': 'application/json' } });
  beforeEach(() => vi.stubGlobal('fetch', fetched.mockReset()));
  afterEach(() => vi.unstubAllGlobals());

  it('is asked for only when signed or held by several servers', () => {
    expect(shouldAsk(['https://plain.example/song.flac'])).toBe(false);
    expect(shouldAsk([a])).toBe(true);
    expect(shouldAsk(['https://plain.example/1', 'https://plain.example/2'])).toBe(true);
  });

  it('comes from the next server when the first refuses, and the log keeps its secrets', async () => {
    fetched.mockResolvedValueOnce(refusal()).mockResolvedValueOnce(new Response('fLaC', { status: 206, headers: { 'content-type': 'audio/flac' } }));
    expect(await firstOpen([a, b], 'Muzo')).toEqual({ url: b, proven: true });
    const line = vi.mocked(trackLog.w).mock.calls.at(-1)![0];
    expect(line).toBe('Muzo: file refused, HTTP 401 application/json from a.example/cnd/2/flac/***; it said: Missing bearer token');
    expect(place(a)).not.toContain('secret');
  });

  it('is no answer when every server refuses, and the player’s to find out when none can be reached', async () => {
    fetched.mockImplementation(async () => refusal());
    expect(await firstOpen([a, b], 'Muzo')).toEqual({ url: null, proven: false });
    fetched.mockRejectedValue(new TypeError('offline'));
    expect(await firstOpen([a, b], 'Muzo')).toEqual({ url: a, proven: false });
  });
});

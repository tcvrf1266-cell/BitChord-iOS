// @vitest-environment happy-dom
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { parseRemoteValues } from './remoteValues';

const CHILL = 'ggMPOg1uX1JOQWZFeDByc2Jm';
const file = (values: object) => JSON.stringify({ format: 1, ...values });
const HOUR = 3_600_000;

/** The module as a new launch loads it. */
async function launch() {
  vi.resetModules();
  return import('./remoteValues');
}

/** A launch after one that fetched [text]. */
async function launchWith(text: string) {
  vi.stubGlobal('fetch', vi.fn(async () => new Response(text)));
  await (await launch()).refreshRemoteValues();
  return launch();
}

beforeEach(() => {
  localStorage.clear();
  vi.useFakeTimers();
});
afterEach(() => {
  vi.useRealTimers();
  vi.unstubAllGlobals();
});

describe('remote values', () => {
  it('leaves out what makes no sense, and a file of another shape', () => {
    expect(parseRemoteValues(file({ later: 1, moods: { Chill: CHILL, Sad: 7, Focus: 'a b&c' }, pcClients: ['WEB', 3] }))).toEqual({ moods: { Chill: CHILL }, pcClients: ['WEB'] });
    for (const bad of ['', '<html>', 'null', '{"moods":{}}', '{"format":2}', file({}) + ' '.repeat(20_000)]) expect(parseRemoteValues(bad)).toBeNull();
  });

  it('uses the app’s own values until a file has been saved, then the file’s from the next launch', async () => {
    const first = await launch();
    vi.stubGlobal('fetch', vi.fn(async () => new Response(file({ moods: { Chill: CHILL } }))));
    expect(first.moodId('Chill', 'ours')).toBe('ours');
    await first.refreshRemoteValues();
    expect(first.moodId('Chill', 'ours')).toBe('ours');
    const next = await launch();
    expect(next.moodId('Chill', 'ours')).toBe(CHILL);
    expect(next.moodId('Sad', 'ours')).toBe('ours');
    expect(next.moodId('toString', 'ours')).toBe('ours');
  });

  it('puts the named clients first and never loses one', async () => {
    const { remoteFirst } = await launchWith(file({ pcClients: ['WEB', 'NOBODY', 'YTMUSIC', 'WEB'] }));
    expect(remoteFirst(['VISIONOS', 'YTMUSIC', 'WEB', 'MWEB'])).toEqual(['WEB', 'YTMUSIC', 'VISIONOS', 'MWEB']);
    localStorage.clear();
    const without = await launchWith(file({}));
    expect(without.remoteFirst(['VISIONOS', 'YTMUSIC'])).toEqual(['VISIONOS', 'YTMUSIC']);
  });

  it('asks a minute after it is first needed and at most every six hours', async () => {
    const { moodId, refreshRemoteValues } = await launch();
    const fetched = vi.fn(async () => new Response(file({})));
    vi.stubGlobal('fetch', fetched);
    moodId('Chill', '');
    await vi.advanceTimersByTimeAsync(59_000);
    expect(fetched).not.toHaveBeenCalled();
    await vi.advanceTimersByTimeAsync(2_000);
    expect(fetched).toHaveBeenCalledTimes(1);
    await refreshRemoteValues(Date.now() + 5 * HOUR);
    expect(fetched).toHaveBeenCalledTimes(1);
    await refreshRemoteValues(Date.now() + 6 * HOUR);
    expect(fetched).toHaveBeenCalledTimes(2);
  });

  it('keeps the last good copy when the next answer is no good', async () => {
    await launchWith(file({ moods: { Chill: CHILL } }));
    for (const answer of [new Response('gone', { status: 404 }), new Response('<html>')]) {
      vi.stubGlobal('fetch', vi.fn(async () => answer));
      await (await launch()).refreshRemoteValues(Date.now() + 7 * HOUR);
      expect((await launch()).moodId('Chill', 'ours')).toBe(CHILL);
    }
  });
});

// @vitest-environment happy-dom
import type { Innertube } from 'youtubei.js/web';
import { beforeEach, describe, expect, it, vi } from 'vitest';
import { forgetVisitor, renewVisitor, savedVisitor, visitorIsOld, VISITOR_MAX_AGE_MS, VISITOR_MIN_INTERVAL_MS } from './visitor';

const session = (id: string) => ({ session: { context: { client: { visitorData: id } } } }) as unknown as Innertube;
const NOW = 1_800_000_000_000;

beforeEach(forgetVisitor);

describe('the visitor id', () => {
  it('is replaced in place, and remembered for the next start', async () => {
    const yt = session('worn');
    expect(await renewVisitor(yt, async () => 'fresh', 'refused', NOW)).toBe(true);
    expect(yt.session.context.client.visitorData).toBe('fresh');
    expect(savedVisitor()).toEqual({ id: 'fresh', at: NOW });
  });

  it('is asked for once in a while, however many songs are refused', async () => {
    const ask = vi.fn(async () => 'fresh');
    const yt = session('worn');
    await Promise.all([renewVisitor(yt, ask, 'a', NOW), renewVisitor(yt, ask, 'b', NOW)]);
    expect(await renewVisitor(yt, ask, 'c', NOW + 60_000)).toBe(false);
    expect(ask).toHaveBeenCalledTimes(1);
    await renewVisitor(yt, ask, 'd', NOW + VISITOR_MIN_INTERVAL_MS + 1);
    expect(ask).toHaveBeenCalledTimes(2);
  });

  it('stays as it was when YouTube gives none', async () => {
    const yt = session('worn');
    expect(await renewVisitor(yt, async () => { throw new Error('offline'); }, 'refused', NOW)).toBe(false);
    expect(yt.session.context.client.visitorData).toBe('worn');
    expect(savedVisitor()).toBeNull();
  });

  it('is old after a few hours, or when nobody knows its age', async () => {
    expect(visitorIsOld(NOW)).toBe(true);
    await renewVisitor(session('worn'), async () => 'fresh', 'old', NOW);
    expect(visitorIsOld(NOW + 60_000)).toBe(false);
    expect(visitorIsOld(NOW + VISITOR_MAX_AGE_MS + 1)).toBe(true);
  });
});

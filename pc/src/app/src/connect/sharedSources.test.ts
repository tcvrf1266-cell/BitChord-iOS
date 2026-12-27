// @vitest-environment happy-dom
import { beforeEach, describe, expect, it, vi } from 'vitest';
import type { AddonConfig } from '@/addons/store';

vi.mock('@/profile', () => ({ useProfile: { getState: () => ({ view: { status: profile } }) } }));
vi.mock('@/state/toast', () => ({ toast: vi.fn() }));
vi.mock('@/addons/store', async (original) => ({
  ...(await original<typeof import('@/addons/store')>()),
  ensureAddonsLoaded: async () => {},
  identifyAddon: async (url: string): Promise<AddonConfig> => {
    if (down.has(url)) throw new Error('down');
    return config(url);
  },
}));
vi.mock('@/extension/bridge', () => ({ getBridge: () => null }));

import { useAddons } from '@/addons/store';
import { receivedSources } from './sharedSources';

let profile = 'off';
const down = new Set<string>();
const config = (url: string, label = 'Muzo Data'): AddonConfig => ({
  id: `id:${url}`, label, baseUrl: url, enabled: true, qualityOptions: [], pickedQuality: null, bitchordAuth: null,
});
const lent = (...urls: string[]) => urls.map((url) => ({ url, name: 'Muzo Data', kind: 'addon' }));
const here = () => useAddons.getState().sources.map((s) => s.baseUrl);

describe('the sources an iPhone lends', () => {
  beforeEach(() => {
    localStorage.clear();
    down.clear();
    profile = 'off';
    useAddons.setState({ sources: [] });
  });

  it('come by themselves, follow its order, and leave when it no longer lists them', async () => {
    useAddons.setState({ sources: [config('https://own.example', 'Mine')] });
    await receivedSources('iPhone', lent('https://m.example/1', 'https://m.example/2'));
    expect(here()).toEqual(['https://own.example', 'https://m.example/1', 'https://m.example/2']);
    await receivedSources('iPhone', lent('https://m.example/2', 'https://m.example/1'));
    expect(here()).toEqual(['https://own.example', 'https://m.example/2', 'https://m.example/1']);
    await receivedSources('iPhone', []);
    expect(here()).toEqual(['https://own.example']);
  });

  it('replace the ones added with a click before, and never what another name says is the listener’s', async () => {
    useAddons.setState({ sources: [config('https://old.example/1'), config('https://old.example/2'), config('https://own.example', 'Mine')] });
    await receivedSources('iPhone', lent('https://new.example/1', 'https://new.example/2', 'https://new.example/3'));
    expect(here()).toEqual(['https://own.example', 'https://new.example/1', 'https://new.example/2', 'https://new.example/3']);
  });

  it('are not touched by a phone whose listener has said nothing yet', async () => {
    useAddons.setState({ sources: [config('https://old.example/1')] });
    await receivedSources('iPhone', []);
    expect(here()).toEqual(['https://old.example/1']);
  });

  it('keep the old address until every new one can be read', async () => {
    vi.useFakeTimers();
    useAddons.setState({ sources: [config('https://old.example/1')] });
    down.add('https://new.example/1');
    const done = receivedSources('iPhone', lent('https://new.example/1'));
    await vi.advanceTimersByTimeAsync(1_000);
    expect(here()).toEqual(['https://old.example/1']);
    down.clear();
    await vi.advanceTimersByTimeAsync(5_000);
    await done;
    expect(here()).toEqual(['https://new.example/1']);
    vi.useRealTimers();
  });

  it('are the profile’s once it is connected', async () => {
    profile = 'connected';
    await receivedSources('iPhone', lent('https://m.example/1'));
    expect(here()).toEqual([]);
  });
});

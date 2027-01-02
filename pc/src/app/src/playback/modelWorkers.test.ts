import { afterEach, describe, expect, it, vi } from 'vitest';

vi.mock('@/playback/automix/analysis/models', () => ({}));
vi.mock('@/playback/karaoke/topVoice', () => ({}));

const workers = {
  karaoke: () => import('@/playback/karaoke/karaoke.worker'),
  'graphics card': () => import('@/playback/karaoke/top.worker'),
  automix: () => import('@/playback/automix/analysis/models.worker'),
};

/**
 * ONNX Runtime starts its threads from the worker's own file, under the name "em-pthread", and talks
 * to them through `onmessage`. A worker that took it over in them too waited for ever: no karaoke
 * and no Automix analysis ever finished on a computer with threads.
 */
describe.each(Object.entries(workers))("the %s models' worker", (_, load) => {
  afterEach(() => {
    vi.unstubAllGlobals();
    vi.resetModules();
  });

  it.each([
    ['', true],
    ['em-pthread', false],
  ])('named "%s" listens for songs: %s', async (name, listens) => {
    const scope: { name: string; onmessage: unknown } = { name, onmessage: null };
    vi.stubGlobal('self', scope);
    await load();
    expect(typeof scope.onmessage === 'function').toBe(listens);
  });
});

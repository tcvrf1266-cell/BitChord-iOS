// @vitest-environment happy-dom
import { act } from 'react';
import { createRoot, type Root } from 'react-dom/client';
import { afterEach, beforeEach, expect, it, vi } from 'vitest';
import type { Track } from '@/data/music/types';

(globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;

const playList = vi.hoisted(() => vi.fn());
vi.mock('@/components/music/play', () => ({ playList, playTrack: vi.fn(), prepareTrack: (track: Track) => track }));
vi.mock('@/components/music/TrackMenu', () => ({ TrackMenu: () => null }));

import { HistoryDays } from './HistoryDays';

const song = (title: string) => ({ videoId: title, title, artists: [], album: null, durationSec: 60, explicit: false, thumbnail: null, index: null, plays: null }) as Track;
const source = { title: 'Recently Played', type: 'library' as const, id: 'recent' };

let root: Root;
let host: HTMLElement;
beforeEach(() => {
  host = document.body.appendChild(document.createElement('div'));
  root = createRoot(host);
});
afterEach(() => {
  act(() => root.unmount());
  host.remove();
});

it('shows the days, narrows them as you type, and still plays the whole history', () => {
  const days = [
    { title: 'Today', tracks: [song('one'), song('two')] },
    { title: 'Yesterday', tracks: [song('three'), song('one')] },
  ];
  act(() => root.render(<HistoryDays days={days} source={source} />));
  const headings = () => [...host.querySelectorAll('h2')].map((h) => h.textContent);
  expect(headings()).toEqual(['Today', 'Yesterday']);

  const field = host.querySelector('input')!;
  act(() => {
    Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value')!.set!.call(field, 'THREE');
    field.dispatchEvent(new Event('input', { bubbles: true }));
  });
  expect(headings()).toEqual(['Yesterday']);

  act(() => host.querySelector<HTMLButtonElement>('button[aria-label="Play three"]')!.click());
  const [tracks, index] = playList.mock.calls[0]!;
  expect(tracks.map((track: Track) => track.title)).toEqual(['one', 'two', 'three']);
  expect(index).toBe(2);
});

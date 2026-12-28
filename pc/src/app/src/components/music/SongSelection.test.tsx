// @vitest-environment happy-dom
import { act } from 'react';
import { createRoot, type Root } from 'react-dom/client';
import { MemoryRouter } from 'react-router';
import { afterEach, beforeEach, expect, it, vi } from 'vitest';
import type { Track } from '@/data/music/types';

(globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;

const play = vi.fn();
const toast = vi.fn();
const add = vi.fn();
const remove = vi.fn();
const download = vi.fn((..._: unknown[]) => Promise.resolve());
const downloads = { active: {}, downloaded: {} as Record<string, string>, collections: {} as Record<string, unknown> };
let signedIn = true;

vi.mock('@/state/toast', () => ({ copyText: vi.fn(), toast: (text: string) => toast(text) }));
vi.mock('@/state/player', () => ({
  currentTrack: () => undefined,
  usePlayer: Object.assign((pick: (s: unknown) => unknown) => pick({ playing: false, items: [], togglePlay: vi.fn() }), {
    getState: () => ({ playTracks: play }),
  }),
}));
vi.mock('@/playback/download', () => ({
  downloadAlbum: (...args: unknown[]) => download(...args),
  downloadTrack: vi.fn(),
  verifyDownloadedTrack: vi.fn(),
  useDownloads: Object.assign((pick: (s: unknown) => unknown) => pick(downloads), { getState: () => downloads }),
}));
vi.mock('@/data/music/queries', () => ({
  useSignedIn: () => signedIn,
  usePlaylistOptions: () => ({ isPending: false, isError: false, data: [{ playlistId: 'PL_FAV', title: 'Favorites' }] }),
  useAddToPlaylist: () => ({ mutate: add }),
  useRemoveFromPlaylist: () => ({ mutate: remove }),
}));
vi.mock('./TrackMenu', async () => {
  const { useAddToPlaylist } = await import('@/data/music/queries');
  return {
    TrackMenu: () => <button data-testid="row-menu" />,
    PlaylistChoices: ({ videoId, onDone }: { videoId: string[]; onDone: () => void }) => {
      const mutation = useAddToPlaylist();
      return (
        <button
          data-testid="favorites"
          onClick={() => {
            mutation.mutate({ playlistId: 'PL_FAV', videoId } as never);
            onDone();
          }}
        />
      );
    },
  };
});

import { SongSelectionBar, useSongSelection } from './SongSelection';
import { TrackList } from './TrackList';

const song = (videoId: string, setVideoId?: string, unavailable?: 'missing'): Track =>
  ({
    videoId,
    title: `Song ${videoId}`,
    artists: [{ id: 'UC1', name: 'Artist' }],
    album: null,
    durationSec: 200,
    explicit: false,
    thumbnail: null,
    index: null,
    plays: null,
    unavailable,
    removal: setVideoId ? { playlistId: 'VLPL1', setVideoId } : undefined,
  }) satisfies Track;

let host: HTMLDivElement;
let root: Root;

function Page({ rows }: { rows: Track[] }) {
  const selection = useSongSelection(rows);
  return (
    <MemoryRouter>
      <button data-testid="start" onClick={selection.start} />
      <TrackList tracks={rows} variant="playlist" picks={selection.picks} />
      <SongSelectionBar listId="VLPL1" listTitle="Mine" rows={rows} selection={selection} prepare={(tracks) => tracks} />
    </MemoryRouter>
  );
}

const show = (rows: Track[]) => act(() => root.render(<Page rows={rows} />));
const click = (target: Element | null | undefined, init: MouseEventInit = {}) =>
  act(() => void target!.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true, ...init })));
const bar = () => host.querySelector('[role="toolbar"]');
const button = (text: string) => [...document.querySelectorAll('button')].find((b) => (b.getAttribute('aria-label') ?? b.textContent) === text);
const box = (id: string) => host.querySelector(`[aria-label="Select Song ${id}"]`);
const start = () => click(host.querySelector('[data-testid="start"]'));

beforeEach(() => {
  host = document.createElement('div');
  document.body.append(host);
  root = createRoot(host);
  signedIn = true;
  downloads.downloaded = {};
  downloads.collections = {};
  for (const mock of [play, toast, add, remove, download]) mock.mockClear();
});
afterEach(() => {
  act(() => root.unmount());
  host.remove();
});

it('picks with a click anywhere on the row, without playing it or following its links', () => {
  show([song('a'), song('b')]);
  expect(bar()).toBeNull();
  start();
  expect(host.querySelector('[data-testid="row-menu"]')).toBeNull();
  const link = box('a')!.closest('[class*="group/row"]')!.querySelector('a')!;
  const event = new MouseEvent('click', { bubbles: true, cancelable: true });
  act(() => void link.dispatchEvent(event));
  expect(event.defaultPrevented).toBe(true);
  expect(box('a')!.getAttribute('aria-checked')).toBe('true');
  expect(bar()!.textContent).toContain('1 selected');
  act(() => void link.dispatchEvent(new MouseEvent('dblclick', { bubbles: true })));
  expect(play).not.toHaveBeenCalled();
  click(box('a'));
  expect(bar()!.textContent).toContain('0 selected');
});

it('counts two clicks that come before the page is drawn again', () => {
  show([song('a'), song('b')]);
  start();
  act(() => ['a', 'b'].forEach((id) => box(id)!.dispatchEvent(new MouseEvent('click', { bubbles: true }))));
  expect(bar()!.textContent).toContain('2 selected');
});

it('takes a run of songs with Shift, and Select all leaves out what cannot be played', () => {
  show([song('a'), song('b'), song('c', undefined, 'missing'), song('d'), song('e')]);
  start();
  click(box('a'));
  click(box('d'), { shiftKey: true });
  expect(bar()!.textContent).toContain('3 selected');
  click(button('Select all'));
  expect(bar()!.textContent).toContain('4 selected');
  expect(box('c')).toBeNull();
});

it('removes only the entry picked when a song is in the playlist twice, after asking', () => {
  show([song('a', 'E1'), song('a', 'E2'), song('b', 'E3')]);
  start();
  const boxes = host.querySelectorAll('[role="checkbox"]');
  click(boxes[1]);
  click(boxes[2]);
  click(button('Remove'));
  expect(remove).not.toHaveBeenCalled();
  expect(document.body.textContent).toContain('Remove 2 songs from this playlist?');
  click([...document.querySelectorAll('[role="alertdialog"] button, [role="dialog"] button')].find((b) => b.textContent === 'Remove'));
  expect(remove.mock.calls[0]![0]).toEqual({
    playlistId: 'VLPL1',
    entries: [
      { videoId: 'a', setVideoId: 'E2' },
      { videoId: 'b', setVideoId: 'E3' },
    ],
  });
  expect(bar()).toBeNull();
});

it('adds the picked songs to a playlist in the page order', () => {
  show([song('a'), song('b'), song('c')]);
  start();
  click(box('c'));
  click(box('a'));
  click(button('Add to playlist'));
  click(document.querySelector('[data-testid="favorites"]'));
  expect(add).toHaveBeenCalledWith({ playlistId: 'PL_FAV', videoId: ['a', 'c'] });
  expect(bar()).toBeNull();
});

it('downloads what is not on the computer yet, beside a download of the same list', () => {
  downloads.downloaded = { a: 'file' };
  show([song('a'), song('b')]);
  start();
  click(button('Select all'));
  click(button('Download'));
  expect(download).toHaveBeenLastCalledWith('VLPL1', 'Mine', [expect.objectContaining({ videoId: 'b' })]);

  downloads.collections = { VLPL1: {} };
  start();
  click(box('b'));
  click(button('Download'));
  expect(download).toHaveBeenLastCalledWith('VLPL1#b', 'Mine', [expect.objectContaining({ videoId: 'b' })]);

  start();
  click(box('a'));
  click(button('Download'));
  expect(toast).toHaveBeenCalledWith('Already downloaded');
  expect(download).toHaveBeenCalledTimes(2);
});

it('leaves out what needs the account when signed out, and closes with Escape', () => {
  signedIn = false;
  show([song('a', 'E1'), song('b', 'E2')]);
  start();
  expect(button('Add to playlist')).toBeUndefined();
  expect(button('Remove')).toBeUndefined();
  act(() => void window.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape' })));
  expect(bar()).toBeNull();
});

it('does not act on a picked song the search hides', () => {
  const rows = [song('a'), song('b')];
  show(rows);
  start();
  click(button('Select all'));
  show(rows.slice(1));
  expect(bar()!.textContent).toContain('1 selected');
});

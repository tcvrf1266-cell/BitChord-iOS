// @vitest-environment happy-dom
import { QueryClientProvider } from '@tanstack/react-query';
import { act, type ReactNode } from 'react';
import { createRoot, type Root } from 'react-dom/client';
import { MemoryRouter, Route, Routes } from 'react-router';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import type { NetworkSong, NetworkState } from '@/desktop';

const { songs, state, network } = vi.hoisted(() => {
  const songs: NetworkSong[] = [
    { id: 'smb:nas/Music/Dalla/02 - Futura.flac', title: 'Futura', artist: null, number: 2, album: 'Dalla', cover: 'smb:nas/Music/Dalla/cover.jpg', ext: 'flac' },
    { id: 'smb:nas/Music/Dalla/01 - Caruso.flac', title: 'Caruso', artist: null, number: 1, album: 'Dalla', cover: null, ext: 'flac' },
    { id: 'smb:nas/Music/Mina - Se telefonando.mp3', title: 'Se telefonando', artist: 'Mina', number: null, album: null, cover: null, ext: 'mp3' },
  ];
  const state: NetworkState = {
    can: { webdav: true, smb: true },
    set: { webdav: true, smb: true },
    fields: { smb_host: 'nas', smb_share: 'Music', webdav_url: '' },
    password: { webdav: false, smb: true },
  };
  const network = {
    state: vi.fn(() => Promise.resolve(state)),
    test: vi.fn(),
    save: vi.fn((..._: unknown[]) => Promise.resolve(state)),
    clear: vi.fn(),
    kept: vi.fn((): Promise<NetworkSong[] | null> => Promise.resolve(null)),
    list: vi.fn((): Promise<unknown> => Promise.resolve({ ok: true, songs })),
    upload: vi.fn(),
    onState: vi.fn(() => () => undefined),
  };
  return { songs, state, network };
});
vi.mock('@/desktop', async (original) => ({ ...(await original<object>()), desktop: { network } }));

import { queryClient } from '@/lib/queryClient';
import NetworkLibraryPage from '@/pages/NetworkLibraryPage';
import { hasLocalDownload, resolveLocalDownload } from '@/playback/downloadedStore';
import { albumsOf, trackOf, useNetwork } from './library';
import { ServerSettings } from './ServerSettings';
import { UploadClash, UploadItem } from './Upload';

let host: HTMLElement;
let root: Root;
const show = (node: ReactNode) => act(async () => root.render(node));
const text = () => document.body.textContent ?? '';
/** The innermost thing on the page that says [words]. */
const said = (words: string, among = '*') => [...document.body.querySelectorAll<HTMLElement>(among)].filter((one) => one.textContent === words).at(-1)!;
const until = (test: () => boolean) => vi.waitFor(async () => {
  await act(async () => undefined);
  expect(test()).toBe(true);
});
const click = (node: HTMLElement) => act(async () => node.click());
const type = (field: HTMLInputElement, value: string) =>
  act(async () => {
    Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value')!.set!.call(field, value);
    field.dispatchEvent(new Event('input', { bubbles: true }));
  });

const page = (href: string) =>
  show(
    <QueryClientProvider client={queryClient}>
      <MemoryRouter initialEntries={[href]}>
        <Routes>
          <Route path="/network/:kind" element={<NetworkLibraryPage />} />
        </Routes>
      </MemoryRouter>
    </QueryClientProvider>,
  );

beforeEach(() => {
  vi.clearAllMocks();
  queryClient.clear();
  useNetwork.setState({ state });
  (globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;
  host = document.body.appendChild(document.createElement('div'));
  root = createRoot(host);
});
afterEach(async () => {
  await act(async () => root.unmount());
  host.remove();
});

describe('the listener’s own server', () => {
  it('plays its songs like files, with the album in its order', async () => {
    const id = songs[0]!.id;
    expect(hasLocalDownload(id)).toBe(true);
    expect(await resolveLocalDownload(id)).toMatchObject({ url: `bitchord-net://song/${encodeURIComponent(id)}`, ext: 'flac' });
    const [dalla, ...others] = albumsOf(songs.map(trackOf));
    expect(others).toEqual([]);
    expect(dalla!.tracks.map((track) => track.title)).toEqual(['Caruso', 'Futura']);
    // The picture inside the song stands in for one beside it.
    expect(dalla!.tracks[0]!.thumbnail).toBe(`bitchord-net://cover/${encodeURIComponent(songs[1]!.id)}`);
  });

  it('shows the songs, finds one and opens an album', async () => {
    await page('/network/smb');
    await until(() => text().includes('Futura'));
    const find = document.querySelector<HTMLInputElement>('input[aria-label="Find in this library"]')!;
    await type(find, 'mina');
    await until(() => !text().includes('Futura'));
    expect(text()).toContain('Se telefonando');
    await type(find, '');
    await click(said('Albums', '[role=tab]'));
    await until(() => !!said('Dalla', 'a span'));
    await click(said('Dalla', 'a span'));
    await until(() => !!said('Dalla', 'h1'));
    expect(text()).toContain('Caruso');
    expect(text()).not.toContain('Se telefonando');
  });

  it('keeps the songs seen last on the page when the server is away', async () => {
    network.kept.mockResolvedValueOnce(songs);
    network.list.mockResolvedValueOnce({ ok: false, reason: 'unreachable', status: null });
    await page('/network/smb');
    await until(() => text().includes('Shown as last seen. The server can’t be reached'));
    expect(text()).toContain('Futura');
  });

  it('keeps a server only once it answers', async () => {
    await show(
      <MemoryRouter>
        <ServerSettings />
      </MemoryRouter>,
    );
    await click([...document.querySelectorAll('button')].filter((one) => one.textContent === 'Edit')[1]!);
    await type(document.querySelector<HTMLInputElement>('[role=dialog] input[type=password]')!, 'wrong');
    network.test.mockResolvedValueOnce({ ok: false, reason: 'signIn', status: null });
    await click(said('Save', 'button'));
    await until(() => text().includes('refused the username or the password'));
    expect(network.save).not.toHaveBeenCalled();
    network.test.mockResolvedValueOnce({ ok: true });
    await click(said('Save', 'button'));
    await until(() => network.save.mock.calls.length === 1);
    expect(network.save).toHaveBeenCalledWith('smb', expect.objectContaining({ smb_host: 'nas', password: 'wrong' }));
  });

  it('asks before writing over a song that is already there', async () => {
    const track = { ...trackOf(songs[2]!), videoId: 'abcdefghijk' };
    await show(
      <>
        <UploadItem track={track} path={'C:\\x.mp3'} onClose={() => undefined} />
        <UploadClash />
      </>,
    );
    network.upload.mockResolvedValue({ ok: true, exists: true });
    await click(said('Upload to WebDAV', 'button'));
    expect(network.upload).toHaveBeenLastCalledWith('C:\\x.mp3', 'Se telefonando', 'Mina', 'ask');
    network.upload.mockResolvedValue({ ok: true, exists: false });
    await click(said('Keep Both', 'button'));
    expect(network.upload).toHaveBeenLastCalledWith('C:\\x.mp3', 'Se telefonando', 'Mina', 'keepBoth');
    expect(said('Keep Both', 'button')).toBeUndefined();
  });
});

import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { createServer, type Server } from 'node:http';
import type { AddressInfo } from 'node:net';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

let userData = '';
const handlers = new Map<string, (...args: unknown[]) => unknown>();
vi.mock('electron', () => ({
  app: { getPath: () => userData },
  ipcMain: { handle: (name: string, handler: (...args: unknown[]) => unknown) => handlers.set(name, handler), on: () => undefined },
  net: { fetch: (url: string, init: RequestInit) => fetch(url, init) },
  safeStorage: {
    isEncryptionAvailable: () => true,
    encryptString: (text: string) => Buffer.from([...text].reverse().join('')),
    decryptString: (bytes: Buffer) => [...bytes.toString()].reverse().join(''),
  },
  shell: {},
}));

import { coverIn } from './mediaTags';
import { handleNetworkRequest, networkHeld, serveNetworkMusic, takeNetwork } from './networkMusic';
import { hostAndPort, NetworkShare, pathOf, shareRoot, type ShareAccess } from './network/share';
import { namesFrom, pickCover, type NetworkSong } from './network/songs';
import { addressOf, entriesOf, normalizeUrl, uploadName } from './network/webdav';

const share: ShareAccess = { host: 'NAS.local', share: 'Music', folder: '', username: '', password: '' };
const picture = Buffer.concat([Buffer.from([0xff, 0xd8, 0xff, 0xe0]), Buffer.alloc(200, 7)]);

beforeEach(() => {
  userData = mkdtempSync(join(tmpdir(), 'bitchord-net-'));
});
afterEach(() => rmSync(userData, { recursive: true, force: true }));

describe('names', () => {
  it('reads the title, the artist and the place from the name of the file', () => {
    expect(namesFrom('Lucio Dalla - Caruso.flac')).toEqual({ title: 'Caruso', artist: 'Lucio Dalla', number: null });
    expect(namesFrom('03 - Futura.mp3')).toEqual({ title: 'Futura', artist: null, number: 3 });
    expect(namesFrom('03. Dalla - Futura.mp3')).toEqual({ title: 'Futura', artist: 'Dalla', number: 3 });
    expect(namesFrom('99 Luftballons.mp3')).toEqual({ title: '99 Luftballons', artist: null, number: null });
    expect(namesFrom('1999 - Remix.mp3')).toEqual({ title: 'Remix', artist: '1999', number: null });
  });

  it('takes a picture called cover before any other', () => {
    const file = (name: string) => ({ id: name, name, folder: 'f', folderName: null });
    expect(pickCover([file('IMG_1.jpg'), file('Folder.jpg'), file('cover.png')])?.name).toBe('cover.png');
    expect(pickCover([file('b.jpg'), file('a.jpg')])?.name).toBe('a.jpg');
    expect(pickCover([])).toBeNull();
  });

  it('writes a name a server can’t take for a folder', () => {
    expect(uploadName('Back in Black', 'AC/DC')).toBe('AC_DC - Back in Black');
    expect(uploadName('..', '')).toBe('track');
  });
});

describe('WebDAV', () => {
  it('reads what is in a folder, whatever the prefix', () => {
    const xml = `<?xml version="1.0"?><D:multistatus xmlns:D="DAV:">
      <D:response><D:href>/dav/Music/</D:href><D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop></D:propstat></D:response>
      <D:response><D:href>/dav/Music/Album%20Uno/</D:href><D:propstat><D:prop><D:displayname>Album Uno</D:displayname><D:resourcetype><D:collection/></D:resourcetype></D:prop></D:propstat></D:response>
      <D:response><D:href>http://inside:8080/dav/Music/A%20-%20B.mp3</D:href><D:propstat><D:prop><D:displayname>Tom &amp; Co &#8211; x.mp3</D:displayname><D:resourcetype/></D:prop></D:propstat><D:responsedescription>ok</D:responsedescription></D:response>
    </D:multistatus>`;
    expect(entriesOf(xml, 'https://nas.example/dav/Music')).toEqual([
      { url: 'https://nas.example/dav/Music/Album%20Uno/', name: 'Album Uno', folder: true },
      { url: 'https://nas.example/dav/Music/A%20-%20B.mp3', name: 'Tom & Co – x.mp3', folder: false },
    ]);
    const plain = '<multistatus xmlns="DAV:"><response><href>b.flac</href><propstat><prop><resourcetype/></prop></propstat></response></multistatus>';
    expect(entriesOf(plain, 'http://nas/m')).toEqual([{ url: 'http://nas/m/b.flac', name: 'b.flac', folder: false }]);
  });

  it('gives the password to its own server only', () => {
    const access = { url: 'https://nas.example/dav', username: 'u', password: 'p' };
    expect(addressOf('webdav:https://nas.example/dav/a.mp3', access)).toBe('https://nas.example/dav/a.mp3');
    expect(addressOf('webdav:https://evil.example/dav/a.mp3', access)).toBeNull();
    expect(addressOf('webdav:http://nas.example/dav/a.mp3', access)).toBeNull();
    expect(addressOf('smb:nas/Music/a.mp3', access)).toBeNull();
    expect(normalizeUrl(' nas.local/dav// ')).toBe('https://nas.local/dav');
  });
});

describe('shared folders', () => {
  it('writes the server as Windows does', () => {
    expect(hostAndPort('smb://NAS:4445/Music')).toEqual({ host: 'nas', port: 4445 });
    expect(hostAndPort('\\\\nas\\Music')).toEqual({ host: 'nas', port: 445 });
    expect(shareRoot(share)).toBe('\\\\nas.local\\Music');
    expect(shareRoot({ ...share, host: '[fe80::1]' })).toBe('\\\\fe80--1.ipv6-literal.net\\Music');
  });

  it('never leaves the share', () => {
    expect(pathOf('smb:nas.local/Music/a/b.mp3', share)).toEqual(['a', 'b.mp3']);
    expect(pathOf('smb:nas.local/Music/../b.mp3', share)).toBeNull();
    expect(pathOf('smb:nas.local/Music/a\\..\\..\\b.mp3', share)).toBeNull();
    expect(pathOf('smb:nas.local/Music/b.mp3:hidden.mp3', share)).toBeNull();
    expect(pathOf('smb:other/Music/b.mp3', share)).toBeNull();
  });

  it('lists the songs with their folders and covers, and signs in once', async () => {
    const root = join(userData, 'share');
    mkdirSync(join(root, 'media', 'Dalla'), { recursive: true });
    mkdirSync(join(root, 'media', '@eaDir'), { recursive: true });
    for (const file of ['Dalla/02 - Futura.flac', 'Dalla/Cover.jpg', 'Dalla/notes.txt', '@eaDir/thumb.mp3', 'Loose - Song.mp3']) writeFileSync(join(root, 'media', file), 'x');
    const signIn = vi.fn(() => Promise.resolve());
    const shares = new NetworkShare(() => root, signIn);
    const access = { ...share, folder: 'media', username: 'edo', password: 'x' };
    const { songs } = await shares.list(access);
    expect(songs.sort((a, b) => a.id.localeCompare(b.id))).toEqual([
      { id: 'smb:nas.local/Music/media/Dalla/02 - Futura.flac', title: 'Futura', artist: null, number: 2, album: 'Dalla', cover: 'smb:nas.local/Music/media/Dalla/Cover.jpg', ext: 'flac' },
      { id: 'smb:nas.local/Music/media/Loose - Song.mp3', title: 'Song', artist: 'Loose', number: null, album: null, cover: null, ext: 'mp3' },
    ]);
    expect(await shares.file('smb:nas.local/Music/media/Loose - Song.mp3', access)).toBe(join(root, 'media', 'Loose - Song.mp3'));
    expect(signIn).toHaveBeenCalledTimes(1);
    await expect(shares.list({ ...access, folder: 'nowhere' })).rejects.toMatchObject({ reason: 'notFound' });
    await expect(shares.list({ ...access, host: 'nas:4445' })).rejects.toMatchObject({ reason: 'port' });
  });
});

describe('pictures inside an MP3', () => {
  const read = (bytes: Buffer) =>
    coverIn({ read: (into, offset, length, position) => Promise.resolve({ bytesRead: bytes.copy(into, offset, position, position + length) }) }, () => Promise.resolve(bytes.length));
  const size = (n: number) => Buffer.from([(n >> 21) & 0x7f, (n >> 14) & 0x7f, (n >> 7) & 0x7f, n & 0x7f]);
  const tag = (version: number, frames: Buffer) => Buffer.concat([Buffer.from('ID3'), Buffer.from([version, 0, 0]), size(frames.length + 10), frames, Buffer.alloc(10)]);

  it.each([3, 4])('finds the front cover of an ID3v2.%i tag', async (version) => {
    const frame = (kind: number, bytes: Buffer) => {
      const inside = Buffer.concat([Buffer.from([1]), Buffer.from('image/jpeg\0'), Buffer.from([kind, 0xff, 0xfe, 0x41, 0, 0, 0]), bytes]);
      const length = Buffer.alloc(4);
      length.writeUInt32BE(inside.length);
      return Buffer.concat([Buffer.from('APIC'), version === 4 ? size(inside.length) : length, Buffer.alloc(2), inside]);
    };
    const found = await read(tag(version, Buffer.concat([frame(4, Buffer.alloc(40, 1)), frame(3, picture)])));
    expect(found?.mime).toBe('image/jpeg');
    expect(found?.bytes.equals(picture)).toBe(true);
  });

  it('finds the one of the oldest tags, and nothing where there is none', async () => {
    const inside = Buffer.concat([Buffer.from([0]), Buffer.from('JPG'), Buffer.from([3, 0]), picture]);
    const old = Buffer.concat([Buffer.from('PIC'), Buffer.from([0, 0, inside.length]), inside]);
    expect((await read(tag(2, old)))?.bytes.equals(picture)).toBe(true);
    expect(await read(tag(3, Buffer.alloc(0)))).toBeNull();
  });
});

describe('a server of one’s own, from the page', () => {
  const song = Buffer.from(Array.from({ length: 5_000 }, (_, i) => i % 251));
  let server: Server;
  let url = '';
  let dropAfter = 0;
  const stored = new Map<string, Buffer>();
  const ask = (name: string, ...args: unknown[]) => handlers.get(`bitchord-network:${name}`)!({}, ...args) as Promise<never>;
  const files: Record<string, Buffer> = { '/dav/Dalla/01%20-%20Futura.flac': song, '/dav/Dalla/folder.jpg': picture };

  beforeEach(async () => {
    server = createServer((request, response) => {
      const { method, url: path = '' } = request;
      if (request.headers.authorization !== `Basic ${Buffer.from('edo:secret').toString('base64')}`) return void response.writeHead(401).end();
      if (method === 'PROPFIND') {
        const row = (href: string, folder: boolean) => `<d:response><d:href>${href}</d:href><d:propstat><d:prop><d:resourcetype>${folder ? '<d:collection/>' : ''}</d:resourcetype></d:prop></d:propstat></d:response>`;
        const rows = path === '/dav/' ? [row('/dav/', true), row('/dav/Dalla/', true)] : [row('/dav/Dalla/', true), ...Object.keys(files).map((file) => row(file, false))];
        return void response.writeHead(207).end(`<d:multistatus xmlns:d="DAV:">${rows.join('')}</d:multistatus>`);
      }
      if (method === 'PUT') {
        const parts: Buffer[] = [];
        request.on('data', (part: Buffer) => parts.push(part));
        return void request.on('end', () => {
          stored.set(path, Buffer.concat(parts));
          response.writeHead(201).end();
        });
      }
      const file = files[path] ?? stored.get(path);
      if (!file) return void response.writeHead(404).end();
      const [, from, to] = /bytes=(\d+)-(\d*)/.exec(request.headers.range ?? '') ?? [];
      const start = Number(from ?? 0);
      const end = to ? Math.min(Number(to), file.length - 1) : file.length - 1;
      response.writeHead(from ? 206 : 200, { 'Content-Length': end - start + 1, ...(from && { 'Content-Range': `bytes ${start}-${end}/${file.length}` }) });
      if (method === 'HEAD') return void response.end();
      if (!dropAfter) return void response.end(file.subarray(start, end + 1));
      const cut = dropAfter;
      dropAfter = 0;
      response.write(file.subarray(start, start + cut), () => setTimeout(() => response.destroy(), 30));
    });
    await new Promise<void>((ready) => server.listen(0, '127.0.0.1', ready));
    url = `http://127.0.0.1:${(server.address() as AddressInfo).port}/dav`;
    serveNetworkMusic(() => null, () => true);
    await ask('clear', 'webdav');
  });
  afterEach(() => new Promise((done) => server.close(done)));

  const values = () => ({ webdav_url: url, webdav_username: 'edo', password: 'secret' });

  it('tests, keeps and lists it, and plays a song and its cover', async () => {
    expect(await ask('test', 'webdav', { ...values(), password: 'wrong' })).toEqual({ ok: false, reason: 'signIn', status: 401 });
    expect(await ask('test', 'webdav', values())).toEqual({ ok: true });
    expect(await ask('list', 'webdav')).toBeNull();
    const state = await ask('save', 'webdav', values());
    expect(state).toMatchObject({ set: { webdav: true }, password: { webdav: true } });
    expect(JSON.stringify(state)).not.toContain('secret');

    const { songs } = (await ask('list', 'webdav')) as { songs: NetworkSong[] };
    const id = `webdav:${url}/Dalla/01%20-%20Futura.flac`;
    expect(songs).toEqual([{ id, title: 'Futura', artist: null, number: 1, album: 'Dalla', cover: `webdav:${url}/Dalla/folder.jpg`, ext: 'flac' }]);
    expect(await ask('kept', 'webdav')).toEqual(songs);

    const get = (kind: string, what: string, range?: string) => handleNetworkRequest(new Request(`bitchord-net://${kind}/${encodeURIComponent(what)}`, range ? { headers: { range } } : {}));
    const piece = await get('song', id, 'bytes=100-199');
    expect([piece.status, piece.headers.get('content-range'), piece.headers.get('content-type')]).toEqual([206, 'bytes 100-199/5000', 'audio/flac']);
    expect(Buffer.from(await piece.arrayBuffer()).equals(song.subarray(100, 200))).toBe(true);
    const cover = await get('cover', songs[0]!.cover!);
    expect(Buffer.from(await cover.arrayBuffer()).equals(picture)).toBe(true);
    expect((await get('song', 'webdav:http://127.0.0.1:1/x.flac')).status).toBe(404);
    expect((await get('song', `webdav:${url}/secret.txt`)).status).toBe(404);
  });

  it('goes on from where a connection broke', async () => {
    await ask('save', 'webdav', values());
    dropAfter = 1_200;
    const answer = await handleNetworkRequest(new Request(`bitchord-net://song/${encodeURIComponent(`webdav:${url}/Dalla/01%20-%20Futura.flac`)}`, { headers: { range: 'bytes=0-' } }));
    expect(Buffer.from(await answer.arrayBuffer()).equals(song)).toBe(true);
  });

  it('sends a download to it, and never over another file unasked', async () => {
    await ask('save', 'webdav', values());
    const songsFolder = join(userData, 'BitChord', 'songs');
    mkdirSync(songsFolder, { recursive: true });
    const path = join(songsFolder, 'x.mp3');
    writeFileSync(path, 'one');
    expect(await ask('upload', path, 'Caruso', 'Dalla', 'ask')).toEqual({ ok: true, exists: false });
    writeFileSync(path, 'two');
    expect(await ask('upload', path, 'Caruso', 'Dalla', 'ask')).toEqual({ ok: true, exists: true });
    expect(await ask('upload', path, 'Caruso', 'Dalla', 'keepBoth')).toEqual({ ok: true, exists: false });
    expect(Object.fromEntries([...stored].map(([name, bytes]) => [name, bytes.toString()]))).toEqual({ '/dav/Dalla%20-%20Caruso.mp3': 'one', '/dav/Dalla%20-%20Caruso%20(1).mp3': 'two' });
    expect(await ask('upload', join(userData, 'bitchord-secrets.json'), 'x', '', 'ask')).toBeNull();
  });

  it('is shared with the other devices under the phones’ names', async () => {
    await ask('save', 'webdav', values());
    expect(networkHeld()).toMatchObject({ webdav_url: url, webdav_username: 'edo' });
    takeNetwork({ settings: { webdav_url: 'https://other/dav', theme_mode: 'dark' }, credentials: {}, addons: null });
    expect(networkHeld()).toMatchObject({ webdav_url: 'https://other/dav' });
    expect(networkHeld()).not.toHaveProperty('theme_mode');
  });
});

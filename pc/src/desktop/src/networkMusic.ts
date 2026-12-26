import { app, ipcMain, net, type BrowserWindow } from 'electron';
import { createHash } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { readFile, stat } from 'node:fs/promises';
import { join } from 'node:path';
import { writeFileAtomic } from './appPaths';
import { note } from './diagnostics';
import { AUDIO_MIME_BY_EXT, downloadExists, serveRangeRequest } from './downloads';
import { coverIn, readEmbeddedCover, type EmbeddedCover, type MediaReader } from './mediaTags';
import { hostAndPort, isShareId, isShareSet, NetworkShare, type ShareAccess } from './network/share';
import { extensionOf, isAudioName, isImageName, NetworkMusicError, type NetworkKind, type NetworkSong } from './network/songs';
import { addressOf, isWebDavId, listWebDav, normalizeUrl, openWebDav, parsedUrl, reasonOf, testWebDav, uploadName, uploadWebDav, type Fetch, type WebDavAccess } from './network/webdav';
import type { Changes, Value } from './profile/values';
import { secret, setSecret } from './secrets';

/**
 * Music on the listener's own server: a WebDAV folder or a folder shared on the network (the
 * iPhone's NetworkLibrary). The page gets the list of songs and never a password; the songs and
 * their covers come through `bitchord-net:`, which reaches those two places and nothing else.
 */
export const NETWORK_SCHEME = 'bitchord-net';

type FromPage = (event: Electron.IpcMainEvent | Electron.IpcMainInvokeEvent) => boolean;

/** The phones' names for them, which are also those the profile shares. */
const FIELDS = {
  webdav: ['webdav_url', 'webdav_username'],
  smb: ['smb_host', 'smb_share', 'smb_base_path', 'smb_username'],
} as const;
const PASSWORD = { webdav: 'webdav_password', smb: 'smb_password' } as const;
const NAMES: readonly string[] = [...FIELDS.webdav, ...FIELDS.smb];
const KINDS: readonly NetworkKind[] = ['webdav', 'smb'];

/** Pictures kept at hand, in bytes. */
const COVERS_KEPT = 48 * 1024 * 1024;
const MAX_COVER = 12 * 1024 * 1024;
/** Songs opened at a time to look for the picture inside them. */
const LOOKING = 4;
const BLOCK = 256 * 1024;

type Settings = Record<string, string>;

const settingsFile = () => join(app.getPath('userData'), 'bitchord-network.json');
const listFile = (kind: NetworkKind) => join(app.getPath('userData'), `bitchord-network-${kind}.json`);

let settings: Settings | null = null;

function held(): Settings {
  if (settings) return settings;
  try {
    const read = JSON.parse(readFileSync(settingsFile(), 'utf8')) as Record<string, unknown>;
    settings = Object.fromEntries(NAMES.flatMap((name) => (typeof read[name] === 'string' ? [[name, read[name]]] : [])));
  } catch {
    settings = {};
  }
  return settings;
}

function keep(change: Settings): void {
  settings = { ...held(), ...change };
  writeFileAtomic(settingsFile(), JSON.stringify(settings));
}

const webdav = (from: Settings = held(), password = secret(PASSWORD.webdav) ?? ''): WebDavAccess => ({
  url: normalizeUrl(from.webdav_url ?? ''),
  username: from.webdav_username ?? '',
  password,
});

const smb = (from: Settings = held(), password = secret(PASSWORD.smb) ?? ''): ShareAccess => ({
  host: from.smb_host ?? '',
  share: from.smb_share ?? '',
  folder: from.smb_base_path ?? '',
  username: from.smb_username ?? '',
  password,
});

/** Only Windows opens shared folders by their address. */
const CAN: Record<NetworkKind, boolean> = { webdav: true, smb: process.platform === 'win32' };
const isSet = (kind: NetworkKind) => CAN[kind] && (kind === 'webdav' ? !!parsedUrl(webdav().url) : isShareSet(smb()));

/** Told apart from another server's, and from the same one's as somebody else. */
const mark = (kind: NetworkKind) =>
  createHash('sha256')
    .update(JSON.stringify(kind === 'webdav' ? [webdav().url, webdav().username] : [hostAndPort(smb().host).host, smb().share, smb().folder, smb().username]))
    .digest('hex')
    .slice(0, 16);

const share = new NetworkShare();
const fetching: Fetch = (url, init) => net.fetch(url, { ...init, bypassCustomProtocolHandlers: true });

const state = () => ({
  can: CAN,
  set: { webdav: isSet('webdav'), smb: isSet('smb') },
  fields: Object.fromEntries(NAMES.map((name) => [name, held()[name] ?? ''])),
  password: { webdav: !!secret(PASSWORD.webdav), smb: !!secret(PASSWORD.smb) },
});

/** What the page typed: the fields of [kind], and a password when a new one was written. */
function typed(kind: NetworkKind, raw: unknown): { fields: Settings; password: string } | null {
  if (!raw || typeof raw !== 'object') return null;
  const from = raw as Record<string, unknown>;
  const fields: Settings = {};
  for (const name of FIELDS[kind]) {
    const value = from[name];
    if (value !== undefined && typeof value !== 'string') return null;
    fields[name] = (value ?? '').trim().slice(0, 2_000);
  }
  const password = typeof from.password === 'string' ? from.password.slice(0, 1_000) : (secret(PASSWORD[kind]) ?? '');
  return { fields, password };
}

const failure = (error: unknown) => {
  const { reason, status } = reasonOf(error);
  return { ok: false as const, reason, status };
};

const readList = (kind: NetworkKind): NetworkSong[] | null => {
  try {
    const kept = JSON.parse(readFileSync(listFile(kind), 'utf8')) as { mark?: string; songs?: NetworkSong[] };
    return kept.mark === mark(kind) && Array.isArray(kept.songs) ? kept.songs : null;
  } catch {
    return null;
  }
};

const listing = new Map<string, Promise<{ ok: true; songs: NetworkSong[] } | ReturnType<typeof failure>>>();

function list(kind: NetworkKind) {
  const from = mark(kind);
  const running = listing.get(kind + from);
  if (running) return running;
  const began = Date.now();
  const work = (kind === 'webdav' ? listWebDav(fetching, webdav()) : share.list(smb())).then(
    ({ songs, unread }) => {
      note('I', 'NetworkMusic', `${kind}: ${songs.length} songs in ${Date.now() - began} ms${unread ? `, ${unread} folders couldn’t be read` : ''}`);
      if (mark(kind) === from) writeFileAtomic(listFile(kind), JSON.stringify({ mark: from, songs }));
      return { ok: true as const, songs };
    },
    (error: unknown) => {
      const why = failure(error);
      note('W', 'NetworkMusic', `${kind}: the list couldn’t be read (${why.reason}${why.status ? ` ${why.status}` : ''})`);
      return why;
    },
  );
  listing.set(kind + from, work);
  void work.finally(() => listing.delete(kind + from));
  return work;
}

const CORS = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Expose-Headers': 'Content-Length, Content-Range, Content-Type, Accept-Ranges',
  'Accept-Ranges': 'bytes',
};
const nothing = (status: number) => new Response(null, { status, headers: CORS });

async function serveSong(request: Request, id: string): Promise<Response> {
  if (!isAudioName(id)) return nothing(404);
  const mime = AUDIO_MIME_BY_EXT[`.${extensionOf(id)}`] ?? null;
  if (isShareId(id)) {
    const path = CAN.smb ? await share.file(id, smb()) : null;
    const info = path ? await stat(path) : null;
    if (!path || !info?.isFile()) return nothing(404);
    return serveRangeRequest(request, () => Promise.resolve({ path, mime: mime ?? 'application/octet-stream', sizeBytes: info.size }));
  }
  const url = addressOf(id, webdav());
  if (!url) return nothing(404);
  const answer = await openWebDav(fetching, webdav(), url, request.headers.get('range'), request.signal);
  const headers = new Headers(CORS);
  headers.set('Content-Type', mime ?? answer.headers.get('content-type') ?? 'application/octet-stream');
  for (const name of ['content-length', 'content-range']) {
    const value = answer.headers.get(name);
    if (value) headers.set(name, value);
  }
  return new Response(answer.body, { status: answer.status, headers });
}

/** Reads pieces of a song on the WebDAV server, a block at a time. */
function remoteReader(url: string, access: WebDavAccess): { reader: MediaReader; size: () => Promise<number> } {
  let total = 0;
  let block: { from: number; bytes: Buffer } | null = null;
  const get = async (from: number, length: number) => {
    const answer = await openWebDav(fetching, access, url, `bytes=${from}-${from + length - 1}`, AbortSignal.timeout(20_000));
    total = Number(answer.headers.get('content-range')?.split('/')[1]) || total;
    if (answer.status !== 206) {
      // The whole song would come: not for a picture.
      await answer.body?.cancel();
      throw new Error('no pieces from this server');
    }
    return Buffer.from(await new Response(answer.body).arrayBuffer());
  };
  return {
    size: () => Promise.resolve(total),
    reader: {
      async read(into, offset, length, position) {
        if (!block || position < block.from || position + length > block.from + block.bytes.length) {
          block = { from: position, bytes: await get(position, Math.max(length, BLOCK)) };
        }
        const start = position - block.from;
        return { bytesRead: block.bytes.copy(into, offset, start, start + length) };
      },
    },
  };
}

const covers = new Map<string, EmbeddedCover | null>();
const coming = new Map<string, Promise<EmbeddedCover | null>>();
let coversSize = 0;
let looking = 0;
const queue: (() => void)[] = [];

async function inTurn<T>(work: () => Promise<T>): Promise<T> {
  if (looking >= LOOKING) await new Promise<void>((go) => queue.push(go));
  else looking += 1;
  try {
    return await work();
  } finally {
    const next = queue.shift();
    if (next) next();
    else looking -= 1;
  }
}

async function readCover(id: string): Promise<EmbeddedCover | null> {
  const file = isShareId(id) && CAN.smb ? await share.file(id, smb()) : null;
  const url = file ? null : addressOf(id, webdav());
  if (isAudioName(id)) {
    if (file) return readEmbeddedCover(file);
    if (!url) return null;
    const { reader, size } = remoteReader(url, webdav());
    return coverIn(reader, size);
  }
  if (!isImageName(id)) return null;
  const mime = extensionOf(id) === 'png' ? 'image/png' : extensionOf(id) === 'webp' ? 'image/webp' : 'image/jpeg';
  if (file) return (await stat(file)).size > MAX_COVER ? null : { bytes: await readFile(file), mime };
  if (!url) return null;
  const answer = await openWebDav(fetching, webdav(), url, null, AbortSignal.timeout(20_000));
  if (Number(answer.headers.get('content-length')) > MAX_COVER) {
    await answer.body?.cancel();
    return null;
  }
  return { bytes: Buffer.from(await new Response(answer.body).arrayBuffer()), mime };
}

async function cover(id: string): Promise<EmbeddedCover | null> {
  const kept = covers.get(id);
  if (kept !== undefined) {
    // Used again: the last to go.
    covers.delete(id);
    covers.set(id, kept);
    return kept;
  }
  const running = coming.get(id) ?? inTurn(() => readCover(id));
  coming.set(id, running);
  try {
    const found = await running;
    if (!covers.has(id)) {
      covers.set(id, found);
      coversSize += found?.bytes.length ?? 0;
      for (const [old, picture] of covers) {
        if (coversSize <= COVERS_KEPT) break;
        covers.delete(old);
        coversSize -= picture?.bytes.length ?? 0;
      }
    }
    return found;
  } finally {
    coming.delete(id);
  }
}

/** Handles `bitchord-net://song/<id>` and `bitchord-net://cover/<id>`, the id of a picture or of a song that has one inside. */
export async function handleNetworkRequest(request: Request): Promise<Response> {
  if (request.method !== 'GET' && request.method !== 'HEAD') return nothing(request.method === 'OPTIONS' ? 204 : 405);
  try {
    const { host, pathname } = new URL(request.url);
    const id = decodeURIComponent(pathname.slice(1));
    if (!isWebDavId(id) && !isShareId(id)) return nothing(404);
    if (host === 'song') return await serveSong(request, id);
    const found = host === 'cover' ? await cover(id) : null;
    if (!found) return nothing(404);
    return new Response(new Uint8Array(found.bytes), { headers: { ...CORS, 'Content-Type': found.mime, 'Cache-Control': 'public, max-age=86400' } });
  } catch (error) {
    if (!request.signal.aborted) {
      const { reason, status } = reasonOf(error);
      note('W', 'NetworkMusic', `a file couldn’t be read (${reason}${status ? ` ${status}` : ''})`);
    }
    return nothing(502);
  }
}

let tell: () => void = () => {};

export function serveNetworkMusic(getWindow: () => BrowserWindow | null, fromPage: FromPage): void {
  tell = () => {
    const window = getWindow();
    if (window && !window.isDestroyed()) window.webContents.send('bitchord-network:state', state());
  };
  const kindOf = (raw: unknown) => KINDS.find((kind) => kind === raw && CAN[kind]) ?? null;

  ipcMain.handle('bitchord-network:state', (event) => (fromPage(event) ? state() : null));
  /** Tries what was typed, without keeping it. */
  ipcMain.handle('bitchord-network:test', async (event, rawKind: unknown, raw: unknown) => {
    const kind = kindOf(rawKind);
    const values = kind && fromPage(event) ? typed(kind, raw) : null;
    if (!kind || !values) return null;
    try {
      if (kind === 'webdav') await testWebDav(fetching, webdav(values.fields, values.password));
      else await share.test(smb(values.fields, values.password));
      return { ok: true };
    } catch (error) {
      return failure(error);
    }
  });
  ipcMain.handle('bitchord-network:save', (event, rawKind: unknown, raw: unknown) => {
    const kind = kindOf(rawKind);
    const values = kind && fromPage(event) ? typed(kind, raw) : null;
    if (!kind || !values) return null;
    keep(values.fields);
    setSecret(PASSWORD[kind], values.password);
    tell();
    return state();
  });
  /** Leaves the server: its address, its password and the list of its songs. */
  ipcMain.handle('bitchord-network:clear', (event, rawKind: unknown) => {
    const kind = kindOf(rawKind);
    if (!kind || !fromPage(event)) return null;
    keep(Object.fromEntries(FIELDS[kind].map((name) => [name, ''])));
    setSecret(PASSWORD[kind], null);
    writeFileAtomic(listFile(kind), '{}');
    tell();
    return state();
  });
  ipcMain.handle('bitchord-network:upload', async (event, path: unknown, title: unknown, artist: unknown, onClash: unknown) => {
    if (!fromPage(event) || typeof title !== 'string' || typeof artist !== 'string' || !isSet('webdav')) return null;
    if (onClash !== 'ask' && onClash !== 'overwrite' && onClash !== 'keepBoth') return null;
    if (typeof path !== 'string' || !downloadExists(path)) return null;
    try {
      const ext = extensionOf(path);
      const file = { name: uploadName(title, artist), ext, mime: AUDIO_MIME_BY_EXT[`.${ext}`] ?? 'application/octet-stream', bytes: await readFile(path) };
      return { ok: true, exists: await uploadWebDav(fetching, webdav(), file, onClash) };
    } catch (error) {
      return failure(error);
    }
  });
  /** The songs as they were last seen, or null. */
  ipcMain.handle('bitchord-network:kept', (event, rawKind: unknown) => {
    const kind = kindOf(rawKind);
    return kind && fromPage(event) && isSet(kind) ? readList(kind) : null;
  });
  ipcMain.handle('bitchord-network:list', (event, rawKind: unknown) => {
    const kind = kindOf(rawKind);
    return kind && fromPage(event) && isSet(kind) ? list(kind) : null;
  });
}

/** What the profile shares of it (profile.ts). */
export const networkHeld = (): Record<string, Value> => ({ ...held() });

export function takeNetwork({ settings: changed, credentials }: Changes): void {
  const mine = Object.entries(changed).filter((entry): entry is [string, string] => NAMES.includes(entry[0]) && typeof entry[1] === 'string');
  if (mine.length) keep(Object.fromEntries(mine));
  if (mine.length || Object.values(PASSWORD).some((name) => name in credentials)) tell();
}

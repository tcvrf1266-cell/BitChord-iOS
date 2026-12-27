import { decoded, extensionOf, NetworkMusicError, walk, type FoundFile, type NetworkSong } from './songs';

/**
 * A WebDAV folder of music (WebDavClient.swift): listed a folder at a time, because many servers
 * refuse a whole tree at once, and read with plain HTTP and a name and password.
 */
export interface WebDavAccess {
  url: string;
  username: string;
  password: string;
}

export type Fetch = (url: string, init: RequestInit) => Promise<Response>;

const PREFIX = 'webdav:';
const TIMEOUT_MS = 20_000;
/** A connection that breaks in the middle of a song is taken up again from there, this many times in a row. */
const RESUMES = 3;
const ASK = `<?xml version="1.0" encoding="utf-8"?>
<d:propfind xmlns:d="DAV:"><d:prop><d:displayname/><d:resourcetype/><d:getcontenttype/></d:prop></d:propfind>`;

/** The address without its last slash; https unless said otherwise. */
export function normalizeUrl(raw: string): string {
  const text = raw.trim().replace(/\/+$/, '');
  return !text || /^https?:\/\//i.test(text) ? text : `https://${text}`;
}

export function parsedUrl(raw: string): URL | null {
  try {
    const url = new URL(normalizeUrl(raw));
    return /^https?:$/.test(url.protocol) && url.hostname ? url : null;
  } catch {
    return null;
  }
}

export const isWebDavId = (id: string) => id.startsWith(PREFIX);

const authorization = ({ username, password }: WebDavAccess): Record<string, string> =>
  username || password ? { Authorization: `Basic ${Buffer.from(`${username}:${password}`, 'utf8').toString('base64')}` } : {};

/** The address of a song or a picture of this server, or null for anywhere else: the password goes nowhere else. */
export function addressOf(id: string, access: WebDavAccess): string | null {
  const server = parsedUrl(access.url);
  const url = isWebDavId(id) ? parsedUrl(id.slice(PREFIX.length)) : null;
  return server && url && url.host === server.host && url.protocol === server.protocol ? url.href : null;
}

export function reasonOf(error: unknown): NetworkMusicError {
  if (error instanceof NetworkMusicError) return error;
  const text = `${String(error)} ${error instanceof Error ? String(error.cause ?? '') : ''}`;
  if (/ERR_CERT|CERT_|SELF_SIGNED|self-signed|ERR_SSL/i.test(text)) return new NetworkMusicError('certificate');
  if (/Timeout|TIMED_OUT/i.test(text)) return new NetworkMusicError('timeout');
  return new NetworkMusicError('unreachable');
}

function refusal(status: number): NetworkMusicError {
  if (status === 401 || status === 403) return new NetworkMusicError('signIn', status);
  if (status === 404 || status === 410) return new NetworkMusicError('notFound', status);
  return new NetworkMusicError('status', status);
}

async function ask(fetch: Fetch, access: WebDavAccess, url: string, depth: '0' | '1'): Promise<Response> {
  const response = await fetch(url, {
    method: 'PROPFIND',
    headers: { Depth: depth, 'Content-Type': 'application/xml; charset=utf-8', ...authorization(access) },
    body: ASK,
    credentials: 'omit',
    signal: AbortSignal.timeout(TIMEOUT_MS),
  }).catch((error: unknown) => Promise.reject(reasonOf(error)));
  if (!response.ok) throw refusal(response.status);
  return response;
}

const ENTITIES: Record<string, string> = { amp: '&', lt: '<', gt: '>', quot: '"', apos: "'" };

/** The text inside a piece of XML. Entities a document defines for itself are left as they are: nothing is fetched or expanded. */
const textOf = (xml: string) =>
  xml
    .split(/(<!\[CDATA\[[\s\S]*?\]\]>)/)
    .map((piece) =>
      piece.startsWith('<![CDATA[')
        ? piece.slice(9, -3)
        : piece
            .replace(/<[^>]*>/g, '')
            .replace(/&(?:#x([\da-f]+)|#(\d+)|(\w+));/gi, (whole, hex?: string, number?: string, name?: string) => {
              if (name) return ENTITIES[name] ?? whole;
              const code = hex ? parseInt(hex, 16) : Number(number);
              return code > 0 && code <= 0x10ffff ? String.fromCodePoint(code) : '';
            }),
    )
    .join('')
    .trim();

const element = (xml: string, name: string) => new RegExp(`<((?:[\\w.-]+:)?)${name}(?:\\s[^>]*)?>([\\s\\S]*?)</\\1${name}\\s*>`, 'i').exec(xml)?.[2] ?? null;

export interface WebDavEntry {
  url: string;
  name: string;
  folder: boolean;
}

/** What a server says is in [folderUrl], without the folder itself. Any prefix for the namespace will do. */
export function entriesOf(xml: string, folderUrl: string): WebDavEntry[] {
  const base = new URL(folderUrl);
  const same = (url: string) => decoded(url).replace(/\/+$/, '').toLowerCase();
  const out: WebDavEntry[] = [];
  for (const [, , inside] of xml.matchAll(/<((?:[\w.-]+:)?)response(?:\s[^>]*)?>([\s\S]*?)<\/\1response\s*>/gi)) {
    const href = textOf(element(inside!, 'href') ?? '');
    if (!href) continue;
    // Always on the server asked: one behind a proxy may give the name it has inside.
    const path = /^https?:\/\/[^/]*/i.test(href) ? href.replace(/^https?:\/\/[^/]*/i, '') : href;
    const url = path.startsWith('/') ? base.origin + path : `${folderUrl.replace(/\/+$/, '')}/${path}`;
    if (same(url) === same(folderUrl)) continue;
    const last = decoded(url.replace(/\/+$/, '').split('/').pop() ?? '');
    out.push({
      url,
      name: textOf(element(inside!, 'displayname') ?? '') || last,
      folder: /<(?:[\w.-]+:)?collection(?:\s[^>]*)?\/?>/i.test(element(inside!, 'resourcetype') ?? ''),
    });
  }
  return out;
}

const root = (access: WebDavAccess) => {
  if (!parsedUrl(access.url)) throw new NetworkMusicError('address');
  return normalizeUrl(access.url);
};

export async function testWebDav(fetch: Fetch, access: WebDavAccess): Promise<void> {
  const response = await ask(fetch, access, `${root(access)}/`, '0');
  await response.body?.cancel();
}

export function listWebDav(fetch: Fetch, access: WebDavAccess): Promise<{ songs: NetworkSong[]; unread: number }> {
  return walk<{ url: string; name: string | null }>(
    { url: root(access), name: null },
    ({ url }) => decoded(url).replace(/\/+$/, '').toLowerCase(),
    async (folder) => {
      const response = await ask(fetch, access, `${folder.url.replace(/\/+$/, '')}/`, '1');
      const entries = entriesOf(await response.text().catch((error: unknown) => Promise.reject(reasonOf(error))), folder.url);
      const files = entries.filter((entry) => !entry.folder);
      return {
        folders: entries.filter((entry) => entry.folder && !/^([.@#$]|lost\+found$)/.test(entry.name)),
        files: files.map((entry): FoundFile => {
          const last = decoded(entry.url.split('/').pop() ?? '');
          return { id: PREFIX + entry.url, name: extensionOf(last) ? last : entry.name, folder: folder.url, folderName: folder.name };
        }),
      };
    },
  );
}

/** "Artist - Title", without what a server could take for a folder. */
export function uploadName(title: string, artist: string): string {
  const name = (artist ? `${artist} - ${title}` : title)
    .replace(/[/\\\u0000-\u001f\u007f]/g, '_')
    .trim()
    .replace(/^\.+|\.+$/g, '')
    .slice(0, 120);
  return name || 'track';
}

/**
 * Puts a file into the library's own folder; true when one with that name was there and was left.
 * "Both" goes on to "name (1)", "name (2)"…
 */
export async function uploadWebDav(
  fetch: Fetch,
  access: WebDavAccess,
  { name, ext, mime, bytes }: { name: string; ext: string; mime: string; bytes: Uint8Array<ArrayBuffer> },
  onClash: 'ask' | 'overwrite' | 'keepBoth',
): Promise<boolean> {
  const folder = root(access);
  for (let copy = 0; copy < (onClash === 'keepBoth' ? 25 : 1); copy++) {
    const url = `${folder}/${encodeURIComponent(`${name}${copy ? ` (${copy})` : ''}.${ext}`)}`;
    if (onClash !== 'overwrite') {
      const there = await fetch(url, { method: 'HEAD', headers: authorization(access), credentials: 'omit', signal: AbortSignal.timeout(TIMEOUT_MS) }).catch(
        (error: unknown) => Promise.reject(reasonOf(error)),
      );
      if (there.ok) continue;
      if (there.status !== 404) throw refusal(there.status);
    }
    const response = await fetch(url, {
      method: 'PUT',
      // Asked again in the same breath, in case something else has just put one there.
      headers: { ...authorization(access), 'Content-Type': mime, ...(onClash !== 'overwrite' && { 'If-None-Match': '*' }) },
      body: bytes,
      credentials: 'omit',
    }).catch((error: unknown) => Promise.reject(reasonOf(error)));
    if (response.ok) return false;
    if (response.status !== 412) throw refusal(response.status);
  }
  return true;
}

export type Opened = { status: number; headers: Headers; body: ReadableStream<Uint8Array> | null };

/** Opens [url], from [range] on, as a player asks for it: see [RESUMES]. */
export async function openWebDav(fetch: Fetch, access: WebDavAccess, url: string, range: string | null, signal?: AbortSignal): Promise<Opened> {
  const open = (from: string | null) =>
    fetch(url, { headers: { ...authorization(access), 'Accept-Encoding': 'identity', ...(from && { Range: from }) }, credentials: 'omit', signal });
  const first = await open(range).catch((error: unknown) => Promise.reject(reasonOf(error)));
  if (!first.ok || !first.body) {
    if (first.status !== 416) throw refusal(first.status);
    return { status: 416, headers: first.headers, body: null };
  }
  const span = /^bytes (\d+)-(\d+)\//.exec(first.headers.get('content-range') ?? '');
  const length = Number(first.headers.get('content-length')) || 0;
  let at = span ? Number(span[1]) : 0;
  const end = span ? Number(span[2]) : length - 1;
  let reader = first.body.getReader();
  let broken = 0;
  const body = new ReadableStream<Uint8Array>({
    async pull(controller) {
      for (;;) {
        try {
          const { done, value } = await reader.read();
          if (value?.byteLength) {
            at += value.byteLength;
            broken = 0;
            controller.enqueue(value);
            return;
          }
          if (!done) continue;
          if (end < 0 || at > end) return controller.close();
          throw new Error('the connection ended early');
        } catch (error) {
          if (signal?.aborted || end < 0 || broken++ >= RESUMES) return controller.error(error);
          await new Promise((later) => setTimeout(later, 500 * broken));
          const again = await open(`bytes=${at}-${end}`).catch(() => null);
          // A server that starts over from the beginning is no use here.
          if (again?.status === 206 && again.body) reader = again.body.getReader();
          else await again?.body?.cancel();
        }
      }
    },
    cancel: (why) => reader.cancel(why),
  });
  return { status: first.status, headers: first.headers, body };
}

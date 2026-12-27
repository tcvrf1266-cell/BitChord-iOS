import { execFile } from 'node:child_process';
import type { Dirent } from 'node:fs';
import { readdir } from 'node:fs/promises';
import { join } from 'node:path';
import { isPrivateFolder, NetworkMusicError, walk, type FoundFile, type NetworkSong } from './songs';

/**
 * A folder shared on the network (SmbConfig.swift, SmbClient.swift). Windows speaks the protocol by
 * itself: `\\server\share` is read like any other folder, once Windows knows the name and password.
 */
export interface ShareAccess {
  host: string;
  share: string;
  folder: string;
  username: string;
  password: string;
}

const PREFIX = 'smb:';
const ANSWER_MS = 25_000;
const DEFAULT_PORT = 445;

export const isShareId = (id: string) => id.startsWith(PREFIX);

/** `nas.local`, `\\nas` or `smb://nas:445/…`. */
export function hostAndPort(raw: string): { host: string; port: number } {
  const text = raw.trim().replace(/^(smb:)?[\\/]+/i, '').split(/[\\/]/)[0]!.toLowerCase();
  const [, inBrackets, port] = /^\[([^\]]*)\](?::(\d+))?$/.exec(text) ?? [];
  if (inBrackets) return { host: inBrackets, port: Number(port) || DEFAULT_PORT };
  const parts = text.split(':');
  return { host: parts[0]!.trim(), port: parts.length === 2 && Number(parts[1]) ? Number(parts[1]) : DEFAULT_PORT };
}

const segments = (path: string) => path.split(/[\\/]+/).filter(Boolean);
/** Names that would lead out of the folder, or to something that isn't a file of it. */
const safe = (path: string[]) => path.every((name) => name !== '.' && name !== '..' && !/[:*?"<>|\0]/.test(name));

export const isShareSet = ({ host, share }: Pick<ShareAccess, 'host' | 'share'>) => !!hostAndPort(host).host && segments(share).length > 0;

/** `\\server\share`, where Windows finds it. */
export function shareRoot({ host, share }: ShareAccess): string {
  const name = hostAndPort(host).host;
  // An IPv6 address has to be written as a name.
  const server = name.includes(':') ? `${name.replace(/:/g, '-').replace('%', 's')}.ipv6-literal.net` : name;
  return `\\\\${server}\\${segments(share)[0]}`;
}

/** The same id as the phones': `smb:<server>/<share>/<path>`. */
const idOf = (access: ShareAccess, path: string[]) => PREFIX + [hostAndPort(access.host).host, segments(access.share)[0], ...path].join('/');

/** The path inside the share of a file of this library, or null for any other's. */
export function pathOf(id: string, access: ShareAccess): string[] | null {
  if (!isShareId(id) || !isShareSet(access)) return null;
  const [host, share, ...path] = segments(id.slice(PREFIX.length));
  const same = host === hostAndPort(access.host).host && share?.toLowerCase() === segments(access.share)[0]!.toLowerCase();
  return same && path.length > 0 && safe(path) ? path : null;
}

/** Windows' own numbers for what went wrong (winerror.h). */
function reasonOf(code: number): NetworkMusicError | null {
  // Already connected with another name: whatever that one may read is there.
  if (code === 1219 || code === 85) return null;
  if ([5, 86, 1326, 1327, 1330, 1331, 1385, 1909, 2202, 1272].includes(code)) return new NetworkMusicError('signIn');
  if (code === 67) return new NetworkMusicError('notFound');
  return new NetworkMusicError('unreachable');
}

const CONNECT = `$ErrorActionPreference = 'Stop'
try { New-SmbMapping -RemotePath $env:BITCHORD_SHARE -UserName $env:BITCHORD_USER -Password $env:BITCHORD_PASSWORD -Persistent $false | Out-Null; 'connected' }
catch { 'refused ' + $_.FullyQualifiedErrorId }`;

/** Gives Windows the name and password, until it is restarted. They travel in the environment, where no list of programs shows them. */
function giveToWindows(root: string, { username, password }: ShareAccess): Promise<void> {
  const program = join(process.env.SystemRoot ?? 'C:\\Windows', 'System32', 'WindowsPowerShell', 'v1.0', 'powershell.exe');
  return new Promise((done, fail) => {
    execFile(
      program,
      ['-NoProfile', '-NonInteractive', '-Command', CONNECT],
      { windowsHide: true, timeout: ANSWER_MS, env: { ...process.env, BITCHORD_SHARE: root, BITCHORD_USER: username, BITCHORD_PASSWORD: password } },
      (error, output) => {
        if (output.includes('connected')) return done();
        const code = /System Error (\d+)/i.exec(output)?.[1];
        const reason = code ? reasonOf(Number(code)) : new NetworkMusicError(error?.killed ? 'timeout' : 'unreachable');
        if (reason) fail(reason);
        else done();
      },
    );
  });
}

async function inTime<T>(work: Promise<T>): Promise<T> {
  let timer: NodeJS.Timeout | undefined;
  try {
    return await Promise.race([work, new Promise<never>((_, fail) => (timer = setTimeout(() => fail(new NetworkMusicError('timeout')), ANSWER_MS)))]);
  } finally {
    clearTimeout(timer);
  }
}

function reading(error: unknown): NetworkMusicError {
  if (error instanceof NetworkMusicError) return error;
  const code = (error as NodeJS.ErrnoException | null)?.code;
  if (code === 'EACCES' || code === 'EPERM') return new NetworkMusicError('signIn');
  if (code === 'ENOENT' || code === 'ENOTDIR') return new NetworkMusicError('notFound');
  return new NetworkMusicError('unreachable');
}

export class NetworkShare {
  private known: string | null = null;
  private connecting: Promise<string> | null = null;

  constructor(
    private readonly where: (access: ShareAccess) => string = shareRoot,
    private readonly signIn: (root: string, access: ShareAccess) => Promise<void> = giveToWindows,
  ) {}

  /** The share's folder, once Windows can open it. */
  private open(access: ShareAccess): Promise<string> {
    if (!isShareSet(access)) return Promise.reject(new NetworkMusicError('address'));
    if (hostAndPort(access.host).port !== DEFAULT_PORT) return Promise.reject(new NetworkMusicError('port'));
    const root = this.where(access);
    if (!access.username) return Promise.resolve(root);
    const key = JSON.stringify([root, access.username, access.password]);
    if (this.known !== key || !this.connecting) {
      this.known = key;
      const connecting = this.signIn(root, access).then(() => root);
      this.connecting = connecting;
      connecting.catch(() => this.connecting === connecting && (this.connecting = null));
    }
    return this.connecting;
  }

  async test(access: ShareAccess): Promise<void> {
    this.connecting = null;
    const root = await this.open(access);
    await inTime(readdir(join(root, ...this.base(access)))).catch((error: unknown) => Promise.reject(reading(error)));
  }

  private base(access: ShareAccess): string[] {
    const path = segments(access.folder);
    if (!safe(path)) throw new NetworkMusicError('address');
    return path;
  }

  async list(access: ShareAccess): Promise<{ songs: NetworkSong[]; unread: number }> {
    const root = await this.open(access);
    const base = this.base(access);
    return walk<string[]>(
      base,
      (path) => path.join('/').toLowerCase(),
      async (path) => {
        const entries: Dirent[] = await inTime(readdir(join(root, ...path), { withFileTypes: true })).catch((error: unknown) => Promise.reject(reading(error)));
        const folder = idOf(access, path);
        return {
          folders: entries.filter((entry) => entry.isDirectory() && !isPrivateFolder(entry.name)).map((entry) => [...path, entry.name]),
          files: entries
            .filter((entry) => entry.isFile() && !entry.name.startsWith('.'))
            .map((entry): FoundFile => ({ id: idOf(access, [...path, entry.name]), name: entry.name, folder, folderName: path.length > base.length ? path.at(-1)! : null })),
        };
      },
    );
  }

  /** Where a file of this library is, or null for any other. */
  async file(id: string, access: ShareAccess): Promise<string | null> {
    const path = pathOf(id, access);
    return path && join(await this.open(access), ...path);
  }
}

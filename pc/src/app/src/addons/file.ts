import { trackLog } from '@/playback/trackLog';
import { proxied } from './media';

/**
 * Whether the file an addon named is really there (AddonFile.kt). Muzo signs
 * its files' addresses and names several servers for each, and one can refuse
 * what the next one sends: asked here, with a first small range, a refusal
 * costs a few hundred milliseconds before the song instead of a song that stops.
 */

const FIRST_BYTES = 1024;
const ONE_MS = 4_000;
const TOTAL_MS = 7_000;

/** Only an address that is signed, or one of several, is asked: any other plays as it always has. */
export const shouldAsk = (urls: string[]) => urls.length > 1 || urls.some((url) => new URL(url).searchParams.has('sig'));

/** The server and the kind of path, without the file's id, its signature or anything long enough to be a key. */
export function place(url: string): string {
  const { host, pathname } = new URL(url);
  const parts = pathname.split('/').filter(Boolean).slice(0, -1);
  return [host, ...parts.map((part) => (part.length > 16 ? '***' : part)), '***'].join('/');
}

/** The first of [urls] whose server sends the file. A null url: refused. Unproven: nobody could say, and the player finds out. */
export async function firstOpen(urls: string[], name: string): Promise<{ url: string | null; proven: boolean }> {
  const until = Date.now() + TOTAL_MS;
  let refused = false;
  for (const url of urls) {
    if (Date.now() > until) break;
    // Aborted once the headers are in, so a server that ignores the range isn't read to the end.
    const enough = new AbortController();
    const timer = setTimeout(() => enough.abort(), ONE_MS);
    try {
      const answer = await fetch(proxied(url), { headers: { Range: `bytes=0-${FIRST_BYTES - 1}` }, signal: enough.signal });
      const type = (answer.headers.get('content-type') ?? '').split(';')[0]!.trim().toLowerCase();
      if (answer.ok && !type.startsWith('text/') && type !== 'application/json') {
        trackLog.d(`${name}: file opens, HTTP ${answer.status} ${type} from ${place(url)}`);
        return { url, proven: true };
      }
      refused = true;
      const said = answer.ok ? '' : (/"error"\s*:\s*"([^"]*)"/.exec(await answer.text())?.[1] ?? '');
      const id = new URL(url).pathname.split('/').pop() ?? '';
      const words = (id ? said.replaceAll(id, '***') : said).slice(0, 120);
      trackLog.w(`${name}: file refused, HTTP ${answer.status} ${type} from ${place(url)}${words ? `; it said: ${words}` : ''}`);
    } catch {
      trackLog.w(`${name}: no answer about a file from ${place(url)}`);
    } finally {
      clearTimeout(timer);
      enough.abort();
    }
  }
  return refused ? { url: null, proven: false } : { url: urls[0] ?? null, proven: false };
}

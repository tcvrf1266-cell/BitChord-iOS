import { ipcMain, net } from 'electron';
import { secret, setSecret } from './secrets';

/**
 * The way to the AIs that make playlists (app/src/ai). The page writes the request and reads the
 * answer; this process adds the listener's key, so a key never goes back to the page once it is
 * saved, and sends it straight to the service.
 */
const SERVICES: Record<string, { base: string; header: (key: string) => Record<string, string> }> = {
  gemini: { base: 'https://generativelanguage.googleapis.com/v1beta/', header: (key) => ({ 'x-goog-api-key': key }) },
  groq: { base: 'https://api.groq.com/openai/v1/', header: (key) => ({ Authorization: `Bearer ${key}` }) },
  openrouter: { base: 'https://openrouter.ai/api/v1/', header: (key) => ({ Authorization: `Bearer ${key}`, 'X-Title': 'BitChord' }) },
};

/** The names the iPhone and the television keep the same keys under. */
const keyName = (service: string) => `ai_playlist_key_${service}`;

const open = new Map<string, AbortController>();

/** The end of each saved key, to show which one it is without showing it. */
const hints = () => Object.fromEntries(Object.keys(SERVICES).map((service) => [service, secret(keyName(service))?.slice(-4) ?? null]));

export function serveAi(fromPage: (event: Electron.IpcMainInvokeEvent) => boolean): void {
  ipcMain.handle('bitchord-ai:keys', (event) => (fromPage(event) ? hints() : null));
  ipcMain.handle('bitchord-ai:set-key', (event, service: unknown, key: unknown) => {
    if (!fromPage(event) || typeof service !== 'string' || !Object.hasOwn(SERVICES, service)) return null;
    setSecret(keyName(service), typeof key === 'string' ? key.trim() : null);
    return hints();
  });
  // Answers with the status as soon as there is one; the text follows in pieces, the last of them null.
  ipcMain.handle('bitchord-ai:open', async (event, id: unknown, service: unknown, path: unknown, body: unknown, newKey: unknown) => {
    if (!fromPage(event) || typeof id !== 'string' || typeof service !== 'string' || typeof path !== 'string') return null;
    const to = Object.hasOwn(SERVICES, service) ? SERVICES[service] : undefined;
    if (!to || !/^[\w./:?=&-]+$/.test(path) || path.includes('..')) return null;
    const key = typeof newKey === 'string' ? newKey.trim() : secret(keyName(service));
    if (!key || !/^[\x21-\x7e]+$/.test(key)) return { status: 401 };
    const abort = new AbortController();
    open.set(id, abort);
    const send = (text: string | null, failed = false) => {
      if (!event.sender.isDestroyed()) event.sender.send('bitchord-ai:piece', id, text, failed);
    };
    try {
      const response = await net.fetch(to.base + path, {
        method: typeof body === 'string' ? 'POST' : 'GET',
        headers: { Accept: 'application/json', ...to.header(key), ...(typeof body === 'string' && { 'Content-Type': 'application/json' }) },
        ...(typeof body === 'string' && { body }),
        signal: abort.signal,
        credentials: 'omit',
      });
      void (async () => {
        try {
          const decoder = new TextDecoder();
          for await (const chunk of response.body ?? []) send(decoder.decode(chunk, { stream: true }));
          send(null);
        } catch {
          send(null, true);
        } finally {
          open.delete(id);
        }
      })();
      return { status: response.status };
    } catch {
      open.delete(id);
      return { status: 0 };
    }
  });
  ipcMain.on('bitchord-ai:close', (_event, id: unknown) => {
    if (typeof id !== 'string') return;
    open.get(id)?.abort();
    open.delete(id);
  });
}

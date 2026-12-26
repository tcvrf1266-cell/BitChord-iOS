import { app, ipcMain, net, session, type BrowserWindow } from 'electron';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { note } from './diagnostics';
import { writeFileAtomic } from './appPaths';
import { Drive } from './profile/drive';
import { ProfileSync, type Host, type Kept, type ProfileView } from './profile/sync';
import { AI_KEYS, CONNECT_SECRET, type Changes, type Holding } from './profile/values';
import { scrobblingHeld, takeScrobbling } from './scrobble';
import { networkHeld, takeNetwork } from './networkMusic';
import { secret, setSecret } from './secrets';
import { openExternally } from './windows';

/**
 * The profile sync (profile/sync.ts) in this app: where each value lives, and when to look. The
 * page keeps the player's settings and says what they are (app/src/profile.ts); the keys stay in
 * this process and never go to the page.
 *
 * The Google client is the television's, compiled in from BITCHORD_GOOGLE_CLIENT_ID and
 * BITCHORD_GOOGLE_CLIENT_SECRET. Without it the feature doesn't show.
 */
declare const __GOOGLE_CLIENT_ID__: string;
declare const __GOOGLE_CLIENT_SECRET__: string;

const clientId = process.env.BITCHORD_GOOGLE_CLIENT_ID || (typeof __GOOGLE_CLIENT_ID__ === 'string' ? __GOOGLE_CLIENT_ID__ : '');
const clientSecret = process.env.BITCHORD_GOOGLE_CLIENT_SECRET || (typeof __GOOGLE_CLIENT_SECRET__ === 'string' ? __GOOGLE_CLIENT_SECRET__ : '');

const TOKEN = 'google_drive_refresh_token';
const MARK = 'profile_device';
const SEALED = [...AI_KEYS, CONNECT_SECRET, 'lastfm_api_key', 'lastfm_secret', 'webdav_password', 'smb_password'];
const SPOTIFY = { url: 'https://open.spotify.com/', name: 'sp_dc' };
/** Kept while the listener has signed out of Spotify here, which signs out their other devices too. */
const SPOTIFY_LEFT = 'spotify_signed_out';
const YEAR_SEC = 365 * 24 * 3_600;

const START_DELAY_MS = 15_000;
const LOOK_EVERY_MS = 30_000;
/** A slider being dragged is one change. */
const SETTLE_MS = 3_000;
const PAGE_TIMEOUT_MS = 10_000;

const UNAVAILABLE: ProfileView = {
  status: 'unavailable',
  hasAccount: false,
  email: null,
  syncing: false,
  lastSync: null,
  problem: null,
  signIn: { state: 'idle' },
};

/** What the page says it holds. */
interface Report extends Pick<Holding, 'settings' | 'addons'> {
  account: string | null;
  /** Whether the list of add-ons has ever been read or written here. */
  addonsRead: boolean;
}

type FromPage = (event: Electron.IpcMainEvent | Electron.IpcMainInvokeEvent) => boolean;

const file = () => join(app.getPath('userData'), 'bitchord-profile.json');

function load(): Kept | null {
  try {
    const kept = JSON.parse(readFileSync(file(), 'utf8')) as Kept;
    return typeof kept.device === 'string' && kept.shadow?.marks ? kept : null;
  } catch {
    return null;
  }
}

const spotifyCookie = async () => (await session.defaultSession.cookies.get(SPOTIFY).catch(() => []))[0]?.value ?? null;

async function setSpotifyCookie(value: string): Promise<void> {
  await session.defaultSession.cookies.set({
    ...SPOTIFY,
    value,
    domain: '.spotify.com',
    path: '/',
    secure: true,
    httpOnly: true,
    sameSite: 'no_restriction',
    expirationDate: Date.now() / 1_000 + YEAR_SEC,
  });
}

export const noteSpotifySignOut = () => setSecret(SPOTIFY_LEFT, '1');

export function serveProfile(getWindow: () => BrowserWindow | null, fromPage: FromPage, listening: Host['listening']): void {
  let report: Report | null = null;
  let written: { id: number; done: () => void } | null = null;
  let writes = 0;
  const send = (channel: string, ...content: unknown[]) => {
    const window = getWindow();
    if (!window || window.isDestroyed()) return false;
    window.webContents.send(channel, ...content);
    return true;
  };

  /** Has the page write [settings] and [addons], and waits until it has said what it holds then. */
  const writePage = ({ settings, addons }: Changes) =>
    new Promise<void>((done, fail) => {
      const id = ++writes;
      const timer = setTimeout(() => fail(new Error('the page didn’t answer')), PAGE_TIMEOUT_MS);
      written = {
        id,
        done: () => {
          clearTimeout(timer);
          done();
        },
      };
      if (!send('bitchord-profile:write', id, { settings, addons })) {
        clearTimeout(timer);
        fail(new Error('there is no window'));
      }
    });

  const sync =
    clientId &&
    new ProfileSync(new Drive(clientId, clientSecret, { load: () => secret(TOKEN), save: (token) => setSecret(TOKEN, token) }, (url, init) => net.fetch(url, init)), {
      load,
      save: (kept) => writeFileAtomic(file(), JSON.stringify(kept)),
      mark: { load: () => secret(MARK), save: (device) => secret(MARK) !== device && setSecret(MARK, device) },
      read: async () => {
        if (!report) return null;
        const scrobbling = scrobblingHeld();
        const spotify = await spotifyCookie();
        if (spotify && secret(SPOTIFY_LEFT)) setSecret(SPOTIFY_LEFT, null);
        const sealed = SEALED.flatMap((name) => {
          const value = secret(name);
          return value ? [[name, value] as const] : [];
        });
        return {
          account: report.account,
          held: {
            settings: { ...report.settings, ...scrobbling.settings, ...networkHeld() },
            credentials: { ...Object.fromEntries(sealed), ...scrobbling.credentials, ...(spotify && { spotify_spdc_token: spotify }) },
            addons: report.addons,
            // Spotify's session can also run out by itself, which signs nobody else out.
            lost: [...scrobbling.lost, ...(report.addonsRead ? [] : ['src.']), ...(spotify || secret(SPOTIFY_LEFT) ? [] : ['cred.spotify_spdc_token'])],
          },
        };
      },
      write: async (changes) => {
        for (const name of SEALED) if (name in changes.credentials) setSecret(name, changes.credentials[name] ?? null);
        takeScrobbling(changes);
        takeNetwork(changes);
        const spotify = changes.credentials.spotify_spdc_token;
        if (spotify) await setSpotifyCookie(spotify);
        await writePage(changes);
      },
      openLink: openExternally,
      listening,
      changed: (view) => send('bitchord-profile:view', view),
      log: (level, message) => note(level, 'ProfileSync', message),
      now: Date.now,
    });

  ipcMain.handle('bitchord-profile:view', (event) => (fromPage(event) ? sync ? sync.view() : UNAVAILABLE : null));
  if (!sync) return;

  let settling: NodeJS.Timeout | undefined;
  ipcMain.on('bitchord-profile:report', (event, content: unknown, answering: unknown) => {
    if (!fromPage(event) || !content || typeof content !== 'object') return;
    const first = !report;
    report = content as Report;
    if (written && written.id === answering) {
      written.done();
      written = null;
      return;
    }
    clearTimeout(settling);
    settling = setTimeout(() => void sync.localChange(), first ? 0 : SETTLE_MS);
  });
  ipcMain.on('bitchord-profile:do', (event, what: unknown) => {
    if (!fromPage(event)) return;
    if (what === 'sign-in') void sync.startSignIn();
    else if (what === 'cancel') sync.cancelSignIn();
    else if (what === 'sync') void sync.sync();
    else if (what === 'disconnect') void sync.disconnect();
  });

  const inFront = () => {
    const window = getWindow();
    return !!window && !window.isDestroyed() && window.isVisible() && !window.isMinimized();
  };
  // Out of the way of the start.
  setTimeout(() => {
    void sync.tick(true);
    // The keys kept in this process have no page to say that they changed.
    setInterval(() => void sync.localChange().then(() => sync.tick(inFront())), LOOK_EVERY_MS);
    app.on('browser-window-focus', () => void sync.tick(true, true));
  }, START_DELAY_MS);
}

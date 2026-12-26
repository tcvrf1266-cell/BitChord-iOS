import { app, ipcMain, net, type BrowserWindow } from 'electron';
import { join } from 'node:path';
import { note } from './diagnostics';
import { Artists, type Card } from './listening/artists';
import { primaryArtist, type Listened } from './listening/month';
import { SharedListening } from './listening/shared';
import { ListeningStore } from './listening/store';
import { PERIODS, type Period } from './listening/summary';
import type { Host } from './profile/sync';

/**
 * The Replay: what was listened to, here and on the listener's other devices. The page says what is
 * playing (app/src/playback/listening.ts) and draws the charts; the files and the sums are here.
 */
type FromPage = (event: Electron.IpcMainEvent | Electron.IpcMainInvokeEvent) => boolean;

/** How far down each chart of the page goes. */
const CHART_LENGTH = 5;
const MAX_LENGTH = 50;
/** A sample is a few seconds: more than this in one isn't listening. */
const MAX_SAMPLE_MS = 60_000;
const CARD_TIMEOUT_MS = 20_000;

const text = (value: unknown, max = 500) => (typeof value === 'string' && value.trim() ? value.trim().slice(0, max) : null);

function readSong(raw: unknown): Listened | null {
  if (!raw || typeof raw !== 'object') return null;
  const song = raw as Record<string, unknown>;
  const id = text(song.id);
  const title = text(song.title);
  if (!id || !title) return null;
  const art = text(song.art, 2_000);
  return {
    id,
    title,
    artist: text(song.artist) ?? '',
    album: text(song.album),
    albumId: text(song.albumId),
    artistId: text(song.artistId),
    // An address only this computer knows would be a broken picture on the others.
    art: art && /^https:/.test(art) ? art : null,
    podcast: song.podcast === true,
  };
}

/** Answers for the page, and gives the profile sync the months to share. */
export function serveListening(getWindow: () => BrowserWindow | null, fromPage: FromPage): NonNullable<Host['listening']> & { store: ListeningStore } {
  const root = join(app.getPath('userData'), 'listening');
  let genresOn = true;
  const send = (channel: string, ...content: unknown[]) => {
    const window = getWindow();
    if (!window || window.isDestroyed()) return false;
    window.webContents.send(channel, ...content);
    return true;
  };

  const cards = new Map<string, (card: Card | null | undefined) => void>();
  const changed = () => {
    store.changed();
    send('bitchord-listening:changed');
  };
  const artists: Artists = new Artists(
    join(root, 'artists.json'),
    {
      // YouTube Music is asked by the page, which has its session.
      card: (name) =>
        new Promise((done) => {
          const timer = setTimeout(() => done(undefined), CARD_TIMEOUT_MS);
          cards.set(name, (card) => {
            clearTimeout(timer);
            cards.delete(name);
            done(card);
          });
          if (!send('bitchord-listening:look-up', name)) cards.get(name)?.(undefined);
        }),
      genres: async (query) => {
        const response = await net.fetch(`https://musicbrainz.org/ws/2/artist/?${new URLSearchParams({ fmt: 'json', limit: '5', query })}`, {
          headers: { 'User-Agent': `BitChord/${app.getVersion()} ( https://github.com/TeamBitChord/BitChord )` },
          credentials: 'omit',
          signal: AbortSignal.timeout(CARD_TIMEOUT_MS),
        });
        return response.ok ? response.text() : null;
      },
      genresOn: () => genresOn,
    },
    changed,
  );
  const store = new ListeningStore(root, artists.factsOf, undefined, (message) => note('W', 'Listening', message));
  const shared = new SharedListening(store, join(root, 'shared.json'));

  ipcMain.on('bitchord-listening:heard', (event, raw: unknown, ms: unknown, play: unknown) => {
    const song = fromPage(event) ? readSong(raw) : null;
    if (!song || typeof ms !== 'number' || !(ms >= 0)) return;
    store.add(song, Math.min(Math.round(ms), MAX_SAMPLE_MS), play === true);
    if (play === true && !song.podcast) artists.noticed(primaryArtist(song.artist));
  });
  ipcMain.on('bitchord-listening:pause', (event) => {
    if (fromPage(event)) store.flush();
  });
  ipcMain.on('bitchord-listening:genres', (event, on: unknown) => {
    if (!fromPage(event) || genresOn === (on !== false)) return;
    genresOn = on !== false;
    changed();
  });
  ipcMain.on('bitchord-listening:card', (event, name: unknown, card: unknown) => {
    if (!fromPage(event) || typeof name !== 'string') return;
    const found = card as { image?: unknown; browseId?: unknown } | null | undefined;
    cards.get(name)?.(found && { image: text(found.image, 2_000), browseId: text(found.browseId) });
  });
  ipcMain.handle('bitchord-listening:summary', async (event, period: unknown, length: unknown) => {
    if (!fromPage(event) || !PERIODS.includes(period as Period)) return null;
    const summary = await store.summary(period as Period, typeof length === 'number' ? Math.min(Math.max(1, Math.round(length)), MAX_LENGTH) : CHART_LENGTH);
    for (const artist of summary.artists.slice(0, CHART_LENGTH)) artists.noticed(artist.title);
    return summary;
  });
  app.on('before-quit', () => store.flush());

  return {
    store,
    sync: async (remote, files, device) => {
      const moved = await shared.sync(remote, files, device);
      if (moved.fetched) send('bitchord-listening:changed');
      return moved;
    },
    leave: (device) => {
      shared.leave(device);
      send('bitchord-listening:changed');
    },
  };
}

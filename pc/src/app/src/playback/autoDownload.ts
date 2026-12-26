import { ytAuthSnapshot } from '@/extension/useYtAuth';
import { fetchPlaylist } from '@/data/music/api';
import { LIKED_MUSIC_PLAYLIST } from '@/data/music/library';
import { onLocalLike } from '@/data/music/queries';
import type { Track } from '@/data/music/types';
import { desktop } from '@/desktop';
import { downloadAlbum, useDownloads, useDownloadSettings } from '@/playback/download';
import { trackLog } from '@/playback/trackLog';

/**
 * Downloads that keep themselves up to date (the iPhone's LikedSongsDownloads and
 * PlaylistSyncDownloads): the liked songs, and the songs added to a playlist downloaded whole.
 *
 * A check reads the lists on YouTube twice a day, when a switch is turned on, and shortly after a
 * like. It only ever adds. A song it has fetched once is remembered, so one deleted here stays
 * deleted. A playlist that grew by more than [LARGE_GROWTH] at once is left for a download by hand.
 */
const KEY = 'bitchord:auto-downloads';
export const CHECK_EVERY_MS = 12 * 60 * 60_000;
export const LARGE_GROWTH = 50;
/** Home's first page and the player go first. */
const LAUNCH_DELAY_MS = 45_000;
/** The app can stay open for days, so it looks at the clock now and then. */
const LOOK_EVERY_MS = 30 * 60_000;
/** Each like restarts the wait, so a run of them brings one look. */
const LIKE_DELAY_MS = 20_000;
/** Between playlists, so a library of them isn't one burst at YouTube. */
const PAUSE_MS = 400;
const MAX_PAGES = 100;

interface Kept {
  title: string;
  /** Every song this list has brought here, deleted ones included. */
  known: string[];
}

interface Saved {
  likedAt: number;
  playlistsAt: number;
  liked: string[];
  playlists: Record<string, Kept>;
}

function load(): Saved {
  const empty: Saved = { likedAt: 0, playlistsAt: 0, liked: [], playlists: {} };
  try {
    return { ...empty, ...(JSON.parse(localStorage.getItem(KEY) ?? '{}') as Partial<Saved>) };
  } catch {
    return empty;
  }
}

function change(edit: (saved: Saved) => void): void {
  const saved = load();
  edit(saved);
  try {
    localStorage.setItem(KEY, JSON.stringify(saved));
  } catch {
    // Storage full: the next check starts over.
  }
}

/** A playlist with a copy on YouTube to compare against: not an album, nor one of Spotify's. */
const followable = (id: string) => !!id && !id.includes(':') && !id.startsWith('MP');

/** [id] was downloaded whole: from now on its new songs are looked for. */
export function followPlaylist(id: string, title: string, tracks: Track[]): void {
  if (!followable(id)) return;
  change((saved) => (saved.playlists[id] = { title, known: tracks.map((track) => track.videoId) }));
}

/** Its downloads were removed: nothing new is fetched for it. */
export function unfollowPlaylist(id: string): void {
  change((saved) => delete saved.playlists[id]);
}

/** The songs of [listing] never fetched before and not here already. */
export function newTracks(listing: Track[], known: readonly string[]): Track[] {
  const { downloaded } = useDownloads.getState();
  const seen = new Set(known);
  return listing.filter((track) => {
    if (!track.videoId || track.unavailable || track.videoId in downloaded || seen.has(track.videoId)) return false;
    seen.add(track.videoId);
    return true;
  });
}

async function everyTrack(id: string): Promise<Track[]> {
  const { page, more } = await fetchPlaylist(id);
  const tracks = [...page.tracks];
  let next = more;
  for (let pages = 1; next && pages < MAX_PAGES; pages++) {
    const chunk = await next();
    tracks.push(...chunk.data);
    next = chunk.next;
  }
  return tracks;
}

const here = (ids: string[]) => {
  const { downloaded } = useDownloads.getState();
  return ids.filter((id) => id in downloaded);
};

const settings = () => useDownloadSettings.getState();
const signedIn = () => ytAuthSnapshot().signedIn;
const busyWith = (id: string) => id in useDownloads.getState().collections;

/** Liked Music, all of it or its newest page. False when it couldn't be read, or is being downloaded already. */
async function checkLiked(whole: boolean): Promise<boolean> {
  if (!settings().likedSongs || !signedIn() || busyWith(LIKED_MUSIC_PLAYLIST)) return false;
  let listing: Track[];
  try {
    listing = whole ? await everyTrack(LIKED_MUSIC_PLAYLIST) : (await fetchPlaylist(LIKED_MUSIC_PLAYLIST)).page.tracks;
  } catch (error) {
    trackLog.w(`auto download: couldn't read Liked Music: ${String(error)}`);
    return false;
  }
  if (!settings().likedSongs) return false;
  const fresh = newTracks(listing, load().liked);
  if (fresh.length) {
    trackLog.i(`auto download: ${fresh.length} liked songs`);
    await downloadAlbum(LIKED_MUSIC_PLAYLIST, 'Liked Music', fresh);
  }
  change((saved) => {
    saved.liked = [...new Set([...saved.liked, ...here(listing.map((track) => track.videoId))])];
    if (whole) saved.likedAt = Date.now();
  });
  return true;
}

async function checkPlaylists(): Promise<void> {
  let reads = 0;
  let failures = 0;
  for (const [id, { title }] of Object.entries(load().playlists)) {
    if (!settings().keepPlaylists) return;
    // Liked Music has its own pass while its switch is on.
    if (id.replace(/^VL/, '') === LIKED_MUSIC_PLAYLIST && settings().likedSongs) continue;
    if (busyWith(id)) continue;
    let listing: Track[];
    try {
      listing = await everyTrack(id);
      reads++;
    } catch {
      failures++;
      continue;
    }
    // Read again: its downloads may have been removed meanwhile.
    const kept = load().playlists[id];
    if (!kept) continue;
    const fresh = newTracks(listing, kept.known);
    if (fresh.length > LARGE_GROWTH) {
      trackLog.i(`auto download: “${title}” gained ${fresh.length} songs; left for a download by hand`);
    } else if (fresh.length) {
      trackLog.i(`auto download: ${fresh.length} new songs in “${title}”`);
      await downloadAlbum(id, title, fresh);
      const got = here(fresh.map((track) => track.videoId));
      change((saved) => saved.playlists[id]?.known.push(...got));
    }
    await new Promise((resolve) => setTimeout(resolve, PAUSE_MS));
  }
  // A playlist since deleted online fails every time and mustn't bring the check back at each look.
  if (reads > 0 || failures === 0) change((saved) => (saved.playlistsAt = Date.now()));
}

let checking: Promise<void> | null = null;

/** Runs the checks that are due, one run at a time. */
export function checkAutoDownloads(now = Date.now()): Promise<void> {
  checking ??= (async () => {
    const due = (at: number) => now - at > CHECK_EVERY_MS || at > now;
    if (settings().likedSongs && due(load().likedAt)) await checkLiked(true);
    if (settings().keepPlaylists && due(load().playlistsAt)) await checkPlaylists();
  })().finally(() => {
    checking = null;
  });
  return checking;
}

let likeTimer: ReturnType<typeof setTimeout> | null = null;

/** A song was liked here: the newest page of Liked Music is read once YouTube has it. */
export function likedJustNow(): void {
  if (!settings().likedSongs) return;
  if (likeTimer) clearTimeout(likeTimer);
  likeTimer = setTimeout(() => {
    likeTimer = null;
    // Songs are still coming down: ask again after them.
    void (checking ?? Promise.resolve()).then(() => checkLiked(false)).then((read) => {
      if (!read && busyWith(LIKED_MUSIC_PLAYLIST)) likedJustNow();
    });
  }, LIKE_DELAY_MS);
}

export function startAutoDownloads(): void {
  if (!desktop?.downloads) return;
  setTimeout(() => void checkAutoDownloads(), LAUNCH_DELAY_MS);
  setInterval(() => void checkAutoDownloads(), LOOK_EVERY_MS);
  onLocalLike((_videoId, liked) => liked && likedJustNow());
  useDownloadSettings.subscribe((now, before) => {
    const liked = now.likedSongs && !before.likedSongs;
    const playlists = now.keepPlaylists && !before.keepPlaylists;
    if (!liked && !playlists) return;
    change((saved) => {
      if (liked) saved.likedAt = 0;
      if (playlists) saved.playlistsAt = 0;
    });
    void (checking ?? Promise.resolve()).then(() => checkAutoDownloads());
  });
}

startAutoDownloads();

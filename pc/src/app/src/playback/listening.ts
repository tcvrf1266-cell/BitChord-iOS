import { create } from 'zustand';
import { persist } from 'zustand/middleware';
import { fetchSearch } from '@/data/music/api';
import { desktop, type HeardSong } from '@/desktop';
import { isExactArtistMatch } from '@/lib/artistCredits';
import { trackLinks } from '@/shell/nowPlayingLinks';
import { getAudio, isRemote, onAutoHandoff, onTrackEnded, usePlayer } from '@/state/player';

/**
 * What was listened to, for the Replay: the time that actually sounded, counted as the iPhone does
 * (ReplayRecorder.swift). A pause stops it and a seek doesn't add to it. The sums are kept by the
 * desktop app (desktop/src/listening.ts); while another device plays, that one counts its own.
 */
export const useReplaySettings = create<{ genres: boolean; setGenres: (on: boolean) => void }>()(
  persist((set) => ({ genres: true, setGenres: (genres) => set({ genres }) }), { name: 'bitchord:replay' }),
);

const TICK_MS = 5_000;
/** A tick later than this (a computer that slept) adds only this much. */
const MAX_STEP_MS = 8_000;
const PLAY_FLOOR_MS = 30_000;
const PLAY_CEILING_MS = 4 * 60_000;

/** How much of a song makes a play of it: half, between half a minute and four. */
export function playThresholdMs(durationSec: number): number {
  return durationSec > 0 ? Math.max(PLAY_FLOOR_MS, Math.min(durationSec * 500, PLAY_CEILING_MS)) : PLAY_FLOOR_MS;
}

function currentSong(): HeardSong | null {
  const { nowPlaying, queue, index } = usePlayer.getState();
  if (!nowPlaying?.title) return null;
  const entry = queue[index]?.track;
  const track = entry?.videoId === nowPlaying.videoId ? entry : null;
  return {
    id: nowPlaying.videoId,
    title: nowPlaying.title,
    artist: nowPlaying.artist,
    artistId: track?.artists[0]?.id ?? null,
    album: track?.album?.name ?? null,
    albumId: track?.album?.id ?? null,
    art: track?.thumbnail ?? nowPlaying.artworkUrl,
  };
}

/** Rows of Home and of a radio name neither album nor artist page: the song's own entry does. */
function complete(song: HeardSong): void {
  if ((song.album && song.artistId) || !/^[\w-]{11}$/.test(song.id)) return;
  void trackLinks(song.id).then((links) => {
    song.album ??= links?.album?.name ?? null;
    song.albumId ??= links?.album?.id ?? null;
    song.artistId ??= links?.artists[0]?.id ?? null;
  });
}

/** The artist called exactly [name] on YouTube Music. */
async function findArtist(name: string): Promise<{ image: string | null; browseId: string | null }> {
  const { top, artists } = await fetchSearch(name);
  const found = [...top, ...artists].find((item) => item.kind === 'artist' && isExactArtistMatch(item.title, name));
  return { image: found?.thumbnail ?? null, browseId: found?.id ?? null };
}

/** Runs for the app's lifetime (AppShell); does nothing outside the desktop app. */
export function startListening(): (() => void) | undefined {
  const api = desktop?.listening;
  if (!api) return;
  let listen: { song: HeardSong; heardMs: number; counted: boolean } | null = null;
  /** Up to when it has been counted; null while nothing sounds. */
  let since: number | null = null;

  const count = () => {
    const now = performance.now();
    if (listen && since !== null) {
      const ms = Math.min(now - since, MAX_STEP_MS);
      listen.heardMs += ms;
      const durationSec = getAudio()?.duration || usePlayer.getState().nowPlaying?.durationSec || 0;
      const play = !listen.counted && listen.heardMs >= playThresholdMs(Number.isFinite(durationSec) ? durationSec : 0);
      listen.counted ||= play;
      if (ms >= 1 || play) api.heard(listen.song, ms, play);
    }
    const { status, nowPlaying } = usePlayer.getState();
    const sounds = status === 'playing' && !!nowPlaying && !isRemote();
    if (sounds && listen?.song.id !== nowPlaying.videoId) {
      const song = currentSong();
      listen = song && { song, heardMs: 0, counted: false };
      if (song) complete(song);
    }
    if (!sounds && since !== null) api.pause();
    since = sounds ? now : null;
  };
  // The same song again is a new listen.
  const ended = () => {
    count();
    listen = null;
  };

  const timer = setInterval(count, TICK_MS);
  api.genres(useReplaySettings.getState().genres);
  const stops = [
    onTrackEnded(ended),
    onAutoHandoff(ended),
    usePlayer.subscribe((state, before) => {
      if (state.nowPlaying?.videoId !== before.nowPlaying?.videoId || state.status !== before.status) count();
    }),
    useReplaySettings.subscribe(({ genres }) => api.genres(genres)),
    api.onLookUp(findArtist),
  ];
  return () => {
    clearInterval(timer);
    count();
    stops.forEach((stop) => stop());
  };
}

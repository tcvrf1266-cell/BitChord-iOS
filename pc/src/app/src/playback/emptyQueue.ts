import { shuffleList } from '@/components/music/play';
import { fetchPlaylist } from '@/data/music/api';
import { LIKED_MUSIC_PLAYLIST } from '@/data/music/library';
import type { Track } from '@/data/music/types';
import { useDownloads } from '@/playback/downloadedStore';
import { trackLog } from '@/playback/trackLog';
import { setEmptyQueueHook, usePlayer } from '@/state/player';
import { useHidden, usePreferences } from '@/state/preferences';
import { toast } from '@/state/toast';

let asking = false;

async function library(): Promise<{ tracks: Track[]; title: string; id?: string }> {
  const { downloaded, meta } = useDownloads.getState();
  const saved = Object.keys(downloaded).flatMap((id) => meta[id]?.track ?? []);
  if (saved.length) return { tracks: saved, title: 'Downloads' };
  const { page } = await fetchPlaylist(LIKED_MUSIC_PLAYLIST);
  return { tracks: page.tracks, title: page.title, id: LIKED_MUSIC_PLAYLIST };
}

/** Play with nothing queued: the downloads, or else Liked Music, shuffled (the iPhone's playLibraryForEmptyQueue). */
export async function playLibraryWhenEmpty(): Promise<void> {
  if (!usePreferences.getState().shuffleWhenEmpty || asking) return;
  asking = true;
  const found = await library().catch(() => null);
  asking = false;
  // A song started meanwhile wins.
  if (usePlayer.getState().nowPlaying) return;
  const hidden = useHidden.getState().ids;
  const tracks = (found?.tracks ?? []).filter((track) => !hidden.has(track.videoId));
  if (!found || !tracks.length) return toast('No downloads or liked songs to play.');
  trackLog.i(`empty queue: shuffling ${tracks.length} songs from ${found.id ?? 'downloads'}`);
  shuffleList(tracks, { source: found.id ? { title: found.title, type: 'playlist', id: found.id } : { title: found.title, type: 'other' } });
}

setEmptyQueueHook(() => void playLibraryWhenEmpty());

import { useQuery } from '@tanstack/react-query';
import { create } from 'zustand';
import type { Track } from '@/data/music/types';
import { desktop, type NetworkFailure, type NetworkKind, type NetworkSong, type NetworkState } from '@/desktop';
import { networkCoverUrl } from '@/playback/ownFiles';
import { queryClient } from '@/lib/queryClient';

/** The listener's own servers as libraries (the iPhone's NetworkLibraryScreen). */
export const NETWORK_KINDS: readonly NetworkKind[] = ['webdav', 'smb'];
export const isNetworkKind = (text: string | undefined): text is NetworkKind => NETWORK_KINDS.some((kind) => kind === text);
export const KIND_NAMES: Record<NetworkKind, string> = { webdav: 'WebDAV', smb: 'SMB' };

export const useNetwork = create<{ state: NetworkState | null }>()(() => ({ state: null }));

let watching = false;

/** Reads what is set up, and follows it: the profile can bring a server from another device. */
export function watchNetwork(): void {
  if (watching || !desktop?.network) return;
  watching = true;
  const take = (state: NetworkState | null) => state && useNetwork.setState({ state });
  desktop.network.onState((state) => {
    take(state);
    void queryClient.invalidateQueries({ queryKey: ['network'] });
  });
  void desktop.network.state().then(take);
}

export class NetworkError extends Error {}

/** Why a server couldn't be used, in words that say what to do. */
export function failureText({ reason, status }: NetworkFailure): string {
  switch (reason) {
    case 'address':
      return 'The address isn’t written right';
    case 'signIn':
      return 'The server refused the username or the password';
    case 'notFound':
      return 'The server answers, but this folder isn’t there';
    case 'certificate':
      return 'The server’s certificate isn’t one Windows trusts';
    case 'timeout':
      return 'The server took too long to answer';
    case 'port':
      return 'Windows opens shared folders only on port 445';
    case 'status':
      return `The server answered with error ${status ?? 0}`;
    default:
      return 'The server can’t be reached from this computer';
  }
}

export function trackOf(song: NetworkSong): Track {
  return {
    videoId: song.id,
    title: song.title,
    artists: song.artist ? [{ id: null, name: song.artist }] : [],
    album: song.album ? { id: null, name: song.album } : null,
    durationSec: null,
    explicit: false,
    // The picture beside the song, or the one inside it.
    thumbnail: networkCoverUrl(song.cover ?? song.id),
    index: song.number,
    plays: null,
  };
}

export interface NetworkGroup {
  name: string;
  detail: string | null;
  thumbnail: string | null;
  tracks: Track[];
}

const byName = new Intl.Collator(undefined, { sensitivity: 'base', numeric: true });

export const sortTracks = (tracks: Track[]) => [...tracks].sort((a, b) => byName.compare(a.title, b.title));

function grouped(tracks: Track[], names: (track: Track) => string | null): Map<string, Track[]> {
  const out = new Map<string, Track[]>();
  for (const track of tracks) {
    const name = names(track);
    if (!name) continue;
    const key = name.toLocaleLowerCase();
    const group = out.get(key);
    if (group) group.push(track);
    else out.set(key, [track]);
  }
  return out;
}

/** As the album has them: by number, and then by the name of the file. */
const inOrder = (tracks: Track[]) => [...tracks].sort((a, b) => (a.index ?? 1_000) - (b.index ?? 1_000) || byName.compare(a.videoId, b.videoId));

export const albumsOf = (tracks: Track[]): NetworkGroup[] =>
  [...grouped(tracks, (track) => track.album?.name ?? null).values()]
    .map((songs) => {
      const artists = new Set(songs.map((song) => song.artists[0]?.name ?? ''));
      return { name: songs[0]!.album!.name, detail: artists.size === 1 ? [...artists][0]! || null : null, thumbnail: songs[0]!.thumbnail, tracks: inOrder(songs) };
    })
    .sort((a, b) => byName.compare(a.name, b.name));

export const artistsOf = (tracks: Track[]): NetworkGroup[] =>
  [...grouped(tracks, (track) => track.artists[0]?.name ?? null).values()]
    .map((songs) => ({ name: songs[0]!.artists[0]!.name, detail: null, thumbnail: songs[0]!.thumbnail, tracks: songs }))
    .sort((a, b) => byName.compare(a.name, b.name));

export const matching = (tracks: Track[], words: string): Track[] => {
  const wanted = words.trim().toLocaleLowerCase();
  if (!wanted) return tracks;
  return tracks.filter((track) => [track.title, track.album?.name, ...track.artists.map((artist) => artist.name)].some((text) => text?.toLocaleLowerCase().includes(wanted)));
};

/** The songs of [kind]: first as they were last seen, and then as they are. */
export function useNetworkSongs(kind: NetworkKind) {
  const on = useNetwork((s) => !!s.state?.set[kind]);
  const kept = useQuery({
    queryKey: ['network', kind, 'kept'],
    queryFn: () => desktop!.network!.kept(kind),
    enabled: on,
    staleTime: Infinity,
  });
  const now = useQuery({
    queryKey: ['network', kind, 'now'],
    queryFn: async () => {
      const answer = await desktop!.network!.list(kind);
      if (!answer) return [];
      if (!answer.ok) throw new NetworkError(failureText(answer));
      return answer.songs;
    },
    enabled: on,
    staleTime: 5 * 60_000,
    retry: false,
  });
  return {
    songs: now.data ?? kept.data ?? null,
    error: now.error,
    loading: now.isFetching,
    refresh: () => void now.refetch(),
  };
}

import { ListPlus, Trash2, X } from 'lucide-react';
import { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import { ConfirmDialog } from '@/components/ConfirmDialog';
import { Menu } from '@/components/Menu';
import { DownloadIcon } from '@/components/icons/MenuIcons';
import { PlaylistChoices } from '@/components/music/TrackMenu';
import { useRemoveFromPlaylist, useSignedIn } from '@/data/music/queries';
import type { Track } from '@/data/music/types';
import { downloadAlbum, useDownloads } from '@/playback/download';
import { isOffYouTube } from '@/playback/ownFiles';
import { toast } from '@/state/toast';

/** A playlist can hold a song twice: its entries are told apart by their own id where YouTube gives one. */
const keyOf = (track: Track) => track.removal?.setVideoId ?? track.videoId;
const pickable = (track: Track) => !track.unavailable && Boolean(track.videoId);

export interface SongPicks {
  has: (track: Track) => boolean;
  /** With [range] (Shift held), everything from the last one touched to this one. */
  toggle: (track: Track, range: boolean) => void;
}

/** Several songs of an album or a playlist picked together, as on the iPhone. */
export function useSongSelection(rows: Track[]) {
  const [keys, setKeys] = useState<Set<string> | null>(null);
  const last = useRef<string | null>(null);
  const start = useCallback(() => {
    last.current = null;
    setKeys(new Set());
  }, []);
  const stop = useCallback(() => setKeys(null), []);
  const all = useCallback(() => setKeys(new Set(rows.filter(pickable).map(keyOf))), [rows]);

  const picks = useMemo<SongPicks | null>(
    () =>
      keys && {
        has: (track) => keys.has(keyOf(track)),
        toggle: (track, range) => {
          if (!pickable(track)) return;
          const key = keyOf(track);
          const from = range ? rows.findIndex((row) => keyOf(row) === last.current) : -1;
          last.current = key;
          // From what is picked by then, not by the last drawing: two quick clicks both count.
          setKeys((picked) => {
            const next = new Set(picked);
            if (from >= 0) {
              const to = rows.findIndex((row) => keyOf(row) === key);
              for (const row of rows.slice(Math.min(from, to), Math.max(from, to) + 1)) if (pickable(row)) next.add(keyOf(row));
            } else if (!next.delete(key)) {
              next.add(key);
            }
            return next;
          });
        },
      },
    [keys, rows],
  );
  // In the page's order. A row the search hides, or that left the playlist, is not acted on.
  const picked = useMemo(() => (keys ? rows.filter((row) => pickable(row) && keys.has(keyOf(row))) : []), [keys, rows]);
  return { picks, picked, start, stop, all };
}

const action =
  'flex min-w-0 flex-1 items-center justify-center gap-2 rounded-pill px-3 py-2 type-callout-medium text-primary hover:bg-quinary disabled:opacity-40 disabled:hover:bg-transparent';

/** How many are picked, all of them at once, and what to do with them. It stays in reach over the player however long the list is. */
export function SongSelectionBar({
  listId,
  listTitle,
  rows,
  selection,
  prepare,
}: {
  listId: string;
  listTitle: string;
  rows: Track[];
  selection: ReturnType<typeof useSongSelection>;
  /** The songs as the queue and the downloads want them: with the album's cover and artists. */
  prepare: (tracks: Track[]) => Track[];
}) {
  const { picks, picked, stop, all } = selection;
  const signedIn = useSignedIn();
  const removeSongs = useRemoveFromPlaylist();
  const [playlists, setPlaylists] = useState<HTMLElement | null>(null);
  const [confirming, setConfirming] = useState(false);
  const active = picks !== null;
  const waiting = playlists !== null || confirming;

  useEffect(() => {
    if (!active || waiting) return;
    const onKey = (event: KeyboardEvent) => {
      if (event.key === 'Escape') stop();
    };
    window.addEventListener('keydown', onKey);
    return () => window.removeEventListener('keydown', onKey);
  }, [active, waiting, stop]);

  if (!active) return null;

  const count = picked.length;
  const songs = count === 1 ? '1 song' : `${count} songs`;
  const addable = picked.map((track) => track.videoId).filter((id) => !isOffYouTube(id));
  const editable = rows.some((row) => row.removal);

  const download = () => {
    const { downloaded, collections } = useDownloads.getState();
    const wanted = prepare(picked).filter((track) => !(track.videoId in downloaded));
    stop();
    if (!wanted.length) return toast('Already downloaded');
    // The list's own id shows the progress beside its menu; taken, these go on their own.
    void downloadAlbum(listId in collections ? `${listId}#${wanted[0]!.videoId}` : listId, listTitle, wanted);
  };

  const remove = () => {
    setConfirming(false);
    const entries = picked.flatMap((track) => (track.removal ? [{ videoId: track.videoId, setVideoId: track.removal.setVideoId }] : []));
    const playlistId = picked.find((track) => track.removal)?.removal?.playlistId;
    stop();
    if (!playlistId) return;
    removeSongs.mutate(
      { playlistId, entries },
      {
        onSuccess: () => toast('Removed from playlist'),
        onError: () => toast('Couldn’t remove them from the playlist'),
      },
    );
  };

  return (
    <div className="pointer-events-none sticky bottom-[calc(var(--player-pill-height)+var(--player-bottom-offset)+12px)] z-10 mt-3 flex justify-center px-5">
      <div
        role="toolbar"
        aria-label="Selected songs"
        className="pointer-events-auto w-[min(560px,100%)] animate-fade rounded-[18px] glass-material px-2 pt-1.5 pb-2 shadow-glass"
      >
        <div className="flex items-center gap-1 ps-3">
          <span className="min-w-0 flex-1 truncate type-body text-primary tabular-nums" aria-live="polite">
            {count === 1 ? '1 selected' : `${count} selected`}
          </span>
          <button type="button" className="rounded-pill px-3 py-1 type-callout-medium text-primary hover:bg-quinary" onClick={all}>
            Select all
          </button>
          <button
            type="button"
            className="grid size-8 place-items-center rounded-full text-primary hover:bg-quinary"
            aria-label="Exit selection"
            title="Exit selection"
            onClick={stop}
          >
            <X size={16} strokeWidth={2.2} />
          </button>
        </div>
        <div className="mt-0.5 flex items-center">
          {signedIn && (
            <button
              type="button"
              className={action}
              disabled={addable.length === 0}
              aria-haspopup="menu"
              onClick={(event) => setPlaylists(playlists ? null : event.currentTarget)}
            >
              <ListPlus size={17} className="shrink-0" />
              <span className="truncate">Add to playlist</span>
            </button>
          )}
          {signedIn && editable && (
            <button type="button" className={action} disabled={!picked.some((track) => track.removal)} onClick={() => setConfirming(true)}>
              <Trash2 size={16} className="shrink-0" />
              <span className="truncate">Remove</span>
            </button>
          )}
          <button type="button" className={action} disabled={count === 0} onClick={download}>
            <DownloadIcon size={17} />
            <span className="truncate">Download</span>
          </button>
        </div>
      </div>
      {playlists && (
        <Menu anchor={playlists} placement="above-start" onClose={() => setPlaylists(null)} label="Add to playlist" panelClassName="w-[240px]">
          <PlaylistChoices
            videoId={addable}
            onDone={() => {
              setPlaylists(null);
              stop();
            }}
          />
        </Menu>
      )}
      {confirming && (
        <ConfirmDialog
          title={`Remove ${songs} from this playlist?`}
          confirmLabel="Remove"
          onConfirm={remove}
          onCancel={() => setConfirming(false)}
        >
          The songs stay on YouTube Music and in your other playlists.
        </ConfirmDialog>
      )}
    </div>
  );
}

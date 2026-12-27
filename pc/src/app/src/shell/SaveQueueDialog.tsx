import { useMutation, useQueryClient } from '@tanstack/react-query';
import { useState } from 'react';
import { Dialog, DialogButton, dialogField } from '@/components/Dialog';
import { createPlaylistOf, type PlaylistPrivacy } from '@/data/music/api';
import { toast } from '@/state/toast';

const PRIVACY: { value: PlaylistPrivacy; label: string }[] = [
  { value: 'PRIVATE', label: 'Private' },
  { value: 'UNLISTED', label: 'Unlisted' },
  { value: 'PUBLIC', label: 'Public' },
];

/** The queue kept as a playlist of the account, as on the iPhone. The queue stays as it is. */
export function SaveQueueDialog({ videoIds, onClose }: { videoIds: string[]; onClose: () => void }) {
  const queries = useQueryClient();
  const [title, setTitle] = useState('');
  const [privacy, setPrivacy] = useState<PlaylistPrivacy>('PRIVATE');
  const name = title.trim();
  const save = useMutation({
    mutationFn: () => createPlaylistOf(name, videoIds, privacy),
    onSuccess: () => {
      toast(`Saved as “${name}” in your playlists`);
      void queries.invalidateQueries({ queryKey: ['music', 'library'] });
      onClose();
    },
  });
  return (
    <Dialog
      title="Save the queue as a playlist"
      description={videoIds.length === 1 ? '1 song' : `${videoIds.length} songs`}
      onClose={onClose}
      onSubmit={() => name && !save.isPending && save.mutate()}
      actions={
        <>
          <DialogButton onClick={onClose}>Cancel</DialogButton>
          <DialogButton tone="primary" type="submit" disabled={!name || save.isPending}>
            {save.isPending ? 'Saving…' : 'Save'}
          </DialogButton>
        </>
      }
    >
      <input
        className={dialogField}
        value={title}
        placeholder="Playlist name"
        aria-label="Playlist name"
        autoFocus
        onChange={(event) => setTitle(event.target.value)}
      />
      <div className="flex items-center justify-between gap-3 type-body">
        <span>Who can see it</span>
        {/* Side by side: a pop-up's menu would open under the dialog. */}
        <div className="inline-flex gap-0.5 rounded-[9px] bg-segmented p-0.5" role="group" aria-label="Who can see it">
          {PRIVACY.map(({ value, label }) => (
            <button
              key={value}
              type="button"
              className="rounded-[7px] px-3 py-[3px] type-callout-emphasized text-secondary aria-pressed:bg-segmented-selected aria-pressed:text-primary aria-pressed:shadow-[0_1px_3px_rgb(0_0_0/0.12)]"
              aria-pressed={privacy === value}
              onClick={() => setPrivacy(value)}
            >
              {label}
            </button>
          ))}
        </div>
      </div>
      {save.isError && (
        <p role="alert" className="type-callout text-red">
          YouTube Music didn’t save the playlist. Try again.
        </p>
      )}
    </Dialog>
  );
}

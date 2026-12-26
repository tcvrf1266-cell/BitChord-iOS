import { CloudUpload } from 'lucide-react';
import { useEffect } from 'react';
import { create } from 'zustand';
import { Dialog, DialogButton } from '@/components/Dialog';
import { MenuItem } from '@/components/Menu';
import type { Track } from '@/data/music/types';
import { desktop } from '@/desktop';
import { queryClient } from '@/lib/queryClient';
import { toast } from '@/state/toast';
import { failureText, useNetwork, watchNetwork } from './library';

/** A copy of a downloaded song on the WebDAV server (the iPhone's WebDavUploads); the file here stays. */
type OnClash = 'ask' | 'overwrite' | 'keepBoth';
interface Upload {
  track: Track;
  path: string;
}

/** The song whose name is already on the server, until the listener says what to do. */
const useClash = create<{ upload: Upload | null }>()(() => ({ upload: null }));

async function send(upload: Upload, onClash: OnClash): Promise<void> {
  const { track, path } = upload;
  toast(`Sending “${track.title}” to your server…`);
  const answer = await desktop?.network?.upload(path, track.title, track.artists.map((artist) => artist.name).join(', '), onClash).catch(() => null);
  if (!answer) return toast('Couldn’t send the song');
  if (!answer.ok) return toast(`Couldn’t send the song: ${failureText(answer)}`);
  if (answer.exists) return useClash.setState({ upload });
  toast(`“${track.title}” is on your server`);
  void queryClient.invalidateQueries({ queryKey: ['network', 'webdav', 'now'] });
}

export function UploadItem({ track, path, onClose }: Upload & { onClose: () => void }) {
  const on = useNetwork((s) => !!s.state?.set.webdav);
  useEffect(watchNetwork, []);
  if (!on || track.videoId.startsWith('webdav:')) return null;
  return (
    <MenuItem
      icon={<CloudUpload size={17} />}
      onSelect={() => {
        onClose();
        void send({ track, path }, 'ask');
      }}
    >
      Upload to WebDAV
    </MenuItem>
  );
}

export function UploadClash() {
  const upload = useClash((s) => s.upload);
  if (!upload) return null;
  const close = () => useClash.setState({ upload: null });
  const answer = (onClash: OnClash) => {
    close();
    void send(upload, onClash);
  };
  return (
    <Dialog
      title={`“${upload.track.title}” is already on the server`}
      description="Overwrite it, or keep both copies?"
      role="alertdialog"
      onClose={close}
      actions={
        <>
          <DialogButton onClick={close}>Skip</DialogButton>
          <DialogButton onClick={() => answer('overwrite')}>Overwrite</DialogButton>
          <DialogButton tone="primary" onClick={() => answer('keepBoth')}>
            Keep Both
          </DialogButton>
        </>
      }
    />
  );
}

import { useMuted } from './mutedArtists';
import { dropMutedAutoplay } from './player';
import { toast } from './toast';

/** Recommends the artist no more, or again: takes what AutoPlay had lined up of theirs out of the queue, and says so. */
export function toggleMuted(name: string, artistId?: string | null, thumbnailUrl?: string | null): void {
  const { artists, mute, unmute } = useMuted.getState();
  if (artists.has(name, artistId)) {
    unmute(name, artistId);
    toast(`${name} can be recommended again`);
    return;
  }
  mute({ name, artistId, thumbnailUrl });
  dropMutedAutoplay();
  toast(`${name} won’t be recommended any more`);
}

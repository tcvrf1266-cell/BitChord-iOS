import { Pin, PinOff } from 'lucide-react';
import { MenuItem } from '@/components/Menu';
import type { MusicItem } from '@/data/music/types';
import { PIN_LIMIT, pinKey, usePins } from '@/state/pins';
import { toast } from '@/state/toast';

export function togglePin(item: MusicItem): void {
  const outcome = usePins.getState().toggle(item);
  toast(outcome === 'full' ? `Home holds up to ${PIN_LIMIT} pins: remove one first` : outcome === 'pinned' ? 'Pinned to the top of Home' : 'Removed from Home');
}

export const usePinned = (item: MusicItem) => usePins((s) => s.keys.has(pinKey(item)));

/** The menu row that pins a song or a page to the top of Home, or takes it off. */
export function PinItem({ item, onClose }: { item: MusicItem; onClose: () => void }) {
  const pinned = usePinned(item);
  return (
    <MenuItem
      icon={pinned ? <PinOff size={17} /> : <Pin size={17} />}
      onSelect={() => {
        onClose();
        togglePin(item);
      }}
    >
      {pinned ? 'Unpin from Home' : 'Pin to Home'}
    </MenuItem>
  );
}

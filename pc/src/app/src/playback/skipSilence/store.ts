/** "Skip silence", off until asked for, as on the iPhone. Kept across visits. */
import { create } from 'zustand';

const KEY = 'bitchord:skip-silence';

function stored(): boolean {
  try {
    return localStorage.getItem(KEY) === 'on';
  } catch {
    return false;
  }
}

export const useSkipSilence = create<{ on: boolean; setOn: (on: boolean) => void }>()((set) => ({
  on: stored(),
  setOn: (on) => {
    try {
      localStorage.setItem(KEY, on ? 'on' : 'off');
    } catch {
      // Storage full or blocked: the setting lasts for this visit.
    }
    set({ on });
  },
}));

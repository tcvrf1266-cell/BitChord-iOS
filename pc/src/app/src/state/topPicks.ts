import { useEffect } from 'react';
import { create } from 'zustand';
import { buildTopPicks, type TopPick } from '@/data/music/topPicks';
import { useYouTubeReady } from '@/data/music/queries';
import { identityOf, useYtAuth } from '@/extension/useYtAuth';
import { trackLog } from '@/playback/trackLog';
import { usePreferences } from './preferences';

/**
 * The row of picks, kept for the hour of the clock it was built in, as on the iPhone: Home opens on
 * the last one, and the first look in a new hour builds the next while that stays up.
 */
interface Stored {
  listener: string;
  hour: string;
  picks: TopPick[];
}
const KEY = 'bitchord:top-picks';

export const useTopPicksRow = create<{ row: Stored | null; building: boolean }>()(() => ({ row: stored(), building: false }));

function stored(): Stored | null {
  try {
    const row = JSON.parse(localStorage.getItem(KEY) ?? 'null') as Stored | null;
    return row && typeof row.listener === 'string' && Array.isArray(row.picks) ? row : null;
  } catch {
    return null;
  }
}

const hourOf = (now: Date) => `${now.toDateString()} ${now.getHours()}`;

export async function refreshTopPicks(listener: string, now = new Date()): Promise<void> {
  const { row, building } = useTopPicksRow.getState();
  if (building || (row?.listener === listener && row.hour === hourOf(now))) return;
  // Somebody else's row never shows, not even while theirs is on its way.
  useTopPicksRow.setState({ building: true, ...(row?.listener !== listener && { row: null }) });
  const picks = await buildTopPicks(now).catch((error: unknown) => {
    trackLog.w(`top picks failed: ${String(error)}`);
    return [];
  });
  trackLog.i(`top picks: ${picks.map(({ kind }) => kind).join(' ') || 'none'}`);
  if (!picks.length) return useTopPicksRow.setState({ building: false });
  const next = { listener, hour: hourOf(now), picks };
  try {
    localStorage.setItem(KEY, JSON.stringify(next));
  } catch {
    // Storage full or blocked: the row lasts for this visit.
  }
  useTopPicksRow.setState({ row: next, building: false });
}

/** The row to draw and whether the first one is on its way. Built from the account, so signed in only. */
export function useTopPicks(): { picks: TopPick[]; loading: boolean; listenerName: string | null } {
  const { ready } = useYouTubeReady();
  const auth = useYtAuth();
  const { row, building } = useTopPicksRow();
  const hidden = usePreferences((s) => s.hideTopPicks);
  const listener = auth.state === 'ready' && auth.auth.signedIn ? identityOf(auth.auth) : null;

  useEffect(() => {
    if (!ready || hidden || !listener) return;
    void refreshTopPicks(listener);
    // Home left open past the hour.
    const clock = setInterval(() => document.visibilityState === 'visible' && void refreshTopPicks(listener), 60_000);
    return () => clearInterval(clock);
  }, [ready, hidden, listener]);

  const mine = !hidden && listener && row?.listener === listener ? row.picks : [];
  return { picks: mine, loading: !hidden && !!listener && building && !mine.length, listenerName: (auth.state === 'ready' && auth.auth.active?.name) || null };
}

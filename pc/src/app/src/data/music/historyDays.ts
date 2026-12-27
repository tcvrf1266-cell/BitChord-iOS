import type { Track } from './types';

/** One heading of the account's listening history and the songs played under it, newest first. */
export interface HistoryDay {
  /** As YouTube Music words it ("Today", "Last week"), in the app's language. */
  title: string;
  tracks: Track[];
}

const plain = (text: string) => text.normalize('NFD').replace(/\p{Diacritic}/gu, '').toLowerCase();

/** The songs whose title or artists hold every word typed, whatever the accents, under their days. */
export function matchingDays(days: HistoryDay[], query: string): HistoryDay[] {
  const words = plain(query).split(/\s+/).filter(Boolean);
  if (!words.length) return days;
  return days
    .map((day) => ({
      ...day,
      tracks: day.tracks.filter((track) => {
        const said = plain([track.title, ...track.artists.map((artist) => artist.name)].join(' '));
        return words.every((word) => said.includes(word));
      }),
    }))
    .filter((day) => day.tracks.length);
}

/**
 * The whole history as one queue that opens on [track]: every song once, though it may have been
 * played on several days, and the one that was clicked where it was clicked.
 */
export function historyQueue(days: HistoryDay[], track: Track): { tracks: Track[]; index: number } {
  const all = days.flatMap((day) => day.tracks);
  const seen = new Set<string>();
  const tracks = all.filter((each) => {
    if (each === track) return true;
    if (each.videoId === track.videoId || seen.has(each.videoId)) return false;
    seen.add(each.videoId);
    return true;
  });
  return { tracks, index: Math.max(0, tracks.indexOf(track)) };
}

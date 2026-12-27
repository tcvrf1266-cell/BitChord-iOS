import { lookupLyrics } from '@/lyrics/repository';
import { useLyricsSettings } from '@/lyrics/settings';
import type { LyricLine } from '@/lyrics/model';
import { usePlayer } from '@/state/player';
import { usePreferences } from '@/state/preferences';
import type { TrackAnalysis } from './automix/analysis/types';
import type { Span } from './automix/engine/wordGuard';
import { setSungSource, sungSpans } from './automix/words';
import { trackLog } from './trackLog';

/**
 * Hands Automix the words of the two songs it is about to mix, while "Respect the lyrics" is on.
 * The lyrics are the player's own lookup, so a song whose lyrics were shown costs nothing.
 */
const KEPT = 40;
const lyrics = new Map<string, readonly LyricLine[] | null>();

function lyricsOf(videoId: string): readonly LyricLine[] | null {
  const known = lyrics.get(videoId);
  if (known !== undefined) return known;
  const track = usePlayer.getState().queue.find((entry) => entry.track.videoId === videoId)?.track;
  if (!track) return null;
  lyrics.set(videoId, null);
  if (lyrics.size > KEPT) lyrics.delete(lyrics.keys().next().value!);
  lookupLyrics({
    videoId,
    title: track.title,
    artist: track.artists.map(({ name }) => name).join(', '),
    durationMs: Math.round((track.durationSec ?? 0) * 1000),
    album: track.album?.name ?? null,
  }).then(
    (found) => {
      if (found?.synced) lyrics.set(videoId, found.lines);
    },
    (error: unknown) => trackLog.w(`no lyrics for the mix: ${String(error)}`, videoId),
  );
  return null;
}

/** Read once per answer: the loop asks every second. */
const read = new WeakMap<TrackAnalysis, { lines: readonly LyricLine[] | null; offsetMs: number; spans: Span[] }>();

setSungSource((analysis) => {
  if (!usePreferences.getState().automixLyricSafe) return null;
  const lines = lyricsOf(analysis.fileKey);
  const { offsetMs } = useLyricsSettings.getState();
  const known = read.get(analysis);
  if (known && known.lines === lines && known.offsetMs === offsetMs) return known.spans;
  const spans = sungSpans(analysis, lines, offsetMs);
  read.set(analysis, { lines, offsetMs, spans });
  return spans;
});

import { useQuery } from '@tanstack/react-query';
import { Flame } from 'lucide-react';
import { useEffect, useMemo, useState } from 'react';
import { useLyricsDelayMs } from '@/lyrics/songDelays';
import { useLyrics } from '@/lyrics/useLyrics';
import { AHEAD_SLACK_MS, bestPartMs, HEARD_WINDOW_MS, parseHeatmap } from '@/playback/bestPart';
import { getInnertube } from '@/playback/youtube/innertube';
import { getPlayhead, usePlayer } from '@/state/player';
import { usePreferences } from '@/state/preferences';

/** A YouTube video, rather than a file or an add-on's key. */
const YOUTUBE_ID = /^[\w-]{11}$/;
const LOOK_EVERY_MS = 500;

const clock = (ms: number) => `${Math.floor(ms / 60_000)}:${String(Math.floor(ms / 1_000) % 60).padStart(2, '0')}`;

function useHeatmap(videoId: string, wanted: boolean) {
  return useQuery({
    queryKey: ['music', 'heatmap', videoId],
    enabled: wanted && YOUTUBE_ID.test(videoId),
    staleTime: Infinity,
    gcTime: 60 * 60_000,
    retry: 1,
    // youtube.com has the curve; YouTube Music doesn't send it.
    queryFn: async () => parseHeatmap((await (await getInnertube()).actions.execute('/next', { videoId, client: 'WEB', parse: false })).data),
  });
}

/**
 * The phones' Best Part button: where the song is replayed the most, and a click to go there. Shown
 * while the song hasn't got there yet, gone once that stretch has been heard, and never for a song
 * whose best part would be a guess.
 */
export function BestPartButton({ className }: { className: string }) {
  const on = usePreferences((s) => s.bestPart);
  const videoId = usePlayer((s) => s.nowPlaying?.videoId ?? '');
  return on && videoId ? <Offer key={videoId} videoId={videoId} className={className} /> : null;
}

function Offer({ videoId, className }: { videoId: string; className: string }) {
  const durationMs = usePlayer((s) => (s.nowPlaying?.durationSec ?? 0) * 1_000);
  const mixing = usePlayer((s) => s.mixing);
  const heat = useHeatmap(videoId, true);
  const lyrics = useLyrics();
  const lines = lyrics.data?.lines;
  const delayMs = useLyricsDelayMs(videoId, lyrics.data?.source);
  const waiting = heat.isLoading;
  // The words alone don't answer while the curve, which goes first, is on its way.
  const start = useMemo(() => (waiting ? null : bestPartMs(heat.data ?? null, lines ?? [], durationMs, delayMs)), [waiting, heat.data, lines, durationMs, delayMs]);
  const [ahead, setAhead] = useState(false);
  const [heard, setHeard] = useState(false);

  useEffect(() => {
    if (start === null || heard) return;
    const look = () => {
      const at = (getPlayhead()?.sec ?? 0) * 1_000;
      const before = at < start - AHEAD_SLACK_MS;
      setAhead(before);
      if (!before && at <= start + HEARD_WINDOW_MS) setHeard(true);
    };
    look();
    const timer = setInterval(look, LOOK_EVERY_MS);
    return () => clearInterval(timer);
  }, [start, heard]);

  if (start === null || !ahead || heard || mixing) return null;
  return (
    <button
      className={`${className} !flex !w-auto !rounded-pill items-center gap-1 px-2.5 animate-column-in motion-reduce:animate-none`}
      aria-label="Jump to the best part"
      title="Jump to the best part"
      onClick={() => {
        setHeard(true);
        usePlayer.getState().seek(start / 1_000);
      }}
    >
      <Flame size={16} />
      <span className="type-[600_12px/16px] tabular-nums">{clock(start)}</span>
    </button>
  );
}

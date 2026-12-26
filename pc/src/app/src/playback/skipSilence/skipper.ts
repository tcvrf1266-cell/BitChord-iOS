/**
 * Skips a silence as the iPhone does while a song streams: where it ends isn't known yet, so the
 * song runs through it fast and unheard, then goes back to just before the sound began again.
 */
import type { GateEvent } from './gate';

/** The fastest an element plays without Chromium cutting its sound, which the gate needs to hear. */
export const SKIP_RATE = 4;
/** Silence kept before the music, which also covers how far off the element's clock can be. */
export const LEAD_IN_SEC = 0.3;

export interface SkipHost {
  audio: Pick<HTMLAudioElement, 'currentTime' | 'playbackRate' | 'paused' | 'seeking' | 'readyState'>;
  /** The song in front, sounding by itself: no blend, party, Karaoke or bit-perfect output. */
  allowed: () => boolean;
  /** The listener's own speed. */
  speed: () => number;
  /** Silences the deck while it runs ahead, until it has settled where it goes back to. */
  mute: (on: boolean) => void;
  log: (text: string) => void;
}

export interface Skipper {
  /** What the gate heard, `ago` seconds before now. */
  hear: (event: GateEvent, ago: number) => void;
  /** Back to normal: the song was moved, paused, changed or mixed. */
  stop: () => void;
  readonly skipping: boolean;
}

export function createSkipper(host: SkipHost): Skipper {
  const { audio } = host;
  let hushAt: number | null = null;
  let from: number | null = null;

  function stop() {
    hushAt = null;
    if (from === null) return;
    from = null;
    audio.playbackRate = host.speed();
    host.mute(false);
  }

  function hear(event: GateEvent, ago: number) {
    if (event === 'hush') {
      hushAt = audio.currentTime;
      return;
    }
    if (event === 'gap') {
      const began = hushAt;
      // A pause or a stalled download is silent too, but the song doesn't move in it.
      const moved = began !== null && audio.currentTime - began > 0.4 * host.speed();
      if (from !== null || !moved || audio.paused || audio.seeking || audio.readyState < 3 || !host.allowed()) return;
      from = audio.currentTime;
      host.mute(true);
      audio.playbackRate = SKIP_RATE;
      return;
    }
    hushAt = null;
    if (from === null) return;
    const start = from;
    const to = Math.max(start, audio.currentTime - ago * SKIP_RATE - LEAD_IN_SEC);
    // Moved before it can be heard again.
    audio.currentTime = to;
    stop();
    host.log(`skipped a silence, ${start.toFixed(1)}s to ${to.toFixed(1)}s`);
  }

  return {
    hear,
    stop,
    get skipping() {
      return from !== null;
    },
  };
}

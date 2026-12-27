import { desktop } from '@/desktop';
import { logTo, trackLog } from './trackLog';
import type { NowPlaying } from '@/state/player';

/**
 * What whoever listens suffered, for the diagnostic log (desktop/src/diagnostics.ts), in the words of
 * the iPhone's log so one script reads both: waits for sound, holes, a page that froze, the network
 * and the outputs. It only writes, and costs nothing while nothing happens.
 */

const tallies = new Map<string, number>();

/** One more of something the tallies line adds up. */
export function count(what: string): void {
  tallies.set(what, (tallies.get(what) ?? 0) + 1);
}

let told = 0;

/** The totals so far, unless nothing was added since the last time. */
function tell(): void {
  const total = [...tallies.values()].reduce((sum, n) => sum + n, 0);
  if (total === told) return;
  told = total;
  logTo('Health', 'info', `tallies: ${[...tallies].map(([what, n]) => `${what} ${n}`).join(', ')}`);
}

let playing = false;

/** Tells the main process, whose heartbeat is for when there is music (desktop/src/diagnostics.ts). */
function setPlaying(on: boolean): void {
  if (playing === on) return;
  playing = on;
  desktop?.diagnostics?.playing(on);
}

const AFTER_A_JUMP_MS = 1_500;

/** Follows one deck's audio element; [current] is the song on it, or null while it isn't the one that is heard. */
export function watchElement(audio: HTMLAudioElement, deck: number, current: () => string | null): void {
  let askedAt = 0;
  let seekAt = 0;
  let stalledAt = 0;
  let heard = false;

  // The song that is playing, and how far it was: a stream refused midway is opened again on the same element.
  let sounding: string | null = null;
  let reached = 0;

  audio.addEventListener('timeupdate', () => {
    if (!audio.paused) reached = audio.currentTime;
  });
  audio.addEventListener('emptied', () => {
    const id = current();
    askedAt = performance.now();
    stalledAt = 0;
    heard = false;
    if (id === null || id !== sounding) return;
    stalledAt = askedAt;
    count('audio.reopened');
    logTo('Glitch', 'warn', `stall at ${reached.toFixed(1)}s on deck ${deck}: the song was opened again`, id);
  });
  audio.addEventListener('play', () => {
    if (!heard) askedAt = performance.now();
  });
  audio.addEventListener('seeking', () => {
    seekAt = performance.now();
  });
  audio.addEventListener('playing', () => {
    const id = current();
    const first = !heard;
    // Also when the song before is still the one that is heard: a crossfade starts this one early.
    heard = true;
    if (id === null) return;
    sounding = id;
    setPlaying(true);
    if (first) {
      count('songs');
      logTo('Playback', 'info', `first sound after ${Math.round(performance.now() - askedAt)} ms`, id);
    }
    if (stalledAt) {
      logTo('Glitch', 'warn', `over after ${Math.round(performance.now() - stalledAt)} ms`, id);
      stalledAt = 0;
    }
  });
  audio.addEventListener('waiting', () => {
    const id = current();
    // Before the first sound, or after a jump: a wait that was to be expected.
    if (id === null || !heard || audio.seeking || performance.now() - seekAt < AFTER_A_JUMP_MS || stalledAt) return;
    // A song that has played to its end waits for nothing.
    if (audio.ended || audio.duration - audio.currentTime < 0.3) return;
    stalledAt = performance.now();
    count('audio.stall');
    logTo('Glitch', 'warn', `stall at ${audio.currentTime.toFixed(1)}s on deck ${deck}: nothing left to play`, id);
  });
  audio.addEventListener('pause', () => {
    // Opening a song again pauses the element too, a moment before it is emptied.
    if (current() !== null) setPlaying(false);
  });
  audio.addEventListener('error', () => {
    // Emptying an element on purpose reports an error of its own.
    if (current() === null || !audio.getAttribute('src')) return;
    count('audio.error');
    logTo('Glitch', 'warn', `the player failed at ${audio.currentTime.toFixed(1)}s: ${audio.error?.code} ${audio.error?.message ?? ''}`, current());
  });
}

const clock = (sec: number) => `${Math.floor(sec / 60)}:${String(Math.floor(sec % 60)).padStart(2, '0')}`;

/** "The problem is here", from the menu of the song that is playing. */
export function markProblem(track: NowPlaying, positionSec: number): void {
  count('user.mark');
  logTo(
    'Mark',
    'warn',
    `MARK #${tallies.get('user.mark')} from song menu · ${track.title} · ${track.artist} at ${clock(positionSec)} · ${track.streamInfo ?? 'no format'}`,
    track.videoId,
  );
}

const FROZEN_MS = 2_000;

/** What the window itself can say. Called once, as the app starts. */
export function watchPage(): void {
  if (!desktop?.diagnostics) return;
  setInterval(tell, 5 * 60_000);
  window.addEventListener('error', (event) => {
    if (event.error) trackLog.e(`page error: ${(event.error as Error).stack ?? event.message}`);
  });
  window.addEventListener('unhandledrejection', (event) => {
    const reason: unknown = event.reason;
    // A request given up on purpose, not a fault.
    if (reason instanceof DOMException && reason.name === 'AbortError') return;
    trackLog.w(`promise refused: ${reason instanceof Error ? (reason.stack ?? reason.message) : String(reason)}`);
  });
  window.addEventListener('online', () => logTo('Network', 'info', 'online again'));
  window.addEventListener('offline', () => logTo('Network', 'warn', 'offline'));
  navigator.mediaDevices?.addEventListener('devicechange', () => logTo('Playback', 'info', 'audio route changed: an output came or went'));
  try {
    new PerformanceObserver((list) => {
      for (const { duration } of list.getEntries()) {
        if (duration >= 200) count('page.slow');
        if (duration >= FROZEN_MS) logTo('Health', 'warn', `the main thread answered again after ${(duration / 1000).toFixed(1)}s`);
      }
    }).observe({ type: 'longtask' });
  } catch {
    // Chromium has it; a test page doesn't.
  }
}

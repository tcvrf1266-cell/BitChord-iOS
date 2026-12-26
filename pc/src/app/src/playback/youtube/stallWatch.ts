/** Silence in the middle of a song that lasts this long is a stream that has stopped, not one that is slow. */
export const STALL_MS = 8_000;

/**
 * Calls [onStall] when the song has waited [STALL_MS] for its next bytes. A server that stops
 * sending without closing the line raises no error: without this the song stays silent for as long
 * as the network takes to notice, half a minute or more.
 */
export function watchStall(audio: HTMLAudioElement, onStall: () => void): void {
  let timer: ReturnType<typeof setTimeout> | undefined;
  const clear = () => {
    clearTimeout(timer);
    timer = undefined;
  };
  audio.addEventListener('waiting', () => {
    if (timer) return;
    timer = setTimeout(() => {
      timer = undefined;
      const starving = !audio.paused && !audio.ended && audio.readyState < 3; // HAVE_FUTURE_DATA
      if (starving) onStall();
    }, STALL_MS);
  });
  for (const event of ['playing', 'pause', 'emptied', 'ended']) audio.addEventListener(event, clear);
}

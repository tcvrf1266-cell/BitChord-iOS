import { proxied } from './media';

/**
 * How long a FLAC lasts by its own header: for addons that name a song and not
 * its length (StreamLengthProbe.kt), read from its first 42 bytes.
 */

const HEADER_BYTES = 42;
const TIMEOUT_MS = 4000;

/** The length in a FLAC's opening bytes: its marker, then STREAMINFO with the sample rate and the number of samples. */
export function flacSeconds(head: Uint8Array): number | null {
  if (head.length < HEADER_BYTES || String.fromCharCode(...head.subarray(0, 4)) !== 'fLaC' || (head[4]! & 0x7f) !== 0) return null;
  const view = new DataView(head.buffer, head.byteOffset, head.byteLength);
  const rate = view.getUint32(18) >>> 12;
  const samples = (head[21]! & 0x0f) * 2 ** 32 + view.getUint32(22);
  return rate > 0 && samples > 0 ? Math.trunc(samples / rate) : null;
}

/** The first bytes of the file at [url] tell its length; null for any other file, or a server that doesn't answer in time. */
export async function flacSecondsOf(url: string, signal?: AbortSignal): Promise<number | null> {
  // Aborted once the header is in, so a server that ignores the range isn't read to the end.
  const enough = new AbortController();
  const timer = setTimeout(() => enough.abort(), TIMEOUT_MS);
  const stop = () => enough.abort();
  signal?.addEventListener('abort', stop);
  try {
    const answer = await fetch(proxied(url), { headers: { Range: `bytes=0-${HEADER_BYTES - 1}` }, signal: enough.signal });
    const reader = answer.ok ? answer.body?.getReader() : undefined;
    if (!reader) return null;
    const head = new Uint8Array(HEADER_BYTES);
    let filled = 0;
    while (filled < HEADER_BYTES) {
      const { done, value } = await reader.read();
      if (done) return null;
      const part = value.subarray(0, HEADER_BYTES - filled);
      head.set(part, filled);
      filled += part.length;
    }
    return flacSeconds(head);
  } catch {
    return null;
  } finally {
    clearTimeout(timer);
    signal?.removeEventListener('abort', stop);
    enough.abort();
  }
}

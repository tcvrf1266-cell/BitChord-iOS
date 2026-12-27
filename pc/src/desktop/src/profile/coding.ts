import { createHash, createHmac } from 'node:crypto';
import { deflateRawSync, inflateRawSync } from 'node:zlib';
import type { State } from './merge';

/**
 * How the shared copy is written: JSON with its keys sorted, compressed, named by its fingerprint.
 * The compression is what Apple calls zlib, which is DEFLATE without the zlib header.
 */
export interface Packed {
  bytes: Buffer;
  hash: string;
}

/** Far more than any profile or month comes to: a damaged file must not fill the memory. */
const MAX_BYTES = 32 * 1024 * 1024;

export function pack(text: string): Packed {
  const bytes = Buffer.from(text, 'utf8');
  return { bytes: deflateRawSync(bytes), hash: createHash('sha256').update(bytes).digest('hex').slice(0, 32) };
}

export const unpack = (bytes: Buffer): string => inflateRawSync(bytes, { maxOutputLength: MAX_BYTES }).toString('utf8');

export function packState(state: State): Packed {
  const entries: Record<string, { t: number; v?: string }> = {};
  for (const key of Object.keys(state.entries).sort()) {
    const { t, v } = state.entries[key]!;
    entries[key] = v === null ? { t } : { t, v };
  }
  return pack(JSON.stringify({ entries, version: state.version }));
}

export function unpackState(bytes: Buffer): State {
  const raw = JSON.parse(unpack(bytes)) as { version?: unknown; entries?: Record<string, { t?: unknown; v?: unknown }> };
  if (typeof raw.version !== 'number' || !raw.entries || typeof raw.entries !== 'object') throw new Error('The shared copy can’t be read');
  const entries: State['entries'] = {};
  for (const [key, entry] of Object.entries(raw.entries)) {
    if (typeof entry?.t !== 'number') throw new Error('The shared copy can’t be read');
    entries[key] = { t: entry.t, v: typeof entry.v === 'string' ? entry.v : null };
  }
  return { version: raw.version, entries };
}

/** A fingerprint of [value] mixed with [device], so a short password can't be looked up from it. */
export const fingerprint = (device: string, value: string) => createHmac('sha256', device).update(value).digest('hex').slice(0, 24);

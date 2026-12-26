import { app, safeStorage } from 'electron';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { writeFileAtomic } from './appPaths';

/**
 * Keys and tokens of the listener's own, sealed with the system's keychain (DPAPI on Windows, the
 * Keychain on a Mac). They stay in this process: the page hears at most that there is one.
 */
interface Sealed {
  sealed: boolean;
  data: string;
}

let stored: Record<string, Sealed> | null = null;
const file = () => join(app.getPath('userData'), 'bitchord-secrets.json');

function read(): Record<string, Sealed> {
  if (stored) return stored;
  try {
    stored = JSON.parse(readFileSync(file(), 'utf8')) as Record<string, Sealed>;
  } catch {
    stored = {};
  }
  return stored;
}

export function secret(name: string): string | null {
  const value = read()[name];
  if (!value) return null;
  try {
    return value.sealed ? safeStorage.decryptString(Buffer.from(value.data, 'base64')) : value.data;
  } catch {
    // Sealed by another user of this computer, or before the system was set up again.
    return null;
  }
}

/** Keeps [value] under [name], or forgets it. */
export function setSecret(name: string, value: string | null): void {
  const next = { ...read() };
  if (!value) delete next[name];
  else if (safeStorage.isEncryptionAvailable()) next[name] = { sealed: true, data: safeStorage.encryptString(value).toString('base64') };
  else next[name] = { sealed: false, data: value };
  stored = next;
  writeFileAtomic(file(), JSON.stringify(next));
}

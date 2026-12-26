import { app } from 'electron';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';

// The official app is called BitChord too and would share this folder: two browsers' worth of
// sign-ins in one profile. It keeps the name ours had until 1.12.11, so nobody signs in again.
app.setPath('userData', join(app.getPath('appData'), 'BitChord Plus'));

/** The language chosen in Settings (tray.ts keeps it), or null for the system's. */
function chosen(): string | null {
  try {
    const file = join(app.getPath('userData'), 'bitchord-desktop.json');
    return (JSON.parse(readFileSync(file, 'utf8')) as { settings?: { language?: string | null } }).settings?.language ?? null;
  } catch {
    return null;
  }
}

export function setLanguage(language: string | null): void {
  globalThis.BITCHORD_LANGUAGE = language ?? app.getPreferredSystemLanguages()[0];
}

// Asked before anything else runs: a text may be read as soon as its module loads.
setLanguage(chosen());

declare global {
  var BITCHORD_LANGUAGE: string | undefined;
}

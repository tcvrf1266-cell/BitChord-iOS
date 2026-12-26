import { app } from 'electron';
import { join } from 'node:path';

// The official app is called BitChord too and would share this folder: two browsers' worth of
// sign-ins in one profile. It keeps the name ours had until 1.12.11, so nobody signs in again.
app.setPath('userData', join(app.getPath('appData'), 'BitChord Plus'));

// Asked of the system before anything else runs: a text may be read as soon as its module loads.
globalThis.BITCHORD_LANGUAGE = app.getPreferredSystemLanguages()[0];

declare global {
  var BITCHORD_LANGUAGE: string | undefined;
}

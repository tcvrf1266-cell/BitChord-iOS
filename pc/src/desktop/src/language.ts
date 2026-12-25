import { app } from 'electron';

// Asked of the system before anything else runs: a text may be read as soon as its module loads.
globalThis.BITCHORD_LANGUAGE = app.getPreferredSystemLanguages()[0];

declare global {
  var BITCHORD_LANGUAGE: string | undefined;
}

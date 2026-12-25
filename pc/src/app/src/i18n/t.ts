import it from './it.json';

/**
 * BitChord Plus speaks the system's language: Italian on an Italian computer,
 * the original English everywhere else. No screen calls this by hand: the
 * build (app/i18n-plugin.mjs) puts `t('…')` around every text of the
 * interface that it.json translates, so upstream's files stay as they are.
 */
const words: Record<string, string> = it;

declare global {
  /** Set by the desktop's main process, which has no page to ask. */
  var BITCHORD_LANGUAGE: string | undefined;
}

export function speaksItalian(): boolean {
  const language = globalThis.BITCHORD_LANGUAGE ?? (typeof navigator === 'undefined' ? '' : navigator.language);
  return /^it\b/i.test(language ?? '');
}

/** [text] in the system's language, its {0}, {1}… filled with [values]. */
export function t(text: string, ...values: unknown[]): string {
  let phrase = text;
  if (speaksItalian()) {
    // "uno||tanti": the first number decides.
    const [one, many] = (words[text] ?? text).split('||') as [string, string?];
    phrase = many !== undefined && values.find((value) => typeof value === 'number') !== 1 ? many : one;
  }
  // Our own folder, beside the official app's (desktop/src/appPaths.ts).
  phrase = phrase.replace(/(Music|Musica)\/BitChord\b/, '$1/BitChord Plus');
  if (phrase.startsWith('jsx:')) phrase = phrase.slice(4);
  return values.length ? phrase.replace(/\{(\d)\}/g, (whole, at) => (Number(at) < values.length ? String(values[Number(at)]) : whole)) : phrase;
}

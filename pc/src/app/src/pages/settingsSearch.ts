import { t } from '@/i18n/t';
import rows from './settingsSearch.json';

/**
 * The search field of Settings, as on the iPhone (SettingsSearch.swift): every word typed has to turn
 * up in what a row says, side by side or not, whatever the accents. A row answers for the settings its
 * page holds, in the app's language and in English, and for the everyday words in settingsSearch.json.
 */
type Row = { holds: string[]; asked: string };

/** They count only when there is nothing else to go by. */
const SMALL_WORDS = new Set(
  ('a ai al alla alle con da dal dalla dei del dell della delle degli di e gli i il in l la le lo nel nella per su sul sulla un una uno ' +
    'an and for from my of on the to with').split(' '),
);

const plain = (text: string) => text.normalize('NFD').replace(/\p{Diacritic}/gu, '').toLowerCase();

export function wordsOf(query: string): string[] {
  const all = plain(query).split(/[\s'’]+/).filter(Boolean);
  const telling = all.filter((word) => !SMALL_WORDS.has(word));
  return telling.length ? telling : all;
}

/** The settings on the page of [title], in the app's language, that say every one of [words]. */
export function settingsFound(title: string, words: string[]): string[] {
  if (!words.length) return [];
  return ((rows as Record<string, Row>)[title]?.holds ?? [])
    .filter((text) => words.every((word) => plain(`${text}\n${t(text)}`).includes(word)))
    .map((text) => t(text));
}

/** Whether the row called [title] (in English, as in the code) answers [words]. No words, every row. */
export function answers(title: string, words: string[]): boolean {
  if (!words.length) return true;
  const row = (rows as Record<string, Row>)[title];
  const said = plain([title, ...(row?.holds ?? [])].flatMap((text) => [text, t(text)]).concat(row?.asked ?? '').join('\n'));
  return words.every((word) => said.includes(word));
}

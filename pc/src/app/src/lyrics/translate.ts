import { isSectionHeader } from './model';

/**
 * Lyrics in the reader's language: BitChordKit's LyricsTranslator, for the words am-lyrics shows.
 *
 * am-lyrics has a translation of its own, but only ever into English. This one goes into the
 * language chosen in Settings, the app's by default, and a failed or partial answer is no answer:
 * the original stays by itself on screen instead of repeating under each line.
 */
export type Translation =
  | { kind: 'translated'; lines: string[] }
  /** The song is already in the language asked for. */
  | { kind: 'same' }
  | { kind: 'unavailable' };

const ENDPOINT = 'https://translate.googleapis.com/translate_a/single';
const INPUT_TOOLS = 'https://inputtools.google.com/request';
const MAX_BATCH_CHARS = 3500;
const PARALLEL = 2;
const DEADLINE_MS = 12_000;
const REMEMBERED = 12;

/** Private-use marks: the only separators Google leaves where they are. */
const mark = (index: number) => `\u{E000}${String(index).padStart(4, '0')}\u{E001}`;
/** Input Tools rewrites the digits in the script it writes, so only the wrapper is matched. */
const MARK = /\u{E000}[^\u{E001}]*\u{E001}/u;

interface Slot {
  line: number;
  text: string;
  header: boolean;
}

interface Answer {
  texts: string[];
  source: string;
  weight: number;
}

export function slotsOf(lines: string[]): Slot[] {
  return lines.flatMap((raw, line) => {
    const text = raw.trim();
    if (!text) return [];
    const header = isSectionHeader(text);
    return [{ line, header, text: header ? text.slice(1, -1).trim() : text }];
  });
}

export function batchesOf(slots: Slot[]): Slot[][] {
  const batches: Slot[][] = [];
  let length = 0;
  for (const slot of slots) {
    const current = batches.at(-1);
    if (!current || length + slot.text.length + 8 > MAX_BATCH_CHARS) {
      batches.push([slot]);
      length = slot.text.length;
    } else {
      current.push(slot);
      length += slot.text.length + 8;
    }
  }
  return batches;
}

const payloadOf = (batch: Slot[]) => batch.map((slot, index) => (index ? `\n${mark(index)}\n` : '') + slot.text).join('');

async function post(url: string, form: Record<string, string>): Promise<unknown> {
  const response = await fetch(url, {
    method: 'POST',
    body: new URLSearchParams(form),
    signal: AbortSignal.timeout(DEADLINE_MS),
    referrerPolicy: 'no-referrer',
  });
  if (!response.ok) throw new Error(`HTTP ${response.status}`);
  return response.json();
}

async function ask(batch: Slot[], payload: string, source: string, target: string): Promise<Answer | null> {
  const root = (await post(ENDPOINT, { client: 'dict-chrome-ex', sl: source, tl: target, dt: 't', q: payload })) as unknown[];
  if (!Array.isArray(root?.[0])) return null;
  const whole = root[0].map((part: unknown) => (Array.isArray(part) && typeof part[0] === 'string' ? part[0] : '')).join('');
  const texts = whole.split(MARK).map((text) => text.trim());
  if (texts.length !== batch.length || texts.some((text) => !text)) return null;
  return { texts, source: typeof root[2] === 'string' ? root[2] : '', weight: payload.length };
}

/** Romanized lyrics back in the script their language is written in, which Google translates far better. */
async function nativeScript(text: string, language: string): Promise<string | null> {
  const root = (await post(INPUT_TOOLS, { text, itc: `${language}-t-i0-und`, num: '1', cp: '0', cs: '1', ie: 'utf-8', oe: 'utf-8' })) as [
    string,
    [string, string[]][]?,
  ];
  return (root?.[0] === 'SUCCESS' && root[1]?.[0]?.[1]?.[0]) || null;
}

/** Every batch's answer, two at a time; null if any failed. */
async function askAll(batches: Slot[][], one: (batch: Slot[]) => Promise<Answer | null>): Promise<Answer[] | null> {
  const answers: Answer[] = [];
  for (let at = 0; at < batches.length; at += PARALLEL) {
    for (const answer of await Promise.all(batches.slice(at, at + PARALLEL).map((batch) => one(batch).catch(() => null)))) {
      if (!answer) return null;
      answers.push(answer);
    }
  }
  return answers;
}

const LEGACY: Record<string, string> = { iw: 'he', in: 'id', ji: 'yi' };
export function baseLanguage(tag: string): string {
  const base = tag.replaceAll('_', '-').split('-')[0]!.toLowerCase();
  return LEGACY[base] ?? base;
}

/** The language most of the text is in. */
function sourceOf(answers: Answer[]): string {
  const weights = new Map<string, number>();
  for (const { source, weight } of answers) weights.set(baseLanguage(source), (weights.get(baseLanguage(source)) ?? 0) + weight);
  return [...weights].sort((a, b) => b[1] - a[1])[0]?.[0] ?? '';
}

const count = (slots: Slot[], letters: RegExp) => slots.reduce((sum, slot) => sum + (slot.text.match(letters)?.length ?? 0), 0);
function mostlyLatin(slots: Slot[]): boolean {
  const latin = count(slots, /\p{Script=Latin}/gu);
  return latin > 0 && latin >= (count(slots, /\p{L}/gu) - latin) * 4;
}

const plain = (text: string) => text.trim().toLowerCase().replace(/\s+/g, ' ');
/** How much of the song came back as it went. */
const untouched = (slots: Slot[], texts: string[]) =>
  slots.reduce((sum, slot, index) => (plain(slot.text) === plain(texts[index]!) ? sum + slot.text.length : sum), 0);

const remembered = new Map<string, Translation>();

/** [lines] in [target], one for one; a blank line stays blank. */
export async function translateLines(lines: string[], target: string): Promise<Translation> {
  const slots = slotsOf(lines);
  if (!slots.length || !target) return { kind: 'unavailable' };
  const key = JSON.stringify([target, lines]);
  const known = remembered.get(key);
  if (known) {
    remembered.delete(key);
    remembered.set(key, known);
    return known;
  }

  const batches = batchesOf(slots);
  const answers = await askAll(batches, (batch) => ask(batch, payloadOf(batch), 'auto', target));
  const source = answers ? sourceOf(answers) : '';
  if (!answers || !source) return { kind: 'unavailable' };

  let result: Translation = { kind: 'same' };
  if (source !== baseLanguage(target)) {
    let texts = answers.flatMap((answer) => answer.texts);
    // Hindi or Punjabi in Latin letters is recognised, then often handed back as it was.
    const left = untouched(slots, texts);
    if (source !== 'en' && mostlyLatin(slots) && left * 3 >= slots.reduce((sum, slot) => sum + slot.text.length, 0)) {
      const again = await askAll(batches, async (batch) => {
        const native = await nativeScript(payloadOf(batch), source);
        return native ? ask(batch, native, source, target) : null;
      });
      const retried = again?.flatMap((answer) => answer.texts);
      if (retried && untouched(slots, retried) < left) texts = retried;
    }
    const out = lines.map(() => '');
    slots.forEach((slot, index) => (out[slot.line] = slot.header ? `[${texts[index]}]` : texts[index]!));
    result = { kind: 'translated', lines: out };
  }
  remembered.set(key, result);
  if (remembered.size > REMEMBERED) remembered.delete(remembered.keys().next().value!);
  return result;
}

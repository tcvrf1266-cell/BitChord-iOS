import { trackLog } from '@/playback/trackLog';

/**
 * Which addons file their catalogue under YouTube's ids, so a YouTube track
 * can be asked for by its own id with no search in between (the iPhone's
 * DirectLookups.swift). Muzo does: a search there costs part of the day's
 * quota, and its rows can state the length of the music video instead of the
 * song's, so the right file was refused. The id names the recording itself.
 *
 * Nothing is assumed of an addon: a search whose winning row's id is the
 * YouTube id that was asked about marks it. If asking by id then comes back
 * empty while a search finds that same id, the addon needs the search first
 * and is left to it for a week.
 */
const KEY = 'bitchord:direct-lookups';
const REFUSAL_MS = 7 * 24 * 60 * 60 * 1000;

/** By addon: 'keyed', or when it refused. No address in it, so what was learned can outlive a launch. */
type States = Record<string, 'keyed' | number>;

function states(): States {
  try {
    return (JSON.parse(localStorage.getItem(KEY) ?? '{}') as States | null) ?? {};
  } catch {
    return {};
  }
}

const set = (configId: string, state: 'keyed' | number) => localStorage.setItem(KEY, JSON.stringify({ ...states(), [configId]: state }));

/** Whether this addon is worth asking by YouTube id before searching. */
export const asksDirectly = (configId: string): boolean => states()[configId] === 'keyed';

/** A search found a row filed under the very YouTube id it was for. */
export function noteKeyed(configId: string, name: string): void {
  const state = states()[configId];
  if (state === 'keyed' || (typeof state === 'number' && Date.now() - state < REFUSAL_MS)) return;
  set(configId, 'keyed');
  trackLog.d(`${name} files its songs under YouTube's ids; asking it by id from now on, without a search`);
}

/** Asked by id it had nothing, and a search found that same id. */
export function noteRefused(configId: string, name: string): void {
  set(configId, Date.now());
  trackLog.w(`${name} gave nothing by id but found the same id by search; searching first again`);
}

/** [id] when it is one of YouTube's: eleven letters, digits, `-` or `_`. */
export const youTubeIdOf = (id: string | null | undefined): string | null => (id && /^[\w-]{11}$/.test(id) ? id : null);

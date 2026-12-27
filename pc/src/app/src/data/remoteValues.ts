/**
 * What YouTube changes now and then, read from `remote/youtube.json` in our repository so that a
 * change doesn't need a new version of the app, as on the iPhone (RemoteValues.swift).
 *
 * A value that is missing or makes no sense leaves the app's own. The copy in use is the one saved
 * before the app opened, so nothing changes under a song.
 */
import { trackLog } from '../playback/trackLog';

const URL = 'https://raw.githubusercontent.com/tcvrf1266-cell/BitChord-iOS/main/remote/youtube.json';
const KEY = 'bitchord:remote-values';
const MAX_AGE_MS = 6 * 3_600_000;
const MAX_CHARS = 16 * 1024;
/** Well after the app opens, so it never stands beside the first song. */
const WAIT_MS = 60_000;

interface RemoteValues {
  /** YouTube Music's id (`params`) of a mood, by the mood's English name. */
  moods: Record<string, string>;
  /** The identities to ask YouTube as, first ones first (resolver.ts, CLIENT_ORDER). */
  pcClients: string[];
}

/** Null when [text] isn't a file this app can read. */
export function parseRemoteValues(text: string): RemoteValues | null {
  if (text.length > MAX_CHARS) return null;
  let root: { format?: unknown; moods?: unknown; pcClients?: unknown } | null;
  try {
    root = JSON.parse(text) as typeof root;
  } catch {
    return null;
  }
  if (!root || root.format !== 1) return null;
  const moods = root.moods && typeof root.moods === 'object' ? Object.entries(root.moods) : [];
  return {
    moods: Object.fromEntries(moods.filter(([, id]) => typeof id === 'string' && /^[A-Za-z0-9_=%-]{8,80}$/.test(id))),
    pcClients: Array.isArray(root.pcClients) ? root.pcClients.filter((name) => typeof name === 'string') : [],
  };
}

interface Saved {
  at: number;
  text: string;
}

function load(): Saved | null {
  try {
    const saved = JSON.parse(localStorage.getItem(KEY) ?? 'null') as Partial<Saved> | null;
    return typeof saved?.at === 'number' && typeof saved.text === 'string' ? (saved as Saved) : null;
  } catch {
    return null;
  }
}

let inUse: RemoteValues | undefined;

function values(): RemoteValues {
  if (!inUse) {
    inUse = parseRemoteValues(load()?.text ?? '') ?? { moods: {}, pcClients: [] };
    if (inUse.pcClients.length) trackLog.i(`youtube.json asks YouTube first as ${inUse.pcClients.join(', ')}`);
    setTimeout(() => void refreshRemoteValues(), WAIT_MS);
  }
  return inUse;
}

/** The id of the mood category called [name], or [ours] when the file has none. */
export const moodId = (name: string, ours: string): string => (Object.hasOwn(values().moods, name) ? values().moods[name]! : ours);

/** [ours] with the ones the file names in front. The others follow as they were, so none is ever lost. */
export function remoteFirst<T extends string>(ours: readonly T[]): readonly T[] {
  const first = [...new Set(values().pcClients)].filter((name): name is T => (ours as readonly string[]).includes(name));
  return first.length ? [...first, ...ours.filter((name) => !first.includes(name))] : ours;
}

/** Asks for the file unless the saved copy is recent. An answer that can't be read leaves the saved one. */
export async function refreshRemoteValues(now = Date.now()): Promise<void> {
  const age = now - (load()?.at ?? -Infinity);
  if (age >= 0 && age < MAX_AGE_MS) return;
  try {
    const answer = await fetch(URL, { credentials: 'omit' });
    const text = answer.ok ? await answer.text() : '';
    if (parseRemoteValues(text)) localStorage.setItem(KEY, JSON.stringify({ at: now, text } satisfies Saved));
  } catch {
    // No network, or no room to save it: the app's own values do.
  }
}

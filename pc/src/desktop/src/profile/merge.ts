/**
 * What travels between the listener's devices, value by value, and the rules that bring two copies
 * together: the same rules and the same stored shape as the iPhone's ProfileState.swift and the
 * television's ProfileState.kt, which read and write the same shared copy. Pure: no files, no
 * network, no clock.
 */

/** One value of the profile and when it was last changed (seconds since 1970). A null value is a removal. */
export interface Entry {
  t: number;
  v: string | null;
}

export interface State {
  version: number;
  entries: Record<string, Entry>;
}

/** Raised, on every platform, when an older build could no longer read the shape. */
export const SCHEMA_VERSION = 1;

/**
 * What this computer last agreed on with the shared copy: per key, the time and a fingerprint of
 * the value held here (never the value, which may be a password). A value that no longer matches
 * its fingerprint was changed here since. [h] is null for a removal.
 */
export interface Mark {
  t: number;
  h: string | null;
}

export interface Shadow {
  /** Whether this computer has met the shared copy at least once. */
  joined: boolean;
  marks: Record<string, Mark>;
}

/** The time of a value this computer had when it met a profile without one: its own until it is changed here. */
export const NOT_SHARED = -1;

/** Everything here that belongs to the profile, read at one moment. */
export interface Snapshot {
  values: Record<string, string>;
  /** Whether [key] is one this app has a place for. */
  known: (key: string) => boolean;
}

/** The smallest step between two changes of one key, for a clock that runs behind. */
const TICK = 0.001;

/** A change made here after seeing one made at [last] is later than it, whatever the clocks say. */
const changeTime = (now: number, last: number | undefined) => (last === undefined ? now : Math.max(now, last + TICK));

const isSetting = (key: string) => key.startsWith('set.');

type Print = (value: string) => string;

/** Both copies, the later change of each key winning: the same whichever side it is asked from. */
export function mergeStates(a: State, b: State): State {
  const entries = { ...a.entries };
  for (const [key, theirs] of Object.entries(b.entries)) {
    const mine = entries[key];
    entries[key] = mine ? later(mine, theirs) : theirs;
  }
  return { version: Math.max(a.version, b.version), entries };
}

function later(a: Entry, b: Entry): Entry {
  if (a.t !== b.t) return a.t > b.t ? a : b;
  // The same instant: a value beats a removal, then the greater text.
  if (a.v === null) return b;
  if (b.v === null) return a;
  return a.v >= b.v ? a : b;
}

/** The agreement without the keys that start with one of [prefixes]: they are then taken from the profile again. */
export function forget(shadow: Shadow, prefixes: string[]): Shadow {
  const kept = Object.entries(shadow.marks).filter(([key]) => !prefixes.some((prefix) => key.startsWith(prefix)));
  return kept.length === Object.keys(shadow.marks).length ? shadow : { ...shadow, marks: Object.fromEntries(kept) };
}

/**
 * Records what changed here since the last agreement. Needs no network, so a change carries the
 * time it was made rather than the time it could be sent.
 */
export function noteChanges({ values, known }: Snapshot, shadow: Shadow, now: number, print: Print): Shadow {
  if (!shadow.joined) return shadow;
  const marks = { ...shadow.marks };
  let changed = false;
  const mark = (key: string, h: string | null) => {
    marks[key] = { t: changeTime(now, shadow.marks[key]?.t), h };
    changed = true;
  };
  for (const [key, value] of Object.entries(values)) {
    const before = shadow.marks[key];
    // A setting never agreed on is one this version has just learnt: its default is not a change.
    if (!known(key) || (!before && isSetting(key))) continue;
    if (before?.h !== print(value)) mark(key, print(value));
  }
  for (const [key, before] of Object.entries(shadow.marks)) {
    // A setting always has a value here: a missing one couldn't be read just now.
    if (before.h === null || key in values || isSetting(key) || !known(key)) continue;
    if (before.t === NOT_SHARED) {
      delete marks[key];
      changed = true;
    } else mark(key, null);
  }
  return changed ? { ...shadow, marks } : shadow;
}

export interface Plan {
  /** The shared copy as it should be from now on. */
  state: State;
  /** What to change here; null removes the value. */
  apply: Record<string, string | null>;
  /** Whether [state] has anything the shared copy lacks. */
  needsUpload: boolean;
  /** What is agreed once [apply] is in place; its fingerprints are then taken again, see [agreed]. */
  shadow: Shadow;
}

/**
 * Brings this computer and the shared copy together, from [noted] ([noteChanges] of this moment).
 *
 * The first time, whatever is here is older than anything shared: it takes the profile, and adds
 * only the keys and sources the profile never had. Settings the profile lacks stay this computer's
 * own until they are changed here.
 */
export function plan({ values, known }: Snapshot, noted: Shadow, remote: State | null, now: number, print: Print): Plan {
  const shared = remote?.entries ?? {};
  const entries = { ...shared };
  const apply: Record<string, string | null> = {};
  const marks: Record<string, Mark> = {};
  let needsUpload = false;
  const send = (key: string, entry: Entry) => {
    entries[key] = entry;
    needsUpload = true;
  };
  for (const key of new Set([...Object.keys(values), ...Object.keys(noted.marks), ...Object.keys(shared)])) {
    const mark = noted.marks[key];
    const there = shared[key];
    const mine = values[key] ?? null;
    if (!known(key) || (isSetting(key) && mine === null)) {
      // Nothing is known about it now: whatever was agreed before still stands.
      if (mark) marks[key] = mark;
      continue;
    }
    const hash = mine === null ? null : print(mine);
    if (there && (!mark || there.t > mark.t)) {
      if (there.v !== mine) apply[key] = there.v;
      marks[key] = { t: there.t, h: there.v === mine ? hash : null };
    } else if (mark) {
      marks[key] = mark;
      if (mark.t !== NOT_SHARED && (there ? mark.t > there.t : mine !== null)) send(key, { t: mark.t, v: mine });
    } else if (mine !== null) {
      const own = remote !== null && isSetting(key);
      marks[key] = { t: own ? NOT_SHARED : now, h: hash };
      if (!own) send(key, { t: now, v: mine });
    }
  }
  return {
    state: { version: Math.max(SCHEMA_VERSION, remote?.version ?? 0), entries },
    apply,
    needsUpload,
    shadow: { joined: true, marks },
  };
}

/**
 * The agreement once [applied] has been written here and read back as [values]: a value this
 * version keeps in its own way, or couldn't take, must not look like a change made here.
 */
export function agreed(shadow: Shadow, applied: Record<string, string | null>, values: Record<string, string>, print: Print): Shadow {
  const marks = { ...shadow.marks };
  for (const key of Object.keys(applied)) {
    const mark = marks[key];
    const held = values[key];
    if (mark) marks[key] = { t: mark.t, h: held === undefined ? null : print(held) };
  }
  return { ...shadow, marks };
}

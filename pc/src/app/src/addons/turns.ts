import { normalizeBase } from './client';

/**
 * Accounts on the same addon server take turns rather than all being asked:
 * asking all of them spent every account's daily quota on the same lookup,
 * and taking turns makes a second account an extension of the first.
 */

interface Slot {
  id: string;
  baseUrl: string;
  resting: boolean;
  /** Its last word was a rate limit, rested since or not. */
  atLimit?: boolean;
}

/** An addon address in the form two spellings of it share. The path keeps its case: it can hold a token. */
export function canonicalAddress(raw: string): string {
  try {
    const u = new URL(normalizeBase(raw));
    return `${u.protocol}//${u.host.toLowerCase()}${u.pathname.replace(/\/+$/, '')}${u.search}`;
  } catch {
    return raw.trim();
  }
}

/**
 * The server an addon address is an account on: its host and how deep its
 * path goes, so `addon.example/key1` and `addon.example/key2` are two accounts
 * on one server. Null for something that isn't an address.
 */
export function accountGroup(baseUrl: string): string | null {
  try {
    const url = new URL(normalizeBase(baseUrl));
    return `${url.host.toLowerCase()}#${url.pathname.split('/').filter(Boolean).length}`;
  } catch {
    return null;
  }
}

/**
 * One account per server: the first in the listener's order that hasn't hit
 * its limit, then one that has but may be tried again. With every one resting the first is kept: its call fails at once
 * and YouTube plays. The same address listed twice is asked once.
 */
export function accountTurns<T extends Slot>(slots: T[]): T[] {
  const seen = new Set<string>();
  const once = slots.filter((slot) => {
    const address = canonicalAddress(slot.baseUrl);
    return !seen.has(address) && !!seen.add(address);
  });
  const chosen = new Map<string, T>();
  for (const slot of [...once.filter((s) => !s.resting && !s.atLimit), ...once.filter((s) => !s.resting), ...once]) {
    const group = accountGroup(slot.baseUrl);
    if (group && !chosen.has(group)) chosen.set(group, slot);
  }
  return once.filter((slot) => {
    const group = accountGroup(slot.baseUrl);
    return !group || chosen.get(group) === slot;
  });
}

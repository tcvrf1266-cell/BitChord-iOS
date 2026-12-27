import type { Innertube } from 'youtubei.js/web';
import { trackLog } from '../trackLog';

/**
 * The anonymous visitor id YouTube knows this app by. YouTube.js keeps its
 * session, id included, for good; but an id wears out: past some use
 * googlevideo answers its URLs with 403 about a megabyte in, whatever the
 * song (seen on the iPhone in December 2026, and there a new id cured it).
 * So the id is replaced when it is old, and when it gets refused.
 */
const VISITOR_KEY = 'bitchord:visitor';
export const VISITOR_MAX_AGE_MS = 3 * 60 * 60_000;
/** Ids asked for in quick succession are refused sooner, so one refusal doesn't lead to the next. */
export const VISITOR_MIN_INTERVAL_MS = 10 * 60_000;

interface Visitor {
  id: string;
  at: number;
}

export function savedVisitor(): Visitor | null {
  try {
    const saved = JSON.parse(localStorage.getItem(VISITOR_KEY) ?? 'null') as Partial<Visitor> | null;
    return typeof saved?.id === 'string' && saved.id && typeof saved.at === 'number' ? { id: saved.id, at: saved.at } : null;
  } catch {
    return null;
  }
}

export function visitorIsOld(now = Date.now()): boolean {
  const saved = savedVisitor();
  return !saved || now - saved.at > VISITOR_MAX_AGE_MS || saved.at > now;
}

let renewing: Promise<boolean> | null = null;
let askedAt = -Infinity;

/**
 * Gives [yt] a new visitor id from [ask], in place: everything already
 * holding the instance uses it from its next request. False when it was too
 * soon to ask again, or YouTube gave none; the old id then stays.
 */
export function renewVisitor(yt: Innertube, ask: () => Promise<string | undefined>, why: string, now = Date.now()): Promise<boolean> {
  if (renewing) return renewing;
  if (now - askedAt < VISITOR_MIN_INTERVAL_MS) return Promise.resolve(false);
  askedAt = now;
  renewing = ask()
    .then((id) => {
      if (!id || id === yt.session.context.client.visitorData) return false;
      yt.session.context.client.visitorData = id;
      localStorage.setItem(VISITOR_KEY, JSON.stringify({ id, at: now }));
      trackLog.i(`new visitor id (${why})`);
      return true;
    })
    .catch((error: unknown) => {
      trackLog.w(`no new visitor id (${why}): ${String(error)}`);
      return false;
    })
    .finally(() => {
      renewing = null;
    });
  return renewing;
}

/** For tests. */
export function forgetVisitor(): void {
  askedAt = -Infinity;
  renewing = null;
  localStorage.removeItem(VISITOR_KEY);
}

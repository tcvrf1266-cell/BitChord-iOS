/**
 * Loudness normalisation, as on the iPhone: YouTube's own figure for each recording says how
 * far it is from the common level, and the song is turned down (at most 15 dB) or up (at most 3).
 * An addon's copy or a file on disk carries no figure, so the recording's is asked for once.
 *
 * A quiet song is only turned up as far as the volume leaves room: at full volume nothing
 * can clip, so no limiter has to touch the sound.
 */
import { create } from 'zustand';

const KEY = 'bitchord:loudness';
const MIN_GAIN_DB = -15;
const MAX_GAIN_DB = 3;
const REMEMBERED = 500;

interface LoudnessState {
  on: boolean;
  /** YouTube's figure by video id: above 0 the recording is louder than the common level. */
  figures: ReadonlyMap<string, number>;
  setOn: (on: boolean) => void;
}

function loadOn(): boolean {
  try {
    return localStorage.getItem(KEY) !== 'off';
  } catch {
    return true;
  }
}

export const useLoudness = create<LoudnessState>()((set) => ({
  on: loadOn(),
  figures: new Map(),
  setOn: (on) => {
    try {
      localStorage.setItem(KEY, on ? 'on' : 'off');
    } catch {
      // Storage full or blocked: the setting lasts for this visit.
    }
    set({ on });
  },
}));

export function noteLoudness(videoId: string, db: number | null | undefined) {
  const { figures } = useLoudness.getState();
  if (db == null || !Number.isFinite(db) || figures.get(videoId) === db) return;
  const next = new Map(figures);
  next.delete(videoId);
  next.set(videoId, db);
  if (next.size > REMEMBERED) next.delete(next.keys().next().value!);
  useLoudness.setState({ figures: next });
}

/** How much a song is turned up or down, in dB; null while it is left alone. */
export function loudnessGainDb(videoId: string | null | undefined, { on, figures } = useLoudness.getState()): number | null {
  const db = videoId && on ? figures.get(videoId) : undefined;
  return db === undefined ? null : Math.min(MAX_GAIN_DB, Math.max(MIN_GAIN_DB, -db));
}

/** The same as a factor on the volume [level], which it never takes past full. */
export function loudnessFactor(videoId: string | null, level: number): number {
  const db = loudnessGainDb(videoId);
  if (db === null) return 1;
  const factor = 10 ** (db / 20);
  return factor > 1 && level > 0 ? Math.max(1, Math.min(factor, 1 / level)) : factor;
}

import type { Track } from '@/data/music/types';

// AI playlists, as in the iPhone app (Features/AIPlaylist) and on the television: the listener
// describes a playlist in their own words, an AI they reach with their own free key suggests the
// songs, and each one is looked up on YouTube Music before the playlist is saved to their library.

/** Which AI suggests the songs. Each has a free tier that asks for no card. */
export const PROVIDERS = {
  gemini: {
    displayName: 'Google Gemini',
    shortName: 'Gemini',
    keyPage: 'aistudio.google.com/apikey',
    /**
     * What Automatic goes through until the key's own list of models has been read. Gemini's
     * `-latest` names follow Google's newest model of each kind; its Pro has no free quota.
     */
    knownModels: ['gemini-flash-latest', 'gemini-flash-lite-latest'],
  },
  groq: {
    displayName: 'Groq',
    shortName: 'Groq',
    keyPage: 'console.groq.com/keys',
    knownModels: ['openai/gpt-oss-120b', 'llama-3.3-70b-versatile', 'openai/gpt-oss-20b'],
  },
  openrouter: {
    displayName: 'OpenRouter',
    shortName: 'OpenRouter',
    keyPage: 'openrouter.ai/settings/keys',
    knownModels: ['deepseek/deepseek-chat-v3.1:free', 'meta-llama/llama-3.3-70b-instruct:free', 'openrouter/free'],
  },
} as const;

export type ProviderId = keyof typeof PROVIDERS;
export const PROVIDER_IDS = Object.keys(PROVIDERS) as ProviderId[];
export const isProvider = (id: unknown): id is ProviderId => typeof id === 'string' && Object.hasOwn(PROVIDERS, id);
export const shortName = (id: ProviderId): string => PROVIDERS[id].shortName;

// ── Size ────────────────────────────────────────────────────────────────

/** How big a playlist to make: a number of songs, or about this many minutes. */
export type Size = { songs: number } | { minutes: number };

export const MAX_SONGS = 200;
export const MAX_MINUTES = 600;
/** What a song is taken to last when only a time was asked for, or its length is unknown. */
const TYPICAL_SECONDS = 210;

const clamp = (value: number, low: number, high: number) => Math.min(high, Math.max(low, value));
export const secondsOf = (song: Track): number => song.durationSec || TYPICAL_SECONDS;
const total = (songs: Track[]) => songs.reduce((sum, song) => sum + secondsOf(song), 0);

/** How many songs the playlist should end up with, roughly. */
export const songsWanted = (size: Size): number =>
  clamp('songs' in size ? size.songs : Math.ceil((Math.max(1, size.minutes) * 60) / TYPICAL_SECONDS), 1, MAX_SONGS);

/** A few more than needed, because some won't be found on YouTube Music. */
export const songsToAsk = (size: Size): number => songsWanted(size) + Math.max(3, Math.floor(songsWanted(size) / 4));

/** Minutes rather than seconds to make, and more of the key's quota. */
export const isLarge = (size: Size): boolean => ('songs' in size ? size.songs > 100 : size.minutes > 360);

const enoughSeconds = (minutes: number) => Math.max(1, minutes) * 60 * 0.97;

/** About how many more songs [songs] need to fill [size]: an AI asked for 200 can stop at 10. */
export function stillNeeded(size: Size, songs: Track[]): number {
  if ('songs' in size) return Math.max(0, songsWanted(size) - songs.length);
  return Math.max(0, Math.ceil((enoughSeconds(size.minutes) - total(songs)) / TYPICAL_SECONDS));
}

/**
 * The playlist cut from [songs]: the first so many, or as many as fill the time without running
 * much past it. A long song that would is skipped for a shorter one further down.
 */
export function fit(size: Size, songs: Track[]): Track[] {
  if ('songs' in size) return songs.slice(0, songsWanted(size));
  const target = Math.max(1, size.minutes) * 60;
  const limit = target + Math.max(90, target / 20);
  const kept: Track[] = [];
  let sum = 0;
  for (const song of songs) {
    if (sum >= enoughSeconds(size.minutes)) break;
    if (sum + secondsOf(song) > limit && kept.length) continue;
    kept.push(song);
    sum += secondsOf(song);
  }
  return kept;
}

// ── What is said and answered ───────────────────────────────────────────

/** One song the AI suggested, as it named it. */
export interface Suggestion {
  title: string;
  artist: string;
}

/** The same song however the AI spelled its case or spacing. */
export const keyOf = ({ title, artist }: Suggestion): string => `${title.trim().toLowerCase()}|${artist.trim().toLowerCase()}`;

/** The AI's answer: a name for the playlist, a line about it, and the songs in playing order. */
export interface Answer {
  title: string;
  description: string;
  tracks: Suggestion[];
}

/** What the listener plays, sent along only when they allow it: names and nothing else. */
export interface Taste {
  /** From the Replay: every device's listening, of all time. */
  topArtists: string[];
  topGenres: string[];
  topSongs: string[];
  recentArtists: string[];
  recentSongs: string[];
  likedSongs: string[];
}

export const tasteText = (taste: Taste): string =>
  [
    ['Most played artists', taste.topArtists] as const,
    ['Favourite genres', taste.topGenres] as const,
    ['Most played songs', taste.topSongs] as const,
    ['Artists played most lately', taste.recentArtists] as const,
    ['Songs played lately', taste.recentSongs] as const,
    ['Liked songs', taste.likedSongs] as const,
  ]
    .filter(([, names]) => names.length)
    .map(([label, names]) => `${label}: ${names.join('; ')}`)
    .join('\n');

/** One try at a playlist: an AI and the model asked. */
export interface Attempt {
  provider: ProviderId;
  model: string;
}

export const attemptLabel = ({ provider, model }: Attempt): string => `${shortName(provider)} · ${model}`;

/** Why a playlist couldn't be made. The page puts it in the listener's words. */
export type Problem =
  | { kind: 'no-key' | 'invalid-key'; provider: ProviderId; detail: string }
  | { kind: 'limit' | 'busy'; detail: string }
  | { kind: 'http'; status: number; detail: string }
  /** Nothing arrived for this many seconds: a model overloaded, or thinking far too long. */
  | { kind: 'slow'; seconds: number }
  | { kind: 'refused' | 'truncated' | 'unreadable' | 'nothing-found' | 'offline' };

export class AiError extends Error {
  constructor(readonly problem: Problem) {
    super([problem.kind, 'status' in problem ? problem.status : null, 'detail' in problem ? problem.detail : null].filter(Boolean).join(': '));
  }
}

/** No credit, billing, quota: about the account, not about how busy the service is. */
export const isAboutMoney = (text: string): boolean =>
  /credit|billing|insufficient[_ ]quota|payment|balance is too low/i.test(text);

/**
 * Where a request goes after a failure: another model of the same AI may well answer, or the key is
 * the problem and no model of this AI will, or nothing else would do better.
 */
export function nextAfter(problem: Problem, provider: ProviderId): 'model' | 'provider' | 'stop' {
  switch (problem.kind) {
    case 'no-key':
    case 'invalid-key':
      return 'provider';
    case 'limit':
      // Gemini counts its free quota per model, so another model still has room.
      return provider !== 'gemini' && isAboutMoney(problem.detail) ? 'provider' : 'model';
    case 'http':
      return problem.status === 402 || isAboutMoney(problem.detail) ? 'provider' : 'model';
    case 'refused':
    case 'nothing-found':
    case 'offline':
      return 'stop';
    default:
      return 'model';
  }
}

// ── Which model ─────────────────────────────────────────────────────────

const PER_PROVIDER = 3;

/**
 * The models Automatic goes through for one AI, best first, out of those the key can use: one of
 * each tier (the strongest, a faster one, the fastest), the newest within a tier. The listener's own
 * pick, when they made one, goes before them all.
 */
export function ladder(provider: ProviderId, chosen: string | null | undefined, available: string[]): string[] {
  const ranked = rank(provider, available);
  const all = [chosen?.trim(), ...(ranked.length ? ranked : PROVIDERS[provider].knownModels)].filter((id): id is string => !!id);
  return [...new Set(all)].slice(0, PER_PROVIDER);
}

interface Candidate {
  id: string;
  tier: number;
  version: number;
  alias: boolean;
}

const pinned = (id: string) => (/\d{4}-?\d{2}-?\d{2}$|-\d{3}$/.test(id) ? 1 : 0);
const preview = (id: string) => (/preview|-exp/.test(id) ? 1 : 0);

const better = (a: Candidate, b: Candidate): number =>
  Number(b.alias) - Number(a.alias) ||
  b.version - a.version ||
  pinned(a.id) - pinned(b.id) ||
  preview(a.id) - preview(b.id) ||
  a.id.length - b.id.length ||
  (a.id < b.id ? -1 : 1);

export function rank(provider: ProviderId, ids: string[]): string[] {
  const tiers = new Map<number, Candidate>();
  for (const id of new Set(ids)) {
    const one = candidate(provider, id);
    const best = one && tiers.get(one.tier);
    if (one && (!best || better(one, best) < 0)) tiers.set(one.tier, one);
  }
  return [...tiers.values()].sort((a, b) => a.tier - b.tier).map((one) => one.id);
}

const NOT_FOR_TEXT: Record<ProviderId, RegExp | null> = {
  // Its Pro has no free quota: it can still be chosen by hand, on the iPhone.
  gemini: /image|tts|audio|live|embed|robotics|computer|veo|imagen|aqa|learnlm|gemma|banana|native|lyria|research|customtools|nano|pro/,
  groq: /whisper|tts|guard|playai|orpheus|compound|embed|vision|distil/,
  openrouter: null,
};

/** Null for what doesn't write text, costs credit, or is too small to name sixty real songs. */
function candidate(provider: ProviderId, id: string): Candidate | null {
  const name = id.toLowerCase();
  if (NOT_FOR_TEXT[provider]?.test(name)) return null;
  const of = (tier: number, version = 0, alias = false): Candidate => ({ id, tier, version, alias });
  if (provider === 'gemini') {
    if (!name.startsWith('gemini')) return null;
    const alias = name.endsWith('-latest');
    return of(name.includes('lite') ? 2 : 1, alias ? 0 : geminiVersion(name), alias);
  }
  if (provider === 'groq') {
    if (name.includes('gpt-oss-120b')) return of(0);
    if (/llama-3\.3-70b|kimi/.test(name)) return of(1);
    return /gpt-oss|qwen|llama-4/.test(name) ? of(2) : null;
  }
  // A named model first: `openrouter/free` hands the request to any of them.
  if (name === 'openrouter/free') return of(2);
  if (!name.endsWith(':free')) return null;
  if (name.includes('deepseek')) return of(0);
  return /llama-3\.3-70b|qwen3|gpt-oss/.test(name) ? of(1) : null;
}

/** The number after `gemini-`, 0 when there is none. */
export const geminiVersion = (model: string): number => Number(/^gemini-(\d+(?:\.\d+)?)/.exec(model.toLowerCase())?.[1] ?? 0);

import { create } from 'zustand';
import { fetchLibrary, fetchPlaylist, searchSongs } from '@/data/music/api';
import { LIKED_MUSIC_PLAYLIST } from '@/data/music/library';
import type { Track } from '@/data/music/types';
import { best, queries, sharesArtist } from '@/data/match/trackMatcher';
import { candidateOf } from '@/data/spotify/api';
import { desktop, type ReplaySummary } from '@/desktop';
import { trackLog } from '@/playback/trackLog';
import { PlaylistBuilder, type Progress } from './builder';
import { AiClient } from './client';
import { AiError, attemptLabel, isProvider, ladder, MAX_MINUTES, MAX_SONGS, PROVIDER_IDS, type Attempt, type Problem, type ProviderId, type Size, type Suggestion, type Taste } from './models';

/**
 * AI playlists for the whole app: the AIs the listener has connected, how they like them made, and
 * the one being made. It is made here and not on its page, which can be left meanwhile.
 */
export interface AiSettings {
  preferred: ProviderId;
  /** Go on to the next model, and then the next AI, when one can't answer. */
  autoRetry: boolean;
  fastAnswers: boolean;
  useTaste: boolean;
  byMinutes: boolean;
  songs: number;
  minutes: number;
  /** The listener's own pick of model, made on the iPhone; without one, Automatic. */
  models: Partial<Record<ProviderId, string>>;
}

/** A playlist the AI made, not saved yet. */
export interface Draft {
  title: string;
  description: string;
  songs: Track[];
  missed: number;
  madeBy: Attempt;
}

export type AiRequest =
  | { state: 'none' }
  | { state: 'taste'; startedAt: number }
  | { state: 'working'; startedAt: number; progress: Progress }
  | { state: 'failed'; problem: Problem }
  | { state: 'ready'; draft: Draft };

interface AiState {
  settings: AiSettings;
  /** The end of each saved key; null while the desktop app hasn't said. */
  keys: Partial<Record<ProviderId, string>> | null;
  request: AiRequest;
}

const SETTINGS_KEY = 'bitchord:ai-playlists';
const MODELS_KEY = 'bitchord:ai-models';
/** How far down the Replay's charts the listener's taste goes. */
const TASTE_LENGTH = 20;
const DAY_MS = 24 * 3_600_000;
/** Each try can cost a minute when a model hangs: past this the listener is better told. */
const MOST_TRIES = 6;

const DEFAULTS: AiSettings = {
  preferred: 'gemini',
  autoRetry: true,
  fastAnswers: true,
  useTaste: true,
  byMinutes: false,
  songs: 25,
  minutes: 60,
  models: {},
};

function read<T>(key: string): Partial<T> {
  try {
    return (JSON.parse(localStorage.getItem(key) ?? '{}') ?? {}) as Partial<T>;
  } catch {
    return {};
  }
}

function clean(saved: Partial<AiSettings>): AiSettings {
  const all = { ...DEFAULTS, ...saved };
  return {
    ...all,
    preferred: isProvider(all.preferred) ? all.preferred : 'gemini',
    songs: Math.min(MAX_SONGS, Math.max(1, Math.round(Number(all.songs)) || DEFAULTS.songs)),
    minutes: Math.min(MAX_MINUTES, Math.max(5, Math.round(Number(all.minutes)) || DEFAULTS.minutes)),
  };
}

export const useAi = create<AiState>()(() => ({ settings: clean(read(SETTINGS_KEY)), keys: null, request: { state: 'none' } }));

export function changeAi(change: Partial<AiSettings>): void {
  const settings = clean({ ...useAi.getState().settings, ...change });
  useAi.setState({ settings });
  localStorage.setItem(SETTINGS_KEY, JSON.stringify(settings));
}

export const sizeOf = (settings: AiSettings): Size => (settings.byMinutes ? { minutes: settings.minutes } : { songs: settings.songs });

export const connectedAis = (keys: AiState['keys']): ProviderId[] => PROVIDER_IDS.filter((id) => keys?.[id]);

/** The one asked first: the preferred one while it is connected. */
export function activeAi({ settings, keys }: Pick<AiState, 'settings' | 'keys'>): ProviderId | null {
  return keys?.[settings.preferred] ? settings.preferred : (connectedAis(keys)[0] ?? null);
}

// ── Keys, kept by the desktop app (desktop/src/ai.ts) ───────────────────

const client = new AiClient();

function hold(hints: Record<string, string | null> | null): void {
  useAi.setState({ keys: Object.fromEntries(Object.entries(hints ?? {}).filter(([id, end]) => isProvider(id) && end)) });
}

export async function loadAiKeys(): Promise<void> {
  hold((await desktop?.ai?.keys().catch(() => null)) ?? null);
}

/**
 * Keeps [key] if the service takes it. One that couldn't be checked, because the service was busy
 * or out of reach, is kept too; the reason comes back either way.
 */
export async function connectAi(provider: ProviderId, key: string): Promise<Problem | null> {
  let problem: Problem | null = null;
  try {
    keepModels(provider, await client.models(provider, key.trim()));
  } catch (error) {
    problem = error instanceof AiError ? error.problem : { kind: 'busy', detail: String(error) };
    if (problem.kind === 'invalid-key') return problem;
  }
  hold((await desktop?.ai?.setKey(provider, key.trim())) ?? null);
  if (!useAi.getState().keys?.[useAi.getState().settings.preferred]) changeAi({ preferred: provider });
  trackLog.i(`AIPlaylist: ${provider} connected${problem ? `, not checked: ${problem.kind}` : ''}`);
  return problem;
}

export async function disconnectAi(provider: ProviderId): Promise<void> {
  hold((await desktop?.ai?.setKey(provider, null)) ?? null);
}

// ── Models ──────────────────────────────────────────────────────────────

type ModelLists = Partial<Record<ProviderId, { at: number; ids: string[] }>>;

function keepModels(provider: ProviderId, ids: string[]): void {
  if (ids.length) localStorage.setItem(MODELS_KEY, JSON.stringify({ ...read<ModelLists>(MODELS_KEY), [provider]: { at: Date.now(), ids } }));
}

/** Reads again the lists of models older than a day, so that no request waits for one. */
export async function refreshModels(): Promise<void> {
  const lists = read<ModelLists>(MODELS_KEY) as ModelLists;
  for (const provider of connectedAis(useAi.getState().keys)) {
    if (Date.now() - (lists[provider]?.at ?? 0) < DAY_MS) continue;
    try {
      keepModels(provider, await client.models(provider, null));
    } catch (error) {
      trackLog.w(`AIPlaylist: ${provider}'s models not read: ${error instanceof Error ? error.message : String(error)}`);
    }
  }
}

/** The tries a request goes through: the first AI's models, best first, then the other AIs'. */
function plan(): Attempt[] {
  const state = useAi.getState();
  const first = activeAi(state);
  if (!first) return [];
  const lists = read<ModelLists>(MODELS_KEY) as ModelLists;
  return [first, ...connectedAis(state.keys).filter((id) => id !== first)]
    .flatMap((provider) => ladder(provider, state.settings.models[provider], lists[provider]?.ids ?? []).map((model) => ({ provider, model })))
    .slice(0, state.settings.autoRetry ? MOST_TRIES : 1);
}

// ── One request ─────────────────────────────────────────────────────────

let under: AbortController | null = null;

export async function createAiPlaylist(prompt: string): Promise<void> {
  if (under) return;
  const abort = (under = new AbortController());
  const { settings, keys } = useAi.getState();
  const tries = plan();
  const size = sizeOf(settings);
  const startedAt = Date.now();
  const show = (request: AiRequest) => {
    if (under === abort) useAi.setState({ request });
  };
  show({ state: 'taste', startedAt });
  trackLog.i(`AIPlaylist: request: ${JSON.stringify(size)}, taste ${settings.useTaste}, plan: ${tries.map(attemptLabel).join(' → ')}`);
  try {
    const taste = settings.useTaste ? await readTaste() : null;
    abort.signal.throwIfAborted();
    const made = await new PlaylistBuilder(find, client).build({
      prompt,
      size,
      taste,
      plan: tries,
      connected: new Set(connectedAis(keys)),
      fast: settings.fastAnswers,
      signal: abort.signal,
      onProgress: (progress) => show({ state: 'working', startedAt, progress }),
    });
    trackLog.i(`AIPlaylist: ${made.songs.length} songs from ${attemptLabel(made.attempt)} in ${Math.round((Date.now() - startedAt) / 1000)} s`);
    show({
      state: 'ready',
      draft: {
        title: made.answer.title || prompt.trim().slice(0, 60),
        description: made.answer.description,
        songs: made.songs,
        missed: made.missed,
        madeBy: made.attempt,
      },
    });
  } catch (error) {
    if (abort.signal.aborted) return;
    if (!(error instanceof AiError)) trackLog.e(`AIPlaylist: ${error instanceof Error ? (error.stack ?? error.message) : String(error)}`);
    show({ state: 'failed', problem: error instanceof AiError ? error.problem : { kind: 'busy', detail: '' } });
  } finally {
    if (under === abort) under = null;
  }
}

/** Stops the one being made, or puts away the one that was. */
export function clearAiPlaylist(): void {
  const abort = under;
  under = null;
  abort?.abort();
  useAi.setState({ request: { state: 'none' } });
}

export function changeDraft(change: (draft: Draft) => Partial<Draft>): void {
  const { request } = useAi.getState();
  if (request.state === 'ready') useAi.setState({ request: { state: 'ready', draft: { ...request.draft, ...change(request.draft) } } });
}

const lineOf = (track: Track) => [track.title, track.artists.map((artist) => artist.name).join(', ')].filter(Boolean).join(' — ');

/** From the Replay and the YouTube Music account: a nicety, never worth holding the request for. */
async function readTaste(): Promise<Taste | null> {
  const all = Promise.all([
    fetchLibrary('recent').then((page) => page.data.tracks, () => []),
    fetchPlaylist(LIKED_MUSIC_PLAYLIST).then(({ page }) => page.tracks, () => []),
    desktop?.listening?.summary('always', TASTE_LENGTH).catch(() => null) ?? null,
  ]);
  const read = await Promise.race([all, new Promise<null>((done) => setTimeout(done, 10_000, null))]);
  return read && tasteOf(...read);
}

export function tasteOf(recent: Track[], liked: Track[], replay: ReplaySummary | null = null): Taste {
  const plays = new Map<string, number>();
  for (const track of recent) for (const { name } of track.artists.slice(0, 1)) plays.set(name, (plays.get(name) ?? 0) + 1);
  const topArtists = (replay?.artists ?? []).slice(0, 15).map(({ title }) => title);
  return {
    topArtists,
    topGenres: (replay?.genres ?? []).slice(0, 8).map(({ title }) => title),
    topSongs: (replay?.songs ?? []).slice(0, TASTE_LENGTH).map(({ title, artist }) => [title, artist].filter(Boolean).join(' — ')),
    recentArtists: [...plays].sort((a, b) => b[1] - a[1]).slice(0, 15).map(([name]) => name).filter((name) => !topArtists.includes(name)),
    recentSongs: [...new Set(recent.map(lineOf))].slice(0, 20),
    likedSongs: liked.slice(0, 25).map(lineOf),
  };
}

/**
 * The YouTube Music song that is [track]. The first thing a search finds is taken only when it is
 * by the same artist: an AI can name a song that doesn't exist, and a gap is better than an
 * unrelated song.
 */
async function find(track: Suggestion): Promise<Track | null> {
  const wordings = queries(track);
  for (const query of wordings.length ? wordings : [`${track.title} ${track.artist}`.trim()]) {
    const songs = await searchSongs(query).catch(() => []);
    const match = best(songs.map((song) => ({ ...candidateOf(song), song })), track)?.song;
    if (match) return match;
    const first = songs[0];
    if (first && track.artist && sharesArtist(track.artist, first.artists.map((artist) => artist.name).join(', '))) return first;
  }
  return null;
}

import { AiError, keyOf, songsToAsk, songsWanted, tasteText, type Answer, type Size, type Suggestion, type Taste } from './models';

/** The words put to the AI, the iPhone app's own, and how its answer is read back. */
export const SYSTEM = `You are the music curator inside BitChord, a YouTube Music player. Build one playlist from the listener's request.

Rules:
- Suggest only real, released recordings that are likely to be on YouTube Music. Never invent a song or an artist.
- Give each song's title and its main artist exactly as credited, with nothing added: no "official video", years, album names or numbering.
- Follow every constraint in the request literally: genre, mood, era, language, tempo, and instrumentation (for example voices only, a cappella, instrumental, no drums).
- No song twice, and no more than three songs by one artist unless the request asks for an artist.
- Put the songs in an order that flows well as a playlist.
- When a listening profile is given, use it to choose within the request: favour what fits their taste and bring in artists they don't already play, unless the request asks for music they know. The request always wins over the profile.
- Write the playlist title (short) and the one-sentence description in the language of the request.
- Answer with one JSON object and nothing else, shaped exactly like {"title": "…", "description": "…", "tracks": [{"title": "…", "artist": "…"}]}.`;

/** Songs asked for at once: asked for 250, Gemini Flash-Lite named 20; asked for 60, it named 60. */
export const PER_ROUND = 60;
const MOST_LISTED = 150;

/** The first ask: the request, the size and, when allowed, the listening profile. */
export function firstAsk(prompt: string, size: Size, taste: Taste | null): string {
  const now = Math.min(songsToAsk(size), PER_ROUND);
  const later = now < songsToAsk(size) ? ' Start with these; more will be asked for in later rounds.' : '';
  const spare = "a few extra cover songs that can't be found";
  const ask =
    'songs' in size
      ? `Suggest ${now} songs (the playlist needs ${songsWanted(size)}; ${spare}).${later}`
      : `The playlist should last about ${size.minutes} minutes. Suggest ${now} songs (about ${songsWanted(size)} are needed; ${spare}).${later}`;
  return parts(prompt, ask, taste);
}

/** A later ask, after the AI stopped short: [more] songs that aren't [already] in. */
export function moreAsk(prompt: string, more: number, already: Suggestion[], taste: Taste | null): string {
  const listed = already.slice(-MOST_LISTED).map((one) => `${one.title} — ${one.artist}`).join('\n');
  return parts(
    prompt,
    `The playlist isn't full yet. Suggest exactly ${more} MORE different songs that fit the request.` +
      (listed && `\n\nAlready in the playlist (do not suggest any of these again):\n${listed}`),
    taste,
  );
}

function parts(prompt: string, ask: string, taste: Taste | null): string {
  const profile = taste && tasteText(taste);
  return [`Request: ${prompt.trim()}`, ask, profile && `The listener's profile, from their listening history:\n${profile}`].filter(Boolean).join('\n\n');
}

// ── Reading the answer ──────────────────────────────────────────────────

const QUOTED = String.raw`"((?:[^"\\]|\\.)*)"`;
export const trackPattern = () => new RegExp(String.raw`\{\s*"title"\s*:\s*${QUOTED}\s*,\s*"artist"\s*:\s*${QUOTED}\s*\}`, 'g');

export function unescape(raw: string): string {
  try {
    return JSON.parse(`"${raw}"`) as string;
  } catch {
    return raw;
  }
}

const text = (value: unknown): string => (typeof value === 'string' ? value : typeof value === 'number' ? String(value) : '');

/** The answer, though a code fence or a sentence stands around its JSON. */
export function readAnswer(written: string): Answer {
  let root: Record<string, unknown> = {};
  try {
    root = JSON.parse(written.slice(written.indexOf('{'), written.lastIndexOf('}') + 1)) as Record<string, unknown>;
  } catch {
    // Not one song: said below.
  }
  const rows = Array.isArray(root.tracks) ? (root.tracks as unknown[]) : [];
  const tracks = rows
    .filter((row): row is Record<string, unknown> => !!row && typeof row === 'object')
    .map((row) => ({ title: text(row.title), artist: text(row.artist) }));
  const answer = cleaned({ title: text(root.title), description: text(root.description), tracks });
  if (!answer) throw new AiError({ kind: 'unreadable' });
  return answer;
}

/** What an answer that broke off had written whole: null when that is not even one song. */
export function salvage(written: string): Answer | null {
  // Before the first song: "title" is also what each song calls its own.
  const head = written.split('"tracks"')[0]!;
  const field = (name: string) => unescape(new RegExp(`"${name}"\\s*:\\s*${QUOTED}`).exec(head)?.[1] ?? '');
  const tracks = [...written.matchAll(trackPattern())].map((m) => ({ title: unescape(m[1]!), artist: unescape(m[2]!) }));
  return cleaned({ title: field('title'), description: field('description'), tracks });
}

function cleaned({ title, description, tracks }: Answer): Answer | null {
  const kept = new Map<string, Suggestion>();
  for (const one of tracks) {
    const track = { title: one.title.trim(), artist: one.artist.trim() };
    if (track.title && !kept.has(keyOf(track))) kept.set(keyOf(track), track);
  }
  return kept.size ? { title: title.trim(), description: description.trim(), tracks: [...kept.values()] } : null;
}

import { desktop } from '@/desktop';
import { trackLog } from '@/playback/trackLog';
import { AiError, attemptLabel, geminiVersion, shortName, type Answer, type Attempt, type ProviderId, type Suggestion } from './models';
import { readAnswer, salvage, SYSTEM, trackPattern, unescape } from './prompt';

/** The longest silence: Gemini sends nothing at all until it has finished thinking. */
const stallSeconds = (fast: boolean) => (fast ? 60 : 120);
/** The whole answer, however steadily it trickles. */
const ANSWER_SECONDS = 300;
/** An answer that has started names a song every second or two. */
const SONGLESS_SECONDS = 75;

/** What to do with an answer as it is written. */
export interface AnswerListener {
  onNamed?(songs: number): void;
  onTrack(track: Suggestion): void;
  /** Enough songs were found: the rest of the answer isn't waited for. */
  hasEnough(): boolean;
}

// ── The way there (desktop/src/ai.ts) ───────────────────────────────────

/** An answer under way: its status, then its text in pieces. */
export interface Exchange {
  status: number;
  /** The next piece, null at the end. Throws when it broke off, or nothing came for [silence] seconds. */
  next(silence: number): Promise<string | null>;
  close(): void;
}

export type Transport = (provider: ProviderId, path: string, body: string | null, key: string | null, silence: number) => Promise<Exchange>;

const inbox = new Map<string, (text: string | null, failed: boolean) => void>();
let listening = false;
let nextId = 0;

function within<T>(seconds: number, promise: Promise<T>): Promise<T> {
  let timer: ReturnType<typeof setTimeout> | undefined;
  const late = new Promise<never>((_, fail) => {
    timer = setTimeout(() => fail(new AiError({ kind: 'slow', seconds })), seconds * 1000);
  });
  return Promise.race([promise, late]).finally(() => clearTimeout(timer));
}

const overTheBridge: Transport = async (provider, path, body, key, silence) => {
  const ai = desktop?.ai;
  if (!ai) throw new AiError({ kind: 'offline' });
  if (!listening) {
    listening = true;
    ai.onPiece((id, text, failed) => inbox.get(id)?.(text, failed));
  }
  const id = `ai-${Date.now()}-${nextId++}`;
  const pieces: (string | null)[] = [];
  let broken = false;
  let wake: (() => void) | null = null;
  inbox.set(id, (text, failed) => {
    broken ||= failed;
    pieces.push(text);
    wake?.();
  });
  const close = () => {
    inbox.delete(id);
    ai.close(id);
    // Whoever still waits for a piece is told there are no more.
    broken = true;
    pieces.push(null);
    wake?.();
  };
  try {
    const answer = await within(silence, ai.open(id, provider, path, body, key));
    if (!answer?.status) throw new AiError({ kind: 'offline' });
    return {
      status: answer.status,
      async next(seconds) {
        if (!pieces.length) await within(seconds, new Promise<void>((done) => (wake = done)));
        wake = null;
        const piece = pieces.shift()!;
        if (piece === null && broken) throw new AiError({ kind: 'busy', detail: '' });
        return piece;
      },
      close,
    };
  } catch (error) {
    close();
    throw error;
  }
};

async function readAll(exchange: Exchange): Promise<string> {
  let all = '';
  for (let piece = await exchange.next(30); piece !== null; piece = await exchange.next(30)) all += piece;
  return all;
}

// ── What is asked ───────────────────────────────────────────────────────

const text = { type: 'STRING' };
const shape = (properties: Record<string, unknown>) => ({
  type: 'OBJECT',
  properties,
  required: Object.keys(properties),
  propertyOrdering: Object.keys(properties),
});
const GEMINI_SCHEMA = shape({ title: text, description: text, tracks: { type: 'ARRAY', items: shape({ title: text, artist: text }) } });

export function requestFor({ provider, model }: Attempt, ask: string, fast: boolean): { path: string; body: string } {
  if (provider === 'gemini') {
    const name = model.replace(/^models\//, '');
    const version = geminiVersion(name);
    // A level from Gemini 3 on, where `-latest` points; a budget on 2.5; nothing before.
    const thinkingConfig =
      fast && (version >= 3 || name.endsWith('-latest')) ? { thinkingLevel: 'low' } : fast && version >= 2.5 ? { thinkingBudget: 512 } : null;
    return {
      path: `models/${name}:streamGenerateContent?alt=sse`,
      body: JSON.stringify({
        systemInstruction: { parts: [{ text: SYSTEM }] },
        contents: [{ role: 'user', parts: [{ text: ask }] }],
        generationConfig: { responseMimeType: 'application/json', responseSchema: GEMINI_SCHEMA, ...(thinkingConfig && { thinkingConfig }) },
      }),
    };
  }
  const thinks = /gpt-oss|qwen3/i.test(model);
  return {
    path: 'chat/completions',
    body: JSON.stringify({
      model,
      messages: [
        { role: 'system', content: SYSTEM },
        { role: 'user', content: ask },
      ],
      // JSON mode and not a schema, which not every free model takes: the prompt spells it out.
      response_format: { type: 'json_object' },
      // Groq's small models refuse a request for more; a round of 60 songs is about 2,000.
      max_tokens: thinks ? 16_000 : 4_096,
      stream: true,
      ...(fast && thinks && { reasoning_effort: 'low' }),
    }),
  };
}

type Json = Record<string, unknown>;
const object = (value: unknown): Json | null => (value && typeof value === 'object' && !Array.isArray(value) ? (value as Json) : null);
const first = (value: unknown): Json | null => (Array.isArray(value) ? object(value[0]) : null);
const string = (value: unknown): string => (typeof value === 'string' ? value : '');
function parse(json: string): Json | null {
  try {
    return object(JSON.parse(json));
  } catch {
    return null;
  }
}

/** A refused request as something to act on: a bad key, a limit, a busy service. */
export function refusal(provider: ProviderId, status: number, body: string): AiError {
  const root = parse(body) ?? parse(body.trim().replace(/^\[|\]$/g, ''));
  const detail = string(object(root?.error)?.message) || `HTTP ${status}`;
  // A 403 can also be a model this key may not use, which another gets past.
  const aboutKey =
    status === 401 || (status === 403 && !/model/i.test(detail)) || (status === 400 && provider === 'gemini' && /api key/i.test(detail));
  if (aboutKey) return new AiError({ kind: 'invalid-key', provider, detail });
  if (status === 429) return new AiError({ kind: 'limit', detail });
  if (status >= 500) return new AiError({ kind: 'busy', detail });
  return new AiError({ kind: 'http', status, detail });
}

// ── The answer, as it is written ────────────────────────────────────────

const REFUSALS = new Set(['content_filter', 'SAFETY', 'PROHIBITED_CONTENT', 'BLOCKLIST', 'SPII']);

/** Reads an answer that arrives as server-sent events, a line at a time. */
export class AnswerReader {
  text = '';
  songsNamed = 0;
  done = false;
  private rest = '';
  private counted = 0;
  private taken = 0;
  private stopped = '';
  private refused = false;

  constructor(private readonly provider: ProviderId) {}

  /** A piece of the stream, wherever it was cut. */
  consume(piece: string): void {
    const lines = (this.rest + piece).split(/\r?\n/);
    this.rest = lines.pop()!;
    for (const line of lines) this.line(line);
  }

  /** The stream is over: its last line may have come without an end. */
  finish(): void {
    this.line(this.rest);
    this.rest = '';
  }

  private line(line: string): void {
    if (!line.startsWith('data:')) return;
    const data = line.slice(5).trim();
    if (data === '[DONE]') {
      this.done = true;
      return;
    }
    const event = parse(data);
    if (!event) return;
    const error = object(event.error);
    if (error) throw this.midway(string(error.type) || string(error.status), string(error.message));
    if (this.provider === 'gemini') {
      if (object(event.promptFeedback)?.blockReason) this.refused = true;
      const candidate = first(event.candidates);
      const parts = object(candidate?.content)?.parts;
      for (const part of Array.isArray(parts) ? (parts as unknown[]).map(object) : []) {
        // Those marked `thought` are its reasoning, not its answer.
        if (part && part.thought !== true) this.append(string(part.text));
      }
      this.stopped = string(candidate?.finishReason) || this.stopped;
    } else {
      const choice = first(event.choices);
      const delta = object(choice?.delta);
      this.append(string(delta?.content));
      if (string(delta?.refusal)) this.refused = true;
      this.stopped = string(choice?.finish_reason) || this.stopped;
    }
  }

  private midway(kind: string, message: string): AiError {
    if (/^(rate_limit_error|RESOURCE_EXHAUSTED|rate_limit_exceeded)$/.test(kind)) return new AiError({ kind: 'limit', detail: message });
    if (/^(authentication_error|permission_error|UNAUTHENTICATED|PERMISSION_DENIED)$/.test(kind)) {
      return new AiError({ kind: 'invalid-key', provider: this.provider, detail: message });
    }
    return new AiError({ kind: 'busy', detail: message });
  }

  private append(piece: string): void {
    this.text += piece;
    for (let at = this.text.indexOf('"artist"', this.counted); at >= 0; at = this.text.indexOf('"artist"', this.counted)) {
      this.songsNamed++;
      this.counted = at + 8;
    }
  }

  /** The songs written whole since the last call. */
  newTracks(): Suggestion[] {
    const pattern = trackPattern();
    pattern.lastIndex = this.taken;
    const found: Suggestion[] = [];
    for (let m = pattern.exec(this.text); m; m = pattern.exec(this.text)) {
      this.taken = pattern.lastIndex;
      found.push({ title: unescape(m[1]!), artist: unescape(m[2]!) });
    }
    return found;
  }

  answer(): string {
    if (this.refused || REFUSALS.has(this.stopped)) throw new AiError({ kind: 'refused' });
    if (this.stopped === 'length' || this.stopped === 'MAX_TOKENS') throw new AiError({ kind: 'truncated' });
    if (!this.text) throw new AiError({ kind: 'unreadable' });
    return this.text;
  }
}

/** Talks to the chosen AI with the listener's key: straight from this computer to the service. */
export class AiClient {
  constructor(private readonly send: Transport = overTheBridge) {}

  /**
   * The AI's playlist. Read as it is written, so a song is looked up while the next is being
   * chosen, and an answer that takes minutes is never cut off while it still arrives. One that
   * breaks off keeps the songs it had named, when they are enough to be worth having.
   *
   * [fast] asks for little thinking: choosing songs needs none, and it is most of the wait.
   */
  async draft(attempt: Attempt, ask: string, wanted: number, fast: boolean, listener: AnswerListener, signal: AbortSignal): Promise<Answer> {
    const name = shortName(attempt.provider);
    const started = performance.now();
    const ms = () => Math.round(performance.now() - started);
    const silence = stallSeconds(fast);
    const reader = new AnswerReader(attempt.provider);
    let exchange: Exchange | null = null;
    const abort = () => exchange?.close();
    signal.addEventListener('abort', abort);
    trackLog.i(`AIPlaylist: asking ${attemptLabel(attempt)} for ${wanted} songs${fast ? ', quick thinking' : ''}`);
    try {
      const { path, body } = requestFor(attempt, ask, fast);
      exchange = await this.send(attempt.provider, path, body, null, silence);
      signal.throwIfAborted();
      if (exchange.status !== 200) throw refusal(attempt.provider, exchange.status, await readAll(exchange));
      trackLog.i(`AIPlaylist: ${name} started answering after ${ms()} ms`);
      let named = 0;
      let lastSong = performance.now();
      while (!reader.done) {
        const piece = await exchange.next(silence);
        signal.throwIfAborted();
        if (piece === null) reader.finish();
        else reader.consume(piece);
        if (reader.songsNamed !== named) {
          named = reader.songsNamed;
          lastSong = performance.now();
          listener.onNamed?.(named);
          reader.newTracks().forEach((track) => listener.onTrack(track));
          const enough = listener.hasEnough() ? salvage(reader.text) : null;
          if (enough) {
            trackLog.i(`AIPlaylist: ${name} had named enough songs after ${named} in ${ms()} ms`);
            return enough;
          }
        }
        if (piece === null) break;
        // A connection kept alive by comments never goes silent by itself.
        if (performance.now() - lastSong > SONGLESS_SECONDS * 1000) throw new AiError({ kind: 'slow', seconds: SONGLESS_SECONDS });
        if (ms() > ANSWER_SECONDS * 1000) throw new AiError({ kind: 'slow', seconds: ANSWER_SECONDS });
      }
      const answer = readAnswer(reader.answer());
      trackLog.i(`AIPlaylist: ${name} answered ${reader.songsNamed} songs in ${ms()} ms`);
      return answer;
    } catch (error) {
      signal.throwIfAborted();
      const failure = error instanceof AiError ? error : new AiError({ kind: 'busy', detail: String(error) });
      const saved = failure.problem.kind === 'refused' ? null : salvage(reader.text);
      trackLog.w(`AIPlaylist: ${name} failed after ${reader.songsNamed} songs in ${ms()} ms (${failure.message}); ${saved?.tracks.length ?? 0} usable`);
      if (!saved || saved.tracks.length < Math.max(5, Math.floor(wanted / 3))) throw failure;
      return saved;
    } finally {
      signal.removeEventListener('abort', abort);
      exchange?.close();
    }
  }

  /** The models a key can use, which also proves that it works. Costs nothing. */
  async models(provider: ProviderId, key: string | null): Promise<string[]> {
    const exchange = await this.send(provider, provider === 'gemini' ? 'models?pageSize=200' : 'models', null, key, 30);
    try {
      const body = await readAll(exchange);
      if (exchange.status !== 200) throw refusal(provider, exchange.status, body);
      const root = parse(body);
      const rows = (list: unknown) => (Array.isArray(list) ? (list as unknown[]).map(object).filter((row): row is Json => row !== null) : []);
      if (provider !== 'gemini') {
        const ids = rows(root?.data).map((row) => string(row.id)).filter(Boolean);
        // OpenRouter's others spend credit.
        return provider === 'openrouter' ? ids.filter((id) => id.endsWith(':free') || id === 'openrouter/free') : ids;
      }
      return rows(root?.models)
        .filter((row) => Array.isArray(row.supportedGenerationMethods) && (row.supportedGenerationMethods as unknown[]).includes('generateContent'))
        .map((row) => string(row.name).replace(/^models\//, ''))
        .filter((id) => id.includes('gemini'));
    } finally {
      exchange.close();
    }
  }
}

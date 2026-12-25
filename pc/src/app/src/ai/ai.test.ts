// @vitest-environment happy-dom
import { describe, expect, it, vi } from 'vitest';
import type { Track } from '@/data/music/types';
import { MatchQueue, PlaylistBuilder, waitHintMs, type Match, type Progress } from './builder';
import { AiClient, AnswerReader, refusal, requestFor, type Transport } from './client';
import { AiError, fit, ladder, nextAfter, rank, songsToAsk, stillNeeded, type Attempt, type Size } from './models';
import { firstAsk, readAnswer, salvage } from './prompt';

const song = (n: number, durationSec = 200): Track => ({
  videoId: `v${n}`,
  title: `Song ${n}`,
  artists: [{ name: `Artist ${n}`, id: null }],
  album: null,
  durationSec,
  explicit: false,
  thumbnail: null,
  index: null,
  plays: null,
});
const names = (from: number, to: number) => Array.from({ length: to - from + 1 }, (_, i) => ({ title: `Song ${from + i}`, artist: `Artist ${from + i}` }));
const answer = (from: number, to: number) => JSON.stringify({ title: 'Mix', description: 'A line', tracks: names(from, to) });
const chat = (text: string, end = 'stop') =>
  [...text.match(/[^]{1,40}/g)!].map((piece) => `data: ${JSON.stringify({ choices: [{ delta: { content: piece } }] })}\n\n`).join('') +
  `data: ${JSON.stringify({ choices: [{ delta: {}, finish_reason: end }] })}\n\ndata: [DONE]\n\n`;

/** A service that gives the listed replies, one for each request, cut in odd places. */
function service(...replies: [status: number, body: string][]) {
  const asked: { provider: string; path: string; body: string | null }[] = [];
  const send: Transport = async (provider, path, body) => {
    asked.push({ provider, path, body });
    const [status, text] = replies[Math.min(asked.length, replies.length) - 1]!;
    const pieces: (string | null)[] = [...text.match(/[^]{1,97}/g) ?? [], null];
    return { status, next: async () => pieces.shift() ?? null, close: () => {} };
  };
  return { asked, client: new AiClient(send) };
}

const everything: Match = async ({ title }) => song(Number(title.split(' ')[1]));
const groq: Attempt = { provider: 'groq', model: 'openai/gpt-oss-120b' };
const gemini: Attempt = { provider: 'gemini', model: 'gemini-flash-latest' };

function build(client: AiClient, size: Size, plan = [groq], match = everything) {
  const seen: Progress[] = [];
  const outcome = new PlaylistBuilder(match, client).build({
    prompt: 'jazz',
    size,
    taste: null,
    plan,
    connected: new Set(['groq', 'gemini']),
    fast: true,
    signal: new AbortController().signal,
    onProgress: (progress) => seen.push(progress),
  });
  return { outcome, seen };
}

describe('size', () => {
  it('asks for a few more than it needs', () => {
    expect(songsToAsk({ songs: 25 })).toBe(31);
    expect(songsToAsk({ minutes: 60 })).toBe(22);
  });
  it('fills a time without running past it', () => {
    const songs = [song(1, 200), song(2, 900), song(3, 200), song(4, 210), song(5, 200)];
    expect(fit({ minutes: 10 }, songs).map((s) => s.videoId)).toEqual(['v1', 'v3', 'v4']);
    expect(stillNeeded({ minutes: 10 }, [song(1, 200)])).toBe(2);
  });
});

describe('models', () => {
  it('takes one of each tier, the newest first, and nothing that costs', () => {
    expect(rank('gemini', ['gemini-2.5-flash', 'gemini-3-pro', 'gemini-flash-latest', 'gemini-3.1-flash-lite', 'gemini-2.5-flash-lite', 'gemini-3-flash-image'])).toEqual([
      'gemini-flash-latest',
      'gemini-3.1-flash-lite',
    ]);
    expect(rank('openrouter', ['openai/gpt-5', 'deepseek/deepseek-v4:free', 'openrouter/free'])).toEqual(['deepseek/deepseek-v4:free', 'openrouter/free']);
  });
  it('puts the listener’s own pick first', () => {
    expect(ladder('gemini', 'gemini-3-pro', [])).toEqual(['gemini-3-pro', 'gemini-flash-latest', 'gemini-flash-lite-latest']);
  });
});

describe('answers', () => {
  it('reads one inside a fence', () => {
    expect(readAnswer('Here:\n```json\n' + answer(1, 2) + '\n```').tracks).toHaveLength(2);
    expect(() => readAnswer('sorry')).toThrow(AiError);
  });
  it('keeps what a broken one had written whole', () => {
    expect(salvage(answer(1, 9).slice(0, -20))).toMatchObject({ title: 'Mix', tracks: names(1, 8) });
  });
  it('hands songs over while they are written, thoughts left out', () => {
    const reader = new AnswerReader('gemini');
    const event = (parts: unknown[]) => `data: ${JSON.stringify({ candidates: [{ content: { parts } }] })}\r\n\r\n`;
    reader.consume(event([{ text: '{"tracks":[{"title":"x","artist":"y"}]', thought: true }, { text: '{"title":"T","tracks":[{"title":"A \\"live\\"","artist":"B"},{"ti' }]).slice(0, 30));
    expect(reader.newTracks()).toEqual([]);
    reader.consume(event([{ text: '{"tracks":[{"title":"x","artist":"y"}]', thought: true }, { text: '{"title":"T","tracks":[{"title":"A \\"live\\"","artist":"B"},{"ti' }]).slice(30));
    expect(reader.newTracks()).toEqual([{ title: 'A "live"', artist: 'B' }]);
    expect(reader.newTracks()).toEqual([]);
    expect(reader.songsNamed).toBe(1);
  });
  it('asks each service in its own way, with quick thinking only where it is understood', () => {
    expect(requestFor(gemini, 'x', true)).toMatchObject({ path: 'models/gemini-flash-latest:streamGenerateContent?alt=sse' });
    expect(requestFor(gemini, 'x', true).body).toContain('"thinkingLevel":"low"');
    expect(requestFor(groq, 'x', true).body).toContain('"reasoning_effort":"low"');
    expect(requestFor({ provider: 'groq', model: 'llama-3.3-70b-versatile' }, 'x', true).body).not.toContain('reasoning_effort');
    expect(firstAsk('jazz', { songs: 100 }, null)).toContain('Suggest 60 songs (the playlist needs 100;');
  });
});

describe('failures', () => {
  it('tells a bad key from a limit and a busy service', () => {
    const body = (message: string) => JSON.stringify({ error: { message } });
    expect(refusal('gemini', 400, body('API key not valid')).problem.kind).toBe('invalid-key');
    expect(refusal('groq', 403, body('model not allowed')).problem.kind).toBe('http');
    expect(refusal('groq', 429, body('slow down')).problem.kind).toBe('limit');
    expect(refusal('groq', 503, 'x').problem.kind).toBe('busy');
  });
  it('leaves an AI whose credit is gone, but not Gemini, which counts by model', () => {
    const limit = { kind: 'limit', detail: 'check your billing details' } as const;
    expect(nextAfter(limit, 'groq')).toBe('provider');
    expect(nextAfter(limit, 'gemini')).toBe('model');
  });
  it('reads how long a limit lasts', () => {
    expect(waitHintMs('Please try again in 7.48s.')).toBe(7480);
    expect(waitHintMs('retry in 1m2.5s')).toBe(62_500);
    expect(waitHintMs('later')).toBeNull();
  });
});

describe('the builder', () => {
  it('makes a playlist and stops looking once it is full', async () => {
    const { client, asked } = service([200, chat(answer(1, 20))]);
    const match = vi.fn(everything);
    const { outcome, seen } = build(client, { songs: 5 }, [groq], match);
    const made = await outcome;
    expect(made.songs.map((s) => s.videoId)).toEqual(['v1', 'v2', 'v3', 'v4', 'v5']);
    expect(match.mock.calls.length).toBeLessThan(20);
    expect(asked).toHaveLength(1);
    expect(seen[0]).toMatchObject({ number: 1, planned: 1, wanted: 5 });
  });
  it('asks again for what is missing', async () => {
    const { client, asked } = service([200, chat(answer(1, 4))], [200, chat(answer(5, 12))]);
    expect((await build(client, { songs: 10 }).outcome).songs).toHaveLength(10);
    expect(asked[1]!.body).toContain('Song 4 — Artist 4');
  });
  it('goes on to the next AI, and tells which one failed', async () => {
    const { client, asked } = service([401, '{"error":{"message":"bad key"}}'], [200, `data: ${JSON.stringify({ candidates: [{ content: { parts: [{ text: answer(1, 9) }] }, finishReason: 'STOP' }] })}\n\n`]);
    const { outcome, seen } = build(client, { songs: 5 }, [groq, { ...groq, model: 'other' }, gemini]);
    expect((await outcome).attempt).toEqual(gemini);
    expect(asked.map((one) => one.provider)).toEqual(['groq', 'gemini']);
    expect(seen.at(-1)!.failures[0]!.problem.kind).toBe('invalid-key');
  });
  it('drops quick thinking for a model that does not take it', async () => {
    const { client, asked } = service([400, '{"error":{"message":"unknown field"}}'], [200, chat(answer(1, 9))]);
    await build(client, { songs: 5 }).outcome;
    expect(asked[0]!.body).toContain('reasoning_effort');
    expect(asked[1]!.body).not.toContain('reasoning_effort');
  });
  it('says so when no song exists', async () => {
    const { client } = service([200, chat(answer(1, 9))]);
    await expect(build(client, { songs: 5 }, [groq], async () => null).outcome).rejects.toMatchObject({ problem: { kind: 'nothing-found' } });
  });
});

it('a queue that is closed lets go of whoever waits', async () => {
  const queue = new MatchQueue({ songs: 5 }, () => new Promise(() => {}), () => {});
  queue.add({ title: 'a', artist: 'b' });
  const settled = queue.settle();
  queue.close();
  await settled;
});

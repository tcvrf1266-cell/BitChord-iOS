// @vitest-environment happy-dom
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { accountGroup, accountTurns } from './turns';

const call = vi.fn();
vi.mock('@/extension/bridge', () => ({ getBridge: () => ({ call }) }));

import { AddonClient, AddonUnavailable, accountUsage, REST_BASE_MS, REST_CAP_MS } from './client';
import { withinBudget } from '@/playback/quality';

const slot = (id: string, baseUrl: string, resting = false) => ({ id, baseUrl, resting });
const ids = (slots: { id: string }[]) => slots.map((s) => s.id);

describe('accounts on one addon server take turns', () => {
  it('knows an account by its server and the depth of its path', () => {
    const group = accountGroup('https://addon.example/key1');
    expect(accountGroup('https://ADDON.example/key2/manifest.json')).toBe(group);
    expect(accountGroup('https://other.example/key1')).not.toBe(group);
    expect(accountGroup('https://addon.example/a/key1')).not.toBe(group);
    expect(accountGroup('not an address')).toBeNull();
  });

  it('asks the first that is not resting, and an address listed twice once', () => {
    const a = slot('a', 'https://addon.example/key1');
    const b = slot('b', 'https://addon.example/key2');
    const other = slot('other', 'https://other.example/key');
    expect(ids(accountTurns([a, b, other]))).toEqual(['a', 'other']);
    expect(ids(accountTurns([{ ...a, resting: true }, b, other]))).toEqual(['b', 'other']);
    expect(ids(accountTurns([{ ...a, resting: true }, { ...b, resting: true }]))).toEqual(['a']);
    expect(ids(accountTurns([{ ...a, atLimit: true }, b]))).toEqual(['b']);
    expect(ids(accountTurns([{ ...a, atLimit: true }, { ...b, resting: true, atLimit: true }]))).toEqual(['a']);
    expect(ids(accountTurns([a, slot('twin', 'https://addon.example/key1/')]))).toEqual(['a']);
  });
});

describe('an addon that refuses', () => {
  const manifest = JSON.stringify({
    id: 'test',
    name: 'Test',
    resources: ['search', 'stream'],
    settings: [{ key: 'quality', type: 'select', default: 'lossless', options: [{ value: 'lossless' }, { value: 'high' }] }],
  });
  let answer: { status: number; headers: Record<string, string>; body: string };
  const asked: string[] = [];

  beforeEach(() => {
    vi.useFakeTimers();
    asked.length = 0;
    answer = { status: 200, headers: {}, body: '{"tracks":[]}' };
    call.mockImplementation((_name: string, { url }: { url: string }) => {
      if (url.includes('manifest.json')) return Promise.resolve({ status: 200, headers: {}, body: manifest });
      asked.push(url);
      return Promise.resolve(answer);
    });
  });
  afterEach(() => vi.useRealTimers());

  it('says so when several of its last files were refused, and apart when none opened', () => {
    const client = new AddonClient('https://addon.example/key');
    for (const id of ['1', '2', '2']) client.noteFile(id, false);
    expect(client.activity().files).toBe('fine');
    client.noteFile('3', false);
    expect(client.activity().files).toBe('allRefused');
    client.noteFile('4', true);
    expect(client.activity().files).toBe('someRefused');
    // Ten files on, the refused ones are too old to count.
    for (let id = 5; id < 14; id++) client.noteFile(`${id}`, true);
    expect(client.activity().files).toBe('fine');
  });

  it('rests after a long refusal, without being contacted, and no longer than the cap', async () => {
    const client = new AddonClient('https://addon.example/key');
    answer = { status: 429, headers: { 'retry-after': '86400' }, body: '' };
    await expect(client.search('a')).rejects.toBeInstanceOf(AddonUnavailable);
    expect(client.isResting).toBe(true);
    const before = asked.length;
    await expect(client.search('b')).rejects.toBeInstanceOf(AddonUnavailable);
    expect(asked.length).toBe(before);
    vi.advanceTimersByTime(REST_CAP_MS + 1);
    expect(client.isResting).toBe(false);
  });

  it('counts as at its limit until the hour it stated, whatever the manifest says', async () => {
    const client = new AddonClient('https://addon.example/key');
    answer = { status: 429, headers: { 'retry-after': '3600' }, body: '{"error":"Daily quota reached for key"}' };
    await expect(client.search('a')).rejects.toBeInstanceOf(AddonUnavailable);
    await client.manifest();
    expect(client.activity().limitEnds).toBe(Date.now() + 3_600_000);
    vi.advanceTimersByTime(REST_CAP_MS + 1);
    expect(client.isResting).toBe(false);
    expect(client.isAtLimit).toBe(true);
    vi.advanceTimersByTime(3_600_000);
    expect(client.isAtLimit).toBe(false);
    expect(client.activity().atLimit).toBe(false);
  });

  it('asks what is left of the day at most once a minute, and not an addon that keeps no count', async () => {
    const client = new AddonClient('https://addon.example/key');
    answer = { status: 200, headers: {}, body: '{"remainingToday":61.75,"dailyLimit":100,"tier":"free"}' };
    await client.refreshAllowance();
    await client.refreshAllowance();
    expect(asked).toEqual(['https://addon.example/key/usage']);
    expect(client.activity()).toMatchObject({ atLimit: false, allowance: { remainingToday: 61.75, dailyLimit: 100 } });
    vi.advanceTimersByTime(61_000);
    answer.body = '{"remainingToday":0,"dailyLimit":100}';
    await client.refreshAllowance();
    expect(client.activity().atLimit).toBe(true);
    vi.advanceTimersByTime(2 * 86_400_000);
    expect(client.activity().allowance).toBeNull();
    answer = { status: 404, headers: {}, body: '' };
    await client.refreshAllowance();
    vi.advanceTimersByTime(61_000);
    await client.refreshAllowance();
    expect(asked).toHaveLength(3);
  });

  it('reads the day from the headers of an answer, and only from a server that counts days', async () => {
    const client = new AddonClient('https://addon.example/addon/key');
    const counted = { 'x-ratelimit-limit': '100', 'x-ratelimit-remaining': '87.75' };
    answer = { status: 200, headers: counted, body: '{"tracks":[]}' };
    await client.search('a');
    expect(client.activity().allowance).toBeNull();
    answer.headers = { ...counted, 'x-ratelimit-cost': '0.25' };
    await client.search('b');
    expect(client.activity().allowance).toEqual({ remainingToday: 87.75, dailyLimit: 100 });
    answer = { status: 404, headers: { ...counted, 'x-ratelimit-remaining': '0', 'x-ratelimit-stream': 'unlimited' }, body: '' };
    await expect(client.search('c')).rejects.toThrow();
    expect(client.activity().atLimit).toBe(true);
  });

  it('asks the account itself when the addon has no count of its own, with the key in a header', async () => {
    const sent: { url: string; headers?: Record<string, string> }[] = [];
    call.mockImplementation((_name: string, params: { url: string; headers?: Record<string, string> }) => {
      sent.push(params);
      return Promise.resolve(
        params.url.endsWith('/user/usage')
          ? { status: 200, headers: {}, body: '{"usageToday":12.5,"dailyLimit":100}' }
          : { status: 404, headers: {}, body: '' },
      );
    });
    const client = new AddonClient('https://addon.example/addon/muzo_1');
    await client.refreshAllowance();
    expect(sent.map((s) => s.url)).toEqual(['https://addon.example/addon/muzo_1/usage', 'https://addon.example/api/v1/user/usage']);
    expect(sent[1]?.headers).toEqual({ 'X-API-Key': 'muzo_1' });
    expect(client.activity().allowance).toEqual({ remainingToday: 87.5, dailyLimit: 100 });
    // An answer's own headers are newer than the account's page.
    call.mockResolvedValue({ status: 200, headers: { 'x-ratelimit-cost': '1', 'x-ratelimit-limit': '100', 'x-ratelimit-remaining': '86.5' }, body: '{"tracks":[]}' });
    await client.search('a');
    vi.advanceTimersByTime(61_000);
    call.mockResolvedValue({ status: 200, headers: {}, body: '{"remainingToday":87.5,"dailyLimit":100}' });
    await client.refreshAllowance();
    expect(client.activity().allowance?.remainingToday).toBe(86.5);
    expect(accountUsage('http://addon.example/addon/key1')).toBeNull();
    expect(accountUsage('https://addon.example/key1')).toBeNull();
  });

  it('rests once its server is down twice running', async () => {
    const client = new AddonClient('https://addon.example/key');
    answer = { status: 523, headers: {}, body: '' };
    await expect(client.search('a')).rejects.toThrow();
    expect(client.isResting).toBe(false);
    await expect(client.search('b')).rejects.toThrow();
    expect(client.isResting).toBe(true);
    vi.advanceTimersByTime(REST_BASE_MS + 1);
    expect(client.isResting).toBe(false);
  });

  it('asks for the compressed copy on High and for the pick on Lossless', async () => {
    const client = new AddonClient('https://addon.example/key', 'lossless');
    await client.search('song', '', '', 'HIGH');
    await client.search('song', '', '', 'LOSSLESS');
    expect(asked[0]).toContain('quality=high');
    expect(asked[1]).toContain('quality=lossless');
  });

  it('passes over a FLAC on High', () => {
    const format = (codec: string) => ({ codec, kbps: null, sampleRateHz: null, bitDepth: null });
    expect(withinBudget(format('flac'), 'HIGH')).toBe(false);
    expect(withinBudget(format('aac'), 'HIGH')).toBe(true);
    expect(withinBudget(format('flac'), 'LOSSLESS')).toBe(true);
  });
});

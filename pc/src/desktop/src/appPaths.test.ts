import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { afterEach, beforeEach, expect, it, vi } from 'vitest';

vi.mock('electron', () => ({ app: { getPath: () => tmpdir() } }));

import { readKeptJson, writeFileAtomic } from './appPaths';
import { FileStorage } from './storage';

let dir = '';
beforeEach(() => {
  dir = mkdtempSync(join(tmpdir(), 'bitchord-kept-'));
  vi.spyOn(console, 'error').mockImplementation(() => {});
});
afterEach(() => {
  rmSync(dir, { recursive: true, force: true });
  vi.restoreAllMocks();
});

it('reads back what it wrote, and says when there is nothing', () => {
  const file = join(dir, 'a.json');
  expect(readKeptJson(file)).toBeNull();
  writeFileAtomic(file, '{"a":1}', 0o600);
  expect(readKeptJson(file)).toEqual({ a: 1 });
  expect(console.error).not.toHaveBeenCalled();
});

it('keeps a copy of a file it cannot understand', () => {
  const file = join(dir, 'a.json');
  writeFileSync(file, '{"keys": "half');
  expect(readKeptJson(file)).toBeNull();
  expect(readFileSync(`${file}.bad`, 'utf8')).toBe('{"keys": "half');
});

it('writes nothing at quitting when nothing changed', async () => {
  const file = join(dir, 'a.json');
  const storage = new FileStorage(file);
  storage.flush();
  expect(existsSync(file)).toBe(false);
  await storage.set({ a: 1 });
  storage.flush();
  expect(readKeptJson(file)).toEqual({ a: 1 });
});

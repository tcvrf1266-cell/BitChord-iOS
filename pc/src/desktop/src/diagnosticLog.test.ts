import { mkdtempSync, readFileSync, rmSync, writeFileSync, existsSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { afterEach, beforeEach, expect, test } from 'vitest';
import { DiagnosticLog, scrub } from './diagnosticLog';

let folder: string;
beforeEach(() => {
  folder = mkdtempSync(join(tmpdir(), 'bitchord-log-'));
});
afterEach(() => rmSync(folder, { recursive: true, force: true }));

const AT = new Date(2026, 10, 1, 14, 3, 22, 123);
const read = (name = 'bitchord.log') => readFileSync(join(folder, name), 'utf8');

test('writes the lines the other platforms write', () => {
  const log = new DiagnosticLog(folder, undefined, () => AT);
  log.start('log started');
  log.record('W', 'Glitch', 'dQw4w9WgXcQ', 'stall\nsecond line');
  log.flush();
  expect(read()).toBe(
    '2026-11-01 14:03:22.123 I App [-] log started\n2026-11-01 14:03:22.123 W Glitch [dQw4w9WgXcQ] stall\n    second line\n',
  );
});

test('says where the run before stopped', () => {
  const first = new DiagnosticLog(folder, undefined, () => AT);
  expect(first.start('one')).toBeNull();
  first.record('I', 'App', null, 'quits');
  first.flush();
  expect(new DiagnosticLog(folder).start('two')).toMatch(/quits$/);
});

test('keeps an older file and copies both, oldest first', async () => {
  const log = new DiagnosticLog(folder, 200, () => AT);
  log.start('first '.repeat(20));
  await new Promise((done) => setTimeout(done, 700));
  log.record('I', 'App', null, 'second '.repeat(20));
  await new Promise((done) => setTimeout(done, 700));
  expect(read('bitchord.1.log')).toContain('first');
  expect(read()).toContain('second');
  const copy = join(folder, 'copy.log');
  log.copyTo(copy);
  expect(read('copy.log')).toMatch(/first[^]*second/);
});

test('keeps nothing once it is off', async () => {
  const log = new DiagnosticLog(folder);
  log.start('on');
  log.flush();
  await log.stop();
  log.record('I', 'App', null, 'late');
  log.flush();
  expect(existsSync(join(folder, 'bitchord.log'))).toBe(false);
});

test('a folder that is a file is refused, not written around', () => {
  writeFileSync(join(folder, 'log'), '');
  expect(() => new DiagnosticLog(join(folder, 'log')).start('x')).toThrow();
});

test('takes secrets out', () => {
  expect(scrub('GET https://a.example/x?sig=abc&n=1 ok')).toBe('GET https://a.example/x?*** ok');
  expect(scrub('Authorization: Bearer abc.def')).not.toContain('abc');
  expect(scrub('access_token=abc123, id 4')).toBe('access_token=***, id 4');
});

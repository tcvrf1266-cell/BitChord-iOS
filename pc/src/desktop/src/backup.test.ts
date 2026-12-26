import { mkdtempSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { describe, expect, test, vi } from 'vitest';
import { backupName, readBackup, restoreListening, writeBackup, type BackupProblem } from './backup';
import { emptyMonth, OpenMonth, totalMs, writeMonth, type Month } from './listening/month';
import { ListeningStore } from './listening/store';

vi.mock('electron', () => ({ app: { getPath: () => '/nowhere', getPreferredSystemLanguages: () => ['en'], setPath: () => {} }, dialog: {}, ipcMain: {}, shell: {}, powerMonitor: {} }));

const AT = new Date(Date.UTC(2026, 11, 26, 1, 2, 3));
const month = (key: string, minutes: number): Month => {
  const open = new OpenMonth(emptyMonth(key));
  open.add({ id: 'a', title: 'A', artist: 'Mina', artistId: null, album: null, albumId: null, art: null, podcast: false }, minutes * 60_000, true, new Date(2026, 10, 3, 12));
  return open.snapshot();
};
const store = () => new ListeningStore(mkdtempSync(join(tmpdir(), 'backup-')));

describe('the file', () => {
  test('is the phones’, and comes back whole', () => {
    const text = writeBackup({ pure_black: true, crossfade_seconds: 4, theme_mode: 'DARK', lastfm_username: 'me', nothing_we_know: 1 }, [month('2026-11', 5)], '2.0.6', AT);
    const raw = JSON.parse(text) as Record<string, unknown>;
    expect(raw).toMatchObject({ app: 'bitchord', version: 1, versionName: '2.0.6', exportedAt: '2026-12-26T01:02:03Z' });
    expect(raw.settings).toEqual({ pure_black: { type: 'bool', value: 'true' }, crossfade_seconds: { type: 'int', value: '4' }, theme_mode: { type: 'string', value: 'DARK' } });
    const back = readBackup(text);
    expect(back.settings).toEqual({ pure_black: true, crossfade_seconds: 4, theme_mode: 'DARK' });
    expect(back.listening).toEqual([JSON.parse(writeMonth(month('2026-11', 5)))]);
  });

  test('of a phone is read for what this app has', () => {
    const phone = { app: 'bitchord', version: 1, versionName: '2.0', exportedAt: '2026-12-25T10:00:00Z', settings: { skip_silence: { type: 'bool', value: 'true' }, lock_screen: { type: 'bool', value: 'true' }, crossfade_seconds: { type: 'string', value: '4' } }, listening: [{ month: 'nonsense' }] };
    expect(readBackup(JSON.stringify(phone))).toEqual({ exportedAt: '2026-12-25T10:00:00Z', settings: { skip_silence: true }, listening: [] });
  });

  test.each<[BackupProblem, string]>([
    ['not-a-backup', 'hello'],
    ['not-a-backup', '{}'],
    ['not-a-backup', '[]'],
    ['other-app', '{"app":"other","versionName":"1"}'],
    ['newer', '{"app":"bitchord","version":2,"versionName":"9"}'],
  ])('is refused as %s: %s', (problem, text) => {
    expect(() => readBackup(text)).toThrow(problem);
  });

  test('is named after the day', () => expect(backupName(new Date(2026, 0, 5))).toBe('bitchord-backup-2026-01-05.json'));
});

describe('its listening', () => {
  const heard = (from: ListeningStore) => from.ownMonths().map((key) => totalMs(JSON.parse(from.text(null, key)!) as Month));

  test('is added once, however often it is imported', () => {
    const here = store();
    expect(restoreListening(here, [month('2026-11', 5)])).toBe(1);
    restoreListening(here, [month('2026-11', 5)]);
    expect(heard(here)).toEqual([5 * 60_000]);
    restoreListening(here, [month('2026-11', 3)]);
    expect(heard(here)).toEqual([5 * 60_000]);
  });

  test('leaves alone the months another device of the profile has', () => {
    const here = store();
    here.put('iphone-0001', '2026-11', writeMonth(month('2026-11', 5)));
    expect(restoreListening(here, [month('2026-11', 5), month('2026-10', 2)])).toBe(1);
    expect(here.ownMonths()).toEqual(['2026-10']);
  });
});

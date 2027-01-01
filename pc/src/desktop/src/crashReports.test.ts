import { mkdirSync, mkdtempSync, readdirSync, utimesSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { expect, it } from 'vitest';
import { crashReports, howItEnded } from './crashReports';

const at = (minute: number) => new Date(2027, 0, 1, 12, minute);
const clock = (d: Date) => `${d.getHours()}:${d.getMinutes()}`;

it('keeps the last three reports, newest first', () => {
  const folder = mkdtempSync(join(tmpdir(), 'crash-'));
  mkdirSync(join(folder, 'reports'));
  for (let i = 1; i <= 5; i++) {
    const file = join(folder, 'reports', `${i}.dmp`);
    writeFileSync(file, '');
    utimesSync(file, at(i), at(i));
  }
  writeFileSync(join(folder, 'settings.dat'), '');
  expect(crashReports(folder).map((r) => r.at)).toEqual([at(5), at(4), at(3)]);
  expect(readdirSync(join(folder, 'reports')).sort()).toEqual(['3.dmp', '4.dmp', '5.dmp']);
  expect(crashReports(join(folder, 'missing'))).toEqual([]);
});

it('tells a crash from an app ended from outside', () => {
  const old = { file: 'a.dmp', at: at(1) };
  expect(howItEnded([old], at(10), clock)).toContain('until 12:10 at least: no crash report');
  expect(howItEnded([{ file: 'b.dmp', at: at(11) }, old], at(10), clock)).toContain('it crashed, report of 12:11');
});

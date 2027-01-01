import { readdirSync, rmSync, statSync } from 'node:fs';
import { join } from 'node:path';

/**
 * What Chromium's crash handler leaves on this computer when a part of the app dies. Nothing is sent
 * anywhere: the reports only tell a crash from an app that was ended from outside.
 */
const KEPT = 3;

interface Report {
  file: string;
  at: Date;
}

/** The reports in [folder], newest first; all but the last few are deleted, as each is some megabytes. */
export function crashReports(folder: string): Report[] {
  const found: Report[] = [];
  let names: string[];
  try {
    names = readdirSync(folder, { recursive: true }) as string[];
  } catch {
    return found;
  }
  for (const name of names) {
    if (!name.endsWith('.dmp')) continue;
    try {
      found.push({ file: join(folder, name), at: statSync(join(folder, name)).mtime });
    } catch {
      // Taken away meanwhile.
    }
  }
  found.sort((a, b) => b.at.getTime() - a.at.getTime());
  for (const { file } of found.slice(KEPT)) rmSync(file, { force: true });
  return found.slice(0, KEPT);
}

/** How a run that said no goodbye ended, as far as it can be told. [alive]: when it last wrote. */
export function howItEnded(reports: Report[], alive: Date | null, clock: (at: Date) => string): string {
  const last = alive ? `, running until ${clock(alive)} at least` : '';
  const crash = reports.find((r) => !alive || r.at >= alive);
  return (
    `the run before this ended without quitting${last}: ` +
    (crash
      ? `it crashed, report of ${clock(crash.at)}`
      : 'no crash report, so it was ended from outside (End task, Task Manager) or the computer stopped')
  );
}

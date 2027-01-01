import { app, crashReporter, ipcMain, powerMonitor, shell, type BrowserWindow } from 'electron';
import os from 'node:os';
import { join } from 'node:path';
import { format } from 'node:util';
import { appRoot } from './appPaths';
import { crashReports, howItEnded } from './crashReports';
import { clock, DiagnosticLog, type Level } from './diagnosticLog';
import { formatDeviceLabel } from './deviceInfo';

/**
 * What goes into the diagnostic log (diagnosticLog.ts): what the page says about every song
 * (app/src/playback/trackLog.ts) and what only this process can see. How the run before this ended,
 * a page or a helper that died or stopped answering, memory and processor time, the computer going
 * to sleep, and whatever this process complains about.
 */

const HEARTBEAT_MS = 5 * 60_000;
const QUITS = 'quits';
const LEVELS = new Set<unknown>(['D', 'I', 'W', 'E']);

let log: DiagnosticLog | null = null;
/** Whether the page said it is playing; a silent app has no heartbeat. */
let playing = false;

export function note(level: Level, category: string, message: string, track: string | null = null): void {
  log?.record(level, category, track, message);
}

function header(): string {
  const cpus = os.cpus();
  return (
    `log started: BitChord ${app.getVersion()} (${app.isPackaged ? 'release' : 'debug'}) · ${formatDeviceLabel()}, ` +
    `${process.arch}, ${cpus[0]?.model.trim() ?? 'unknown processor'}, ${cpus.length} threads, ` +
    `${Math.round(os.totalmem() / 1048576)} MB · Electron ${process.versions.electron} · ` +
    `tz ${Intl.DateTimeFormat().resolvedOptions().timeZone}`
  );
}

/** In the app's own folder; beside its settings where Windows keeps apps out of Music. */
function start(): void {
  if (log) return;
  for (const directory of [join(appRoot(), 'log'), join(app.getPath('userData'), 'log')]) {
    try {
      const next = new DiagnosticLog(directory);
      const before = next.start(header());
      log = next;
      const reports = crashReports(app.getPath('crashDumps'));
      if (before && !before.endsWith(QUITS)) note('W', 'App', howItEnded(reports, next.aliveBefore, clock));
      // Kept on this computer: the only trace of a crash too sudden for a line here.
      crashReporter.start({ uploadToServer: false });
      break;
    } catch (error) {
      console.error(`BitChord: no log in ${directory}`, error);
    }
  }
}

export async function setDiagnosticLog(on: boolean): Promise<void> {
  if (on) return start();
  const stopped = log;
  log = null;
  await stopped?.stop();
}

const MB = (kilobytes: number) => Math.round(kilobytes / 1024);

function health(): string {
  const parts = app.getAppMetrics().map((m) => {
    const name = m.name ?? m.serviceName ?? m.type;
    return `${name} ${MB(m.memory.workingSetSize)} MB ${m.cpu.percentCPUUsage.toFixed(1)}%`;
  });
  const total = app.getAppMetrics().reduce((sum, m) => sum + m.memory.workingSetSize, 0);
  return `footprint ${MB(total)} MB: ${parts.join(' · ')} · free ${Math.round(os.freemem() / 1048576)} MB`;
}

/** Every five minutes, while there is music. */
function beat(): void {
  if (log && playing) note('I', 'Health', health());
  log?.stillHere();
}

/** This process's own complaints go to the file too. */
function listenToConsole(): void {
  for (const [name, level] of [['warn', 'W'], ['error', 'E']] as const) {
    const original = console[name].bind(console);
    console[name] = (...args: unknown[]) => {
      original(...args);
      note(level, 'Main', format(...args));
    };
  }
}

/** First of all, so that a start that goes wrong is in the file too. */
export function setUpDiagnostics(on: boolean): void {
  listenToConsole();
  if (on) start();
  setInterval(beat, HEARTBEAT_MS).unref();

  // Only watches: what Electron does about it stays the same.
  process.on('uncaughtExceptionMonitor', (error) => {
    note('E', 'Crash', `in the main process\n${error.stack ?? String(error)}`);
    log?.flush();
  });
  process.on('unhandledRejection', (reason) => {
    console.error('BitChord: unhandled rejection', reason);
  });
  app.on('child-process-gone', (_event, details) => {
    const level = details.reason === 'clean-exit' || details.reason === 'killed' ? 'I' : 'E';
    note(level, 'Crash', `${details.name ?? details.serviceName ?? details.type} gone: ${details.reason}, code ${details.exitCode}`);
  });
  powerMonitor.on('suspend', () => note('I', 'System', 'the computer goes to sleep'));
  powerMonitor.on('resume', () => note('I', 'System', 'the computer woke up'));
  powerMonitor.on('shutdown', () => note('I', 'System', 'the computer shuts down'));
}

/** What happens to the page, and to its window. */
export function watchWindow(window: BrowserWindow): void {
  const page = window.webContents;
  page.on('render-process-gone', (_event, details) => {
    note('E', 'Crash', `the page is gone: ${details.reason}, code ${details.exitCode}`);
    log?.flush();
  });
  page.on('did-fail-load', (_event, code, description, _url, isMainFrame) => {
    if (isMainFrame) note('E', 'App', `the page did not load: ${description} (${code})`);
  });
  let stuckAt = 0;
  window.on('unresponsive', () => {
    stuckAt = Date.now();
    note('W', 'Glitch', 'the window stopped answering');
  });
  window.on('responsive', () => note('W', 'Glitch', `the window answers again after ${Date.now() - stuckAt} ms`));
  window.on('hide', () => note('I', 'App', 'window hidden'));
  window.on('show', () => note('I', 'App', 'window shown'));
}

export function sayGoodbye(): void {
  note('I', 'App', QUITS);
  log?.flush();
}

/** One file with everything kept, in Downloads, shown in its folder. Its path, or null when there is none. */
function handOver(): string | null {
  if (!log) return null;
  const at = new Date();
  const day = `${at.getFullYear()}-${String(at.getMonth() + 1).padStart(2, '0')}-${String(at.getDate()).padStart(2, '0')}`;
  const time = `${String(at.getHours()).padStart(2, '0')}-${String(at.getMinutes()).padStart(2, '0')}`;
  const target = join(app.getPath('downloads'), `bitchord_pc_${day}_${time}.log`);
  try {
    note('I', 'Health', health());
    log.copyTo(target);
    shell.showItemInFolder(target);
    return target;
  } catch (error) {
    console.error('BitChord: the log could not be copied', error);
    return null;
  }
}

export function serveDiagnostics(fromPage: (event: Electron.IpcMainEvent | Electron.IpcMainInvokeEvent) => boolean): void {
  ipcMain.on('bitchord-diagnostics:line', (event, level: unknown, category: unknown, track: unknown, message: unknown) => {
    if (!log || !fromPage(event) || !LEVELS.has(level) || typeof category !== 'string' || typeof message !== 'string') return;
    note(level as Level, category, message, typeof track === 'string' ? track : null);
  });
  ipcMain.on('bitchord-diagnostics:playing', (event, now: unknown) => {
    if (fromPage(event)) playing = now === true;
  });
  ipcMain.handle('bitchord-diagnostics:hand-over', (event) => (fromPage(event) ? handOver() : null));
}

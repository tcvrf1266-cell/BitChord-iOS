import { app, dialog, ipcMain, type BrowserWindow } from 'electron';
import { readFile, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { note } from './diagnostics';
import { isMonth, parseMonth, writeMonth, type Month } from './listening/month';
import type { ListeningStore } from './listening/store';
import { settingsForFile, settingsOfFile, type Value } from './profile/values';

/**
 * Settings and listening history as one JSON file, field for field the phones' own (Android's
 * Backup.kt, the iPhone's ReplayBackup.swift): a file made on one is read on the others. Never the
 * keys, the sign-ins or the downloads.
 */
const APP = 'bitchord';
/** Goes up when an older build can no longer read the file. */
const VERSION = 1;
const MAX_BYTES = 100 * 1024 * 1024;

export type BackupProblem = 'not-a-backup' | 'other-app' | 'newer' | 'failed';

export class BackupError extends Error {
  constructor(readonly problem: BackupProblem) {
    super(problem);
  }
}

export interface Backup {
  exportedAt: string;
  settings: Record<string, Value>;
  listening: Month[];
}

export function writeBackup(settings: Record<string, Value>, listening: Month[], versionName: string, at: Date): string {
  return JSON.stringify(
    {
      app: APP,
      version: VERSION,
      versionName,
      // Without the milliseconds, as the phones write it.
      exportedAt: at.toISOString().replace(/\.\d+Z$/, 'Z'),
      settings: settingsForFile(settings),
      listening: listening.map((month) => JSON.parse(writeMonth(month)) as unknown),
    },
    null,
    2,
  );
}

/** Reads the whole file before anything is touched: a refused one changes nothing. */
export function readBackup(text: string): Backup {
  let raw: Record<string, unknown> | null;
  try {
    raw = JSON.parse(text.replace(/^\uFEFF/, '')) as Record<string, unknown> | null;
  } catch {
    throw new BackupError('not-a-backup');
  }
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) throw new BackupError('not-a-backup');
  if (raw.app !== undefined && raw.app !== APP) throw new BackupError('other-app');
  if (typeof raw.version === 'number' && raw.version > VERSION) throw new BackupError('newer');
  // Every export says when and by which version; `{}` says nothing.
  if (!raw.versionName && !raw.exportedAt) throw new BackupError('not-a-backup');
  const months = Array.isArray(raw.listening) ? (raw.listening as unknown[]) : [];
  return {
    exportedAt: typeof raw.exportedAt === 'string' ? raw.exportedAt : '',
    settings: settingsOfFile(raw.settings),
    listening: months.flatMap((month) => (isMonth((month as Partial<Month> | null)?.month) ? [parseMonth(JSON.stringify(month))] : [])),
  };
}

const pad = (value: number) => String(value).padStart(2, '0');
export const backupName = (at: Date) => `bitchord-backup-${at.getFullYear()}-${pad(at.getMonth() + 1)}-${pad(at.getDate())}.json`;

/**
 * Adds the file's months to this computer's. For a month held already, each day keeps the fuller
 * of the two, so importing twice, or a file made here, counts nothing twice. With the profile's
 * other devices here too, only the months nobody has are taken: theirs may be the very same.
 */
export function restoreListening(store: ListeningStore, months: Month[]): number {
  const shared = store.devices();
  const held = new Set(shared.length ? [...store.ownMonths(), ...shared.flatMap((device) => store.monthsOf(device))] : []);
  const wanted = months.filter(({ month }) => !held.has(month));
  for (const month of wanted) store.raiseOwn(month);
  return wanted.length;
}

export function serveBackup(getWindow: () => BrowserWindow | null, fromPage: (event: Electron.IpcMainInvokeEvent) => boolean, store: ListeningStore): void {
  let opened: Backup | null = null;
  const FILTERS = [{ name: 'JSON', extensions: ['json'] }];

  const answer = async <T extends object>(what: () => Promise<T | null> | T) => {
    try {
      const done = await what();
      return done && { ok: true as const, ...done };
    } catch (error) {
      const problem: BackupProblem = error instanceof BackupError ? error.problem : 'failed';
      note('W', 'Backup', `${problem}: ${String(error)}`);
      return { ok: false as const, problem };
    }
  };

  ipcMain.handle('bitchord-backup:save', (event, settings: unknown) => {
    const window = getWindow();
    if (!fromPage(event) || !window || !settings || typeof settings !== 'object') return null;
    return answer(async () => {
      const at = new Date();
      const { canceled, filePath } = await dialog.showSaveDialog(window, { defaultPath: join(app.getPath('documents'), backupName(at)), filters: FILTERS });
      if (canceled || !filePath) return null;
      const months = store.ownMonths().flatMap((month) => {
        const text = store.text(null, month);
        try {
          return text === null ? [] : [parseMonth(text)];
        } catch {
          // A damaged month doesn't keep the others out of the file.
          return [];
        }
      });
      await writeFile(filePath, writeBackup(settings as Record<string, Value>, months, app.getVersion(), at), 'utf8');
      note('I', 'Backup', `exported ${months.length} months`);
      return { months: months.length };
    });
  });

  ipcMain.handle('bitchord-backup:open', (event) => {
    const window = getWindow();
    if (!fromPage(event) || !window) return null;
    return answer(async () => {
      opened = null;
      const { canceled, filePaths } = await dialog.showOpenDialog(window, { properties: ['openFile'], filters: FILTERS });
      if (canceled || !filePaths[0]) return null;
      const bytes = await readFile(filePaths[0]);
      if (bytes.length > MAX_BYTES) throw new BackupError('not-a-backup');
      opened = readBackup(bytes.toString('utf8'));
      return { exportedAt: opened.exportedAt, months: opened.listening.length };
    });
  });

  ipcMain.handle('bitchord-backup:restore', (event) => {
    if (!fromPage(event)) return null;
    return answer(() => {
      if (!opened) throw new BackupError('failed');
      const { settings, listening } = opened;
      opened = null;
      const months = restoreListening(store, listening);
      note('I', 'Backup', `imported ${Object.keys(settings).length} settings and ${months} of ${listening.length} months`);
      return { settings, months };
    });
  });
}

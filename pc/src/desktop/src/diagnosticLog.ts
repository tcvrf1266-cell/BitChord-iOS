import { appendFileSync, closeSync, copyFileSync, fstatSync, mkdirSync, openSync, readFileSync, readSync, renameSync, rmSync, statSync, utimesSync } from 'node:fs';
import { appendFile } from 'node:fs/promises';
import { join } from 'node:path';

/** Debug, information, warning, error: the letters the phone's and the television's logs use. */
export type Level = 'D' | 'I' | 'W' | 'E';

const MAX_MESSAGE = 6_000;
const MAX_WAITING = 2_000;
const WRITE_EVERY_MS = 500;

const QUERY = /(https?:\/\/[^\s"'<>?#]*)\?[^\s"'<>]*/g;
const BEARER = /\b(bearer|basic)\s+[A-Za-z0-9._~+/=-]+/gi;
const SECRET = new RegExp(
  '\\b((?:[a-z_]*(?:token|cookie|password|passwd|secret|sapisid|spdc|api[_-]?key|api[_-]?sig' +
    '|authorization|session[_-]?key)|sk)["\']?\\s*[:=]\\s*["\']?)[^\\s"\',;&)\\]}]+',
  'gi',
);

/**
 * Takes out what must not sit in a file that is handed to someone: the query of an address, where
 * signatures and tokens ride, `token=` pairs and credentials. The iPhone's rules.
 */
export function scrub(text: string): string {
  return text.replace(QUERY, '$1?***').replace(BEARER, '$1 ***').replace(SECRET, '$1***');
}

const cap = (text: string, limit: number) => (text.length > limit ? `${text.slice(0, limit)}…(${text.length - limit} more)` : text);

const two = (n: number) => String(n).padStart(2, '0');

/** Local time, as in the other platforms' logs. */
export function clock(at: Date): string {
  return (
    `${at.getFullYear()}-${two(at.getMonth() + 1)}-${two(at.getDate())} ` +
    `${two(at.getHours())}:${two(at.getMinutes())}:${two(at.getSeconds())}.${String(at.getMilliseconds()).padStart(3, '0')}`
  );
}

/**
 * The log file, as the iPhone app and the television keep it and in the same words, so one script
 * reads them all: `2026-11-01 14:03:22.123 W Glitch [dQw4w9WgXcQ] message`, the video id being `-`
 * for a line about nothing in particular. The lines after the first of a long message are indented,
 * so every line that starts with a date starts an entry.
 *
 * Lines wait up to half a second and are written together, off the main thread. A file that passes
 * [maxFileBytes] becomes the older one, replacing it, so the disk holds about twice that.
 */
export class DiagnosticLog {
  private readonly file: string;
  private readonly older: string;
  private waiting: string[] = [];
  private lost = 0;
  private size = 0;
  private timer: ReturnType<typeof setTimeout> | undefined;
  private writing: Promise<void> | null = null;
  private inFlight = '';
  private on = false;
  /** When the run before this last wrote, or last said it was there. */
  aliveBefore: Date | null = null;

  constructor(
    readonly directory: string,
    private readonly maxFileBytes = 4 * 1024 * 1024,
    private readonly now: () => Date = () => new Date(),
  ) {
    this.file = join(directory, 'bitchord.log');
    this.older = join(directory, 'bitchord.1.log');
  }

  get enabled(): boolean {
    return this.on;
  }

  /** Starts writing; throws when the folder can't be written to. Returns the last line of the run before this. */
  start(header: string): string | null {
    mkdirSync(this.directory, { recursive: true });
    const before = this.lastEntry();
    if (before) this.aliveBefore = statSync(this.file).mtime;
    appendFileSync(this.file, '');
    this.size = statSync(this.file).size;
    this.on = true;
    this.record('I', 'App', null, header);
    if (before) this.record('I', 'App', null, `previous run's last line: ${before}`);
    return before;
  }

  /** Marks the file as still in use, without a line in it: a quiet app has nothing to say for hours. */
  stillHere(): void {
    try {
      const at = this.now();
      if (this.on) utimesSync(this.file, at, at);
    } catch {
      // Only the time of a sudden end is lost.
    }
  }

  /** Stops writing and deletes what was written. */
  async stop(): Promise<void> {
    this.on = false;
    clearTimeout(this.timer);
    this.timer = undefined;
    this.waiting = [];
    await this.writing;
    rmSync(this.file, { force: true });
    rmSync(this.older, { force: true });
  }

  record(level: Level, category: string, track: string | null, message: string): void {
    if (!this.on) return;
    // A flood is worth less than the memory it would wait in.
    if (this.waiting.length >= MAX_WAITING) {
      this.lost++;
      return;
    }
    if (this.lost && !this.waiting.length) {
      this.waiting.push(this.line('W', 'App', null, `${this.lost} lines not written: too many at once`));
      this.lost = 0;
    }
    this.waiting.push(this.line(level, category, track, message));
    this.timer ??= setTimeout(() => void this.write(), WRITE_EVERY_MS);
  }

  /** What is waiting, on disk before this returns: for quitting, and for what the app is about to die with. */
  flush(): void {
    clearTimeout(this.timer);
    this.timer = undefined;
    // A write that was under way may not have reached the disk; a line twice is better than none.
    const text = this.inFlight + this.waiting.join('');
    this.waiting = [];
    this.inFlight = '';
    if (!text) return;
    try {
      appendFileSync(this.file, text);
      this.size += Buffer.byteLength(text);
    } catch {
      // A full disk, or the folder went away.
    }
  }

  /** Everything kept, oldest first, as one file at [target]. */
  copyTo(target: string): void {
    this.flush();
    try {
      copyFileSync(this.older, target);
    } catch {
      rmSync(target, { force: true });
    }
    appendFileSync(target, readFileSync(this.file));
  }

  private line(level: Level, category: string, track: string | null, message: string): string {
    const text = scrub(cap(message, MAX_MESSAGE)).replace(/\r\n/g, '\n').trimEnd().replace(/\n/g, '\n    ');
    return `${clock(this.now())} ${level} ${category} [${track ?? '-'}] ${text}\n`;
  }

  private async write(): Promise<void> {
    this.timer = undefined;
    if (this.writing || !this.waiting.length) return;
    this.inFlight = this.waiting.join('');
    this.waiting = [];
    const bytes = Buffer.byteLength(this.inFlight);
    this.writing = (async () => {
      try {
        if (this.size > 0 && this.size + bytes > this.maxFileBytes) {
          rmSync(this.older, { force: true });
          renameSync(this.file, this.older);
          this.size = 0;
        }
        await appendFile(this.file, this.inFlight);
        this.size += bytes;
      } catch {
        // A full disk, or the folder went away: the next lines try again.
      }
    })();
    await this.writing;
    this.inFlight = '';
    this.writing = null;
    if (this.waiting.length && this.on) this.timer ??= setTimeout(() => void this.write(), WRITE_EVERY_MS);
  }

  private lastEntry(): string | null {
    let handle: number | undefined;
    try {
      handle = openSync(this.file, 'r');
      const { size } = fstatSync(handle);
      const tail = Buffer.alloc(Math.min(size, 16_384));
      readSync(handle, tail, 0, tail.length, size - tail.length);
      const last = tail.toString('utf8').split('\n').findLast((line) => /^\d{4}-/.test(line));
      return last ? cap(last, 300) : null;
    } catch {
      return null;
    } finally {
      if (handle !== undefined) closeSync(handle);
    }
  }
}

import { mkdirSync, readdirSync, readFileSync, rmSync, statSync } from 'node:fs';
import { readFile } from 'node:fs/promises';
import { join } from 'node:path';
import { readKept, setAside, writeFileAtomic } from '../appPaths';
import { emptyMonth, isMonth, monthOf, OpenMonth, parseMonth, raised, writeMonth, type Listened, type Month } from './month';
import { covers, summarize, type ArtistFacts, type Period, type Summary } from './summary';

/** Three years. */
export const MONTHS_KEPT = 36;
/** How often the month being played is written, in listening. */
const WRITE_EVERY_MS = 30_000;

/** A name that is safe as a folder's. */
export const isDevice = (name: unknown): name is string => typeof name === 'string' && /^[a-z0-9-]{8,64}$/.test(name);

function monthsIn(folder: string): string[] {
  try {
    return readdirSync(folder)
      .flatMap((name) => (name.endsWith('.json') && isMonth(name.slice(0, -5)) ? name.slice(0, -5) : []))
      .sort();
  } catch {
    return [];
  }
}

/**
 * What was listened to: on this computer in `own`, a file for each month, and on the listener's
 * other devices in a folder for each beside it. Kept apart because a device shares only its own
 * months: they are added together when the Replay is read, so nothing is ever counted twice.
 */
export class ListeningStore {
  private open: OpenMonth | null = null;
  private unwritten = 0;
  private dirty = false;
  /** Goes up with every change, so that a summary knows whether it is still right. */
  private version = 0;
  private last: { key: string; summary: Promise<Summary> } | null = null;

  constructor(
    private readonly root: string,
    private readonly factsOf: (artist: string) => ArtistFacts | null = () => null,
    private readonly now: () => Date = () => new Date(),
    private readonly log: (message: string) => void = () => {},
  ) {}

  private folder(device: string | null): string {
    if (device !== null && !isDevice(device)) throw new Error('Not a device');
    return device === null ? join(this.root, 'own') : join(this.root, 'devices', device);
  }

  private file = (device: string | null, month: string) => join(this.folder(device), `${month}.json`);

  /** What was looked up of an artist has changed, or a month has. */
  changed(): void {
    this.version++;
  }

  // ---- This computer's own -------------------------------------------------------

  add(song: Listened, ms: number, play: boolean): void {
    const at = this.now();
    this.month(monthOf(at)).add(song, ms, play, at);
    this.dirty = true;
    this.unwritten += ms;
    this.changed();
    if (this.unwritten >= WRITE_EVERY_MS) this.flush();
  }

  private month(key: string): OpenMonth {
    if (this.open?.key === key) return this.open;
    this.flush();
    this.open = new OpenMonth(this.read(null, key) ?? emptyMonth(key));
    const extra = this.ownMonths().slice(0, -MONTHS_KEPT);
    for (const month of extra) rmSync(this.file(null, month), { force: true });
    return this.open;
  }

  flush(): void {
    this.unwritten = 0;
    if (!this.dirty || !this.open) return;
    try {
      writeFileAtomic(this.file(null, this.open.key), writeMonth(this.open.snapshot()));
      this.dirty = false;
    } catch (error) {
      this.log(`couldn’t write ${this.open.key}: ${String(error)}`);
    }
  }

  ownMonths = () => monthsIn(this.folder(null));

  /** When the file of [month] last changed. */
  stamp(month: string): number {
    this.flush();
    try {
      return statSync(this.file(null, month)).mtimeMs;
    } catch {
      return 0;
    }
  }

  /**
   * Brings this computer's own month up to a fuller copy of it from the shared copy: its file was
   * lost, or put back from an older backup.
   */
  raiseOwn(copy: Month): void {
    this.flush();
    const month = raised(this.read(null, copy.month) ?? emptyMonth(copy.month), copy);
    writeFileAtomic(this.file(null, copy.month), writeMonth(month));
    if (this.open?.key === copy.month) this.open = null;
    this.changed();
  }

  // ---- The other devices' -----------------------------------------------------------

  devices(): string[] {
    try {
      return readdirSync(join(this.root, 'devices')).filter(isDevice);
    } catch {
      return [];
    }
  }

  monthsOf = (device: string) => monthsIn(this.folder(device));

  put(device: string, month: string, text: string): void {
    writeFileAtomic(this.file(device, month), text);
    this.changed();
  }

  drop(device: string, month: string): void {
    rmSync(this.file(device, month), { force: true });
    this.changed();
  }

  /** Files what was played here so far under [device], as another device's. */
  handOver(device: string): void {
    this.flush();
    for (const month of this.ownMonths()) {
      this.put(device, month, readFileSync(this.file(null, month), 'utf8'));
      rmSync(this.file(null, month), { force: true });
    }
    this.open = null;
    mkdirSync(this.folder(null), { recursive: true });
    this.changed();
  }

  // ---- Reading ------------------------------------------------------------------------

  /** The file as it is, or null when there is none. */
  text(device: string | null, month: string): string | null {
    if (device === null) this.flush();
    return readKept(this.file(device, month));
  }

  private read(device: string | null, month: string): Month | null {
    const text = this.text(device, month);
    const read = text === null ? null : this.parse(text, month);
    // The next song is written over it.
    if (text !== null && !read) setAside(this.file(device, month), 'not a month');
    return read;
  }

  private parse(text: string, month: string): Month | null {
    try {
      const read = parseMonth(text);
      return read.month === month ? read : null;
    } catch (error) {
      this.log(`${month} can’t be read: ${String(error)}`);
      return null;
    }
  }

  summary(period: Period, length: number): Promise<Summary> {
    const today = this.now();
    const key = [period, length, today.toDateString(), this.version].join();
    if (this.last?.key !== key) this.last = { key, summary: this.summarize(period, length, today) };
    return this.last.summary;
  }

  private async summarize(period: Period, length: number, today: Date): Promise<Summary> {
    this.flush();
    const folders: (string | null)[] = [null, ...this.devices()];
    const all = folders.flatMap((device) => (device === null ? this.ownMonths() : this.monthsOf(device)).map((month) => ({ device, month })));
    const read = await Promise.all(
      all
        .filter(({ month }) => covers(period, month, today))
        // This computer's own first: where two rows become one, its id is the one that is kept.
        .map(async ({ device, month }) => this.parse(await readFile(this.file(device, month), 'utf8').catch(() => ''), month)),
    );
    const since = all.reduce<string | null>((first, { month }) => (first === null || month < first ? month : first), null);
    return summarize(
      period,
      read.filter((month) => month !== null),
      since,
      today,
      length,
      this.factsOf,
    );
  }
}

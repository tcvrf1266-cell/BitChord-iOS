import { rmSync, readFileSync } from 'node:fs';
import { writeFileAtomic } from '../appPaths';
import { pack, unpack } from '../profile/coding';
import type { Remote, RemoteFile } from '../profile/drive';
import { isMonth, monthOf, parseMonth, totalMs } from './month';
import { isDevice, MONTHS_KEPT, type ListeningStore } from './store';

/**
 * The listening half of the profile sync: a file for each device and month, moved whole. The
 * iPhone's ProfileMonths and the television's ProfileListening do the same with the same folder.
 */
export interface Shard {
  device: string;
  month: string;
}

export interface SharedMonth extends Shard {
  ms: number;
  hash: string;
}

const nameOf = ({ device, month }: Shard) => `${device}_${month}`;

export interface MonthPlan {
  /** This device's own months, and another's when the shared copy lost it. */
  send: Shard[];
  /** Other devices' months to fetch. */
  fetch: Shard[];
  /** This device's months whose shared copy holds more: fetched, folded in and sent back. */
  recover: Shard[];
}

/** A device writes only its own months, so the larger copy is the later one. */
export function planMonths(device: string, own: SharedMonth[], held: SharedMonth[], shared: SharedMonth[], oldest: string): MonthPlan {
  const plan: MonthPlan = { send: [], fetch: [], recover: [] };
  const there = new Map(shared.map((month) => [nameOf(month), month]));
  const known = new Set<string>();
  for (const [months, mine] of [
    [own, true],
    [held, false],
  ] as const) {
    for (const month of months) {
      if (month.month < oldest) continue;
      known.add(nameOf(month));
      const copy = there.get(nameOf(month));
      if (!copy) plan.send.push(month);
      else if (copy.hash === month.hash) continue;
      else if (mine) (copy.ms > month.ms ? plan.recover : plan.send).push(month);
      else (copy.ms < month.ms ? plan.send : plan.fetch).push(month);
    }
  }
  for (const month of shared) {
    if (month.month < oldest || known.has(nameOf(month))) continue;
    (month.device === device ? plan.recover : plan.fetch).push(month);
  }
  return plan;
}

/** What is known of a month without reading it again. Losing it costs a read. */
interface Known {
  /** When the file had changed last; null for another device's month. */
  stamp: number | null;
  ms: number;
  hash: string;
  /** Whether the shared copy has it as it is here. */
  shared: boolean;
}

const KIND = 'month';
/** While a song plays its month changes all the time: it goes up now and then, not every time. */
const SEND_EVERY_MS = 600_000;

const latestFirst = (a: Shard, b: Shard) => (a.month < b.month ? 1 : a.month > b.month ? -1 : 0);

export class SharedListening {
  private lastSent = -Infinity;

  constructor(
    private readonly store: ListeningStore,
    private readonly recordsFile: string,
    private readonly now: () => number = Date.now,
  ) {}

  private records(): Map<string, Known> {
    try {
      return new Map(Object.entries(JSON.parse(readFileSync(this.recordsFile, 'utf8')) as Record<string, Known>));
    } catch {
      return new Map();
    }
  }

  private keep = (records: Map<string, Known>) => writeFileAtomic(this.recordsFile, JSON.stringify(Object.fromEntries(records)));

  forget(): void {
    rmSync(this.recordsFile, { force: true });
  }

  async sync(remote: Remote, files: RemoteFile[], device: string): Promise<{ sent: number; fetched: number }> {
    const sendOwn = this.now() - this.lastSent >= SEND_EVERY_MS;
    const known = this.records();
    const there = new Map<string, SharedMonth & { file: string }>();
    const extras: string[] = [];
    for (const { id, properties } of files) {
      const { device: from, month, hash } = properties;
      const ms = Number(properties.ms);
      if (properties.kind !== KIND || !isDevice(from) || !isMonth(month) || !hash || !Number.isFinite(ms)) continue;
      const copy = { device: from, month, ms, hash, file: id };
      // Twice when an upload went through and its answer was lost.
      const twin = there.get(nameOf(copy));
      if (twin) extras.push(twin.ms >= ms ? id : twin.file);
      if (!twin || twin.ms < ms) there.set(nameOf(copy), copy);
    }

    const today = new Date(this.now());
    const oldest = monthOf(new Date(today.getFullYear(), today.getMonth() - (MONTHS_KEPT - 1), 1));
    const plan = planMonths(device, this.measureOwn(device, known, sendOwn), this.measureHeld(known), [...there.values()], oldest);

    let fetched = 0;
    let sent = 0;
    // The latest months first: they are what the page opens on.
    for (const shard of plan.recover.sort(latestFirst)) {
      this.store.raiseOwn(parseMonth(unpack(await remote.download(there.get(nameOf(shard))!.file))));
      fetched++;
    }
    for (const shard of plan.fetch.sort(latestFirst)) {
      const { file, ms, hash } = there.get(nameOf(shard))!;
      const text = unpack(await remote.download(file));
      if (parseMonth(text).month !== shard.month) continue;
      this.store.put(shard.device, shard.month, text);
      known.set(nameOf(shard), { stamp: null, ms, hash, shared: true });
      this.keep(known);
      fetched++;
    }
    for (const shard of [...plan.send, ...plan.recover].sort(latestFirst)) {
      const mine = shard.device === device;
      const stamp = mine ? this.store.stamp(shard.month) : null;
      const text = this.store.text(mine ? null : shard.device, shard.month);
      if (text === null) continue;
      const ms = totalMs(parseMonth(text));
      const { bytes, hash } = pack(text);
      const name = nameOf(shard);
      await remote.upload(bytes, name, { kind: KIND, device: shard.device, month: shard.month, ms: String(ms), hash }, there.get(name)?.file ?? null);
      known.set(name, { stamp, ms, hash, shared: true });
      this.keep(known);
      sent++;
    }
    for (const id of extras) await remote.delete(id);
    this.keep(known);
    if (sendOwn) this.lastSent = this.now();
    return { sent, fetched };
  }

  /**
   * Before joining another profile: takes away the other devices' months, and this computer's own
   * that the profile being left has already. What it doesn't have yet stays, under the old name.
   */
  leave(device: string): void {
    const known = this.records();
    const settled = this.store.ownMonths().filter((month) => {
      const record = known.get(nameOf({ device, month }));
      return record?.shared && record.stamp === this.store.stamp(month);
    });
    for (const shard of this.held()) if (known.get(nameOf(shard))?.shared) this.store.drop(shard.device, shard.month);
    this.store.handOver(device);
    for (const month of settled) this.store.drop(device, month);
    this.forget();
    this.lastSent = -Infinity;
  }

  private held = (): Shard[] => this.store.devices().flatMap((device) => this.store.monthsOf(device).map((month) => ({ device, month })));

  private measureOwn(device: string, known: Map<string, Known>, sendOwn: boolean): SharedMonth[] {
    return this.store.ownMonths().flatMap((month) => {
      const shard = { device, month };
      const stamp = this.store.stamp(month);
      const record = known.get(nameOf(shard));
      if (record && (record.stamp === stamp || (!sendOwn && record.shared))) return { ...shard, ms: record.ms, hash: record.hash };
      return this.measure(shard, this.store.text(null, month), stamp, known);
    });
  }

  private measureHeld(known: Map<string, Known>): SharedMonth[] {
    return this.held().flatMap((shard) => {
      const record = known.get(nameOf(shard));
      if (record && record.stamp === null) return { ...shard, ms: record.ms, hash: record.hash };
      return this.measure(shard, this.store.text(shard.device, shard.month), null, known);
    });
  }

  private measure(shard: Shard, text: string | null, stamp: number | null, known: Map<string, Known>): SharedMonth[] {
    if (text === null) return [];
    try {
      const measured = { ms: totalMs(parseMonth(text)), hash: pack(text).hash };
      known.set(nameOf(shard), { ...measured, stamp, shared: false });
      return [{ ...shard, ...measured }];
    } catch {
      // A damaged file has nothing to share, and doesn't keep the others from it.
      return [];
    }
  }
}

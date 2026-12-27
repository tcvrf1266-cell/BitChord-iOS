/**
 * Headphone correction from the AutoEq project (github.com/jaakkopasanen/AutoEq), as on the
 * iPhone: its index of measured headphones, searched here, and a pick's GraphicEQ curve
 * fitted to the equaliser's seven bands.
 */
import { BANDS_HZ, MANUAL_Q, RANGE_DB, SLOTS, type FilterKind } from './curve';

const BASE = 'https://raw.githubusercontent.com/jaakkopasanen/AutoEq/master/results/';

export interface Headphone {
  /** "Sony WH-1000XM4 (ANC Off)". */
  name: string;
  /** Its folder under results/, decoded. */
  path: string;
  /** Who measured it, with the rig where AutoEq names one. */
  measuredBy: string;
  rank: number;
  folded: string;
}

/** Measurements AutoEq itself recommends first. */
const SOURCES = ['oratory1990', 'crinacle', 'rtings', 'innerfidelity', 'hypethesonics'];

export const fold = (text: string) =>
  text
    .normalize('NFD')
    .replace(/\p{M}/gu, '')
    .toLowerCase();

/** `- [Name](./source/rig/Name) by source on rig`, one per line. */
export function parseIndex(text: string): Headphone[] {
  const out: Headphone[] = [];
  for (const line of text.split('\n')) {
    const found = /^\s*- \[(.+?)\]\(\.\/(.+)\) by (.+?)(?: on (.+?))?\s*$/.exec(line);
    if (!found) continue;
    const [, name, encoded, source, rig] = found as unknown as [string, string, string, string, string | undefined];
    let path: string;
    try {
      path = decodeURIComponent(encoded);
    } catch {
      continue;
    }
    const rank = SOURCES.indexOf(source.toLowerCase());
    out.push({ name, path, measuredBy: rig ? `${source} · ${rig}` : source, rank: rank < 0 ? SOURCES.length : rank, folded: fold(name) });
  }
  return out;
}

/** The headphones whose name holds every word of [query], those that start with it first. */
export function searchHeadphones(query: string, all: readonly Headphone[], limit = 60): Headphone[] {
  const folded = fold(query.trim());
  const words = folded.split(/\s+/).filter(Boolean);
  if (!words.length) return [];
  const place = (h: Headphone) =>
    h.folded.startsWith(folded) ? 0 : h.folded.includes(` ${words[0]}`) || h.folded.includes(`-${words[0]}`) ? 1 : 2;
  return all
    .filter((h) => words.every((word) => h.folded.includes(word)))
    .sort((a, b) => place(a) - place(b) || a.rank - b.rank || a.name.length - b.name.length || a.name.localeCompare(b.name))
    .slice(0, limit);
}

async function text(url: string): Promise<string> {
  const response = await fetch(url, { signal: AbortSignal.timeout(20_000) });
  if (!response.ok) throw new Error(`AutoEq answered ${response.status}`);
  return response.text();
}

export async function fetchHeadphones(): Promise<Headphone[]> {
  const all = parseIndex(await text(`${BASE}INDEX.md`));
  if (!all.length) throw new Error('AutoEq’s list could not be read');
  return all;
}

export async function fetchCorrection(headphone: Headphone): Promise<number[]> {
  const folder = headphone.path.split('/').at(-1)!;
  const path = `${headphone.path}/${folder} GraphicEQ.txt`.split('/').map(encodeURIComponent).join('/');
  const points = parseGraphicEq(await text(BASE + path));
  if (points.length < 8) throw new Error('AutoEq’s curve could not be read');
  return fitBands(points);
}

export type Point = [hz: number, db: number];

/** `GraphicEQ: 20 -9.9; 21 -10.0; …`. */
export function parseGraphicEq(raw: string): Point[] {
  return raw
    .slice(raw.indexOf(':') + 1)
    .split(';')
    .map((pair) => pair.trim().split(/\s+/).map(Number))
    .filter((pair): pair is Point => pair.length === 2 && pair.every(Number.isFinite) && pair[0]! > 0);
}

const SAMPLE_RATE = 48_000;

/** One filter's gain at [hz] in decibels, for the digital filters as filters.ts runs them. */
export function filterDb(kind: FilterKind, centre: number, gainDb: number, hz: number, q: number = MANUAL_Q): number {
  if (Math.abs(gainDb) <= 1e-6) return 0;
  const a = 10 ** (gainDb / 40);
  const w = Math.tan((Math.PI * Math.min(hz, SAMPLE_RATE * 0.49)) / SAMPLE_RATE) / Math.tan((Math.PI * centre) / SAMPLE_RATE);
  const s = Math.sqrt(a) / q;
  const c =
    kind === 'bell'
      ? [1, a / q, 1, 1, 1 / (a * q), 1]
      : kind === 'lowShelf'
        ? [a, a * s, a * a, a, s, 1]
        : [a * a, a * s, a, 1, s, a];
  const above = (c[2]! - c[0]! * w * w) ** 2 + (c[1]! * w) ** 2;
  const below = (c[5]! - c[3]! * w * w) ** 2 + (c[4]! * w) ** 2;
  return 10 * Math.log10(above / below);
}

/** The curve at [hz], linear between its points on a log-frequency axis, flat past its ends. */
function valueAt(points: readonly Point[], hz: number): number {
  if (hz <= points[0]![0]) return points[0]![1];
  const after = points.findIndex(([at]) => at > hz);
  if (after < 0) return points.at(-1)![1];
  const [h0, d0] = points[after - 1]!;
  const [h1, d1] = points[after]!;
  return d0 + ((d1 - d0) * Math.log(hz / h0)) / Math.log(h1 / h0);
}

/** Gaussian elimination with partial pivoting; null for a singular system. */
function solve(matrix: number[][], vector: number[]): number[] | null {
  const n = vector.length;
  const a = matrix.map((row, i) => [...row, vector[i]!]);
  for (let col = 0; col < n; col++) {
    let pivot = col;
    for (let row = col + 1; row < n; row++) if (Math.abs(a[row]![col]!) > Math.abs(a[pivot]![col]!)) pivot = row;
    if (Math.abs(a[pivot]![col]!) < 1e-12) return null;
    [a[col], a[pivot]] = [a[pivot]!, a[col]!];
    for (let row = col + 1; row < n; row++) {
      const factor = a[row]![col]! / a[col]![col]!;
      for (let k = col; k <= n; k++) a[row]![k]! -= factor * a[col]![k]!;
    }
  }
  const x = Array<number>(n).fill(0);
  for (let row = n - 1; row >= 0; row--) {
    let sum = a[row]![n]!;
    for (let k = row + 1; k < n; k++) sum -= a[row]![k]! * x[k]!;
    x[row] = sum / a[row]![row]!;
  }
  return x;
}

/**
 * The seven gains that come closest to a correction curve: a few Gauss-Newton steps on the
 * summed responses, plus a free overall level the automatic preamp takes care of.
 */
export function fitBands(points: readonly Point[]): number[] {
  const slots = SLOTS.slice(0, BANDS_HZ.length);
  const grid = Array.from({ length: 64 }, (_, i) => 25 * (16_000 / 25) ** (i / 63));
  const target = grid.map((hz) => valueAt(points, hz));
  const n = slots.length + 1;
  let x = Array<number>(n).fill(0);
  x[n - 1] = target.reduce((sum, db) => sum + db, 0) / target.length;
  for (let round = 0; round < 8; round++) {
    const jtj = Array.from({ length: n }, () => Array<number>(n).fill(0));
    const jtr = Array<number>(n).fill(0);
    grid.forEach((hz, at) => {
      let model = x[n - 1]!;
      const row = slots.map(({ kind, hz: centre }, i) => {
        model += filterDb(kind, centre, x[i]!, hz);
        return (filterDb(kind, centre, x[i]! + 0.25, hz) - filterDb(kind, centre, x[i]! - 0.25, hz)) / 0.5;
      });
      row.push(1);
      // The deepest bass and highest treble are the least certain parts of a measurement.
      const weight = hz > 10_000 || hz < 30 ? 0.4 : 1;
      for (let i = 0; i < n; i++) {
        jtr[i]! += weight * row[i]! * (target[at]! - model);
        for (let j = 0; j < n; j++) jtj[i]![j]! += weight * row[i]! * row[j]!;
      }
    });
    // A little damping keeps neighbouring bands from fighting each other.
    for (let i = 0; i < n - 1; i++) jtj[i]![i]! += 0.05;
    const step = solve(jtj, jtr);
    if (!step) break;
    const next = x.map((value, i) => (i < n - 1 ? Math.min(RANGE_DB, Math.max(-RANGE_DB, value + step[i]!)) : value + step[i]!));
    const moved = Math.max(...next.map((value, i) => Math.abs(value - x[i]!)));
    x = next;
    if (moved < 0.05) break;
  }
  return x.slice(0, n - 1).map((db) => Math.round(db * 2) / 2 || 0);
}

import { filterDb, type Point } from './autoEq';
import type { FilterKind } from './curve';

/**
 * A headphone's correction read from a file the listener has, as on the iPhone (HeadphoneCurveFile):
 * what AutoEq, squig.link and Equalizer APO write (`Preamp:` and `Filter 1: ON PK Fc 143 Hz Gain
 * -5.2 dB Q 1.10`), AutoEq's `GraphicEQ:` line, and Poweramp's presets (`.json`).
 *
 * Whatever the filters, only the curve they add up to is kept: the equalizer has seven bands of its
 * own, and a curve is what can be fitted to them.
 */
export interface CurveFile {
  /** The name written in the file, where it has one. */
  name: string | null;
  /** The curve, low to high. The overall level is left out: the equalizer makes up for its own. */
  points: Point[];
}

/** Files this size are something else; a curve takes a few kilobytes. */
export const MAX_CURVE_BYTES = 1_000_000;
/** More filters than anyone's correction has. */
const MAX_FILTERS = 64;

interface Filter {
  kind: FilterKind;
  hz: number;
  gainDb: number;
  q: number;
}

/** The text of a file picked, whichever way Windows' programs wrote it. */
export async function readCurveFile(file: File): Promise<CurveFile | null> {
  if (file.size > MAX_CURVE_BYTES) return null;
  const bytes = new Uint8Array(await file.arrayBuffer());
  const encoding = bytes[0] === 0xff && bytes[1] === 0xfe ? 'utf-16le' : bytes[0] === 0xfe && bytes[1] === 0xff ? 'utf-16be' : 'utf-8';
  return parseCurve(new TextDecoder(encoding).decode(bytes));
}

/** Null when there is no curve in it, or a flat one. */
export function parseCurve(raw: string): CurveFile | null {
  const text = raw.replace(/^\uFEFF/, '').trim();
  const read = /^[{[]/.test(text) ? poweramp(text) : equalizerApo(text);
  return read?.points.some(([, db]) => Math.abs(db - read.points[0]![1]) >= 0.1) ? read : null;
}

function equalizerApo(text: string): CurveFile | null {
  let name: string | null = null;
  const filters: Filter[] = [];
  for (const line of text.split(/\r\n|\r|\n/).map((one) => one.trim())) {
    if (line.startsWith('#')) {
      name ??= /^#+\s*name:\s*(.*)$/i.exec(line)?.[1]?.trim() || null;
      continue;
    }
    const colon = line.indexOf(':');
    if (colon < 0) continue;
    const label = line.slice(0, colon).toLowerCase();
    const rest = line.slice(colon + 1);
    if (label.startsWith('graphiceq')) {
      const points = graphic(rest);
      return points.length >= 2 ? { name, points } : null;
    }
    const filter = label.startsWith('filter') && filters.length < MAX_FILTERS && apoFilter(rest);
    if (filter) filters.push(filter);
  }
  return filters.length ? { name, points: curveOf(filters) } : null;
}

/** `20 -9.9; 21 -10.0; …` */
function graphic(text: string): Point[] {
  return text
    .split(';')
    .map((pair) => pair.trim().split(/\s+/).map(number))
    .filter((pair): pair is Point => pair.length === 2 && pair.every((n) => n !== null) && pair[0]! > 0)
    .sort((a, b) => a[0] - b[0]);
}

/** One preset, or the first of several. */
function poweramp(text: string): CurveFile | null {
  let root: unknown;
  try {
    root = JSON.parse(text);
  } catch {
    return null;
  }
  for (const preset of Array.isArray(root) ? root : [root]) {
    const { name, bands } = (preset ?? {}) as { name?: unknown; bands?: unknown };
    if (!Array.isArray(bands)) continue;
    const filters = bands.slice(0, MAX_FILTERS).map(powerampFilter).filter((filter) => filter !== null);
    if (filters.length) return { name: (typeof name === 'string' && name.trim()) || null, points: curveOf(filters) };
  }
  return null;
}

/** `ON PK Fc 143 Hz Gain -5.2 dB Q 1.10`, in any order after the kind. */
function apoFilter(text: string): Filter | null {
  const words = text.trim().split(/\s+/);
  if (words.length < 2 || words[0]!.toUpperCase() !== 'ON') return null;
  const after = (label: string) => {
    const at = words.findIndex((word) => word.toLowerCase() === label);
    const value = at < 0 ? null : number(words[at + 1]);
    return value !== null && words[at + 2]?.toLowerCase() === 'khz' ? value * 1_000 : value;
  };
  return filterOf(kindOf(words[1]!), after('fc'), after('gain'), after('q'));
}

/** Poweramp numbers its kinds; the ones that aren't a bell or a shelf are left out. */
const POWERAMP_KINDS: Partial<Record<number, FilterKind>> = { 3: 'bell', 4: 'lowShelf', 5: 'highShelf' };

function powerampFilter(band: unknown): Filter | null {
  if (!band || typeof band !== 'object') return null;
  const { enabled, type, frequency, freq, gain, q } = band as Record<string, unknown>;
  if (enabled === false) return null;
  const kind = typeof type === 'number' ? POWERAMP_KINDS[type] : typeof type === 'string' ? kindOf(type) : null;
  return filterOf(kind ?? null, number(frequency) ?? number(freq), number(gain), number(q));
}

const clamp = (value: number, low: number, high: number) => Math.min(high, Math.max(low, value));

function filterOf(kind: FilterKind | null, hz: number | null, gainDb: number | null, q: number | null): Filter | null {
  if (!kind || hz === null || gainDb === null || hz <= 0) return null;
  return { kind, hz: clamp(hz, 10, 24_000), gainDb: clamp(gainDb, -30, 30), q: q === null ? 0.707 : clamp(q, 0.1, 30) };
}

function kindOf(word: string): FilterKind | null {
  switch (word.toUpperCase()) {
    case 'PK':
    case 'PEQ':
    case 'PEAK':
    case 'PEAKING':
    case 'BELL':
      return 'bell';
    case 'LS':
    case 'LSC':
    case 'LSQ':
    case 'LSH':
    case 'LOWSHELF':
    case 'LOW_SHELF':
      return 'lowShelf';
    case 'HS':
    case 'HSC':
    case 'HSQ':
    case 'HSH':
    case 'HIGHSHELF':
    case 'HIGH_SHELF':
      return 'highShelf';
    default:
      return null;
  }
}

/** What the filters add up to, from 20 Hz to 20 kHz. */
const curveOf = (filters: readonly Filter[]): Point[] =>
  Array.from({ length: 240 }, (_, i) => {
    const hz = 20 * 1_000 ** (i / 239);
    return [hz, filters.reduce((sum, { kind, hz: centre, gainDb, q }) => sum + filterDb(kind, centre, gainDb, hz, q), 0)];
  });

/** A number with a point or a comma, as some European exports write it. */
function number(value: unknown): number | null {
  if (typeof value === 'string' && value.trim()) value = Number(value.replace(',', '.'));
  return typeof value === 'number' && Number.isFinite(value) ? value : null;
}

/**
 * One calendar month of listening on one device, as sums rather than a list of plays: the file the
 * iPhone (ReplayStore.swift) and the television (ListeningStats.kt) write, so that each reads the
 * others' as its own. Pure: files are store.ts's, and what travels between devices shared.ts's.
 */
export interface DayStats {
  ms: number;
  plays: number;
}

/** By day, `2026-12-25`. */
export type Days = Record<string, DayStats>;

export interface TrackEntry extends DayStats {
  id: string;
  title: string;
  artist: string;
  album: string | null;
  albumId: string | null;
  artistId: string | null;
  art: string | null;
  /** When it last played, Unix milliseconds. */
  last: number;
  days: Days;
  podcast: boolean;
}

/** One artist's or album's sums. */
export interface NameEntry extends DayStats {
  name: string;
  /** An album's artist. */
  sub: string | null;
  art: string | null;
  id: string | null;
  key: string | null;
  days: Days;
}

export interface Month {
  version: number;
  /** `2026-12`. */
  month: string;
  tracks: TrackEntry[];
  artists: NameEntry[];
  albums: NameEntry[];
  /** Milliseconds by hour of the day. */
  hours: number[];
  /** Milliseconds by day of the month. */
  days: Record<string, number>;
}

/** What a sample of listening says of the song. */
export interface Listened {
  id: string;
  title: string;
  /** The whole credit, as shown. */
  artist: string;
  album: string | null;
  albumId: string | null;
  artistId: string | null;
  art: string | null;
  podcast: boolean;
}

/** Generous enough that nobody reaches them by listening; the least played go first. */
const MAX_TRACKS = 600;
const MAX_NAMES = 400;

const pad = (n: number) => String(n).padStart(2, '0');
export const monthOf = (at: Date) => `${at.getFullYear()}-${pad(at.getMonth() + 1)}`;
export const dayOf = (at: Date) => `${monthOf(at)}-${pad(at.getDate())}`;

export const isMonth = (text: unknown): text is string => typeof text === 'string' && /^\d{4}-(0[1-9]|1[0-2])$/.test(text);

/**
 * Who a song is credited to on the artists' chart: the first name of the credit. Split on
 * punctuation and "feat.", never on "and" or "with", which are as often part of a band's name.
 */
export function primaryArtist(credit: string): string {
  const name = credit.split(/\s*,\s*|\s+&\s+|\s+x\s+|\s+feat\.?\s+|\s+ft\.?\s+|\s+featuring\s+/i).find((part) => part.trim());
  return (name ?? credit).trim();
}

const SEPARATOR = '\u001f';
export const artistKey = (name: string) => primaryArtist(name).toLowerCase();
export const titleKey = (name: string, artist: string | null) => (name + SEPARATOR + (artist ?? '')).toLowerCase();
/** An album by its id, which holds whatever the credit says, or by title and artist. */
export const albumKey = (entry: Pick<NameEntry, 'id' | 'name' | 'sub'>) => entry.id ?? titleKey(entry.name, entry.sub);

export const emptyMonth = (month: string): Month => ({
  version: 1,
  month,
  tracks: [],
  artists: [],
  albums: [],
  hours: Array<number>(24).fill(0),
  days: {},
});

/** Everything played in the month. Only ever grows on the device that plays it. */
export const totalMs = (month: Month) => Object.values(month.days).reduce((sum, ms) => sum + ms, 0);

// ---- Reading a file ----------------------------------------------------------------

type Raw = Record<string, unknown>;
const text = (value: unknown) => (typeof value === 'string' && value ? value : null);
const count = (value: unknown) => (typeof value === 'number' && Number.isFinite(value) && value > 0 ? Math.round(value) : 0);
const rows = (value: unknown) => (Array.isArray(value) ? value.filter((row): row is Raw => !!row && typeof row === 'object') : []);

function readDays(value: unknown): Days {
  const days: Days = {};
  if (value && typeof value === 'object') {
    for (const [day, stats] of Object.entries(value as Record<string, Raw | null>)) {
      if (/^\d{4}-\d\d-\d\d$/.test(day) && stats) days[day] = { ms: count(stats.ms), plays: count(stats.plays) };
    }
  }
  return days;
}

const readName = (row: Raw): NameEntry => ({
  name: text(row.name) ?? '',
  sub: text(row.sub),
  art: text(row.art),
  id: text(row.id),
  ms: count(row.ms),
  plays: count(row.plays),
  key: text(row.key),
  days: readDays(row.days),
});

/** Throws when [json] isn't a month. What another version added is left out. */
export function parseMonth(json: string): Month {
  const raw = JSON.parse(json) as Raw | null;
  if (!raw || !isMonth(raw.month)) throw new Error('This isn’t a month of listening');
  const hours = Array.isArray(raw.hours) ? raw.hours : [];
  const days = raw.days && typeof raw.days === 'object' ? (raw.days as Raw) : {};
  return {
    version: count(raw.version) || 1,
    month: raw.month,
    tracks: rows(raw.tracks).flatMap((row) => {
      const id = text(row.id);
      if (!id) return [];
      return {
        id,
        title: text(row.title) ?? '',
        artist: text(row.artist) ?? '',
        album: text(row.album),
        albumId: text(row.albumId),
        artistId: text(row.artistId),
        art: text(row.art),
        ms: count(row.ms),
        plays: count(row.plays),
        last: count(row.last),
        days: readDays(row.days),
        podcast: row.podcast === true,
      };
    }),
    artists: rows(raw.artists).map(readName),
    albums: rows(raw.albums).map(readName),
    hours: Array.from({ length: 24 }, (_, hour) => count(hours[hour])),
    days: Object.fromEntries(Object.entries(days).flatMap(([day, ms]) => (/^\d{1,2}$/.test(day) ? [[day, count(ms)]] : []))),
  };
}

const compare = (a: string, b: string) => (a < b ? -1 : a > b ? 1 : 0);
const sortedDays = (days: Days): Days => Object.fromEntries(Object.entries(days).sort(([a], [b]) => compare(a, b)));

/** The month as text, its rows in a fixed order: an unchanged month always reads the same. */
export function writeMonth(month: Month): string {
  const names = (entries: NameEntry[], key: (entry: NameEntry) => string) =>
    entries
      .map((entry) => ({ ...entry, key: key(entry), days: sortedDays(entry.days) }))
      .sort((a, b) => compare(a.key, b.key));
  return JSON.stringify({
    ...month,
    tracks: [...month.tracks].sort((a, b) => compare(a.id, b.id)).map((track) => ({ ...track, days: sortedDays(track.days) })),
    artists: names(month.artists, (entry) => artistKey(entry.name)),
    albums: names(month.albums, albumKey),
  } satisfies Month);
}

// ---- Adding to it --------------------------------------------------------------------

/** The month being written to, with its rows at hand: a song playing adds to it every few seconds. */
export class OpenMonth {
  readonly key: string;
  private readonly tracks: Map<string, TrackEntry>;
  private readonly artists: Map<string, NameEntry>;
  private readonly albums: Map<string, NameEntry>;
  private readonly hours: number[];
  private readonly days: Record<string, number>;

  constructor(month: Month) {
    this.key = month.month;
    this.tracks = new Map(month.tracks.map((track) => [track.id, track]));
    this.artists = new Map(month.artists.map((entry) => [artistKey(entry.name), entry]));
    this.albums = new Map(month.albums.map((entry) => [albumKey(entry), entry]));
    this.hours = [...month.hours];
    this.days = { ...month.days };
  }

  /** Adds [ms] of [song], heard at [at]; [play] once per listen, when enough of it has gone by. */
  add(song: Listened, ms: number, play: boolean, at: Date): void {
    const day = dayOf(at);
    const plays = play ? 1 : 0;
    const count = (entry: DayStats & { days: Days }) => {
      entry.ms += ms;
      entry.plays += plays;
      const today = (entry.days[day] ??= { ms: 0, plays: 0 });
      today.ms += ms;
      today.plays += plays;
    };

    let track = this.tracks.get(song.id);
    if (!track) {
      track = { ...song, ms: 0, plays: 0, last: 0, days: {} };
      this.tracks.set(song.id, track);
    }
    count(track);
    track.last = at.getTime();
    // Filled in as it becomes known: the look-up that finds the album lands while the song plays.
    track.album ??= song.album;
    track.albumId ??= song.albumId;
    track.artistId ??= song.artistId;
    track.art ??= song.art;
    track.podcast ||= song.podcast;

    const named = (rows: Map<string, NameEntry>, key: string, name: string, sub: string | null, id: string | null) => {
      let entry = rows.get(key);
      if (!entry) {
        entry = { name, sub, art: song.art, id: null, ms: 0, plays: 0, key: null, days: {} };
        rows.set(key, entry);
      }
      count(entry);
      entry.id ??= id;
      entry.art ??= song.art;
    };
    // An episode is billed to its show, which is nobody's favourite artist.
    if (!song.podcast) {
      const artist = primaryArtist(song.artist);
      if (artist) named(this.artists, artistKey(artist), artist, null, song.artistId);
      const album = song.album?.trim();
      if (album) named(this.albums, albumKey({ id: song.albumId, name: album, sub: song.artist }), album, song.artist, song.albumId);
    }

    this.hours[at.getHours()]! += ms;
    this.days[at.getDate()] = (this.days[at.getDate()] ?? 0) + ms;
  }

  snapshot(): Month {
    const most = <T extends DayStats>(rows: Map<string, T>, limit: number) => {
      const all = [...rows.values()];
      return all.length <= limit ? all : all.sort((a, b) => b.ms - a.ms).slice(0, limit);
    };
    return {
      ...emptyMonth(this.key),
      tracks: most(this.tracks, MAX_TRACKS),
      artists: most(this.artists, MAX_NAMES),
      albums: most(this.albums, MAX_NAMES),
      hours: [...this.hours],
      days: { ...this.days },
    };
  }
}

// ---- Two copies of one month -----------------------------------------------------------

/**
 * Two copies of the *same device's* month as one: for each day, the fuller of the two. Never for
 * two devices, whose plays add up instead. Doing it twice changes nothing.
 */
export function raised(mine: Month, theirs: Month): Month {
  if (mine.month !== theirs.month) return mine;
  const raise = <T extends DayStats & { days: Days }>(a: T, b: T): Pick<T, 'ms' | 'plays' | 'days'> => {
    const days: Days = {};
    for (const day of new Set([...Object.keys(a.days), ...Object.keys(b.days)])) {
      days[day] = {
        ms: Math.max(a.days[day]?.ms ?? 0, b.days[day]?.ms ?? 0),
        plays: Math.max(a.days[day]?.plays ?? 0, b.days[day]?.plays ?? 0),
      };
    }
    // Plus whatever no day accounts for: months from before the rows kept their days.
    const dated = (of: Days, what: keyof DayStats) => Object.values(of).reduce((sum, stats) => sum + stats[what], 0);
    const total = (what: keyof DayStats) => dated(days, what) + Math.max(0, a[what] - dated(a.days, what), b[what] - dated(b.days, what));
    return { ms: total('ms'), plays: total('plays'), days };
  };
  const together = <T>(a: T[], b: T[], key: (row: T) => string, join: (a: T, b: T) => T): T[] => {
    const all = new Map(a.map((row) => [key(row), row]));
    for (const row of b) {
      const here = all.get(key(row));
      all.set(key(row), here ? join(here, row) : row);
    }
    return [...all.values()];
  };
  const name = (a: NameEntry, b: NameEntry): NameEntry => ({ ...a, ...raise(a, b), art: a.art ?? b.art, id: a.id ?? b.id });
  return {
    ...mine,
    tracks: together(mine.tracks, theirs.tracks, (track) => track.id, (a, b) => ({
      ...a,
      ...raise(a, b),
      last: Math.max(a.last, b.last),
      album: a.album ?? b.album,
      albumId: a.albumId ?? b.albumId,
      artistId: a.artistId ?? b.artistId,
      art: a.art ?? b.art,
      podcast: a.podcast || b.podcast,
    })),
    artists: together(mine.artists, theirs.artists, (entry) => artistKey(entry.name), name),
    albums: together(mine.albums, theirs.albums, (entry) => titleKey(entry.name, entry.sub), name),
    hours: mine.hours.map((ms, hour) => Math.max(ms, theirs.hours[hour] ?? 0)),
    days: Object.fromEntries(
      [...new Set([...Object.keys(mine.days), ...Object.keys(theirs.days)])].map((day) => [day, Math.max(mine.days[day] ?? 0, theirs.days[day] ?? 0)]),
    ),
  };
}

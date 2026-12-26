import { albumKey, artistKey, dayOf, monthOf, primaryArtist, titleKey, type DayStats, type Days, type Month, type NameEntry, type TrackEntry } from './month';

/** The Replay: every device's months added together, in the order the charts show them. */
export const PERIODS = ['week', 'month', 'year', 'always'] as const;
export type Period = (typeof PERIODS)[number];

export interface RankedSong extends DayStats {
  id: string;
  title: string;
  artist: string;
  album: string | null;
  albumId: string | null;
  artistId: string | null;
  art: string | null;
}

export interface Ranked extends DayStats {
  title: string;
  subtitle: string | null;
  art: string | null;
  browseId: string | null;
}

export interface Summary {
  period: Period;
  totalMs: number;
  totalPlays: number;
  /** The first of each chart; the counts below are of everything. */
  songs: RankedSong[];
  artists: Ranked[];
  albums: Ranked[];
  genres: Ranked[];
  distinctSongs: number;
  distinctArtists: number;
  distinctAlbums: number;
  /** The hour of the day with the most listening. */
  peakHour: number | null;
  /** `2026-12-25`. */
  busiestDay: string | null;
  busiestDayMs: number;
  /** The first month of all with any listening, whatever the period. */
  since: string | null;
}

/** What is known of an artist beyond the name (artists.ts). */
export interface ArtistFacts {
  image: string | null;
  browseId: string | null;
  genres: string[];
}

/** Past this much for each play, a song without an album is an episode or a long mix. */
const LONG_LISTEN_MS = 20 * 60_000;

/** Months recorded before episodes were told apart are judged by their shape. */
const isEpisode = (track: TrackEntry) => track.podcast || (!track.album && !track.albumId && track.ms >= LONG_LISTEN_MS * Math.max(1, track.plays));

/** A file has a different address on every device: the same song on two is one row. */
const songKey = (track: TrackEntry) => (/^(content|file|local):/.test(track.id) ? `local\u001f${titleKey(track.title, track.artist)}` : track.id);

function addDays(into: Days, from: Days): void {
  for (const [day, { ms, plays }] of Object.entries(from)) {
    const here = into[day];
    into[day] = { ms: (here?.ms ?? 0) + ms, plays: (here?.plays ?? 0) + plays };
  }
}

function add<T extends TrackEntry | NameEntry>(rows: Map<string, T>, key: string, row: T): void {
  const here = rows.get(key);
  if (!here) {
    rows.set(key, { ...row, days: { ...row.days } });
    return;
  }
  here.ms += row.ms;
  here.plays += row.plays;
  addDays(here.days, row.days);
  here.art ??= row.art;
  if ('last' in here && 'last' in row) {
    here.last = Math.max(here.last, row.last);
    here.podcast ||= row.podcast;
    here.album ??= row.album;
    here.albumId ??= row.albumId;
    here.artistId ??= row.artistId;
  } else if ('sub' in here && 'sub' in row) {
    here.id ??= row.id;
  }
}

/** The days a week covers, from Monday; null for the periods made of whole months. */
function daysOf(period: Period, today: Date): Set<string> | null {
  if (period !== 'week') return null;
  const days = new Set<string>();
  for (let back = (today.getDay() + 6) % 7; back >= 0; back--) days.add(dayOf(new Date(today.getFullYear(), today.getMonth(), today.getDate() - back)));
  return days;
}

/** Whether [month] has anything to do with [period]. */
export function covers(period: Period, month: string, today: Date): boolean {
  if (period === 'always') return true;
  if (period === 'year') return month.startsWith(`${today.getFullYear()}-`);
  if (period === 'month') return month === monthOf(today);
  return [...daysOf(period, today)!].some((day) => day.startsWith(month));
}

/** What [row] comes to within [days]. A row that never kept its days counts whole. */
function within(row: DayStats & { days: Days }, days: Set<string> | null): DayStats {
  if (!days || !Object.keys(row.days).length) return { ms: row.ms, plays: row.plays };
  const sum = { ms: 0, plays: 0 };
  for (const [day, stats] of Object.entries(row.days)) {
    if (!days.has(day)) continue;
    sum.ms += stats.ms;
    sum.plays += stats.plays;
  }
  return sum;
}

const byTime = (a: DayStats, b: DayStats) => b.ms - a.ms || b.plays - a.plays;

/** By time and plays together, so a short song on repeat isn't buried under one long mix. */
function rankSongs<T extends DayStats>(songs: T[]): T[] {
  const most = (what: keyof DayStats) => songs.reduce((top, song) => Math.max(top, song[what]), 1);
  const topMs = most('ms');
  const topPlays = most('plays');
  const score = (song: DayStats) => song.ms / topMs + song.plays / topPlays;
  return songs.sort((a, b) => score(b) - score(a) || byTime(a, b));
}

export function summarize(
  period: Period,
  months: Iterable<Month>,
  since: string | null,
  today: Date,
  length: number,
  factsOf: (artist: string) => ArtistFacts | null,
): Summary {
  const days = daysOf(period, today);
  const tracks = new Map<string, TrackEntry>();
  const artists = new Map<string, NameEntry>();
  const albums = new Map<string, NameEntry>();
  const hours = Array<number>(24).fill(0);
  const byDay = new Map<string, number>();
  for (const month of months) {
    for (const track of month.tracks) add(tracks, songKey(track), track);
    // Older builds filed an artist under the whole credit.
    for (const entry of month.artists) add(artists, artistKey(entry.name), { ...entry, name: primaryArtist(entry.name) });
    for (const entry of month.albums) add(albums, albumKey(entry), entry);
    month.hours.forEach((ms, hour) => (hours[hour]! += ms));
    for (const [day, ms] of Object.entries(month.days)) {
      const date = `${month.month}-${day.padStart(2, '0')}`;
      if (!days || days.has(date)) byDay.set(date, (byDay.get(date) ?? 0) + ms);
    }
  }

  const heard = [...tracks.values()].map((track) => ({ track, ...within(track, days) })).filter(({ ms }) => ms > 0);
  // An episode is listening, so its minutes count, but it isn't a song.
  const episodes = heard.filter(({ track }) => isEpisode(track));
  const songs = rankSongs(heard.filter(({ track }) => !isEpisode(track)));
  // A name that only ever fronts episodes is a show.
  const musicians = new Set(songs.map(({ track }) => artistKey(track.artist)));
  const shows = new Set(episodes.map(({ track }) => artistKey(track.artist)).filter((name) => !musicians.has(name)));

  const rank = (entries: Iterable<NameEntry>) =>
    [...entries]
      .map((entry) => ({ entry, ...within(entry, days) }))
      .filter(({ ms }) => ms > 0)
      .sort(byTime);
  const rankedArtists = rank([...artists].filter(([key]) => !shows.has(key)).map(([, entry]) => entry)).map(({ entry, ms, plays }): Ranked => {
    const facts = factsOf(entry.name);
    return { title: entry.name, subtitle: null, art: facts?.image ?? entry.art, browseId: entry.id ?? facts?.browseId ?? null, ms, plays };
  });

  // One record has more than one id, and none in the months from before albums had theirs.
  const releases = new Map<string, NameEntry>();
  for (const entry of [...albums.values()].sort((a, b) => Number(!!b.id) - Number(!!a.id) || b.ms - a.ms)) add(releases, titleKey(entry.name, entry.sub), entry);
  const rankedAlbums = rank(releases.values()).map(
    ({ entry, ms, plays }): Ranked => ({ title: entry.name, subtitle: entry.sub, art: entry.art, browseId: entry.id, ms, plays }),
  );

  const genres = new Map<string, Ranked>();
  for (const { title, ms, plays } of rankedArtists) {
    for (const genre of factsOf(title)?.genres ?? []) {
      const here = genres.get(genre) ?? { title: genre, subtitle: null, art: null, browseId: null, ms: 0, plays: 0 };
      genres.set(genre, { ...here, ms: here.ms + ms, plays: here.plays + plays });
    }
  }

  const sum = (rows: DayStats[], what: keyof DayStats) => rows.reduce((total, row) => total + row[what], 0);
  const busiest = [...byDay].reduce<[string, number] | null>((top, day) => (day[1] > (top?.[1] ?? 0) ? day : top), null);
  const loudest = Math.max(...hours);
  return {
    period,
    totalMs: sum(songs, 'ms') + sum(episodes, 'ms'),
    totalPlays: sum(songs, 'plays'),
    songs: songs.slice(0, length).map(({ track, ms, plays }) => ({
      id: track.id,
      title: track.title,
      artist: track.artist,
      album: track.album,
      albumId: track.albumId,
      artistId: track.artistId,
      art: track.art,
      ms,
      plays,
    })),
    artists: rankedArtists.slice(0, length),
    albums: rankedAlbums.slice(0, length),
    genres: [...genres.values()].sort(byTime).slice(0, length),
    distinctSongs: songs.length,
    distinctArtists: rankedArtists.length,
    distinctAlbums: rankedAlbums.length,
    peakHour: loudest > 0 ? hours.indexOf(loudest) : null,
    busiestDay: busiest?.[0] ?? null,
    busiestDayMs: busiest?.[1] ?? 0,
    since,
  };
}

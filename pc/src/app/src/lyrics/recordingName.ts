import { line, type LyricLine } from './model';

/**
 * A song's title and artist taken apart, so that what a lyrics database found
 * can be told from another song, or another recording of the same one, before
 * its words are shown. The iPhone's RecordingName.swift, rule for rule.
 */

const BRACKETED = /[([（][^)\]）]*[)\]）]/g;
const DASH = /[ \t]+[-–—][ \t]+/;
/** YouTube Music joins the artists with its own language's "and". */
const ARTIST_SEPARATORS = /\s*(?:[()[\]（）]|,|&|;|\/|、|・|\s+(?:and|e|y|et|und|x|with|feat\.?|ft\.?)\s+)\s*/i;
/** Bracket words that make it a different recording, not a different label. */
const VERSION_WORDS = new Set([
  'live', 'remix', 'remixed', 'mix', 'acoustic', 'unplugged', 'instrumental', 'karaoke', 'cappella', 'acapella',
  'demo', 'edit', 'version', 'cover', 'sped', 'slowed', 'reverb', 'nightcore', 'lofi', 'orchestral', 'extended',
]);
const LENGTH_WORDS = new Set(['mix', 'edit', 'version', 'extended']);

/** Lower case, accents and apostrophes off ("ROSÉ" is "rose", "Don't" is "dont"), letters and digits only. */
export const normalized = (value: string): string =>
  value
    .normalize('NFD')
    .replace(/[\p{Mn}'’‘`´]/gu, '')
    .toLowerCase()
    .replace(/[^\p{L}\p{N}]+/gu, ' ')
    .trim();

/** Whether a normalized name is in Latin letters, and so can be compared: a Chinese database may file a song under another script. */
export const isLatin = (name: string): boolean => name.length > 0 && [...name].every((c) => c.codePointAt(0)! < 0x250);

/** One name inside another run together, long enough not to be chance. */
const holds = (long: string, short: string): boolean => {
  const name = short.replaceAll(' ', '');
  return [...name].length >= 4 && long.replaceAll(' ', '').includes(name);
};
const overlap = (a: Set<string>, b: Set<string>): boolean => [...a].some((x) => b.has(x));
const same = (a: Set<string>, b: Set<string>): boolean => a.size === b.size && [...a].every((x) => b.has(x));

export class RecordingName {
  /** "Song (Live) - 2011 Remaster" → "song". */
  readonly core: string;
  /** The version words in the parts `core` leaves out: "live", "remix"… */
  readonly versions: Set<string>;
  readonly artists: Set<string>;
  /** What follows a " - ", what a bracket holds: an upload is often "Artist - Title", and a song can carry its better known name in brackets. */
  private readonly otherNames: Set<string>;
  /** "Artist" of an "Artist - Title" upload, whose channel may be a label's. */
  private readonly leadingArtist: string | null;

  constructor(title: string, artist: string) {
    const stripped = title.replace(BRACKETED, ' ');
    const dash = DASH.exec(stripped);
    const head = normalized(dash ? stripped.slice(0, dash.index) : stripped);
    const tail = dash ? stripped.slice(dash.index + dash[0].length) : null;
    const asides = [...(title.match(BRACKETED) ?? []), tail ?? ''];
    this.core = head || normalized(title);
    this.versions = new Set(normalized(asides.join(' ')).split(' ').filter((w) => VERSION_WORDS.has(w)));
    this.artists = new Set(artist.split(ARTIST_SEPARATORS).map(normalized).filter(Boolean));
    this.otherNames = new Set(asides.map(normalized).filter(Boolean));
    this.leadingArtist = tail !== null && head ? head : null;
  }

  /** This very recording by name: same title, same version words, an artist in common. For an answer other sources will build on. */
  isSame(other: RecordingName): boolean {
    return other.core === this.core && this.isSameVersion(other) && (!this.artists.size || overlap(other.artists, this.artists));
  }

  isSameVersion(other: RecordingName): boolean {
    return same(other.versions, this.versions);
  }

  /** This song, in whatever version: the titles agree, and so do the artists where both are known. */
  isSameSong(other: RecordingName): boolean {
    return this.sharesTitle(other) && this.sharesArtist(other);
  }

  sharesTitle(other: RecordingName): boolean {
    return this.core === other.core || other.otherNames.has(this.core) || this.otherNames.has(other.core);
  }

  /** Whether a name on one side is on the other. A channel counts for its artist ("QueenVEVO"). */
  sharesArtist(other: RecordingName): boolean {
    if (!this.artists.size || !other.artists.size) return true;
    const mine = new Set([...this.artists, ...(this.leadingArtist ? [this.leadingArtist] : [])]);
    const theirs = new Set([...other.artists, ...(other.leadingArtist ? [other.leadingArtist] : [])]);
    return overlap(mine, theirs) || [...mine].some((a) => [...theirs].some((b) => holds(a, b) || holds(b, a)));
  }

  /**
   * Whether the two are sung differently: one is live, a remix, a cover… and
   * the other isn't. "Edit", "version", "mix" and "extended" are left to the
   * length: they are as often a label's word for the ordinary recording.
   */
  isOtherTake(other: RecordingName): boolean {
    const sung = (name: RecordingName) => new Set([...name.versions].filter((w) => !LENGTH_WORDS.has(w)));
    return !same(sung(this), sung(other));
  }

  get hasLatinArtists(): boolean {
    return [...this.artists].every(isLatin);
  }
}

/**
 * The words alone, for lyrics of the right song timed on another recording of
 * it: shown without times they are right, and scrolled at the wrong moment
 * they are not. One break between two verses is kept.
 */
export function withoutTimes(lines: LyricLine[]): LyricLine[] {
  const words = lines.map((l) => line(0, l.text));
  const kept = words.filter((l, i) => l.text || (i > 0 && words[i - 1]!.text));
  return kept.at(-1)?.text === '' ? kept.slice(0, -1) : kept;
}

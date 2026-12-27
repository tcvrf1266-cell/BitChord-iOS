import { readFileSync } from 'node:fs';
import { writeFileAtomic } from '../appPaths';
import type { ArtistFacts } from './summary';

/**
 * What the Replay shows of an artist beyond the name: a picture and a page from YouTube Music,
 * genres from MusicBrainz. Asked once for each artist, slowly and in the background, and kept.
 * MusicBrainz is sent the name and nothing else, and only while the listener leaves it on.
 */
interface Known extends ArtistFacts {
  /** When each half was last asked for, Unix milliseconds. */
  cardAt: number;
  genresAt: number;
}

export type Card = Pick<ArtistFacts, 'image' | 'browseId'>;

interface Sources {
  /** The artist called exactly this on YouTube Music; null when there is none, undefined when it couldn't be asked. */
  card(name: string): Promise<Card | null | undefined>;
  /** MusicBrainz's answer to a search, or null when it couldn't be had. */
  genres(query: string): Promise<string | null>;
  genresOn(): boolean;
}

const RETRY_MS = 14 * 24 * 3_600_000;
/** MusicBrainz takes one request a second. */
const SPACING_MS = 1_500;
const MAX_ARTISTS = 4_000;
const MAX_NAME = 120;
const GENRES_EACH = 2;

const keyOf = (name: string) => name.trim().toLowerCase();

export class Artists {
  private known: Map<string, Known> | null = null;
  private readonly waiting = new Map<string, string>();
  private working = false;

  constructor(
    private readonly file: string,
    private readonly sources: Sources,
    /** Something was learnt, and there is a pause before the next. */
    private readonly learnt: () => void,
    private readonly sleep: (ms: number) => Promise<void> = (ms) => new Promise((done) => setTimeout(done, ms)),
  ) {}

  private get all(): Map<string, Known> {
    if (this.known) return this.known;
    try {
      this.known = new Map(Object.entries(JSON.parse(readFileSync(this.file, 'utf8')) as Record<string, Known>));
    } catch {
      this.known = new Map();
    }
    return this.known;
  }

  factsOf = (name: string): ArtistFacts | null => {
    const known = this.all.get(keyOf(name));
    if (!known) return null;
    return { image: known.image, browseId: known.browseId, genres: this.sources.genresOn() ? known.genres : [] };
  };

  private lacks(name: string): { card: boolean; genres: boolean } {
    const known = this.all.get(keyOf(name));
    const old = (at: number | undefined) => Date.now() - (at ?? 0) > RETRY_MS;
    return {
      card: !known?.browseId && old(known?.cardAt),
      genres: this.sources.genresOn() && !known?.genres.length && old(known?.genresAt),
    };
  }

  /** [name] was played, or is on the page: what is missing of them is looked up. */
  noticed(name: string): void {
    const key = keyOf(name);
    if (!key || key.length > MAX_NAME || this.waiting.has(key)) return;
    const { card, genres } = this.lacks(name);
    if (!card && !genres) return;
    this.waiting.set(key, name.trim());
    if (!this.working) void this.work();
  }

  private async work(): Promise<void> {
    this.working = true;
    for (const [key, name] of this.waiting) {
      const { card, genres } = this.lacks(name);
      const next: Known = { image: null, browseId: null, genres: [], cardAt: 0, genresAt: 0, ...this.all.get(key) };
      const before = JSON.stringify(next);
      if (card) {
        const found = await this.sources.card(name).catch(() => undefined);
        if (found !== undefined) Object.assign(next, found, { cardAt: Date.now() });
      }
      if (genres) {
        const answer = await this.sources.genres(musicBrainzQuery(name)).catch(() => null);
        if (answer !== null) Object.assign(next, { genres: genresIn(answer, name), genresAt: Date.now() });
      }
      if (JSON.stringify(next) !== before) {
        this.all.set(key, next);
        this.save();
        this.learnt();
      }
      await this.sleep(SPACING_MS);
      this.waiting.delete(key);
    }
    this.working = false;
  }

  private save(): void {
    const latest = ({ cardAt, genresAt }: Known) => Math.max(cardAt, genresAt);
    if (this.all.size > MAX_ARTISTS) this.known = new Map([...this.all].sort(([, a], [, b]) => latest(b) - latest(a)).slice(0, MAX_ARTISTS));
    writeFileAtomic(this.file, JSON.stringify(Object.fromEntries(this.all)));
  }
}

// ---- MusicBrainz ----------------------------------------------------------------------

/** Exactly this name, as a phrase. */
export const musicBrainzQuery = (name: string) => `artist:"${name.trim().replaceAll('\\', '\\\\').replaceAll('"', '\\"')}"`;

/**
 * The genres of the artist called [name] in MusicBrainz's [answer], the most voted first. A search
 * always finds somebody: only an artist of exactly this name counts, and the first is the one
 * people mean.
 */
export function genresIn(answer: string, name: string): string[] {
  interface Artist {
    name?: string;
    'sort-name'?: string;
    aliases?: { name?: string }[];
    tags?: { name?: string; count?: number }[];
  }
  let artists: Artist[];
  try {
    artists = (JSON.parse(answer) as { artists?: Artist[] }).artists ?? [];
  } catch {
    return [];
  }
  const match = artists.find((artist) =>
    [artist.name, artist['sort-name'], ...(artist.aliases ?? []).map((alias) => alias.name)].some((known) => known && keyOf(known) === keyOf(name)),
  );
  const tags = [...(match?.tags ?? [])].sort((a, b) => (b.count ?? 0) - (a.count ?? 0));
  return [...new Set(tags.flatMap((tag) => genreOf(tag.name ?? '') ?? []))].slice(0, GENRES_EACH);
}

const plain = (tag: string) =>
  tag
    .toLowerCase()
    .replaceAll('-', ' ')
    .replaceAll('&', 'and')
    .replace(/[^a-z0-9 ]/g, '')
    .replace(/\s+/g, ' ')
    .trim();

/** People tag artists with countries and "seen live" too: only these are genres. */
const GENRES = `
  Pop, Rock, Hip-Hop, Rap, R&B, Soul, Funk, Jazz, Blues, Country, Folk, Indie, Indie Pop, Indie Rock, Alternative, Alternative Rock, Metal,
  Heavy Metal, Punk, Punk Rock, Hardcore, Electronic, House, Deep House, Techno, Trance, Dubstep, Drum & Bass, EDM, Ambient, Lo-Fi,
  Synthpop, Disco, Classical, Opera, Soundtrack, Instrumental, Acoustic, Reggae, Reggaeton, Dancehall, Ska, Latin, Salsa, Bossa Nova,
  Afrobeats, Afrobeat, K-Pop, J-Pop, J-Rock, C-Pop, Bollywood, Punjabi, Desi, Bhangra, Hindi, Sufi, Ghazal, Singer-Songwriter, Emo, Grunge,
  Shoegaze, Psychedelic, Progressive Rock, Hard Rock, Garage Rock, Post-Punk, New Wave, Gospel, Christian, World, Experimental, Trap, Drill,
  Grime, Phonk, Hyperpop, Chillout, Downtempo, Jungle, Garage, Bluegrass, Americana, Swing, Big Band, Motown, Britpop, Dream Pop, Art Pop,
  Noise, Industrial, Gothic, Doom Metal, Black Metal, Death Metal, Thrash Metal, Metalcore, Post-Rock, Math Rock, Jam Band, Surf Rock,
  Rockabilly, Boom Bap, Cloud Rap, Conscious Hip Hop, West Coast Rap, East Coast Rap
`;

/** Other names of the same genres. */
const ALSO: Record<string, string> = {
  'R&B': 'rnb, r and b, rhythm and blues, contemporary randb',
  'Hip-Hop': 'hiphop, hip hop rap, underground hip hop',
  'Lo-Fi': 'lofi, lo fi hip hop, chillhop',
  'K-Pop': 'kpop, korean',
  'J-Pop': 'jpop',
  'J-Rock': 'jrock',
  'C-Pop': 'cpop',
  'Drum & Bass': 'dnb, drum n bass, drumandbass',
  'Electronic': 'electronica, electro, dance',
  'Synthpop': 'electropop, synth pop',
  'Indie Rock': 'indierock',
  'Indie Pop': 'indiepop',
  'Alternative Rock': 'alt rock, altrock',
  'Singer-Songwriter': 'singersongwriter',
  'Pop': 'female vocalists',
  'Bollywood': 'hindi pop, filmi',
  'Desi': 'indian',
  'Afrobeats': 'afro beats, afropop, amapiano',
  'Reggaeton': 'regueton',
  'Latin': 'latin pop',
  'Downtempo': 'trip hop',
  'Metal': 'nu metal',
  'Rock': 'classic rock, soft rock, pop rock',
  'Punk': 'pop punk',
  'Hardcore': 'hardcore punk',
  'Classical': 'orchestral',
  'Soundtrack': 'film score, score, ost',
  'Chillout': 'chill, chillwave',
  'Christian': 'worship',
  'Rap': 'rap rock, gangsta rap',
};

const NAMES = new Map([
  ...GENRES.split(',').map((genre) => [plain(genre), genre.trim().replace(/\s+/g, ' ')] as const),
  ...Object.entries(ALSO).flatMap(([genre, others]) => others.split(', ').map((other) => [other, genre] as const)),
]);

export const genreOf = (tag: string): string | null => NAMES.get(plain(tag)) ?? null;

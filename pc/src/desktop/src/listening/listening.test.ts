import { mkdtempSync, readFileSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { deflateRawSync } from 'node:zlib';
import { describe, expect, test, vi } from 'vitest';
import type { Remote, RemoteFile } from '../profile/drive';
import { Artists, genreOf, genresIn, musicBrainzQuery } from './artists';
import { emptyMonth, OpenMonth, parseMonth, primaryArtist, raised, totalMs, writeMonth, type Listened, type Month } from './month';
import { planMonths, SharedListening, type SharedMonth } from './shared';
import { ListeningStore } from './store';
import { summarize, type Period } from './summary';

vi.mock('electron', () => ({ app: { getPath: () => '/nowhere' } }));

const MINUTE = 60_000;
const song = (id: string, over: Partial<Listened> = {}): Listened => ({
  id,
  title: `Song ${id}`,
  artist: 'Mina',
  artistId: 'UCmina',
  album: 'Album',
  albumId: 'MPREb_1',
  art: null,
  podcast: false,
  ...over,
});
const folder = () => mkdtempSync(join(tmpdir(), 'listening-'));

function month(key: string, plays: [Listened, minutes: number, at: Date][]): Month {
  const open = new OpenMonth(emptyMonth(key));
  for (const [what, minutes, at] of plays) open.add(what, minutes * MINUTE, true, at);
  return open.snapshot();
}

const charts = (period: Period, months: Month[], today: Date) => summarize(period, months, null, today, 5, () => null);

describe('a month', () => {
  test('counts a song, its lead artist, its album, the hour and the day', () => {
    const at = new Date(2026, 11, 24, 21, 30);
    const one = month('2026-12', [
      [song('a', { artist: 'Mina & Lucio Dalla' }), 3, at],
      [song('a', { artist: 'Mina & Lucio Dalla' }), 2, at],
    ]);
    expect(one.tracks).toMatchObject([{ id: 'a', ms: 5 * MINUTE, plays: 2, days: { '2026-12-24': { ms: 5 * MINUTE, plays: 2 } }, last: at.getTime() }]);
    expect(one.artists).toMatchObject([{ name: 'Mina', ms: 5 * MINUTE, plays: 2, id: 'UCmina' }]);
    expect(one.albums).toMatchObject([{ name: 'Album', sub: 'Mina & Lucio Dalla', ms: 5 * MINUTE }]);
    expect(one.hours[21]).toBe(5 * MINUTE);
    expect(one.days).toEqual({ 24: 5 * MINUTE });
    expect(totalMs(one)).toBe(5 * MINUTE);
  });

  test('takes the album found while the song plays', () => {
    const at = new Date(2026, 11, 24);
    const open = new OpenMonth(emptyMonth('2026-12'));
    open.add(song('a', { album: null, albumId: null }), 1_000, false, at);
    open.add(song('a'), 1_000, false, at);
    expect(open.snapshot().tracks).toMatchObject([{ album: 'Album', albumId: 'MPREb_1', ms: 2_000, plays: 0 }]);
  });

  test('an episode has minutes but no artist', () => {
    const one = month('2026-12', [[song('e', { podcast: true }), 40, new Date(2026, 11, 2)]]);
    expect(one.artists).toEqual([]);
    expect(one.albums).toEqual([]);
    expect(totalMs(one)).toBe(40 * MINUTE);
  });

  test('reads the file of the television, whose empty fields are written out, and of the iPhone, whose aren’t', () => {
    const television = `{"version":1,"month":"2026-11","tracks":[{"id":"a","title":"T","artist":"A","album":null,"albumId":null,"artistId":null,"art":null,"ms":1200,"plays":1,"last":5,"days":{"2026-11-03":{"ms":1200,"plays":1}},"podcast":false}],"artists":[{"name":"A","sub":null,"art":null,"id":null,"ms":1200,"plays":1,"key":"a","days":{}}],"albums":[],"hours":[0,1200],"days":{"3":1200},"trackDays":{"2026-11-03":{"ms":1200,"plays":1}},"artistDays":null,"albumDays":null}`;
    const iphone = `{"month":"2026-11","tracks":[{"artist":"A","days":{"2026-11-03":{"ms":1200,"plays":1}},"id":"a","last":5,"ms":1200,"plays":1,"title":"T"}],"artists":[{"days":{},"key":"a","ms":1200,"name":"A","plays":1}],"days":{"3":1200},"hours":[0,1200],"version":1}`;
    expect(writeMonth(parseMonth(television))).toBe(writeMonth(parseMonth(iphone)));
    expect(parseMonth(television).hours).toHaveLength(24);
    expect(() => parseMonth('{"month":"2026-13"}')).toThrow();
    expect(() => parseMonth('[]')).toThrow();
  });

  test('reads the same whatever order its rows were counted in', () => {
    const at = new Date(2026, 11, 24);
    const there = month('2026-12', [[song('a'), 1, at], [song('b'), 1, at]]);
    const back = month('2026-12', [[song('b'), 1, at], [song('a'), 1, at]]);
    expect(writeMonth(there)).toBe(writeMonth(back));
  });

  test('two copies of one device’s month come to the fuller of each day, once', () => {
    const early = month('2026-12', [[song('a'), 2, new Date(2026, 11, 1)], [song('a'), 3, new Date(2026, 11, 2)]]);
    const late = month('2026-12', [[song('a'), 3, new Date(2026, 11, 2)], [song('b'), 4, new Date(2026, 11, 3)]]);
    const both = raised(early, late);
    expect(totalMs(both)).toBe(9 * MINUTE);
    expect(both.tracks.map(({ id, ms }) => [id, ms / MINUTE])).toEqual([['a', 5], ['b', 4]]);
    expect(writeMonth(raised(both, late))).toBe(writeMonth(both));
  });

  test('credits are split on punctuation and not on words', () => {
    expect(['Mina, Celentano', 'Marracash feat. Elisa', 'Florence and the Machine', ' & ', 'Alex x Max'].map(primaryArtist)).toEqual([
      'Mina',
      'Marracash',
      'Florence and the Machine',
      '&',
      'Alex',
    ]);
  });
});

describe('the charts', () => {
  const friday = new Date(2026, 11, 25, 12);

  test('add the devices together, and a song on repeat beats one long mix', () => {
    const phone = month('2026-12', [[song('a'), 3, new Date(2026, 11, 24)], [song('a'), 3, new Date(2026, 11, 24)]]);
    const computer = month('2026-12', [[song('a'), 3, new Date(2026, 11, 25)], [song('mix'), 15, new Date(2026, 11, 25)]]);
    const summary = charts('month', [phone, computer], friday);
    expect(summary.songs.map(({ id, plays }) => [id, plays])).toEqual([['a', 3], ['mix', 1]]);
    expect(summary).toMatchObject({ totalMs: 24 * MINUTE, totalPlays: 4, distinctSongs: 2, distinctArtists: 1, busiestDay: '2026-12-25', busiestDayMs: 18 * MINUTE });
    // Reading them leaves them as they were.
    expect(phone.tracks[0]!.ms).toBe(6 * MINUTE);
  });

  test('a week starts on Monday, and can start in the month before', () => {
    const november = month('2026-11', [[song('sun'), 1, new Date(2026, 10, 29)], [song('mon'), 2, new Date(2026, 10, 30)]]);
    const december = month('2026-12', [[song('tue'), 3, new Date(2026, 11, 1)]]);
    const summary = charts('week', [november, december], new Date(2026, 11, 1, 12));
    expect(summary.songs.map(({ id }) => id)).toEqual(['tue', 'mon']);
    expect(summary.totalMs).toBe(5 * MINUTE);
    expect(summary.busiestDay).toBe('2026-12-01');
  });

  test('an episode counts in the minutes only, and its show isn’t an artist', () => {
    const all = month('2026-12', [[song('a'), 3, friday], [song('e', { artist: 'The Show', album: null, albumId: null }), 45, friday]]);
    const summary = charts('always', [all], friday);
    expect(summary.songs.map(({ id }) => id)).toEqual(['a']);
    expect(summary.artists.map(({ title }) => title)).toEqual(['Mina']);
    expect(summary.totalMs).toBe(48 * MINUTE);
  });

  test('one album filed with and without its id is one row', () => {
    const summary = charts('always', [month('2026-11', [[song('a', { albumId: null }), 3, friday]]), month('2026-12', [[song('b'), 3, friday]])], friday);
    expect(summary.albums).toMatchObject([{ title: 'Album', browseId: 'MPREb_1', ms: 6 * MINUTE }]);
  });

  test('genres are the artists’, and an empty Replay is empty', () => {
    const facts = () => ({ image: 'https://i/a', browseId: null, genres: ['Pop'] });
    const summary = summarize('always', [month('2026-12', [[song('a'), 3, friday]])], '2026-12', friday, 5, facts);
    expect(summary.genres).toMatchObject([{ title: 'Pop', ms: 3 * MINUTE }]);
    expect(summary.artists).toMatchObject([{ art: 'https://i/a', browseId: 'UCmina' }]);
    expect(charts('always', [], friday)).toMatchObject({ totalMs: 0, songs: [], peakHour: null, busiestDay: null });
  });
});

/** The shared folder, as Google Drive's: whole files with properties. */
class Folder implements Remote {
  readonly files = new Map<string, RemoteFile & { bytes: Buffer }>();
  private next = 0;
  owner = () => Promise.resolve({ id: 'o', email: '' });
  list = () => Promise.resolve([...this.files.values()]);
  download = (id: string) => Promise.resolve(this.files.get(id)!.bytes);
  upload(bytes: Buffer, name: string, properties: Record<string, string>, replacing: string | null) {
    const id = replacing ?? `f${this.next++}`;
    this.files.set(id, { id, name, properties, bytes });
    return Promise.resolve();
  }
  delete(id: string) {
    this.files.delete(id);
    return Promise.resolve();
  }
}

class Computer {
  readonly root = folder();
  now = new Date(2026, 11, 25, 12);
  readonly store = new ListeningStore(this.root, undefined, () => this.now);
  readonly shared = new SharedListening(this.store, join(this.root, 'shared.json'), () => this.now.getTime());
  constructor(readonly device: string) {}
  sync = async (remote: Folder) => this.shared.sync(remote, await remote.list(), this.device);
  hears = (id: string, minutes: number) => this.store.add(song(id), minutes * MINUTE, true);
  total = async () => (await this.store.summary('always', 5)).totalMs / MINUTE;
}

describe('the files', () => {
  test('listening is on disk after a while, and after a stop', async () => {
    const { root, store, now } = new Computer('computer1');
    store.add(song('a'), 5_000, false);
    expect(store.ownMonths()).toEqual([]);
    store.flush();
    expect(parseMonth(readFileSync(join(root, 'own', '2026-12.json'), 'utf8')).tracks[0]!.ms).toBe(5_000);
    const again = new ListeningStore(root, undefined, () => now);
    again.add(song('a'), 5_000, true);
    expect((await again.summary('month', 5)).songs).toMatchObject([{ ms: 10_000, plays: 1 }]);
  });

  test('a new month has its own file, and a damaged one is left out', async () => {
    const computer = new Computer('computer1');
    computer.hears('a', 1);
    computer.now = new Date(2027, 0, 1, 0, 5);
    computer.hears('b', 1);
    computer.store.flush();
    expect(computer.store.ownMonths()).toEqual(['2026-12', '2027-01']);
    expect((await computer.store.summary('year', 5)).songs.map(({ id }) => id)).toEqual(['b']);
    writeFileSync(join(computer.root, 'own', '2026-12.json'), '{');
    computer.store.changed();
    expect(await computer.total()).toBe(1);
  });
});

describe('between devices', () => {
  test('each adds the other’s months to its own, however often they sync', async () => {
    const remote = new Folder();
    const [a, b] = [new Computer('computer1'), new Computer('computer2')];
    a.hears('a', 3);
    b.hears('b', 4);
    expect(await a.sync(remote)).toEqual({ sent: 1, fetched: 0 });
    expect(await b.sync(remote)).toEqual({ sent: 1, fetched: 1 });
    expect(await a.sync(remote)).toEqual({ sent: 0, fetched: 1 });
    expect(await b.sync(remote)).toEqual({ sent: 0, fetched: 0 });
    expect([await a.total(), await b.total()]).toEqual([7, 7]);
    expect([...remote.files.values()].map(({ name }) => name).sort()).toEqual(['computer1_2026-12', 'computer2_2026-12']);
    expect(remote.files.get('f0')!.properties).toMatchObject({ kind: 'month', device: 'computer1', month: '2026-12', ms: String(3 * MINUTE) });
  });

  test('the month being played goes up every ten minutes, not every time', async () => {
    const remote = new Folder();
    const computer = new Computer('computer1');
    computer.hears('a', 3);
    await computer.sync(remote);
    computer.hears('a', 3);
    computer.now = new Date(computer.now.getTime() + 2 * MINUTE);
    expect(await computer.sync(remote)).toEqual({ sent: 0, fetched: 0 });
    computer.now = new Date(computer.now.getTime() + 9 * MINUTE);
    expect(await computer.sync(remote)).toEqual({ sent: 1, fetched: 0 });
  });

  test('a computer that lost its files takes its own months back', async () => {
    const remote = new Folder();
    const before = new Computer('computer1');
    before.hears('a', 30);
    await before.sync(remote);
    const after = new Computer('computer1');
    after.hears('b', 1);
    expect(await after.sync(remote)).toEqual({ sent: 1, fetched: 1 });
    expect(await after.total()).toBe(31);
    expect(remote.files.size).toBe(1);
  });

  test('takes the television’s file as it is, and one uploaded twice once', async () => {
    const remote = new Folder();
    const file = (hash: string, ms: number) => {
      const text = `{"month":"2026-12","tracks":[{"id":"t","title":"T","artist":"A","ms":${ms},"plays":1}],"days":{"3":${ms}}}`;
      return remote.upload(deflateRawSync(text), 'x', { kind: 'month', device: 'television', month: '2026-12', ms: String(ms), hash }, null);
    };
    await file('old', MINUTE);
    await file('new', 2 * MINUTE);
    await remote.upload(Buffer.from('?'), 'y', { kind: 'month', device: '../../etc', month: '2026-12', ms: '1', hash: 'z' }, null);
    const computer = new Computer('computer1');
    expect(await computer.sync(remote)).toEqual({ sent: 0, fetched: 1 });
    expect(await computer.total()).toBe(2);
    expect([...remote.files.values()].map(({ properties }) => properties.hash)).toEqual(['new', 'z']);
  });

  test('joining another profile leaves what the last one has, and keeps what it hasn’t', async () => {
    const first = new Folder();
    const [phone, computer] = [new Computer('telephone'), new Computer('computer1')];
    phone.hears('p', 5);
    await phone.sync(first);
    computer.hears('a', 3);
    await computer.sync(first);
    computer.now = new Date(2027, 0, 2);
    computer.hears('b', 2);
    computer.shared.leave('computer1');
    expect(await computer.total()).toBe(2);
    const second = new Folder();
    await computer.shared.sync(second, [], 'computer9');
    expect([...second.files.values()].map(({ name }) => name)).toEqual(['computer1_2027-01']);
  });

  test('what moves', () => {
    const at = (device: string, ms: number, hash: string, key = '2026-12'): SharedMonth => ({ device, month: key, ms, hash });
    const names = (own: SharedMonth[], held: SharedMonth[], there: SharedMonth[]) => {
      const { send, fetch, recover } = planMonths('me', own, held, there, '2024-01');
      return [send, fetch, recover].map((shards) => shards.map(({ device, month: key }) => `${device} ${key}`));
    };
    expect(names([at('me', 5, 'a')], [], [])).toEqual([['me 2026-12'], [], []]);
    expect(names([at('me', 5, 'a')], [], [at('me', 5, 'a')])).toEqual([[], [], []]);
    expect(names([at('me', 5, 'a')], [], [at('me', 9, 'b')])).toEqual([[], [], ['me 2026-12']]);
    expect(names([], [at('tv', 5, 'a')], [at('tv', 9, 'b')])).toEqual([[], ['tv 2026-12'], []]);
    expect(names([], [at('tv', 5, 'a')], [])).toEqual([['tv 2026-12'], [], []]);
    expect(names([at('me', 1, 'a', '2023-01')], [], [at('tv', 1, 'a', '2023-01')])).toEqual([[], [], []]);
  });
});

describe('artists', () => {
  const answer = JSON.stringify({
    artists: [
      { name: 'Mina Harker', tags: [{ name: 'rock', count: 9 }] },
      { name: 'Mina', tags: [{ name: 'italian', count: 9 }, { name: 'pop', count: 5 }, { name: 'r&b', count: 2 }, { name: 'jazz', count: 3 }] },
    ],
  });

  test('genres come from the artist of exactly that name, the most voted first', () => {
    expect(genresIn(answer, 'mina ')).toEqual(['Pop', 'Jazz']);
    expect(genresIn(answer, 'Mia')).toEqual([]);
    expect(genresIn('<html>', 'Mina')).toEqual([]);
    expect(['hip-hop', 'Hip Hop', 'R&B', 'rnb', 'Drum & Bass', 'seen live', 'cloud rap'].map(genreOf)).toEqual(['Hip-Hop', 'Hip-Hop', 'R&B', 'R&B', 'Drum & Bass', null, 'Cloud Rap']);
    expect(musicBrainzQuery('Say "Hi" \\')).toBe('artist:"Say \\"Hi\\" \\\\"');
  });

  test('each is asked for once, and what couldn’t be asked is asked again', async () => {
    const file = join(folder(), 'artists.json');
    const card = vi.fn().mockResolvedValueOnce(undefined).mockResolvedValue({ image: 'https://i/m', browseId: 'UCmina' });
    const genres = vi.fn().mockResolvedValue(answer);
    const settle = () => new Promise((done) => setTimeout(done, 5));
    const artists = new Artists(file, { card, genres, genresOn: () => true }, () => {}, async () => {});
    artists.noticed('Mina');
    artists.noticed('mina');
    await settle();
    expect([card.mock.calls.length, genres.mock.calls.length]).toEqual([1, 1]);
    artists.noticed('Mina');
    await settle();
    artists.noticed('Mina');
    await settle();
    expect([card.mock.calls.length, genres.mock.calls.length]).toEqual([2, 1]);
    const again = new Artists(file, { card, genres, genresOn: () => false }, () => {});
    expect(again.factsOf('MINA')).toEqual({ image: 'https://i/m', browseId: 'UCmina', genres: [] });
  });
});

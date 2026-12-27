import { createHash } from 'node:crypto';
import { describe, expect, it } from 'vitest';
import { pack, packState, unpackState } from './coding';
import { Drive, DriveError, type Grant, type Remote, type RemoteFile } from './drive';
import type { State } from './merge';
import { ProfileSync, type Host, type Kept, type ProfileView } from './sync';
import { addonKey, changesOf, snapshotOf, type Holding, type SharedAddon, plistOf, textOfPlist } from './values';

/** The hidden folder, as a map. */
class Folder implements Remote {
  files = new Map<string, RemoteFile & { bytes: Buffer }>();
  downloads = 0;
  uploads = 0;
  down = false;
  private made = 0;

  private reach() {
    if (this.down) throw new DriveError('offline', 'no network');
  }
  account = 'me';
  async owner() {
    return { id: this.account, email: 'me@example.com' };
  }
  async list() {
    this.reach();
    return [...this.files.values()].map(({ id, name, properties }) => ({ id, name, properties }));
  }
  async download(id: string) {
    this.downloads++;
    return this.files.get(id)!.bytes;
  }
  async upload(bytes: Buffer, name: string, properties: Record<string, string>, replacing: string | null) {
    this.reach();
    this.uploads++;
    const id = replacing ?? `f${++this.made}`;
    this.files.set(id, { id, name, properties, bytes });
  }
  async delete(id: string) {
    this.files.delete(id);
  }

  get state(): State {
    return unpackState([...this.files.values()].find((file) => file.properties.kind === 'state')!.bytes);
  }
  /** Another device changes the shared copy. */
  write(change: (entries: State['entries']) => void) {
    const state: State = this.files.size ? this.state : { version: 1, entries: {} };
    change(state.entries);
    const { bytes, hash } = packState(state);
    this.files.set('f0', { id: 'f0', name: 'profile', properties: { kind: 'state', hash }, bytes });
  }
}

const clock = { ms: 1_766_600_000_000 };

/** A computer with this app on it. */
class Computer implements Host {
  held: Holding = { settings: { theme_mode: 'DARK', crossfade_seconds: 0, autoplay: true }, credentials: {}, addons: [], lost: [] };
  kept: Kept | null = null;
  marked: string | null = null;
  seen: ProfileView | null = null;
  said: string[] = [];
  sync: ProfileSync;
  mark = { load: () => this.marked, save: (device: string) => void (this.marked = device) };

  constructor(readonly folder: Folder) {
    this.sync = new ProfileSync(folder, this);
  }
  load = () => this.kept;
  save = (kept: Kept) => void (this.kept = structuredClone(kept));
  read = async () => ({ account: 'yt', held: structuredClone(this.held) });
  async write({ settings, credentials, addons }: Parameters<Host['write']>[0]) {
    // This computer offers a crossfade of 12 seconds at most.
    if (typeof settings.crossfade_seconds === 'number') settings.crossfade_seconds = Math.min(12, settings.crossfade_seconds);
    Object.assign(this.held.settings, settings);
    for (const [name, value] of Object.entries(credentials)) {
      if (value) this.held.credentials[name] = value;
      else delete this.held.credentials[name];
    }
    if (addons) this.held.addons = addons;
  }
  asks = 0;
  askPhones = () => void this.asks++;
  /** What the listening was asked, a word for each time. */
  heard: string[] = [];
  listening = {
    sync: async (_remote: Remote, files: RemoteFile[], device: string) => {
      this.heard.push(`sync ${files.length} ${device === this.kept!.device}`);
      return { sent: 0, fetched: 0 };
    },
    leave: (device: string) => void this.heard.push(`leave ${device}`),
  };
  changed = (view: ProfileView) => void (this.seen = view);
  log = (_level: string, message: string) => void this.said.push(message);
  now = () => (clock.ms += 1_000);
}

const setting = (type: string, value: string) => JSON.stringify({ type, value });
const muzo: SharedAddon = { label: 'Muzo', baseUrl: 'https://addon.example/key1', enabled: true, pickedQuality: 'lossless' };
const second: SharedAddon = { label: 'Muzo 2', baseUrl: 'https://addon.example/key2', enabled: true, pickedQuality: null };
const seconds = () => clock.ms / 1_000;

describe('the shared copy', () => {
  it('reads what the iPhone wrote and writes what it reads', () => {
    const swift = String.raw`{"entries":{"cred.x":{"t":1766621000.25},"set.webdav_url":{"t":1766621000.5,"v":"{\"type\":\"string\",\"value\":\"https:\/\/nas\/dav\"}"}},"version":1}`;
    const state = unpackState(pack(swift).bytes);
    expect(state.entries['cred.x']).toEqual({ t: 1766621000.25, v: null });
    expect(state.entries['set.webdav_url']!.v).toBe(String.raw`{"type":"string","value":"https:\/\/nas\/dav"}`.replaceAll(String.raw`\/`, '/'));
    expect(unpackState(packState(state).bytes)).toEqual(state);
  });

  it('is an error when cut or damaged, not an empty profile', () => {
    const { bytes } = packState({ version: 1, entries: { a: { t: 1, v: 'x'.repeat(4000) } } });
    expect(() => unpackState(bytes.subarray(0, bytes.length / 2))).toThrow();
    expect(() => unpackState(Buffer.alloc(40, 7))).toThrow();
    expect(() => unpackState(pack('{"version":1}').bytes)).toThrow();
  });
});

describe('the listening', () => {
  it('goes with every sync, and is told when the profile becomes another’s', async () => {
    const folder = new Folder();
    const computer = new Computer(folder);
    await computer.sync.connect();
    await computer.sync.sync();
    expect(computer.heard).toEqual(['sync 0 true', 'sync 1 true']);
    const { device } = computer.kept!;
    await computer.sync.connect();
    expect(computer.heard).toHaveLength(3);
    folder.account = 'somebody else';
    await computer.sync.connect();
    expect(computer.heard.slice(3)).toEqual([`leave ${device}`, 'sync 1 true']);
    expect(computer.kept!.device).not.toBe(device);
  });
});

describe('values', () => {
  it('names and spells add-ons and settings as the phones do', () => {
    const { values, known } = snapshotOf({ settings: { crossfade_seconds: 6, scrobble_delay_percent: 0.5, volume: 1 }, credentials: {}, addons: [muzo], lost: [] });
    expect(addonKey(muzo.baseUrl)).toMatch(/^src\.addon\.[0-9a-f]{20}$/);
    expect(values).toEqual({
      'set.crossfade_seconds': '{"type":"int","value":"6"}',
      'set.scrobble_delay_percent': '{"type":"float","value":"0.5"}',
      [addonKey(muzo.baseUrl)]: '{"baseUrl":"https://addon.example/key1","enabled":true,"id":"","kind":"ADDON","label":"Muzo","pickedQuality":"lossless"}',
      'src.order': addonKey(muzo.baseUrl),
    });
    expect(known('set.eq_gains')).toBe(false);
    expect(known('src.JIOSAAVN')).toBe(false);
  });

  it('puts add-ons in the profile’s order and passes over what it can’t use', () => {
    const held: Holding = { settings: {}, credentials: {}, addons: [muzo], lost: [] };
    const module = 'src.addon.00000000000000000000';
    const { values } = snapshotOf({ ...held, addons: [second] });
    const changes = changesOf(
      {
        ...values,
        [module]: '{"baseUrl":"x","enabled":true,"id":"","kind":"CUSTOM_MODULE","label":"M"}',
        'src.order': [module, addonKey(second.baseUrl), addonKey(muzo.baseUrl)].join(','),
        'set.crossfade_seconds': setting('string', '6'),
      },
      held,
    );
    expect(changes.addons).toEqual([second, muzo]);
    expect(changes.settings).toEqual({});
  });
});

describe('two devices', () => {
  it('a new computer takes the profile and offers only what the profile never had', async () => {
    const folder = new Folder();
    folder.write((entries) => {
      entries['set.theme_mode'] = { t: 10, v: setting('string', 'LIGHT') };
      entries['cred.listenbrainz_token'] = { t: 10, v: 'token' };
      entries[addonKey(muzo.baseUrl)] = { t: 10, v: String.raw`{"baseUrl":"https:\/\/addon.example\/key1","enabled":true,"id":"","kind":"ADDON","label":"Muzo","pickedQuality":"lossless"}` };
      entries['src.order'] = { t: 10, v: addonKey(muzo.baseUrl) };
      entries['def.home_pins_v2'] = { t: 10, v: 'blob' };
    });
    const pc = new Computer(folder);
    pc.held.credentials.ai_playlist_key_groq = 'gsk';
    // A new installation has no list of add-ons at all.
    pc.held.lost = ['src.'];
    await pc.sync.connect();
    expect(pc.held.settings.theme_mode).toBe('LIGHT');
    expect(pc.held.credentials.listenbrainz_token).toBe('token');
    expect(pc.held.addons).toEqual([muzo]);
    const { entries } = folder.state;
    expect(entries['cred.ai_playlist_key_groq']!.v).toBe('gsk');
    expect(entries['def.home_pins_v2']!.v).toBe('blob');
    // Its own default stays its own.
    expect(entries['set.autoplay']).toBeUndefined();
    expect(pc.seen).toMatchObject({ status: 'connected', email: 'me@example.com', problem: null });
  });

  it('a change goes up, comes down, and then nothing moves any more', async () => {
    const folder = new Folder();
    const [a, b] = [new Computer(folder), new Computer(folder)];
    await a.sync.connect();
    await b.sync.connect();
    a.held.settings.crossfade_seconds = 6;
    a.held.addons = [muzo, second];
    a.held.credentials.listenbrainz_token = 'one';
    await a.sync.localChange();
    await b.sync.sync();
    expect(b.held).toMatchObject({ settings: { crossfade_seconds: 6 }, addons: [muzo, second], credentials: { listenbrainz_token: 'one' } });
    b.held.addons = [second];
    b.held.credentials = {};
    await b.sync.localChange();
    await a.sync.sync();
    expect(a.held).toMatchObject({ addons: [second], credentials: {} });
    const { uploads, downloads } = folder;
    for (const pc of [a, b, a, b]) {
      await pc.sync.localChange();
      await pc.sync.sync();
    }
    expect([folder.uploads, folder.downloads]).toEqual([uploads, downloads]);
  });

  it('a value this computer keeps in its own way doesn’t go back changed', async () => {
    const folder = new Folder();
    const pc = new Computer(folder);
    await pc.sync.connect();
    folder.write((entries) => (entries['set.crossfade_seconds'] = { t: seconds() + 1, v: setting('int', '20') }));
    await pc.sync.sync();
    await pc.sync.localChange();
    await pc.sync.sync();
    expect(pc.held.settings.crossfade_seconds).toBe(12);
    expect(folder.state.entries['set.crossfade_seconds']!.v).toBe(setting('int', '20'));
    // Changed here on purpose, it does.
    pc.held.settings.crossfade_seconds = 3;
    await pc.sync.localChange();
    expect(folder.state.entries['set.crossfade_seconds']!.v).toBe(setting('int', '3'));
  });

  it('the later change wins, with the time it was made and not the time it was sent', async () => {
    const folder = new Folder();
    const [a, b] = [new Computer(folder), new Computer(folder)];
    await a.sync.connect();
    await b.sync.connect();
    folder.down = true;
    a.held.settings.theme_mode = 'LIGHT';
    await a.sync.localChange();
    expect(a.seen!.problem).toBe('offline');
    folder.down = false;
    b.held.settings.theme_mode = 'SYSTEM';
    await b.sync.localChange();
    await a.sync.sync();
    expect(a.held.settings.theme_mode).toBe('SYSTEM');
    expect(a.seen!.problem).toBeNull();
  });
});

describe('what is lost is not removed', () => {
  it('when the add-ons’ file or the sealed store is gone, the profile brings it back', async () => {
    const folder = new Folder();
    const pc = new Computer(folder);
    pc.held.addons = [muzo];
    pc.held.credentials.listenbrainz_token = 'one';
    await pc.sync.connect();
    pc.held.addons = [];
    pc.held.lost = ['src.'];
    await pc.sync.localChange();
    expect(pc.held.addons).toEqual([muzo]);

    pc.held.lost = [];
    pc.held.credentials = {};
    pc.marked = null;
    await pc.sync.localChange();
    await pc.sync.sync();
    expect(pc.held.credentials.listenbrainz_token).toBe('one');
  });

  it('a setting this version has just learnt takes the profile’s value', async () => {
    const folder = new Folder();
    const pc = new Computer(folder);
    await pc.sync.connect();
    folder.write((entries) => (entries['set.repeat_mode'] = { t: 5, v: setting('int', '2') }));
    pc.held.settings.repeat_mode = 0;
    await pc.sync.localChange();
    await pc.sync.sync();
    expect(pc.held.settings.repeat_mode).toBe(2);
  });

  it('a copy written by a later version stops the sync and touches nothing', async () => {
    const folder = new Folder();
    const pc = new Computer(folder);
    await pc.sync.connect();
    const later = packState({ version: 9, entries: {} });
    folder.files.set('f1', { id: 'f1', name: 'profile', properties: { kind: 'state', hash: later.hash }, bytes: later.bytes });
    pc.held.settings.theme_mode = 'LIGHT';
    await pc.sync.localChange();
    expect(pc.seen!.problem).toBe('newer-version');
    expect(folder.files.get('f1')!.bytes).toBe(later.bytes);
  });
});

describe('signing in', () => {
  const answer = (status: number, body: unknown) => new Response(JSON.stringify(body), { status });

  it('uses what the iPhone gave, without a secret, and a fresh token when one ends early', async () => {
    let kept: Grant | null = null;
    const asked: string[] = [];
    const bodies: string[] = [];
    const replies = [
      answer(200, { access_token: 'a1', expires_in: 3600 }),
      answer(401, { error: { errors: [{ reason: 'authError' }] } }),
      answer(200, { access_token: 'a2', expires_in: 3600 }),
      answer(200, { files: [{ id: '1', name: 'profile', appProperties: { kind: 'state' } }] }),
    ];
    const drive = new Drive({ load: () => kept, save: (next) => (kept = next) }, async (url, init) => {
      asked.push(`${init.method} ${url.split('?')[0]} ${(init.headers as Record<string, string>).Authorization ?? ''}`.trim());
      if (init.method === 'POST') bodies.push(String(init.body));
      return replies.shift()!;
    });
    expect(drive.isSignedIn).toBe(false);
    drive.signIn({ client: 'phone', token: 'r1' });
    expect([drive.holds({ client: 'phone', token: 'r1' }), drive.holds({ client: 'phone', token: 'r2' })]).toEqual([true, false]);
    expect(await drive.list()).toEqual([{ id: '1', name: 'profile', properties: { kind: 'state' } }]);
    expect(bodies[0]).toBe('client_id=phone&refresh_token=r1&grant_type=refresh_token');
    expect(asked.slice(-3)).toEqual([
      'GET https://www.googleapis.com/drive/v3/files Bearer a1',
      'POST https://oauth2.googleapis.com/token',
      'GET https://www.googleapis.com/drive/v3/files Bearer a2',
    ]);
    drive.signOut();
    expect(kept).toBeNull();
  });

  it('says when Google no longer accepts it', async () => {
    const drive = new Drive({ load: () => ({ client: 'c', token: 't' }), save: () => {} }, async () => answer(400, { error: 'invalid_grant' }));
    await expect(drive.list()).rejects.toMatchObject({ problem: 'signed-out' });
  });

  const given = (token = 't') => ({ answer: 'given', client: 'c', token });

  it('is given by the iPhone, and only that one can take it back', async () => {
    const pc = new Computer(new Folder());
    await pc.sync.localChange();
    expect(pc.sync.wantsProfile).toBe(true);
    pc.sync.startSignIn();
    expect([pc.asks, pc.seen!.signIn]).toEqual([1, { state: 'looking' }]);
    pc.sync.askedOn('iPhone');
    expect(pc.seen!.signIn).toEqual({ state: 'asking', name: 'iPhone' });
    await pc.sync.answered('phone', 'iPhone', { answer: 'unavailable' });
    expect(pc.seen!.signIn).toEqual({ state: 'refused', reason: 'unavailable' });

    // Said later, with nobody on the page.
    pc.sync.cancelSignIn();
    await pc.sync.answered('phone', 'iPhone', given());
    expect([pc.seen!.status, pc.seen!.signIn.state, pc.sync.wantsProfile]).toEqual(['connected', 'idle', false]);

    // A guest's iPhone neither replaces the profile nor signs it out.
    await pc.sync.answered('guest', 'Guest', given('theirs'));
    await pc.sync.answered('guest', 'Guest', { answer: 'withdrawn' });
    expect([pc.seen!.status, pc.kept!.giver]).toEqual(['connected', 'phone']);

    await pc.sync.answered('phone', 'iPhone', { answer: 'withdrawn' });
    expect([pc.seen!.status, pc.sync.wantsProfile]).toEqual(['off', true]);
    expect(pc.said.join()).not.toContain('theirs');
  });

  it('comes back after a disconnection only when the listener asks', async () => {
    const pc = new Computer(new Folder());
    await pc.sync.connect();
    await pc.sync.disconnect();
    expect(pc.sync.wantsProfile).toBe(false);
    await pc.sync.answered('phone', 'iPhone', given());
    expect(pc.seen!.status).toBe('off');
    pc.sync.startSignIn();
    await pc.sync.answered('phone', 'iPhone', given());
    expect(pc.seen!.status).toBe('connected');
  });
});

describe('the iPhone’s lists', () => {
  // Written by Python's plistlib, byte for byte what Apple writes for a piece of data alone.
  it('are property lists holding one piece of data', () => {
    expect(plistOf('[]')).toBe('YnBsaXN0MDBCW10IAAAAAAAAAQEAAAAAAAAAAQAAAAAAAAAAAAAAAAAAAAs=');
    expect(plistOf('x'.repeat(20))).toBe('YnBsaXN0MDBPEBR4eHh4eHh4eHh4eHh4eHh4eHh4eAgAAAAAAAABAQAAAAAAAAABAAAAAAAAAAAAAAAAAAAAHw==');
    const mark = (length: number) => createHash('sha256').update(Buffer.from(plistOf('y'.repeat(length)), 'base64')).digest('hex').slice(0, 16);
    expect([200, 40_000, 70_000].map(mark)).toEqual(['21b360a93175d1be', 'd47bdf1cee1e899a', '53c0d3b688fc27a4']);
    for (const text of ['[]', 'à'.repeat(20), 'z'.repeat(300), 'z'.repeat(70_000)]) expect(textOfPlist(plistOf(text))).toBe(text);
    expect(textOfPlist('')).toBeNull();
    expect(textOfPlist(Buffer.from('bplist00'.padEnd(60, 'q')).toString('base64'))).toBeNull();
  });

  it('go from one computer to the other, and never back empty', async () => {
    const folder = new Folder();
    const [one, two] = [new Computer(folder), new Computer(folder)];
    one.held.settings.hidden_songs_v1 = '[{"videoId":"a"}]';
    two.held.settings.hidden_songs_v1 = '';
    await one.sync.connect();
    await two.sync.connect();
    await one.sync.sync();
    expect([one, two].map((computer) => computer.held.settings.hidden_songs_v1)).toEqual(['[{"videoId":"a"}]', '[{"videoId":"a"}]']);
  });
});

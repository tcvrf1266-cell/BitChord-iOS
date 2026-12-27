import type { ProfileAnswer } from '@bitchord/shared/connect';
import { packState, unpackState, fingerprint } from './coding';
import { DriveError, type Drive, type DriveProblem, type Grant, type Remote, type RemoteFile } from './drive';
import { agreed, forget, mergeStates, noteChanges, plan, SCHEMA_VERSION, type Shadow, type State } from './merge';
import { changesOf, snapshotOf, type Changes, type Holding } from './values';

/**
 * The whole profile, the same on every device: settings, keys, accounts, sources and the listening
 * of each. Kept in the
 * hidden folder Google Drive gives each app, on the listener's own Google account, so nobody else
 * (the app's makers included) can read it. The iPhone's ProfileSync, sharing one copy with it.
 *
 * One yes on the iPhone, which hands its sign-in over through Connect, then nothing to press: a change made here goes up within
 * moments, and one made elsewhere is brought in when the window comes to the front and while it
 * stays open. Every value carries the time it was changed and the later change wins (merge.ts).
 */
export type Status =
  /** Not started yet. */
  | 'unavailable'
  /** Not connected for the account signed in now. */
  | 'off'
  | 'connected'
  /** Google no longer accepts the sign-in: one more confirmation. */
  | 'reconnect';

export type Problem = 'offline' | 'storage-full' | 'newer-version' | 'refused';

export type SignIn =
  | { state: 'idle' }
  /** No iPhone or iPad that can give the profile is connected yet. */
  | { state: 'looking' }
  /** The one called [name] has been asked: the listener says yes there. */
  | { state: 'asking'; name: string }
  /** Given: the first sync is running. */
  | { state: 'joining' }
  /** unavailable: that iPhone or iPad isn't connected to a profile itself. */
  | { state: 'refused'; reason: 'declined' | 'unavailable' | 'no-connection' };

export interface ProfileView {
  status: Status;
  /** Whether YouTube Music is signed in: the profile belongs to that account. */
  hasAccount: boolean;
  email: string | null;
  syncing: boolean;
  /** When the last sync that went through ended. */
  lastSync: number | null;
  problem: Problem | null;
  signIn: SignIn;
}

/** What is kept on disk between runs. None of it is secret. */
export interface Kept {
  /** The name this computer goes by in the shared copy. */
  device: string;
  /** Whose profile the data here belongs to. */
  owner: string | null;
  /** Which YouTube Music account goes with which Drive. */
  connection: { account: string; ownerId: string; email: string } | null;
  shadow: Shadow;
  /** The iPhone or iPad the sign-in came from: only that one can take it back. */
  giver?: string | null;
  /** The listener disconnected the profile here: only they bring it back. */
  left?: boolean;
}

export interface Host {
  load(): Kept | null;
  save(kept: Kept): void;
  /** Lives in the sealed store: when it is gone, so are the keys, and their absence isn't a removal. */
  mark: { load: () => string | null; save: (device: string) => void };
  /** Everything here that belongs to the profile; null while the page isn't ready to say. */
  read(): Promise<{ account: string | null; held: Holding } | null>;
  write(changes: Changes): Promise<void>;
  /** Asks the connected iPhones and iPads for the profile (connect/manager.ts). */
  askPhones(): void;
  /** The months of listening, which have files of their own in the shared copy (listening/shared.ts). */
  listening?: {
    sync(remote: Remote, files: RemoteFile[], device: string): Promise<{ sent: number; fetched: number }>;
    /** Clears what belongs to the profile that [device] is leaving. */
    leave(device: string): void;
  };
  changed(view: ProfileView): void;
  log(level: 'I' | 'W', message: string): void;
  now(): number;
}

/** The account or the profile changed while a sync was running: it stops where it is. */
class ProfileChanged extends Error {}
class NewerVersion extends Error {}

/** How long the open window waits between looks at the shared copy, and how long a hidden one does. */
const REMOTE_INTERVAL_MS = 120_000;
const BACKGROUND_INTERVAL_MS = 600_000;
/** Coming to the front, spaced so that flicking between windows doesn't ask every time. */
const FRONT_SPACING_MS = 15_000;

const newDevice = () => crypto.randomUUID().replaceAll('-', '');
const EMPTY: Shadow = { joined: false, marks: {} };

export class ProfileSync {
  private kept: Kept;
  private account: string | null = null;
  private signIn: SignIn = { state: 'idle' };
  private joinProblem: string | null = null;
  private expired = false;
  private syncing = false;
  private lastSync: number | null = null;
  private lastAttempt = 0;
  private problem: Problem | null = null;
  /** The shared copy as last read, with its fingerprint: an unchanged one isn't fetched again. */
  private seen: { hash: string; state: State } | null = null;
  /** One sync, sign-in or disconnection at a time. */
  private queue: Promise<unknown> = Promise.resolve();

  constructor(
    private readonly remote: Remote & Partial<Pick<Drive, 'isSignedIn' | 'holds' | 'signIn' | 'signOut'>>,
    private readonly host: Host,
  ) {
    this.kept = host.load() ?? { device: newDevice(), owner: null, connection: null, shadow: EMPTY };
  }

  view(): ProfileView {
    return {
      status: this.status(),
      hasAccount: this.account !== null,
      email: this.kept.connection?.email ?? null,
      syncing: this.syncing,
      lastSync: this.lastSync,
      problem: this.problem,
      signIn: this.signIn,
    };
  }

  private status(): Status {
    const { connection } = this.kept;
    if (!connection || connection.account !== this.account) return 'off';
    return this.expired || this.remote.isSignedIn === false ? 'reconnect' : 'connected';
  }

  private say(): void {
    this.host.changed(this.view());
  }

  private exclusively<T>(work: () => Promise<T>): Promise<T> {
    const next = this.queue.then(work, work);
    this.queue = next.catch(() => undefined);
    return next;
  }

  private keep(change: Partial<Kept>): void {
    this.kept = { ...this.kept, ...change };
    this.host.save(this.kept);
  }

  private print = (value: string) => fingerprint(this.kept.device, value);

  // ---- Connecting ----------------------------------------------------------------

  /** Whether to ask an iPhone or iPad that connects for the profile, without the listener doing anything. */
  get wantsProfile(): boolean {
    const { connection, left } = this.kept;
    return !!this.account && !left && (!connection || this.status() === 'reconnect');
  }

  /** Whether the listener is waiting on the page for the profile. */
  get isAsking(): boolean {
    return this.signIn.state === 'looking' || this.signIn.state === 'asking';
  }

  private show(signIn: SignIn): void {
    this.signIn = signIn;
    this.say();
  }

  /** Asks the listener's iPhone or iPad for the profile, now or as soon as one connects. */
  startSignIn(): void {
    if (!this.account || this.isAsking || this.signIn.state === 'joining') return;
    this.keep({ left: false });
    this.show({ state: 'looking' });
    this.host.askPhones();
  }

  /** The page was left. A sign-in already given goes on. */
  cancelSignIn(): void {
    if (this.signIn.state !== 'joining') this.show({ state: 'idle' });
  }

  /** The iPhone or iPad called [name] was asked, for the listener looking at the page. */
  askedOn(name: string): void {
    if (this.isAsking) this.show({ state: 'asking', name });
  }

  /** What an iPhone or iPad says about the profile. */
  async answered(from: string, name: string, { answer, client, token }: Omit<ProfileAnswer, 't'>): Promise<void> {
    const { giver } = this.kept;
    if (answer === 'given') {
      // Never from a device nobody asked: a guest's phone would bring the guest's profile.
      if (client && token && (this.isAsking || this.wantsProfile || giver === from)) await this.join(from, name, { client, token });
    } else if (answer === 'asking') this.askedOn(name);
    else if (answer === 'withdrawn') {
      if (giver !== from) return;
      this.host.log('I', `${name} took the profile back`);
      await this.leave(false);
    } else if (this.isAsking) this.show({ state: 'refused', reason: answer === 'declined' ? 'declined' : 'unavailable' });
  }

  private async join(from: string, name: string, grant: Grant): Promise<void> {
    // The phone says it again every time it connects.
    if (this.status() === 'connected' && this.remote.holds?.(grant)) return this.cancelSignIn();
    this.remote.signIn?.(grant);
    this.keep({ giver: from, left: false });
    this.host.log('I', `${name} gave the profile's sign-in`);
    await this.finishJoining();
  }

  /** The first sync with a sign-in just given, or given while Google couldn't be reached. */
  private async finishJoining(): Promise<void> {
    const watched = this.isAsking;
    if (watched) this.show({ state: 'joining' });
    try {
      await this.connect();
      this.joinProblem = null;
      this.show({ state: 'idle' });
    } catch (error) {
      const said = describe(error);
      // Tried twice a minute while there is no network: said once.
      if (watched || this.joinProblem !== said) this.host.log('W', `couldn't connect: ${said}`);
      this.joinProblem = said;
      if (error instanceof DriveError && error.problem === 'signed-out') this.remote.signOut?.();
      this.show(watched ? { state: 'refused', reason: 'no-connection' } : { state: 'idle' });
    }
  }

  /** Joins the profile of the Google account just signed in to, and syncs for the first time. */
  async connect(): Promise<void> {
    await this.exclusively(async () => {
      const here = await this.host.read();
      this.account = here?.account ?? null;
      if (!here || !this.account) throw new Error('nobody is signed in to YouTube Music');
      const owner = await this.remote.owner();
      const { kept } = this;
      let device = kept.device;
      if (kept.owner && kept.owner !== owner.id) {
        // Somebody else's profile: what came from the last one must not end up in it.
        this.host.listening?.leave(device);
        await this.host.write({ settings: {}, credentials: Object.fromEntries(Object.keys(here.held.credentials).map((name) => [name, null])), addons: [] });
        device = newDevice();
      }
      this.keep({
        device,
        owner: owner.id,
        connection: { account: this.account, ownerId: owner.id, email: owner.email },
        shadow: !kept.connection || kept.owner !== owner.id ? EMPTY : kept.shadow,
      });
      this.host.mark.save(device);
      this.seen = null;
      this.expired = false;
      this.host.log('I', `connected as device ${device.slice(0, 6)}`);
    });
    await this.sync();
  }

  /** Stops the sync here. Everything stays as it is, on this computer and in the shared copy. */
  disconnect(): Promise<void> {
    // The iPhone would bring it back at once.
    return this.leave(true);
  }

  private leave(byHand: boolean): Promise<void> {
    return this.exclusively(async () => {
      this.remote.signOut?.();
      // Coming back, this computer takes the profile as it is then.
      this.keep({ connection: null, shadow: EMPTY, giver: null, left: byHand });
      this.expired = false;
      this.seen = null;
      this.problem = null;
      this.lastSync = null;
      this.host.log('I', 'disconnected');
      this.say();
    });
  }

  // ---- When ------------------------------------------------------------------------

  /** Something here may have changed: it goes up now, or with the time it was made once the network is back. */
  async localChange(): Promise<void> {
    if (await this.noteChanges()) await this.sync();
  }

  /** Called twice a minute, and when the window comes to the [front]. */
  async tick(front: boolean, justNow = false): Promise<void> {
    if (this.syncing) return;
    if (!this.kept.connection && this.remote.isSignedIn && this.account) {
      // Given while Google couldn't be reached.
      if (this.signIn.state !== 'joining') await this.finishJoining();
      return;
    }
    // Signed in to YouTube Music after the iPhone connected, or refused by Google since.
    if (this.wantsProfile) this.host.askPhones();
    const waited = this.host.now() - this.lastAttempt;
    if (waited >= (justNow ? FRONT_SPACING_MS : front ? REMOTE_INTERVAL_MS : BACKGROUND_INTERVAL_MS)) await this.sync();
  }

  /** Stamps what changed here with the time it is now. True when something did. */
  private noteChanges(): Promise<boolean> {
    return this.exclusively(async () => {
      const here = await this.host.read();
      if (!here) return false;
      this.setAccount(here.account);
      if (this.status() !== 'connected' || this.host.mark.load() !== this.kept.device) return false;
      const next = noteChanges(snapshotOf(here.held), forget(this.kept.shadow, here.held.lost), this.host.now() / 1_000, this.print);
      if (next === this.kept.shadow) return false;
      this.keep({ shadow: next });
      return true;
    });
  }

  private setAccount(account: string | null): void {
    if (this.account === account) return;
    this.account = account;
    this.say();
  }

  // ---- Syncing -----------------------------------------------------------------------

  sync(): Promise<void> {
    return this.exclusively(async () => {
      const here = await this.host.read();
      if (!here) return;
      this.setAccount(here.account);
      if (this.status() !== 'connected') return;
      this.syncing = true;
      this.lastAttempt = this.host.now();
      this.say();
      try {
        await this.run(here.held);
        this.problem = null;
        this.lastSync = this.host.now();
      } catch (error) {
        if (error instanceof ProfileChanged) return;
        if (error instanceof DriveError && error.problem === 'signed-out') {
          this.expired = true;
          this.host.log('W', 'Google no longer accepts the sign-in');
          return;
        }
        const found = problemOf(error);
        // Once per kind: a computer left without a network asks every two minutes.
        if (found !== this.problem) this.host.log('W', `sync failed: ${describe(error)}`);
        this.problem = found;
      } finally {
        this.syncing = false;
        this.say();
      }
    });
  }

  private async run(held: Holding): Promise<void> {
    const began = this.host.now();
    const { connection } = this.kept;
    const stillConnected = () => {
      if (this.kept.connection !== connection) throw new ProfileChanged();
    };
    const files = await this.remote.list();
    const states = files.filter((file) => file.properties.kind === 'state');
    stillConnected();

    let shared: State | null = null;
    if (states.length === 1 && this.seen && states[0]!.properties.hash === this.seen.hash) {
      shared = this.seen.state;
    } else {
      for (const file of states) {
        const state = unpackState(await this.remote.download(file.id));
        if (state.version > SCHEMA_VERSION) throw new NewerVersion('The shared copy was written by a later version of the app');
        shared = shared ? mergeStates(shared, state) : state;
      }
      stillConnected();
    }

    let { shadow } = this.kept;
    if (shadow.joined && this.host.mark.load() !== this.kept.device) {
      // The sealed store was lost and started again: its emptiness is not a removal.
      shadow = EMPTY;
      this.host.log('W', 'the keys kept here were lost: taking the profile again');
    }
    const now = this.host.now() / 1_000;
    const snapshot = snapshotOf(held);
    const next = plan(snapshot, noteChanges(snapshot, forget(shadow, held.lost), now, this.print), shared, now, this.print);
    let after = next.shadow;
    const brought = Object.keys(next.apply);
    if (brought.length) {
      await this.host.write(changesOf(next.apply, held));
      const read = await this.host.read();
      if (!read) throw new ProfileChanged();
      after = agreed(after, next.apply, snapshotOf(read.held).values, this.print);
    }
    this.keep({ shadow: after });
    this.host.mark.save(this.kept.device);

    if (next.needsUpload || states.length > 1) {
      const packed = packState(next.state);
      await this.remote.upload(packed.bytes, 'profile', { kind: 'state', hash: packed.hash }, states[0]?.id ?? null);
      stillConnected();
      for (const extra of states.slice(1)) await this.remote.delete(extra.id);
      this.seen = { hash: packed.hash, state: next.state };
    } else {
      const hash = states[0]?.properties.hash;
      this.seen = hash ? { hash, state: next.state } : null;
    }

    const months = (await this.host.listening?.sync(this.remote, files, this.kept.device)) ?? { sent: 0, fetched: 0 };
    if (brought.length || next.needsUpload || months.sent || months.fetched) {
      const kinds = ['set', 'cred', 'src'].map((kind) => [kind, brought.filter((key) => key.startsWith(`${kind}.`)).length] as const);
      const list = kinds.filter(([, count]) => count).map(([kind, count]) => `${kind} ${count}`).join(', ');
      this.host.log('I', `brought [${list}], sent ${next.needsUpload ? 'changes' : 'nothing'}, months ${months.sent} up ${months.fetched} down, ${this.host.now() - began} ms`);
    }
  }
}

const describe = (error: unknown) => (error instanceof Error ? error.message : String(error));

function problemOf(error: unknown): Problem {
  if (error instanceof NewerVersion) return 'newer-version';
  const known: Partial<Record<DriveProblem, Problem>> = { offline: 'offline', 'storage-full': 'storage-full' };
  return (error instanceof DriveError && known[error.problem]) || 'refused';
}

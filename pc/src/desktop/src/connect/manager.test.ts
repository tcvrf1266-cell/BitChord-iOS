import type { ConnectEvent, SessionMessage } from '@bitchord/shared/connect';
import { describe, expect, it, vi } from 'vitest';
import * as linking from './link';
import { ConnectManager, type ProfileAsker } from './manager';

vi.mock('electron', () => ({ app: { getVersion: () => '1' }, powerMonitor: {}, safeStorage: {} }));

/** A phone with a session up, as the handshake leaves it. */
function connect(manager: ConnectManager, id: string, features: string[]) {
  const sent: SessionMessage[] = [];
  let closed = () => {};
  const link = { peer: { name: id, features }, send: (message: SessionMessage) => sent.push(message), onClosed: (then: () => void) => (closed = then), close: () => {} };
  const inside = manager as unknown as { attach(id: string, link: unknown, found: unknown): void; onMessage(id: string, message: SessionMessage): void };
  inside.attach(id, link, { id, name: id, host: 'h', port: 1, via: 'mdns' });
  return { asks: () => sent.flatMap((m) => (m.t === 'profileRequest' ? [m.asked] : [])), say: (m: SessionMessage) => inside.onMessage(id, m), leave: () => closed() };
}

describe('the profile', () => {
  it('is asked for once by itself, again by the listener, and its sign-in stays out of the page', () => {
    vi.useFakeTimers();
    const events: ConnectEvent[] = [];
    const heard: string[] = [];
    const profile = {
      isAsking: false as boolean,
      wantsProfile: true,
      askedOn: (name: string) => void heard.push(`asked on ${name}`),
      answered: (from: string, _name: string, { answer }: { answer: string }) => void heard.push(`${from}: ${answer}`),
    } satisfies ProfileAsker;
    const manager = new ConnectManager((event) => events.push(event));
    manager.serveProfile(profile);
    const android = connect(manager, 'Pixel', ['queue']);
    const iphone = connect(manager, 'iPhone', ['queue', 'profile']);
    manager.askForProfile();
    expect([android.asks(), iphone.asks()]).toEqual([[], [false]]);

    profile.isAsking = true;
    manager.askForProfile();
    expect(iphone.asks()).toEqual([false, true]);
    iphone.say({ t: 'profile', answer: 'given', client: 'c', token: 'hidden' });
    expect(heard).toEqual(['asked on iPhone', 'iPhone: given']);
    expect(JSON.stringify(events)).not.toContain('hidden');

    profile.isAsking = false;
    iphone.say({ t: 'profile', answer: 'withdrawn' });
    manager.askForProfile();
    expect(iphone.asks()).toEqual([false, true, false]);
    vi.useRealTimers();
  });
});

it('says once that a phone does not answer, however often it looks', async () => {
  const warn = vi.spyOn(console, 'warn').mockImplementation(() => {});
  const inside = new ConnectManager(() => {}) as unknown as { consider(found: unknown): Promise<void> };
  // Nobody listens on port 1.
  for (let n = 0; n < 3; n++) await inside.consider({ id: 'iPhone', name: 'iPhone', host: '127.0.0.1', port: 1, via: 'remembered' });
  expect(warn).toHaveBeenCalledTimes(1);
  warn.mockRestore();
});

describe('phones not paired yet', () => {
  /** A phone that only says hello, as link.ts hears it. */
  function phone(manager: ConnectManager) {
    const inside = manager as unknown as { consider(found: unknown): Promise<void>; dropGone(): void; live: Map<string, { unseen: number }> };
    let invites: boolean | undefined;
    vi.spyOn(linking, 'greet').mockImplementation(
      () => Promise.resolve({ socket: { close: () => {} }, hello: { id: 'i', name: 'iPhone', platform: 'ios', form: 'phone', ...(invites === undefined ? {} : { invites }) } }) as never,
    );
    return {
      look: async (reached: boolean) => {
        for (const entry of inside.live.values()) entry.unseen++;
        if (reached) await inside.consider({ id: 'i', name: 'iPhone', host: 'h', port: 1, via: 'mdns' });
        inside.dropGone();
      },
      invite: (on: boolean) => (invites = on),
    };
  }
  const seen = (manager: ConnectManager) => manager.snapshot().devices.map((d) => [d.name, d.invites]);

  it('are listed with their invitation, which starts nothing, and go after three looks without them', async () => {
    const manager = new ConnectManager(() => {});
    const pair = vi.spyOn(manager, 'pair');
    const iphone = phone(manager);
    await iphone.look(true);
    expect(seen(manager)).toEqual([['iPhone', false]]);
    iphone.invite(true);
    await iphone.look(true);
    expect(seen(manager)).toEqual([['iPhone', true]]);
    iphone.invite(false);
    await iphone.look(true);
    expect(seen(manager)).toEqual([['iPhone', false]]);
    await iphone.look(false);
    await iphone.look(false);
    expect(seen(manager)).toHaveLength(1);
    await iphone.look(false);
    expect(seen(manager)).toEqual([]);
    expect(pair).not.toHaveBeenCalled();
    vi.restoreAllMocks();
  });

  it('are looked for only while the window is on screen', () => {
    vi.useFakeTimers();
    let shown = false;
    const inside = new ConnectManager(() => {}, () => shown) as unknown as { run(): void; halt(): void; scanSoon(): void };
    const scan = vi.spyOn(inside, 'scanSoon').mockImplementation(() => {});
    inside.run();
    vi.advanceTimersByTime(60_000);
    expect(scan).toHaveBeenCalledTimes(1);
    shown = true;
    vi.advanceTimersByTime(24_000);
    expect(scan).toHaveBeenCalledTimes(3);
    inside.halt();
    vi.useRealTimers();
  });
});

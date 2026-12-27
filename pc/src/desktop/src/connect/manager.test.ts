import type { ConnectEvent, SessionMessage } from '@bitchord/shared/connect';
import { describe, expect, it, vi } from 'vitest';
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

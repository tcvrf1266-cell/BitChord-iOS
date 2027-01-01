// @vitest-environment happy-dom
import { act } from 'react';
import { createRoot, type Root } from 'react-dom/client';
import { afterEach, beforeEach, expect, it, vi } from 'vitest';
import type { ConnectPairing } from '@bitchord/shared/connect';

const connect = vi.hoisted(() => ({ pairWith: vi.fn(), cancelPairing: vi.fn() }));
vi.mock('./session', async () => {
  const { create } = await import('zustand');
  return { ...connect, useConnect: create(() => ({ snapshot: null, remote: null })) };
});

import { ConnectInvitation } from './ConnectInvitation';
import { useConnect } from './session';

(globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;

let root: Root;
/** The dialog's words, null without one. */
const dialog = () => document.querySelector('[aria-modal]')?.textContent ?? null;
const click = (label: string) => act(() => [...document.querySelectorAll('button')].find((b) => b.textContent === label)!.click());

const say = (invites: boolean, pairing: ConnectPairing | null = null) =>
  act(() =>
    useConnect.setState({
      snapshot: {
        enabled: true,
        name: 'PC',
        form: 'desktop',
        pairing,
        devices: [
          { id: 'i', name: 'iPhone', platform: 'ios', form: 'phone', paired: false, connected: false, state: null, stateAt: 0, queue: null, addons: null, invites, givesSources: false },
        ],
      },
    }),
  );

beforeEach(() => {
  vi.clearAllMocks();
  useConnect.setState({ snapshot: null });
  root = createRoot(document.createElement('div'));
  act(() => root.render(<ConnectInvitation />));
});
afterEach(() => act(() => root.unmount()));

it('asks once for each invitation, and pairs only on a click', () => {
  say(false);
  expect(dialog()).toBeNull();
  say(true);
  expect(dialog()).toContain('iPhone wants to connect');
  click('Not now');
  say(true);
  expect(dialog()).toBeNull();
  // Taken back there, then sent again.
  say(false);
  say(true);
  expect(connect.pairWith).not.toHaveBeenCalled();
  click('Pair');
  expect(connect.pairWith).toHaveBeenCalledWith('i');
});

it('shows the code to compare, and goes when they are paired', () => {
  say(true);
  click('Pair');
  say(true, { deviceId: 'i', name: 'iPhone', code: '123456', status: 'waiting' });
  expect(dialog()).toContain('123 456');
  say(false, { deviceId: 'i', name: 'iPhone', code: '123456', status: 'paired' });
  expect(dialog()).toBeNull();
});

it('says why it did not work, and Cancel stops a pairing', () => {
  say(true);
  click('Pair');
  say(true, { deviceId: 'i', name: 'iPhone', code: null, status: 'declined' });
  expect(dialog()).toContain('iPhone said no.');
  click('Close');
  expect(connect.cancelPairing).not.toHaveBeenCalled();
  say(false);
  say(true);
  click('Pair');
  say(true, { deviceId: 'i', name: 'iPhone', code: '123456', status: 'waiting' });
  click('Cancel');
  expect(connect.cancelPairing).toHaveBeenCalledOnce();
  expect(dialog()).toBeNull();
});

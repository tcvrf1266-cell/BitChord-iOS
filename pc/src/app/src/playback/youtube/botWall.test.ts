// @vitest-environment happy-dom
import { beforeEach, describe, expect, it, vi } from 'vitest';

let signedIn = true;
vi.mock('@/extension/useYtAuth', () => ({ ytAuthSnapshot: () => ({ signedIn }) }));
vi.mock('./botguard', () => ({ botguard: { mint: async () => 'token' } }));

import { accountGoesFirst, BotWallError, onSessionChanged, resolvePlayer, UnplayableError, WALL_MS } from './resolver';

const player = (playabilityStatus: object, streamingData?: object) => ({ success: true, status_code: 200, data: { playabilityStatus, streamingData, responseContext: {}, videoDetails: { videoId: 'a' } } });
const yt = (answer: () => unknown) => ({ session: { context: { client: { visitorData: 'v' } }, player: null }, actions: { execute: vi.fn(async () => answer()) } }) as never;
const wall = (reason: string) => yt(() => player({ status: 'LOGIN_REQUIRED', reason }));

beforeEach(() => {
  signedIn = true;
  onSessionChanged();
});

describe('YouTube taking the anonymous visitor for a bot', () => {
  it.each(['Accedi per confermare di non essere un bot', 'Sign in to confirm you’re not a bot'])('is no verdict on the song: %s', async (reason) => {
    await expect(resolvePlayer(wall(reason), 'song')).rejects.toBeInstanceOf(BotWallError);
    // Asked again it goes out again, with every client: nothing was held against the song.
    const again = wall(reason);
    await expect(resolvePlayer(again, 'song')).rejects.toBeInstanceOf(BotWallError);
    expect((again as unknown as { actions: { execute: ReturnType<typeof vi.fn> } }).actions.execute).toHaveBeenCalledTimes(3);
  });

  it('puts the account first for half an hour, for a listener who has one', async () => {
    expect(accountGoesFirst()).toBe(false);
    await resolvePlayer(wall('Sign in to confirm you’re not a bot'), 'song').catch(() => {});
    expect(accountGoesFirst()).toBe(true);
    expect(accountGoesFirst(Date.now() + WALL_MS + 1)).toBe(false);
    signedIn = false;
    expect(accountGoesFirst()).toBe(false);
  });

  it('leaves an age gate what it was', async () => {
    const error = await resolvePlayer(wall('Sign in to confirm your age'), 'song').catch((e: unknown) => e);
    expect(error).toBeInstanceOf(UnplayableError);
    expect((error as UnplayableError).ageGated).toBe(true);
    expect(accountGoesFirst()).toBe(false);
  });
});

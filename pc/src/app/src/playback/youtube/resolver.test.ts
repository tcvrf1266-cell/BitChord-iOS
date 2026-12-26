// @vitest-environment happy-dom
import { beforeEach, describe, expect, it } from 'vitest';
import { clientsFor, isDemoted, noteRefusedMidSong } from './resolver';

const DAY = 24 * 3_600_000;
const NOW = Date.now();

beforeEach(() => localStorage.clear());

describe('a client that is cut off mid-song', () => {
  it('goes first until it has happened to two songs, however often to one', () => {
    noteRefusedMidSong('VISIONOS', 'one', NOW);
    noteRefusedMidSong('VISIONOS', 'one', NOW + 1000);
    expect(clientsFor('next')[0]).toBe('VISIONOS');
    noteRefusedMidSong('VISIONOS', 'two', NOW + 2000);
    expect(clientsFor('next')).toEqual(['YTMUSIC', 'VISIONOS', 'WEB', 'MWEB']);
  });

  it('is tried first again after a week, and two songs far apart mean nothing', () => {
    noteRefusedMidSong('VISIONOS', 'one', NOW - 3 * DAY);
    noteRefusedMidSong('VISIONOS', 'two', NOW);
    expect(isDemoted('VISIONOS', NOW)).toBe(false);
    noteRefusedMidSong('VISIONOS', 'three', NOW);
    expect(isDemoted('VISIONOS', NOW + 6 * DAY)).toBe(true);
    expect(isDemoted('VISIONOS', NOW + 8 * DAY)).toBe(false);
  });

  it('leaves the order alone when no client can be trusted, or the note is unreadable', () => {
    for (const client of ['VISIONOS', 'YTMUSIC', 'WEB', 'MWEB'] as const) {
      noteRefusedMidSong(client, 'one', NOW);
      noteRefusedMidSong(client, 'two', NOW);
    }
    expect(clientsFor('next')[0]).toBe('VISIONOS');
    localStorage.setItem('bitchord:youtube:refused-mid-song', '{');
    expect(clientsFor('next')[0]).toBe('VISIONOS');
  });
});

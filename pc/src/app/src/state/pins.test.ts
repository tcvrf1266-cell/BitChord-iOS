// @vitest-environment happy-dom
import { beforeEach, describe, expect, it } from 'vitest';
import type { MusicItem } from '@/data/music/types';
import { PIN_LIMIT, usePins } from './pins';

const item = (kind: MusicItem['kind'], id: string): MusicItem => ({
  kind, id, title: `T ${id}`, subtitle: 'S', artists: [], album: null, thumbnail: 'https://i', wide: kind === 'video', durationSec: null, explicit: false,
});
const pins = () => usePins.getState();

beforeEach(() => pins().take(''));

describe('the pins shared with the phones', () => {
  it('writes them as Swift does, and reads them back', () => {
    expect(pins().toggle(item('album', 'MPREb_1'))).toBe('pinned');
    pins().toggle(item('video', 'v1'));
    pins().toggle(item('spotify-playlist', 'sp'));
    expect(JSON.parse(pins().text)).toEqual([
      { page: { _0: { browseId: 'MPREb_1', title: 'T MPREb_1', subtitle: 'S', thumbnailUrl: 'https://i', type: 'ALBUM' } } },
      { track: { _0: { videoId: 'v1', title: 'T v1', subtitle: 'S', thumbnailUrl: 'https://i', isVideo: true } } },
      { page: { _0: { browseId: 'spotify:playlist:sp', title: 'T sp', subtitle: 'S', thumbnailUrl: 'https://i', type: 'PLAYLIST' } } },
    ]);
    expect(pins().cards.map(({ kind, id }) => [kind, id])).toEqual([['album', 'MPREb_1'], ['video', 'v1'], ['spotify-playlist', 'sp']]);
  });

  it('knows a playlist by either spelling of its id, and takes it off', () => {
    pins().take('[{"page":{"_0":{"browseId":"PLx","title":"P","subtitle":"","type":"PLAYLIST"}}}]');
    expect(pins().cards[0]).toMatchObject({ kind: 'playlist', id: 'VLPLx' });
    expect(pins().toggle(item('playlist', 'VLPLx'))).toBe('unpinned');
    expect(pins().text).toBe('[]');
  });

  it('keeps what only the phone can open, and never pushes a pin out', () => {
    const phones = { page: { _0: { browseId: 'local:playlist:1', title: 'Mine', subtitle: '', type: 'PLAYLIST' } } };
    pins().take(JSON.stringify([phones]));
    expect(pins().cards).toEqual([]);
    for (let n = 1; n < PIN_LIMIT; n++) expect(pins().toggle(item('song', `s${n}`))).toBe('pinned');
    expect(pins().toggle(item('song', 'more'))).toBe('full');
    expect((JSON.parse(pins().text) as unknown[])[0]).toEqual(phones);
    pins().take('nonsense');
    expect(pins().cards).toEqual([]);
  });
});

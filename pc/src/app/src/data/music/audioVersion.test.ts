import { expect, it, vi } from 'vitest';

const execute = vi.fn();
const getUpNext = vi.fn();

vi.mock('@/playback/youtube/innertube', () => ({
  getInnertube: vi.fn(),
  getMusicClient: vi.fn(async () => ({ music: { getUpNext }, actions: { execute } })),
  getSignedInnertube: vi.fn(),
}));

import { fetchAudioVersion } from './api';

it("leaves a song that is already the catalogue's alone", async () => {
  // "Prefer Music Only" asks for every row of the queue. Searched for, this one came back as a karaoke band's.
  getUpNext.mockResolvedValue({
    contents: [
      {
        type: 'PlaylistPanelVideo',
        video_id: 'sFvENQBc-F8',
        title: 'Smooth Criminal (2012 Remaster)',
        artists: [{ name: 'Michael Jackson' }],
        album: { name: 'Bad' },
        duration: { seconds: 258 },
      },
    ],
  });
  expect(await fetchAudioVersion('sFvENQBc-F8')).toBeNull();
  expect(execute).not.toHaveBeenCalled();
});

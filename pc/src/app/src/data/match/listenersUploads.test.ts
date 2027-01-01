import { describe, expect, it } from 'vitest';
import { best, readingsOfTitle, sameRecording, type MatchCandidate } from './trackMatcher';

// Real rows of a playlist made of listeners' uploads, the same as in the iPhone's TrackMatcherTests.
const secs = (text: string | null) => (text ? text.split(':').reduce((t, p) => t * 60 + Number(p), 0) : null);
const song = (title: string, artist: string, length: string | null = null): MatchCandidate => ({ title, artist, durationSec: secs(length), album: null });

function found(title: string, uploader: string, length: string | null, ...candidates: MatchCandidate[]) {
  const target = { title, artist: uploader, durationSec: secs(length), isVideo: true };
  expect(best(candidates, target)).toBeNull();
  for (const reading of readingsOfTitle(target)) {
    const match = sameRecording(candidates, reading);
    if (match) return match;
  }
  return null;
}

describe("a listener's upload", () => {
  it('is found by the artist in its title', () => {
    const live = song('Blue Train (Live In Stockholm, Sweden / 1961)', 'John Coltrane', '10:45');
    const studio = song('Blue Train (Remastered 2003/Rudy Van Gelder Edition)', 'John Coltrane', '10:45');
    expect(found('John Coltrane - Blue Train', 'jazzhole13', '10:45', live, studio)).toBe(studio);
    const soWhat = song('So What (feat. John Coltrane & Bill Evans)', 'Miles Davis', '9:23');
    expect(found('So What - Miles Davis (1959)', 'djbuddylovecooljazz', '9:23', soWhat)).toBe(soWhat);
    const nefertiti = song('Nefertiti', 'Miles Davis', '7:55');
    expect(found('Nefertiti by Miles Davis', 'Hafiz Latif', '7:56', nefertiti)).toBe(nefertiti);
    const unit7 = song('Unit 7', 'Wes Montgomery & Wynton Kelly Trio', '6:47');
    expect(found('Wynton Kelly Trio (Wes Montgomery)_ Unit 7', 'rapitroy', '6:44', unit7)).toBe(unit7);
    const yardbird = song('Yardbird Suite', 'Charlie Parker Septet', '2:58');
    expect(found('Charlie "Bird" Parker - Yardbird Suite', 'ConvertToMetal', '3:01', yardbird)).toBe(yardbird);
    const cherryBomb = song('Cherry Bomb', 'The Runaways', '2:18');
    expect(found('9. The Runaways - Cherry Bomb', 'Joel Gustafsson', '2:18', cherryBomb)).toBe(cherryBomb);
  });

  it('is taken at its word only when everything agrees', () => {
    const studio = song('Waltz for Debby', 'Bill Evans', '7:00');
    const upload = 'Bill Evans - Waltz For Debby';
    expect(found(upload, 'jazzhole13', '7:02', studio)).toBe(studio);
    expect(found(upload, 'jazzhole13', '4:30', studio)).toBeNull();
    expect(found(upload, 'jazzhole13', null, studio)).toBeNull();
    expect(found(`${upload} (Live)`, 'jazzhole13', '7:00', studio)).toBeNull();
    expect(found(`${upload} (Cover)`, 'jazzhole13', '7:00', studio)).toBeNull();
    expect(found(upload, 'jazzhole13', '7:00', song('Waltz for Debby', 'Monica Zetterlund', '7:00'))).toBeNull();
    expect(found(upload, 'jazzhole13', '7:00', song('Waltz for Debby', '', '7:00'))).toBeNull();
    expect(readingsOfTitle({ title: 'bitch lasagna', artist: 'PewDiePie' })).toEqual([]);
    expect(readingsOfTitle({ title: 'Hi-Fly', artist: 'Somebody' })).toEqual([]);
    expect(readingsOfTitle({ title: 'Queen - Bohemian Rhapsody', artist: 'Queen' }).map((r) => r.artist)).toEqual(['Bohemian Rhapsody']);
  });
});

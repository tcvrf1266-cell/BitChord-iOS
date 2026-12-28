import { describe, expect, it } from 'vitest';
import { line } from './model';
import { bestGeniusUrl, bestLrclibLines, kugouHashes, lrclibClean } from './providers';
import { RecordingName, withoutTimes } from './recordingName';

/** The iPhone's RecordingNameTests, LRCFormatTests and LineSyncedProviderTests, on the same names. */
const same = (title: string, artist: string, otherTitle: string, otherArtist: string) =>
  new RecordingName(title, artist).isSameSong(new RecordingName(otherTitle, otherArtist));

describe('RecordingName', () => {
  it('knows the same song under its many names', () => {
    expect(same("Per un'ora d'amore", 'Matia Bazar', 'Per Un’Ora D’Amore', 'Matia Bazar')).toBe(true);
    expect(same('Con te partirò', 'Andrea Bocelli', 'Con Te Partiro', 'Andrea Bocelli')).toBe(true);
    expect(same('Bohemian Rhapsody - Remastered 2011', 'Queen', 'Bohemian Rhapsody (Remastered 2011)', 'Queen')).toBe(true);
    expect(same('Queen – Bohemian Rhapsody', 'Queen Official', 'Bohemian Rhapsody', 'Queen')).toBe(true);
    expect(same('Vasco Rossi - Sally', 'UltraSuoniRecords', 'Sally', 'Vasco Rossi')).toBe(true);
    expect(same('Zitti e buoni', 'ManeskinOfficial', 'ZITTI E BUONI', 'Måneskin')).toBe(true);
    expect(same('Volare', 'Il Volo', 'Nel blu, dipinto di blu (Volare)', 'Il Volo')).toBe(true);
    expect(same('Musica leggerissima', 'Colapesce e Dimartino', 'Musica leggerissima', 'Colapesce, Dimartino')).toBe(true);
    expect(same('Sally', 'Vasco Rossi', 'Sally', '')).toBe(true);
  });

  it('keeps other songs out', () => {
    expect(same('Sally', 'Vasco Rossi', 'Albachiara', 'Vasco Rossi')).toBe(false);
    expect(same('Sally', 'Vasco Rossi', 'Sally', 'Qualcun Altro')).toBe(false);
    expect(same('Sally (Live)', 'Vasco Rossi', 'Albachiara (Live)', 'Vasco Rossi')).toBe(false);
    expect(same('Song A - 2011 Remaster', 'Blur', 'Song B - 2011 Remaster', 'Blur')).toBe(false);
    expect(same('Home', 'Michael Bublé', 'Coming Home', 'Michael Bublé')).toBe(false);
  });

  it('calls another take only what is sung differently', () => {
    const song = new RecordingName('Get Lucky', 'Daft Punk');
    expect(song.isOtherTake(new RecordingName('Get Lucky (Radio Edit)', 'Daft Punk'))).toBe(false);
    expect(song.isOtherTake(new RecordingName('Get Lucky (Live)', 'Daft Punk'))).toBe(true);
    expect(song.isSame(new RecordingName('Get Lucky (Radio Edit)', 'Daft Punk'))).toBe(false);
  });

  it('keeps one break between verses when the times go', () => {
    const lines = withoutTimes([line(0, ''), line(9000, 'one'), line(12000, ''), line(13000, ''), line(20000, 'two'), line(30000, '')]);
    expect(lines.map((l) => l.text)).toEqual(['one', '', 'two']);
    expect(lines.every((l) => l.timeMs === 0)).toBe(true);
  });
});

describe('LRCLIB search', () => {
  const wanted = new RecordingName('Sally', 'Vasco Rossi');
  const hit = (trackName: string, artistName: string, duration: number, words: string) => ({ trackName, artistName, duration, syncedLyrics: `[00:05.00]${words}` });
  const best = (hits: ReturnType<typeof hit>[]) => bestLrclibLines(hits, 280, wanted)?.lines.filter((l) => l.text) ?? null;

  it('does not take another song or take for this one', () => {
    expect(best([hit('Albachiara', 'Vasco Rossi', 280, 'wrong song'), hit('Sally', 'Qualcun Altro', 280, 'wrong artist')])).toBeNull();
    expect(best([hit('Sally (Live)', 'Vasco Rossi', 280, 'live'), hit('Sally', 'VASCO ROSSI', 284, 'studio')])!.map((l) => l.text)).toEqual(['studio']);
  });

  it('gives the words of another cut without their times', () => {
    expect(best([hit('Sally (Live)', 'Vasco Rossi', 280, 'live')])!.map((l) => [l.text, l.timeMs])).toEqual([['live', 0]]);
    expect(best([hit('Sally', 'Vasco Rossi', 288, 'in step')])![0]!.timeMs).toBe(5000);
    expect(best([hit('Sally', 'Vasco Rossi', 289, 'too long')])![0]!.timeMs).toBe(0);
    expect(best([hit('Sally', 'Vasco Rossi', 0, 'no length')])![0]!.timeMs).toBe(5000);
  });

  it('asks for a remix by its name', () => {
    expect(lrclibClean('Cenere (Remix)')).toBe('Cenere (Remix)');
    expect(lrclibClean('Cenere (Official Video)')).toBe('Cenere');
  });
});

it('leaves out the other songs KuGou answers with', () => {
  const entry = (hash: string, songname: string, singername: string) => ({ hash, songname, singername, duration: 248 });
  const rows = [
    entry('other', 'Starboy', 'Daft Punk'), entry('live', 'Get Lucky (Live)', 'Daft Punk'), entry('cover', 'Get Lucky', 'Halestorm'),
    entry('right', 'Get Lucky (Radio Edit)', 'Daft Punk、Pharrell Williams'), entry('script', 'Get Lucky', '蠢朋克'),
  ];
  expect(kugouHashes(rows, 248, new RecordingName('Get Lucky', 'Daft Punk'))).toEqual(['right', 'script']);
  // Names in another script say nothing either way.
  expect(kugouHashes(rows, 248, new RecordingName('晴天', '周杰伦'))).toHaveLength(5);
});

it('wants both the title and the artist from Genius', () => {
  const result = (title: string, artist_names: string) => ({ title, artist_names, url: `https://genius.com/${title}`, path: `/${title}` });
  const hits = [result('Around the World', 'Daft Punk'), result('Get Lucky (Radio Edit)', 'Daft Punk'), result('Get Lucky', 'Daft Punk')];
  expect(bestGeniusUrl(hits, 'One More Time', 'Daft Punk')).toBeNull();
  expect(bestGeniusUrl(hits, 'Get Lucky', 'Halestorm')).toBeNull();
  expect(bestGeniusUrl(hits, 'Get Lucky', 'Daft Punk')).toBe('https://genius.com/Get Lucky');
  expect(bestGeniusUrl(hits, 'Get Lucky (Radio Edit)', 'DaftPunkVEVO')).toBe('https://genius.com/Get Lucky (Radio Edit)');
});

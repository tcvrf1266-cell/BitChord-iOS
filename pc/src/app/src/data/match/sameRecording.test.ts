import { describe, expect, it } from 'vitest';
import cases from './same_recording.json';
import { best, queries, score, type MatchCandidate, type MatchTarget } from './trackMatcher';

/**
 * The cases the iPhone and the TV answer too, from the same file: pc/prepare.sh copies it here from
 * BitChordKit/Tests/SourcesTests/Fixtures/same_recording.json.
 */
interface Row {
  title: string;
  artist: string;
  seconds?: number;
  album?: string;
  explicit?: boolean;
}

const candidate = ({ title, artist, seconds, album, explicit }: Row): MatchCandidate => ({
  title,
  artist,
  durationSec: seconds ?? null,
  album: album ?? null,
  explicit: explicit ?? null,
});
const target = ({ title, artist, seconds, album, explicit }: Row): MatchTarget => ({
  title,
  artist,
  durationSec: seconds ?? null,
  album: album ?? null,
  isExplicit: explicit ?? null,
});

describe('the same recording on every device', () => {
  it.each(cases.same)('$why: $wanted.title / $found.title', ({ same, wanted, found }) => {
    expect(score(candidate(found), target(wanted)) !== null).toBe(same);
  });

  it.each(cases.picks)('$why', ({ wanted, found, pick }) => {
    const rows = found.map(candidate);
    expect(best(rows, target(wanted))).toBe(pick === null ? null : rows[pick]);
  });

  it.each(cases.queries)('searches for "$wanted.title"', ({ wanted, queries: expected }) => {
    expect(queries(target(wanted))).toEqual(expected);
  });
});

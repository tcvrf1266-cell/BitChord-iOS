import { describe, expect, it } from 'vitest';
import { speedLabel, validSpeed } from './speed';

describe('playback speed', () => {
  it('stays within half and double, in steps of 0.05', () => {
    expect(validSpeed(1.27)).toBe(1.25);
    expect(validSpeed(9)).toBe(2);
    expect(validSpeed(0.1)).toBe(0.5);
    expect(validSpeed('1.5')).toBe(1.5);
  });

  it('is normal for anything that isn’t a speed', () => {
    for (const value of [null, undefined, '', 'fast', Number.NaN]) expect(validSpeed(value)).toBe(1);
  });

  it('reads with the language’s decimal mark', () => {
    expect(speedLabel(1.25, 'it')).toBe('1,25×');
    expect(speedLabel(2, 'en')).toBe('2×');
  });
});

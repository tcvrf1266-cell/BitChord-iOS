import { describe, expect, it } from 'vitest';
import { accentVariables, hexColor, luminance, PALETTES, underWhite } from './accentPalette';

describe('colour palettes', () => {
  it('keeps the app’s own colours for Apple Music, and for a custom one never chosen', () => {
    expect(accentVariables('apple_music', '#123456', true)).toBeNull();
    expect(accentVariables('custom', '', true)).toBeNull();
  });

  it('writes white only on a fill dark enough for it', () => {
    for (const palette of PALETTES)
      for (const dark of [true, false]) {
        const colours = accentVariables(palette, '#ffee00', dark);
        if (colours) expect(1.05 / (luminance(colours['--keyColorBG']!) + 0.05)).toBeGreaterThanOrEqual(3);
      }
    expect(underWhite('#3a3a3c')).toBe('#3a3a3c');
  });

  it('reads the iPhone’s hex and nothing else', () => {
    expect(hexColor('#FF8800')).toBe('#ff8800');
    expect(hexColor(' ff8800 ')).toBe('#ff8800');
    expect(hexColor('red')).toBeNull();
    expect(hexColor('#fff')).toBeNull();
  });
});

/**
 * The iPhone's colour palettes (AccentPalette.swift): the accent of the buttons, switches, progress
 * bars and highlights. Apple Music's is the app's own; the others are tuned for each theme.
 */
export const PALETTES = ['apple_music', 'spotify', 'tidal', 'claude', 'monochrome', 'custom'] as const;
export type Palette = (typeof PALETTES)[number];

const ACCENTS: Partial<Record<Palette, { light: string; dark: string }>> = {
  spotify: { light: '#14a048', dark: '#1ed760' },
  tidal: { light: '#00968f', dark: '#33ffee' },
  claude: { light: '#c15f3c', dark: '#d97757' },
  monochrome: { light: '#3a3a3c', dark: '#8e8e93' },
};

export const isPalette = (value: unknown): value is Palette => PALETTES.includes(value as Palette);

/** "#RRGGBB" or "RRGGBB" in the form the page uses, or null. */
export function hexColor(text: string): string | null {
  const hex = /^#?([0-9a-f]{6})$/i.exec(text.trim())?.[1];
  return hex ? `#${hex.toLowerCase()}` : null;
}

const channels = (hex: string) => [1, 3, 5].map((at) => parseInt(hex.slice(at, at + 2), 16)) as [number, number, number];
const toHex = (rgb: number[]) => `#${rgb.map((c) => Math.round(c).toString(16).padStart(2, '0')).join('')}`;

export function luminance(hex: string): number {
  const [r, g, b] = channels(hex).map((c) => {
    const part = c / 255;
    return part <= 0.04045 ? part / 12.92 : ((part + 0.055) / 1.055) ** 2.4;
  }) as [number, number, number];
  return 0.2126 * r + 0.7152 * g + 0.0722 * b;
}

/** The colour, darkened until the white label of a filled button is 3 to 1 against it. */
export function underWhite(hex: string): string {
  let colour = hex;
  for (let step = 0; step < 40 && luminance(colour) > 0.3; step++) colour = toHex(channels(colour).map((c) => c * 0.95));
  return colour;
}

const VARIABLES = ['--keyColor', '--keyColor-rgb', '--keyColor-rollover', '--keyColor-pressed', '--keyColorBG', '--selectionColor', '--switchOn'];

/** What the palette puts in place of tokens.css's accent; null keeps the app's own. */
export function accentVariables(palette: Palette, customHex: string, dark: boolean): Record<string, string> | null {
  const custom = palette === 'custom' ? hexColor(customHex) : null;
  const accent = custom ?? ACCENTS[palette]?.[dark ? 'dark' : 'light'];
  if (!accent) return null;
  const filled = underWhite(accent);
  return {
    '--keyColor': accent,
    '--keyColor-rgb': channels(accent).join(', '),
    '--keyColor-rollover': `color-mix(in srgb, ${accent} 88%, ${dark ? 'white' : 'black'})`,
    '--keyColor-pressed': `color-mix(in srgb, ${accent} 80%, black)`,
    '--keyColorBG': filled,
    '--selectionColor': filled,
    '--switchOn': filled,
  };
}

/** The colour the choice is shown with. */
export const swatch = (palette: Palette, customHex: string, dark: boolean): string =>
  accentVariables(palette, customHex, dark)?.['--keyColor'] ?? (dark ? '#fa586a' : '#d60017');

export function paintAccent(palette: Palette, customHex: string): void {
  const { style, dataset } = document.documentElement;
  const colours = accentVariables(palette, customHex, dataset.theme === 'dark');
  for (const name of VARIABLES) {
    if (colours) style.setProperty(name, colours[name]!);
    else style.removeProperty(name);
  }
}

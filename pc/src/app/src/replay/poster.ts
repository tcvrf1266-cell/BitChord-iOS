import type { ReplaySummary } from '@/desktop';
import markSvg from '@/assets/logo-mark.svg?raw';
import { artworkAtPixels } from '@/lib/artwork';
import { FALLBACK_TRIO, loadBackdropTrio, type BackdropTrio, type Vec3 } from '@/lib/meshPalette';
import { collage, habits, headline, recap, rowsOf, storyArt, storyHue, wordsOf, type StoryPage, type StoryRow } from './story';
import { artistCount, grouped, plays, songCount, time } from './words';

/**
 * A card of the Replay as one 1080 × 1920 picture, at the iPhone's own
 * coordinates (Features/Social/ReplayPoster.swift). The story on the screen is
 * this same picture, so what is shared is what was seen.
 */

export const POSTER_WIDTH = 1080;
export const POSTER_HEIGHT = 1920;
const MARGIN = 72;
const CONTENT = POSTER_WIDTH - MARGIN * 2;
const ACCENT = '#fa2d48';

export interface PosterContent {
  summary: ReplaySummary;
  page: StoryPage;
  title: string;
  /** Whose Replay it is, under the title. */
  holder: string | null;
}

type Picture = HTMLImageElement;

/** Draws the card on [canvas] once its pictures are here; false when [signal] ended first. */
export async function drawPoster(canvas: HTMLCanvasElement, content: PosterContent, signal: AbortSignal): Promise<boolean> {
  const lit = storyArt(content.summary, content.page);
  const [pictures, trio, mark] = await Promise.all([
    loadPictures(artOf(content)),
    lit ? loadBackdropTrio(lit).catch(() => FALLBACK_TRIO) : FALLBACK_TRIO,
    logoMark(),
    Promise.all(['400', '600', '800'].map((weight) => document.fonts.load(`${weight} 40px "DM Sans"`).catch(() => []))),
  ]);
  if (signal.aborted) return false;
  canvas.width = POSTER_WIDTH;
  canvas.height = POSTER_HEIGHT;
  const context = canvas.getContext('2d');
  if (!context) return false;
  new Poster(context, content, pictures, mark).draw(trio);
  return true;
}

export function posterFile(canvas: HTMLCanvasElement): Promise<Blob> {
  return new Promise((resolve, reject) => canvas.toBlob((blob) => (blob ? resolve(blob) : reject(new Error('No picture'))), 'image/png'));
}

// ---- Pictures ---------------------------------------------------------------------------

function artOf({ summary, page }: PosterContent): string[] {
  if (page === 'intro' || page === 'minutes') {
    const { covers, faces } = collage(summary);
    return [...covers, ...faces];
  }
  if (page === 'songs' || page === 'artists' || page === 'albums') return rowsOf(summary, page).flatMap((row) => row.art ?? []);
  if (page !== 'everything') return [];
  return [...rowsOf(summary, 'songs'), ...rowsOf(summary, 'artists'), ...rowsOf(summary, 'albums', 3)].flatMap((row) => row.art ?? []);
}

/** The ones that load: a missing cover gets a coloured tile, never an error. */
async function loadPictures(urls: string[]): Promise<Map<string, Picture>> {
  const found = await Promise.all(
    [...new Set(urls)].map(async (url) => {
      const image = new Image();
      // Without this the canvas could not be turned into a file.
      image.crossOrigin = 'anonymous';
      image.referrerPolicy = 'no-referrer';
      image.src = artworkAtPixels(url, 544);
      return image.decode().then(
        () => [url, image] as const,
        () => null,
      );
    }),
  );
  return new Map(found.filter((one) => one !== null));
}

async function logoMark(): Promise<Picture | null> {
  const image = new Image();
  image.src = `data:image/svg+xml,${encodeURIComponent(markSvg.replace(/width="\d+" height="\d+"/, 'width="730" height="484"').replaceAll('currentColor', '#ffffff'))}`;
  return image.decode().then(
    () => image,
    () => null,
  );
}

/** [colour] turned [degrees] around the wheel at the same lightness (the CSS hue-rotate matrix). */
export function turned([r, g, b]: Vec3, degrees: number): Vec3 {
  const cos = Math.cos((degrees * Math.PI) / 180);
  const sin = Math.sin((degrees * Math.PI) / 180);
  const mix = (...[kr, kg, kb]: number[]) => Math.min(1, Math.max(0, r * kr! + g * kg! + b * kb!));
  return [
    mix(0.213 + cos * 0.787 - sin * 0.213, 0.715 - cos * 0.715 - sin * 0.715, 0.072 - cos * 0.072 + sin * 0.928),
    mix(0.213 - cos * 0.213 + sin * 0.143, 0.715 + cos * 0.285 + sin * 0.14, 0.072 - cos * 0.072 - sin * 0.283),
    mix(0.213 - cos * 0.213 - sin * 0.787, 0.715 - cos * 0.715 + sin * 0.715, 0.072 + cos * 0.928 + sin * 0.072),
  ];
}

/** The colour of the tile that stands in for a missing cover: the same for the same words. */
function tile(words: string): string {
  let hash = 0;
  for (const letter of words) hash = (hash * 31 + letter.codePointAt(0)!) | 0;
  return `hsl(${((hash % 360) + 360) % 360} 55% 45%)`;
}

// ---- Drawing ----------------------------------------------------------------------------

const heading = (size: number) => `800 ${size}px "DM Sans", system-ui, sans-serif`;
const strong = (size: number) => `600 ${size}px "DM Sans", system-ui, sans-serif`;
const plain = (size: number) => `400 ${size}px "DM Sans", system-ui, sans-serif`;
const white = (alpha: number) => `rgb(255 255 255 / ${alpha})`;

interface TextStyle {
  font: string;
  color?: string;
  /** Between letters, in ems. */
  tracking?: number;
  end?: boolean;
  /** Longer words end in "…". */
  within?: number;
}

class Poster {
  constructor(
    private readonly on: CanvasRenderingContext2D,
    private readonly content: PosterContent,
    private readonly pictures: Map<string, Picture>,
    private readonly mark: Picture | null,
  ) {}

  draw(trio: BackdropTrio) {
    const { summary, page } = this.content;
    this.backdrop(trio, storyHue(page));
    this.header();
    if (page === 'everything') return this.everything();
    const top = this.headline(headline(summary, page), 300) + 56;
    switch (page) {
      case 'intro':
        this.collage(top);
        return this.note('Built from your listening, only for you');
      case 'minutes':
        this.collage(top);
        return this.note(this.minutesDetail());
      case 'songs':
      case 'artists':
      case 'albums':
        return this.leaderboard(rowsOf(summary, page), top, page === 'artists');
      case 'genres':
        return this.genres(top);
      case 'habits':
        return habits(summary).forEach(({ value, label }, i) => {
          this.text(value, MARGIN, top + 100 + i * 240, { font: heading(110), within: CONTENT });
          this.text(label, MARGIN, top + 164 + i * 240, { font: plain(42), color: white(0.6), within: CONTENT });
        });
      case 'summary':
        return recap(summary).forEach(({ label, value }, i) => {
          this.text(label, MARGIN, top + 40 + i * 150, { font: plain(40), color: white(0.55) });
          this.text(value, MARGIN, top + 104 + i * 150, { font: strong(58), within: CONTENT });
        });
    }
  }

  /** Four wide lights in the cover's own colours, under an ink that keeps white words legible. */
  private backdrop(trio: BackdropTrio, hue: number) {
    const css = (colour: Vec3, alpha: number) => `rgb(${turned(colour, hue).map((part) => Math.round(part * 255)).join(' ')} / ${alpha})`;
    this.on.fillStyle = css(trio.deep, 1);
    this.on.fillRect(0, 0, POSTER_WIDTH, POSTER_HEIGHT);
    const lights: [number, number, Vec3][] = [
      [0.2, 0.16, trio.acc],
      [0.84, 0.22, trio.prim],
      [0.76, 0.66, trio.acc],
      [0.18, 0.78, trio.prim],
    ];
    for (const [fx, fy, colour] of lights) {
      const [x, y] = [POSTER_WIDTH * fx, POSTER_HEIGHT * fy];
      const light = this.on.createRadialGradient(x, y, 0, x, y, POSTER_WIDTH * 0.95);
      light.addColorStop(0, css(colour, 0.95));
      light.addColorStop(1, css(colour, 0));
      this.on.fillStyle = light;
      this.on.fillRect(0, 0, POSTER_WIDTH, POSTER_HEIGHT);
    }
    const ink = this.on.createLinearGradient(0, 0, 0, POSTER_HEIGHT);
    ink.addColorStop(0, 'rgb(0 0 0 / 0.35)');
    ink.addColorStop(0.42, 'rgb(0 0 0 / 0.15)');
    ink.addColorStop(1, 'rgb(0 0 0 / 0.55)');
    this.on.fillStyle = ink;
    this.on.fillRect(0, 0, POSTER_WIDTH, POSTER_HEIGHT);
  }

  private header() {
    const brand = { font: heading(46), color: white(0.9) };
    const brandWidth = this.width('BitChord', brand);
    const markWidth = 66;
    const markLeft = POSTER_WIDTH - MARGIN - brandWidth - 20 - markWidth;
    this.text('BitChord', POSTER_WIDTH - MARGIN, 132, { ...brand, end: true });
    if (this.mark) this.on.drawImage(this.mark, markLeft, 94, markWidth, (markWidth * 484) / 730);
    this.text(this.content.title, MARGIN, 132, { font: heading(46), within: markLeft - MARGIN - 32 });
    if (this.content.holder) this.label(this.content.holder, MARGIN, 182, 24, 0.55, 0.1);
  }

  /** The sentence, wrapped word by word. Returns the bottom of its last line. */
  private headline(sentence: string, top: number): number {
    const style = (loud: boolean) => ({ font: loud ? heading(88) : strong(88), color: loud ? '#fff' : white(0.62) });
    const space = this.width(' ', style(false));
    let x = MARGIN;
    let y = top + 88;
    for (const word of wordsOf(sentence)) {
      const widths = word.map(({ text, loud }) => this.width(text, style(loud)));
      const whole = widths.reduce((sum, width) => sum + width, 0);
      if (x > MARGIN && x + whole > MARGIN + CONTENT) {
        x = MARGIN;
        y += 108;
      }
      word.forEach(({ text, loud }, i) => {
        this.text(text, x, y, style(loud));
        x += widths[i]!;
      });
      x += space;
    }
    return y + 24;
  }

  private collage(top: number) {
    const { covers, faces } = collage(this.content.summary);
    const tall = 900;
    const squares = [
      [0.22, 0.3, 500, -3],
      [0.02, 0.06, 260, -9],
      [0.66, 0, 215, 7],
    ] as const;
    const circles = [
      [0, 0.62, 185],
      [0.72, 0.32, 225],
      [0.46, 0.76, 200],
    ] as const;
    covers.forEach((url, i) => {
      const [fx, fy, size, angle] = squares[i]!;
      this.on.save();
      this.on.translate(MARGIN + CONTENT * fx + size / 2, top + tall * fy + size / 2);
      this.on.rotate((angle * Math.PI) / 180);
      this.art(url, '', -size / 2, -size / 2, size, false, true);
      this.on.restore();
    });
    faces.forEach((url, i) => {
      const [fx, fy, size] = circles[i]!;
      this.art(url, '', MARGIN + CONTENT * fx, top + tall * fy, size, true, true);
    });
  }

  private minutesDetail(): string {
    const { summary } = this.content;
    const hours = Math.floor(summary.totalMs / 3_600_000);
    return hours > 1 ? `That’s ${grouped(hours)} hours, over ${plays(summary.totalPlays)}` : plays(summary.totalPlays);
  }

  private note(words: string) {
    this.text(words, MARGIN, POSTER_HEIGHT - 72, { font: plain(38), color: white(0.6), within: CONTENT });
  }

  /** The number one large, the others under it. */
  private leaderboard(rows: StoryRow[], top: number, round: boolean) {
    const [lead, ...others] = rows;
    if (!lead) return;
    const hero = 348;
    this.art(lead.art, lead.title, MARGIN, top, hero, round, true);
    const x = MARGIN + hero + 48;
    const within = POSTER_WIDTH - MARGIN - x;
    let y = top + 100;
    for (const line of this.lines(lead.title, { font: heading(66) }, within, 2)) {
      this.text(line, x, y, { font: heading(66), within });
      y += 74;
    }
    if (lead.subtitle) {
      this.text(lead.subtitle, x, y - 4, { font: plain(46), color: white(0.7), within });
      y += 62;
    }
    this.text(`${time(lead.ms)} · ${plays(lead.plays)}`, x, y, { font: plain(38), color: white(0.55), within });

    others.forEach((row, i) => {
      const rowTop = top + hero + 90 + i * 148;
      const stat = { font: plain(36), color: white(0.5) };
      const nameLeft = MARGIN + 62 + 108 + 28;
      this.text(String(i + 2), MARGIN, rowTop + 72, { font: heading(44), color: white(0.45) });
      this.art(row.art, row.title, MARGIN + 62, rowTop, 108, round);
      const listened = time(row.ms);
      this.text(listened, POSTER_WIDTH - MARGIN, rowTop + 72, { ...stat, end: true });
      this.text(row.title, nameLeft, rowTop + 72, { font: strong(48), within: POSTER_WIDTH - MARGIN - nameLeft - this.width(listened, stat) - 32 });
    });
  }

  private genres(top: number) {
    const [lead, ...others] = rowsOf(this.content.summary, 'genres');
    if (!lead) return;
    this.text(lead.title, MARGIN, top + 120, { font: heading(this.fitting(lead.title, 150, CONTENT)), within: CONTENT });
    this.text(time(lead.ms), MARGIN, top + 186, { font: plain(46), color: white(0.6) });
    others.forEach((row, i) => {
      const y = top + 300 + i * 106;
      this.text(String(i + 2), MARGIN, y, { font: heading(48), color: white(0.45) });
      this.text(row.title, MARGIN + 80, y, { font: strong(52), within: CONTENT - 360 });
      this.text(time(row.ms), POSTER_WIDTH - MARGIN, y, { font: plain(38), color: white(0.5), end: true });
    });
  }

  // The whole Replay on one card.

  private everything() {
    const { summary } = this.content;
    this.text(grouped(summary.totalMs / 60_000), MARGIN, 420, { font: heading(148) });
    this.label('Minutes listened', MARGIN, 476, 30, 0.7);
    const counts = [plays(summary.totalPlays), songCount(summary.distinctSongs), artistCount(summary.distinctArtists)];
    this.text(counts.join(' · '), MARGIN, 532, { font: plain(30), color: white(0.6), within: CONTENT });

    const columnWidth = (CONTENT - 36) / 2;
    const right = MARGIN + columnWidth + 36;
    const songs = rowsOf(summary, 'songs');
    const artists = rowsOf(summary, 'artists');
    this.label('Top songs', MARGIN, 620, 28, 0.7);
    if (artists.length) this.label('Top artists', right, 620, 28, 0.7);
    songs.forEach((row, i) => this.row(row, i, MARGIN, 674 + i * 116, columnWidth, false));
    artists.forEach((row, i) => this.row(row, i, right, 674 + i * 116, columnWidth, true));

    let y = 674 + Math.max(songs.length, artists.length) * 116 + 40;
    const albums = rowsOf(summary, 'albums', 3);
    if (albums.length) {
      this.label('Top albums', MARGIN, y, 28, 0.7);
      const size = 200;
      albums.forEach((album, i) => {
        const x = MARGIN + (i * (CONTENT - size)) / 2;
        const under = { within: size };
        this.art(album.art, album.title, x, y + 40, size, false);
        this.text(album.title, x, y + size + 78, { font: strong(25), ...under });
        this.text(album.subtitle ?? time(album.ms), x, y + size + 110, { font: plain(22), color: white(0.55), ...under });
      });
      y += size + 170;
    }
    const genres = rowsOf(summary, 'genres', 4);
    if (genres.length) {
      this.label('Top genres', MARGIN, y, 28, 0.7);
      let x = MARGIN;
      for (const { title } of genres) {
        const width = this.width(title, { font: strong(32) }) + 44;
        if (x + width > POSTER_WIDTH - MARGIN) break;
        this.on.fillStyle = white(0.15);
        this.on.beginPath();
        this.on.roundRect(x, y + 44, width, 62, 31);
        this.on.fill();
        this.text(title, x + 22, y + 86, { font: strong(32) });
        x += width + 14;
      }
    }
    this.text('Counted on your devices with BitChord Plus', MARGIN, POSTER_HEIGHT - 64, { font: strong(24), color: white(0.45), tracking: 0.04 });
  }

  private row(row: StoryRow, i: number, x: number, y: number, width: number, round: boolean) {
    this.text(String(i + 1), x, y + 57, { font: heading(34), color: i === 0 ? ACCENT : white(0.45) });
    this.art(row.art, row.title, x + 44, y, 84, round);
    const left = x + 44 + 84 + 20;
    const within = x + width - left;
    this.text(row.title, left, y + 36, { font: strong(30), within });
    this.text([row.subtitle, time(row.ms)].filter(Boolean).join(' · '), left, y + 72, { font: plain(25), color: white(0.6), within });
  }

  // ---- Pieces ----

  private art(url: string | null, words: string, x: number, y: number, size: number, round: boolean, raised = false) {
    const picture = url ? this.pictures.get(url) : undefined;
    const outline = new Path2D();
    outline.roundRect(x, y, size, size, round ? size / 2 : size * 0.07);
    this.on.save();
    if (raised) {
      this.on.shadowColor = 'rgb(0 0 0 / 0.45)';
      this.on.shadowBlur = 40;
      this.on.shadowOffsetY = 16;
    }
    this.on.fillStyle = picture ? '#1c1c1e' : tile(words);
    this.on.fill(outline);
    this.on.restore();
    if (!picture) {
      const letter = [...words.trim()][0]?.toLocaleUpperCase();
      if (letter) {
        const style = { font: heading(size * 0.45), color: white(0.85) };
        this.text(letter, x + (size - this.width(letter, style)) / 2, y + size * 0.66, style);
      }
      return;
    }
    const side = Math.min(picture.naturalWidth, picture.naturalHeight);
    this.on.save();
    this.on.clip(outline);
    this.on.drawImage(picture, (picture.naturalWidth - side) / 2, (picture.naturalHeight - side) / 2, side, side, x, y, size, size);
    this.on.restore();
  }

  private set(style: TextStyle) {
    this.on.font = style.font;
    this.on.letterSpacing = style.tracking ? `${style.tracking * Number(/(\d+(?:\.\d+)?)px/.exec(style.font)![1])}px` : '0px';
  }

  private width(words: string, style: TextStyle): number {
    this.set(style);
    return this.on.measureText(words).width;
  }

  private text(words: string, x: number, baseline: number, style: TextStyle) {
    const shown = style.within === undefined ? words : this.shortened(words, style, style.within);
    const width = this.width(shown, style);
    this.on.fillStyle = style.color ?? '#fff';
    this.on.fillText(shown, style.end ? x - width : x, baseline);
  }

  private label(words: string, x: number, baseline: number, size: number, alpha: number, tracking = 0.14) {
    this.text(words.toLocaleUpperCase(), x, baseline, { font: strong(size), color: white(alpha), tracking });
  }

  private shortened(words: string, style: TextStyle, within: number): string {
    if (this.width(words, style) <= within) return words;
    const letters = [...words];
    while (letters.length > 1 && this.width(`${letters.join('').trimEnd()}…`, style) > within) letters.pop();
    return `${letters.join('').trimEnd()}…`;
  }

  /** [words] on at most [most] lines; the last one keeps what doesn't fit, for text() to shorten. */
  private lines(words: string, style: TextStyle, within: number, most: number): string[] {
    const lines: string[] = [];
    for (const word of words.split(/\s+/)) {
      const longer = lines.length ? `${lines.at(-1)} ${word}` : word;
      if (lines.length && (lines.length === most || this.width(longer, style) <= within)) lines[lines.length - 1] = longer;
      else lines.push(word);
    }
    return lines;
  }

  /** The largest size, down to half of [size], at which [words] fit in one line. */
  private fitting(words: string, size: number, within: number): number {
    const width = this.width(words, { font: heading(size) });
    return Math.max(size / 2, Math.min(size, Math.floor((size * within) / width)));
  }
}

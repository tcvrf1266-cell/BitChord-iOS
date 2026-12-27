import { Check, ChevronLeft, ChevronRight, Copy, Download, Pause, X } from 'lucide-react';
import { useEffect, useMemo, useRef, useState, type ComponentProps, type PointerEvent } from 'react';
import { createPortal } from 'react-dom';
import type { ReplayPeriod, ReplaySummary } from '@/desktop';
import { drawPoster, POSTER_HEIGHT, POSTER_WIDTH, posterFile } from './poster';
import { habits, headline, recap, rowsOf, storyPages, storyTitle, type StoryPage } from './story';
import { time } from './words';

/** How long a card stays before the next one, as on the phones. */
const PAGE_SECONDS = 14;
/** A press this long was made to stop the clock, not to turn the card. */
const HOLD_MS = 500;
/** The share of a card, from its left edge, that means "back". */
const BACK_ZONE = 0.32;

const stillness = () => matchMedia('(prefers-reduced-motion: reduce)').matches;

export interface ReplayStoriesProps {
  summary: ReplaySummary;
  period: ReplayPeriod;
  start: StoryPage;
  holder: string | null;
  onClose: () => void;
}

/**
 * The Replay as a run of cards. They turn by themselves; the arrow keys, the
 * buttons beside the card and a click on either side of it turn them by hand,
 * the space bar or holding the card stops the clock, Escape leaves.
 */
export function ReplayStories({ summary, period, start, holder, onClose }: ReplayStoriesProps) {
  const pages = useMemo(() => storyPages(summary), [summary]);
  const [at, setAt] = useState(() => Math.max(0, pages.indexOf(start)));
  // Opened on the picture to share, it waits there.
  const [paused, setPaused] = useState(start === 'everything');
  const [held, setHeld] = useState(false);
  const [drawn, setDrawn] = useState<StoryPage | null>(null);
  const [away, setAway] = useState(document.hidden);
  const dialog = useRef<HTMLDivElement>(null);
  const canvas = useRef<HTMLCanvasElement>(null);
  const pressed = useRef(0);
  const page = pages[Math.min(at, pages.length - 1)]!;
  const last = at >= pages.length - 1;
  const turn = (by: number) => setAt((now) => Math.min(pages.length - 1, Math.max(0, now + by)));

  useEffect(() => {
    const drawing = new AbortController();
    void drawPoster(canvas.current!, { summary, page, title: storyTitle(period), holder }, drawing.signal).then((done) => done && setDrawn(page));
    return () => drawing.abort();
  }, [summary, period, holder, page]);

  useEffect(() => {
    const before = document.activeElement;
    dialog.current?.focus();
    const onVisibility = () => setAway(document.hidden);
    document.addEventListener('visibilitychange', onVisibility);
    return () => {
      document.removeEventListener('visibilitychange', onVisibility);
      if (before instanceof HTMLElement) before.focus();
    };
  }, []);

  useEffect(() => {
    // Ahead of the player's own keys, which would skip the song or stop it.
    const onKey = (event: KeyboardEvent) => {
      if (event.ctrlKey || event.metaKey || event.altKey) return;
      const onButton = event.target instanceof HTMLElement && event.target.closest('button');
      if (event.key === 'ArrowRight') turn(1);
      else if (event.key === 'ArrowLeft') turn(-1);
      else if (event.key === ' ' && !onButton) setPaused((now) => !now);
      else if (event.key === 'Escape') onClose();
      else {
        // A focused button still hears its own space bar, the player doesn't.
        if (event.key === ' ') event.stopImmediatePropagation();
        return;
      }
      event.preventDefault();
      event.stopImmediatePropagation();
    };
    window.addEventListener('keydown', onKey, true);
    return () => window.removeEventListener('keydown', onKey, true);
  });

  const onPress = () => {
    pressed.current = performance.now();
    setHeld(true);
  };
  const onRelease = (event: PointerEvent<HTMLElement>) => {
    if (!held) return;
    setHeld(false);
    if (performance.now() - pressed.current > HOLD_MS) return;
    const card = event.currentTarget.getBoundingClientRect();
    turn((event.clientX - card.left) / card.width < BACK_ZONE ? -1 : 1);
  };

  const running = !paused && !held && !away && drawn === page;
  return createPortal(
    <div
      ref={dialog}
      role="dialog"
      aria-modal="true"
      aria-label="Your Replay"
      tabIndex={-1}
      className="fixed inset-0 z-(--z-modal) flex animate-fade flex-col items-center justify-center gap-4 bg-black/90 px-4 pt-12 pb-5 text-white [-webkit-app-region:no-drag]"
      onPointerDown={(event) => event.target === event.currentTarget && onClose()}
    >
      <RoundButton label="Close Replay" onClick={onClose} className="absolute top-12 right-5">
        <X size={18} aria-hidden="true" />
      </RoundButton>
      <div className="flex min-h-0 w-full flex-1 items-center justify-center gap-5" onPointerDown={(event) => event.target === event.currentTarget && onClose()}>
        <RoundButton label="Previous" disabled={at === 0} onClick={() => turn(-1)}>
          <ChevronLeft size={20} aria-hidden="true" />
        </RoundButton>
        <div
          className="relative aspect-[9/16] h-full max-w-[calc(100vw-160px)] cursor-pointer touch-none overflow-hidden rounded-[18px] bg-[#17171a] shadow-[0_20px_60px_rgb(0_0_0/0.5)] select-none"
          onPointerDown={(event) => event.button === 0 && onPress()}
          onPointerUp={onRelease}
          onPointerLeave={() => setHeld(false)}
          onPointerCancel={() => setHeld(false)}
        >
          <canvas
            ref={canvas}
            width={POSTER_WIDTH}
            height={POSTER_HEIGHT}
            role="img"
            aria-label={described(summary, page)}
            className={`size-full object-contain transition-opacity duration-300 ${drawn === page ? 'opacity-100' : 'opacity-0'}`}
          />
          <Segments count={pages.length} at={at} running={running} last={last} onDone={() => turn(1)} />
          {paused && !last && (
            <span className="pointer-events-none absolute right-3 bottom-3 grid size-9 place-items-center rounded-full bg-black/45">
              <Pause size={16} fill="currentColor" aria-label="Paused" />
            </span>
          )}
        </div>
        <RoundButton label="Next" disabled={last} onClick={() => turn(1)}>
          <ChevronRight size={20} aria-hidden="true" />
        </RoundButton>
      </div>
      <ShareButtons key={page} canvas={canvas} ready={drawn === page} name={last ? 'BitChord Replay' : `BitChord Replay ${at + 1}`} onUse={() => setPaused(true)} />
    </div>,
    document.body,
  );
}

function Segments({ count, at, running, last, onDone }: { count: number; at: number; running: boolean; last: boolean; onDone: () => void }) {
  const still = stillness();
  return (
    <div aria-hidden="true" className="pointer-events-none absolute inset-x-[6.5%] top-[2.2%] flex gap-1">
      {Array.from({ length: count }, (_, i) => (
        <span key={i} className="h-[2.5px] flex-1 overflow-hidden rounded-pill bg-white/30">
          {i < at && <span className="block size-full bg-white" />}
          {i === at && (
            // The bar is the clock: a card is over when it is full. Without animations the cards wait for a hand.
            <span
              key={at}
              className="block size-full origin-left bg-white"
              style={still || last ? undefined : { animation: `replay-fill ${PAGE_SECONDS}s linear both`, animationPlayState: running ? 'running' : 'paused' }}
              onAnimationEnd={onDone}
            />
          )}
        </span>
      ))}
    </div>
  );
}

function ShareButtons({ canvas, ready, name, onUse }: { canvas: { current: HTMLCanvasElement | null }; ready: boolean; name: string; onUse: () => void }) {
  const [copied, setCopied] = useState<'yes' | 'no' | null>(null);
  const copy = async () => {
    onUse();
    try {
      await navigator.clipboard.write([new ClipboardItem({ 'image/png': posterFile(canvas.current!) })]);
      setCopied('yes');
    } catch {
      setCopied('no');
    }
  };
  const save = async () => {
    onUse();
    const url = URL.createObjectURL(await posterFile(canvas.current!));
    const link = document.createElement('a');
    link.href = url;
    link.download = `${name}.png`;
    link.click();
    setTimeout(() => URL.revokeObjectURL(url), 60_000);
  };
  const look = 'flex items-center gap-2 rounded-pill bg-white/15 px-4 py-2 type-callout-emphasized transition-colors duration-150 hover:bg-white/25 focus-visible:ring-2 focus-visible:ring-white disabled:opacity-45';
  return (
    <div className="flex flex-none items-center gap-3" aria-live="polite">
      <button type="button" className={look} disabled={!ready} onClick={() => void copy()}>
        {copied === 'yes' ? <Check size={15} aria-hidden="true" /> : <Copy size={15} aria-hidden="true" />}
        {copied === 'yes' ? 'Picture copied' : copied === 'no' ? 'Couldn’t copy to the clipboard' : 'Copy picture'}
      </button>
      <button type="button" className={look} disabled={!ready} onClick={() => void save()}>
        <Download size={15} aria-hidden="true" />
        Save picture
      </button>
    </div>
  );
}

function RoundButton({ label, className = '', ...props }: ComponentProps<'button'> & { label: string }) {
  return (
    <button
      type="button"
      aria-label={label}
      title={label}
      className={`grid size-10 flex-none place-items-center rounded-full bg-white/12 transition-[background-color,opacity] duration-150 hover:bg-white/25 focus-visible:ring-2 focus-visible:ring-white disabled:opacity-25 disabled:hover:bg-white/12 ${className}`}
      {...props}
    />
  );
}

/** What a card says, for a screen reader: the card itself is a picture. */
function described(summary: ReplaySummary, page: StoryPage): string {
  const sentence = headline(summary, page).replaceAll('*', '');
  const lines =
    page === 'songs' || page === 'artists' || page === 'albums' || page === 'genres'
      ? rowsOf(summary, page).map((row, i) => [`${i + 1}. ${row.title}`, row.subtitle, time(row.ms)].filter(Boolean).join(', '))
      : page === 'habits'
        ? habits(summary).map(({ value, label }) => `${label}: ${value}`)
        : page === 'summary' || page === 'everything'
          ? recap(summary).map(({ label, value }) => `${label}: ${value}`)
          : [];
  return [sentence, ...lines].filter(Boolean).join('\n');
}

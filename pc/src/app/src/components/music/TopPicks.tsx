import { CloudRain, Crosshair, Heart, HeartCrack, Leaf, Sun, Zap, type LucideIcon } from 'lucide-react';
import { useState, type ReactNode } from 'react';
import { PrefetchLink } from '@/components/PrefetchLink';
import { PlayIcon } from '@/components/icons/Transport';
import { shelfSection } from '@/components/shelf';
import { MOODS, moodQueue, pickId, pickQueue, type Mood, type TopPick } from '@/data/music/topPicks';
import type { Track } from '@/data/music/types';
import { ShelfSkeleton } from '@/skeletons/ShelfSkeleton';
import { useMuted } from '@/state/mutedArtists';
import { useHidden, usePreferences } from '@/state/preferences';
import { toast } from '@/state/toast';
import { useTopPicks } from '@/state/topPicks';
import { trackLog } from '@/playback/trackLog';
import { Artwork } from './Artwork';
import { hrefFor } from './links';
import { playList } from './play';
import { ShelfScroller, ShelfTitle } from './ShelfView';

const TITLE = 'Top Picks for You';

const MOOD: Record<Mood, { name: string; line: string; icon: LucideIcon; colors: [string, string] }> = {
  energy: { name: 'Energy', line: 'High-voltage tracks to keep you moving.', icon: Zap, colors: ['#ff6b36', '#ed215c'] },
  relax: { name: 'Relax', line: 'Easy, soothing sounds to slow things down.', icon: Leaf, colors: ['#4fc7ab', '#29739e'] },
  feelingBlue: { name: 'Feeling Blue', line: 'Sad songs for when you need them.', icon: CloudRain, colors: ['#5c7ddb', '#2e3380'] },
  feelGood: { name: 'Feel Good', line: 'Bright, upbeat songs to lift the day.', icon: Sun, colors: ['#ffcc40', '#ff8033'] },
  focus: { name: 'Focus', line: 'Steady music to keep you in the zone.', icon: Crosshair, colors: ['#8c73f2', '#45339e'] },
  heartbreak: { name: 'Heartbreak', line: 'Breakup anthems, one tear at a time.', icon: HeartCrack, colors: ['#994d8c', '#401f4d'] },
  love: { name: 'Love', line: 'Romantic songs for the moment.', icon: Heart, colors: ['#ff668c', '#bf1a59'] },
};

/** Asks for a station's songs and plays them, once at a time. */
function useStation(): [asking: string | null, play: (id: string, songs: () => Promise<Track[]>) => void] {
  const [asking, setAsking] = useState<string | null>(null);
  const play = async (id: string, songs: () => Promise<Track[]>) => {
    if (asking) return;
    setAsking(id);
    const hidden = useHidden.getState().ids;
    const found = (
      await songs().catch((error: unknown) => {
        trackLog.w(`${id} station failed: ${String(error)}`);
        return [];
      })
    ).filter((track) => !hidden.has(track.videoId));
    const tracks = useMuted.getState().artists.without(found, (track) => track);
    setAsking(null);
    if (!tracks.length) return toast('Could not load these tracks');
    playList(tracks, 0, { source: { title: TITLE, type: 'home' } });
  };
  return [asking, (id, songs) => void play(id, songs)];
}

function MoodArt({ mood }: { mood: Mood }) {
  const { name, icon: Icon, colors } = MOOD[mood];
  return (
    <div
      className="relative aspect-square w-full overflow-hidden rounded-artwork-md text-white"
      style={{ background: `linear-gradient(135deg, ${colors[0]}, ${colors[1]})` }}
    >
      <span className="absolute inset-x-4 top-3.5 type-title-2-emphasized [text-shadow:0_1px_8px_#0000004d]">{name}</span>
      <Icon className="absolute bottom-4 left-4 size-1/4 opacity-90" strokeWidth={2.2} aria-hidden="true" />
    </div>
  );
}

/** Faces in circles over a wash of the main one. */
function Faces({ images }: { images: string[] }) {
  return (
    <div className="relative isolate flex aspect-square w-full items-center justify-center overflow-hidden rounded-artwork-md bg-joe">
      {images[0] && <Artwork src={images[0]} displayWidth={240} className="absolute! inset-0 scale-125 opacity-70 blur-2xl" />}
      <span className="absolute inset-0 bg-black/25" aria-hidden="true" />
      {images.slice(0, 3).map((image, i) => (
        <div key={image} className={`relative rounded-full ring-2 ring-white/85 ${i ? '-ml-[9%] w-[30%]' : 'w-[46%]'}`} style={{ zIndex: 3 - i }}>
          <Artwork src={image} displayWidth={i ? 80 : 130} radius="50%" />
        </div>
      ))}
    </div>
  );
}

function wordsOf(pick: TopPick, listenerName: string | null): { over: string; title: string; under: string } {
  switch (pick.kind) {
    case 'release':
      return { over: `New from ${pick.artist}`, title: pick.item.title, under: pick.item.subtitle };
    case 'station': {
      const first = listenerName?.trim().split(/\s+/)[0];
      return { over: 'Made for You', title: first ? `${first}’s Station` : 'Your Station', under: '' };
    }
    case 'mood':
      return { over: 'Mood for You', title: MOOD[pick.mood].name, under: MOOD[pick.mood].line };
    case 'similar':
      return { over: `Featuring ${pick.artist}`, title: `${pick.artist} & Similar Artists`, under: '' };
    case 'artist':
      return { over: `Featuring ${pick.artist}`, title: pick.artist, under: pick.audience ?? '' };
    case 'newReleases':
      return { over: 'Made for You', title: pick.title, under: pick.subtitle };
    case 'discovery':
      return { over: 'Made for You', title: 'Discovery Station', under: '' };
  }
}

const overlay = 'absolute inset-0 z-2 grid place-items-center rounded-artwork-md bg-lockup-hover opacity-0 transition-opacity duration-100 ease-in group-hover/art:opacity-100 focus-visible:opacity-100';

function PlayOver({ label, asking, onClick }: { label: string; asking: boolean; onClick: () => void }) {
  return (
    <button className={`${overlay} ${asking ? 'opacity-100' : ''}`} aria-label={`Play ${label}`} aria-busy={asking} onClick={onClick}>
      <span className={`grid size-11 place-items-center rounded-full bg-thin-material text-white [backdrop-filter:saturate(180%)_blur(16px)] ${asking ? 'animate-pulse' : ''}`}>
        <PlayIcon size={22} />
      </span>
    </button>
  );
}

function Card({ over, title, under, children }: { over: string; title: string; under: string; children: ReactNode }) {
  return (
    <li className="flex min-w-0 flex-col [contain:layout_style]">
      <span className="mb-1.5 truncate type-footnote text-secondary">{over}</span>
      <div className="group/art relative">{children}</div>
      <span className="mt-2 truncate type-callout">{title}</span>
      {under && <span className="truncate type-callout text-secondary">{under}</span>}
    </li>
  );
}

/** Top Picks for You: a release and a few stations made from what the account listens to. */
export function TopPicksShelf() {
  const { picks: all, loading, listenerName } = useTopPicks();
  const muted = useMuted((s) => s.artists);
  const picks = all.filter((pick) => !muted.mutesPick(pick));
  const [asking, play] = useStation();
  if (loading) return <ShelfSkeleton kind="square" />;
  if (!picks.length) return null;
  return (
    <section className={shelfSection} aria-label={TITLE}>
      <ShelfTitle title={TITLE} />
      <ShelfScroller key={picks.length} kind="square">
        {picks.map((pick) => {
          const id = pickId(pick);
          const words = wordsOf(pick, listenerName);
          return (
            <Card key={id} {...words}>
              {pick.kind === 'mood' ? (
                <MoodArt mood={pick.mood} />
              ) : pick.kind === 'similar' || pick.kind === 'artist' ? (
                <Faces images={pick.images} />
              ) : (
                <Artwork src={pick.images[0] ?? null} displayWidth={240} radius="var(--radius-artwork-medium)" />
              )}
              {pick.kind === 'release' ? (
                <PrefetchLink to={hrefFor(pick.item) ?? '/'} className="absolute inset-0 z-2 rounded-artwork-md hover:bg-lockup-hover" aria-label={words.title} />
              ) : (
                <PlayOver label={words.title} asking={asking === id} onClick={() => play(id, () => pickQueue(pick))} />
              )}
            </Card>
          );
        })}
      </ShelfScroller>
    </section>
  );
}

/** Find Your Mood: the seven stations, each played from its tile. */
export function MoodShelf() {
  const hidden = usePreferences((s) => s.hideHomeMoods);
  const [asking, play] = useStation();
  if (hidden) return null;
  return (
    <section className={shelfSection} aria-label="Find Your Mood">
      <ShelfTitle title="Find Your Mood" />
      <ShelfScroller kind="square">
        {MOODS.map((mood) => (
          <li key={mood} className="group/art relative">
            <MoodArt mood={mood} />
            <PlayOver label={MOOD[mood].name} asking={asking === mood} onClick={() => play(mood, () => moodQueue(mood))} />
          </li>
        ))}
      </ShelfScroller>
    </section>
  );
}

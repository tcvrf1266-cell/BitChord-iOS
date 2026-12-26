import { keepPreviousData, useQuery, useQueryClient } from '@tanstack/react-query';
import { ChartNoAxesColumn, Image, Play } from 'lucide-react';
import { useEffect, useState, type ReactNode } from 'react';
import { useNavigate } from 'react-router';
import { PageHeader } from '@/components/PageHeader';
import { Artwork } from '@/components/music/Artwork';
import { albumHref } from '@/components/music/links';
import { playList } from '@/components/music/play';
import { EmptyState } from '@/components/music/States';
import type { Track } from '@/data/music/types';
import { desktop, type HeardSong, type ReplayEntry, type ReplayPeriod, type ReplaySummary } from '@/desktop';
import { useYtAuth } from '@/extension/useYtAuth';
import { useReplaySettings } from '@/playback/listening';
import { ReplayStories } from '@/replay/ReplayStories';
import type { StoryPage } from '@/replay/story';
import { day, grouped, hour, monthName, periodName, plays, time } from '@/replay/words';
import { artistPageFor } from '@/shell/nowPlayingLinks';

/** What the listener has played, on this computer and on every device of their profile. */
export default function ReplayPage() {
  const [period, setPeriod] = useState<ReplayPeriod>('always');
  const { data, isPending } = useReplay(period);
  return (
    <>
      <PageHeader title="Replay" />
      <div className="mx-(--body-gutter) mt-4 mb-7 flex flex-wrap items-center justify-between gap-x-6 gap-y-3">
        <p className="type-title-3 text-secondary first-letter:uppercase">{periodName(period)}</p>
        <PeriodTabs period={period} onChange={setPeriod} />
      </div>
      {data && !data.songs.length && (
        <EmptyState
          title="You haven’t listened to enough yet"
          detail={period === 'always' ? 'Listen a little more, and BitChord turns it into your Replay.' : 'Nothing in this period yet: try a longer one.'}
        />
      )}
      {data && data.songs.length > 0 && <Stories summary={data} />}
      {data && data.songs.length > 0 && <Charts summary={data} />}
      {!data && !isPending && <EmptyState title="Couldn’t read your Replay" />}
    </>
  );
}

function useReplay(period: ReplayPeriod) {
  const client = useQueryClient();
  // Pictures and other devices' months arrive after the page has opened.
  useEffect(() => desktop?.listening?.onChange(() => void client.invalidateQueries({ queryKey: ['replay'] })), [client]);
  return useQuery({
    queryKey: ['replay', period],
    queryFn: async () => (await desktop?.listening?.summary(period)) ?? null,
    // What is playing adds to it all the time: read again whenever the page opens.
    staleTime: 0,
    placeholderData: keepPreviousData,
  });
}

const PERIODS: { period: ReplayPeriod; label: string }[] = [
  { period: 'week', label: 'Weekly' },
  { period: 'month', label: 'Monthly' },
  { period: 'year', label: 'Yearly' },
  { period: 'always', label: 'All time' },
];

function PeriodTabs({ period, onChange }: { period: ReplayPeriod; onChange: (period: ReplayPeriod) => void }) {
  return (
    <div
      role="tablist"
      aria-label="Period"
      className="inline-flex items-center gap-0.5 rounded-pill bg-quinary p-[3px] shadow-[inset_0_0_0_0.75px_var(--systemQuaternary)]"
    >
      {PERIODS.map(({ period: one, label }) => (
        <button
          key={one}
          type="button"
          role="tab"
          aria-selected={one === period}
          onClick={() => onChange(one)}
          className={`rounded-pill px-4 py-1.5 type-callout-emphasized transition-[background-color,color,box-shadow] duration-150 ${
            one === period ? 'bg-page text-primary shadow-[0_1px_4px_rgb(0_0_0/0.25)]' : 'text-secondary hover:text-primary'
          }`}
        >
          {label}
        </button>
      ))}
    </div>
  );
}

/** The Replay as a run of cards, with its songs playing, and as a picture to share. */
function Stories({ summary }: { summary: ReplaySummary }) {
  const [open, setOpen] = useState<{ summary: ReplaySummary; start: StoryPage } | null>(null);
  const auth = useYtAuth();
  // The charts keep counting: the cards stay on the ones they were opened with.
  const show = (start: StoryPage) => setOpen({ summary, start });
  const look = 'flex items-center gap-2 rounded-pill px-4 py-2 type-callout-emphasized transition-[background-color,opacity] duration-150';
  return (
    <div className="mx-(--body-gutter) mb-7 flex flex-wrap gap-3">
      <button
        type="button"
        className={`${look} bg-key text-white hover:opacity-90`}
        onClick={() => {
          playList(summary.songs.map(toTrack), 0, SOURCE);
          show('intro');
        }}
      >
        <Play size={14} fill="currentColor" aria-hidden="true" />
        Play your Replay
      </button>
      <button type="button" className={`${look} bg-quinary hover:bg-quaternary`} onClick={() => show('everything')}>
        <Image size={15} aria-hidden="true" />
        Share as a picture
      </button>
      {open && (
        <ReplayStories summary={open.summary} period={open.summary.period} start={open.start} holder={auth.state === 'ready' ? (auth.auth.active?.name ?? null) : null} onClose={() => setOpen(null)} />
      )}
    </div>
  );
}

const SOURCE = { source: { title: 'Replay', type: 'other' } } as const;

function Charts({ summary }: { summary: ReplaySummary }) {
  const navigate = useNavigate();
  const genresOn = useReplaySettings((s) => s.genres);
  const { songs, artists, albums, genres } = summary;
  const play = (index: number) => playList(songs.map(toTrack), index, SOURCE);
  // Few rows know their page: the name does for the others.
  const openArtist = ({ browseId, title }: ReplayEntry) =>
    void artistPageFor('src:', { name: title, id: browseId }).then((href) => navigate(href));
  const openAlbum = ({ browseId, title, subtitle }: ReplayEntry) =>
    void navigate(albumHref(browseId) ?? `/search?q=${encodeURIComponent([title, subtitle].filter(Boolean).join(' '))}`);
  return (
    <div className="mx-(--body-gutter) mb-16">
      <div className="mb-9 grid grid-cols-2 gap-4 min-[1100px]:grid-cols-4">
        <Highlight label="Minutes listened" value={grouped(summary.totalMs / 60_000)} detail={plays(summary.totalPlays)} art={songs[0]!.art} />
        <Highlight label="Top song" value={songs[0]!.title} detail={songs[0]!.artist} art={songs[0]!.art} onClick={() => play(0)} />
        {artists[0] && (
          <Highlight label="Top artist" value={artists[0].title} detail={time(artists[0].ms)} art={artists[0].art} onClick={() => openArtist(artists[0]!)} />
        )}
        {albums[0] && (
          <Highlight label="Top album" value={albums[0].title} detail={albums[0].subtitle} art={albums[0].art} onClick={() => openAlbum(albums[0]!)} />
        )}
      </div>
      <div className="grid gap-x-10 gap-y-9 min-[1000px]:grid-cols-2">
        <Chart title="Top songs">
          {songs.map((song, i) => (
            <Row key={song.id} rank={i + 1} title={song.title} subtitle={song.artist} listening={song} art={song.art} onClick={() => play(i)} />
          ))}
        </Chart>
        <Chart title="Top artists">
          {artists.map((artist, i) => (
            <Row key={artist.title} rank={i + 1} title={artist.title} listening={artist} art={artist.art} round onClick={() => openArtist(artist)} />
          ))}
        </Chart>
        {albums.length > 0 && (
          <Chart title="Top albums">
            {albums.map((album, i) => (
              <Row
                key={`${album.title}|${album.subtitle ?? ''}`}
                rank={i + 1}
                title={album.title}
                subtitle={album.subtitle}
                listening={album}
                art={album.art}
                onClick={() => openAlbum(album)}
              />
            ))}
          </Chart>
        )}
        {genresOn && (
          <Chart title="Top genres">
            {genres.length > 0 ? (
              genres.map((genre, i) => <Row key={genre.title} rank={i + 1} title={genre.title} listening={genre} share={genre.ms / genres[0]!.ms} />)
            ) : (
              <li className="type-body text-secondary">Genres appear as your listening grows.</li>
            )}
          </Chart>
        )}
      </div>
      <h2 className="mt-10 mb-3 type-title-2-emphasized">Your listening</h2>
      <div className="grid grid-cols-3 gap-4">
        <Count label="Songs" value={summary.distinctSongs} />
        <Count label="Artists" value={summary.distinctArtists} />
        <Count label="Albums" value={summary.distinctAlbums} />
      </div>
      <div className="mt-4 flex flex-col gap-1 type-body text-secondary">
        {summary.peakHour !== null && <p>{`You listen most around ${hour(summary.peakHour)}.`}</p>}
        {summary.busiestDay && <p>{`Your biggest day was ${day(summary.busiestDay)}, with ${time(summary.busiestDayMs)} of music.`}</p>}
        {summary.since && <p>{`Counting since ${monthName(summary.since)}. It stays on your devices and in your own Google Drive, if you use the shared profile.`}</p>}
      </div>
    </div>
  );
}

/** One of the headline figures, lit by its own picture. */
function Highlight({ label, value, detail, art, onClick }: { label: string; value: string; detail: string | null; art: string | null; onClick?: () => void }) {
  const Card = onClick ? 'button' : 'div';
  return (
    <Card
      {...(onClick && { type: 'button', onClick })}
      className="group/card relative isolate flex h-[168px] min-w-0 flex-col justify-between overflow-hidden rounded-[16px] bg-neutral-800 p-4 text-start text-white shadow-[0_4px_20px_rgb(0_0_0/0.18)] outline-offset-2"
    >
      {art && (
        <span aria-hidden="true" className="absolute inset-0 -z-1 scale-150 blur-2xl saturate-150 transition-transform duration-500 group-hover/card:scale-[1.7]">
          <Artwork src={art} displayWidth={96} />
        </span>
      )}
      <span aria-hidden="true" className="absolute inset-0 -z-1 bg-linear-to-b from-black/25 to-black/60" />
      <span className="type-callout-emphasized opacity-85">{label}</span>
      <span className="flex min-w-0 flex-col gap-0.5">
        <span className="line-clamp-2 type-title-1-emphasized">{value}</span>
        {detail && <span className="truncate type-body opacity-80">{detail}</span>}
      </span>
    </Card>
  );
}

function Chart({ title, children }: { title: string; children: ReactNode }) {
  return (
    <section>
      <h2 className="mb-2 type-title-2-emphasized">{title}</h2>
      <ol className="flex flex-col">{children}</ol>
    </section>
  );
}

interface RowProps {
  rank: number;
  title: string;
  subtitle?: string | null;
  listening: { ms: number; plays: number };
  art?: string | null;
  round?: boolean;
  /** Of the first row's listening, drawn as a bar where there is no picture. */
  share?: number;
  onClick?: () => void;
}

function Row({ rank, title, subtitle, listening, art, round = false, share, onClick }: RowProps) {
  const content = (
    <>
      <span className="w-6 flex-none text-center type-title-3-emphasized text-key tabular-nums">{rank}</span>
      {share === undefined && (
        <span className="size-12 flex-none">
          {art ? (
            <Artwork src={art} displayWidth={96} radius={round ? '50%' : '6px'} />
          ) : (
            <span className={`grid size-full place-items-center bg-quaternary text-secondary ${round ? 'rounded-full' : 'rounded-[6px]'}`}>
              <ChartNoAxesColumn size={18} aria-hidden="true" />
            </span>
          )}
        </span>
      )}
      <span className="flex min-w-0 flex-1 flex-col gap-0.5">
        <span className="truncate type-body-emphasized text-primary">{title}</span>
        {share !== undefined && (
          <span aria-hidden="true" className="my-1 h-1 rounded-pill bg-key" style={{ width: `${Math.max(4, share * 100)}%` }} />
        )}
        <span className="truncate type-callout text-secondary">{[subtitle, time(listening.ms)].filter(Boolean).join(' · ')}</span>
      </span>
      {listening.plays > 0 && <span className="flex-none type-callout text-secondary tabular-nums">{plays(listening.plays)}</span>}
    </>
  );
  const row = 'flex w-full min-w-0 items-center gap-3 rounded-[10px] px-2 py-1.5 text-start';
  return (
    <li>
      {onClick ? (
        <button type="button" onClick={onClick} className={`${row} transition-colors duration-150 hover:bg-quinary`}>
          {content}
        </button>
      ) : (
        <div className={row}>{content}</div>
      )}
    </li>
  );
}

function Count({ label, value }: { label: string; value: number }) {
  return (
    <div className="flex flex-col items-center gap-0.5 rounded-[14px] bg-quinary py-4">
      <span className="type-title-1-emphasized tabular-nums">{grouped(value)}</span>
      <span className="type-callout text-secondary">{label}</span>
    </div>
  );
}

const toTrack = (song: HeardSong): Track => ({
  videoId: song.id,
  title: song.title,
  artists: song.artist ? [{ name: song.artist, id: song.artistId }] : [],
  album: song.album ? { name: song.album, id: song.albumId } : null,
  durationSec: null,
  explicit: false,
  thumbnail: song.art,
  index: null,
  plays: null,
});

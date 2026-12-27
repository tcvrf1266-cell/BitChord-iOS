import { RefreshCw, Search, Shuffle } from 'lucide-react';
import { useDeferredValue, useEffect, useMemo, useState } from 'react';
import { Navigate, useParams, useSearchParams } from 'react-router';
import { PageHeader } from '@/components/PageHeader';
import { PrefetchLink } from '@/components/PrefetchLink';
import { PlayIcon } from '@/components/icons/Transport';
import { Artwork } from '@/components/music/Artwork';
import { detailButton } from '@/components/music/DetailHeader';
import { EmptyState, LoadError, stateStyles } from '@/components/music/States';
import { TrackList } from '@/components/music/TrackList';
import { playList, shuffleList } from '@/components/music/play';
import type { NetworkKind } from '@/desktop';
import { albumsOf, artistsOf, isNetworkKind, KIND_NAMES, matching, sortTracks, trackOf, useNetwork, useNetworkSongs, watchNetwork, type NetworkGroup } from '@/network/library';
import { PlainSkeleton } from '@/skeletons/PageSkeletons';
import { seeAllGrid, seeAllTracks } from './pageStyles';

const TABS = [
  { id: 'songs', label: 'Songs' },
  { id: 'artists', label: 'Artists' },
  { id: 'albums', label: 'Albums' },
] as const;

/** Cards drawn at first, and added each time the end of them comes near. */
const CARDS = 120;

/** The music on the listener's own server, by song, artist or album (the iPhone's NetworkLibraryScreen). */
export default function NetworkLibraryPage() {
  const { kind } = useParams();
  const state = useNetwork((s) => s.state);
  useEffect(watchNetwork, []);
  if (!isNetworkKind(kind)) return <Navigate to="/home" replace />;
  if (!state) return <PlainSkeleton />;
  if (!state.set[kind]) {
    return (
      <div className={stateStyles.state}>
        <p className={stateStyles.title}>{kind === 'webdav' ? 'Music on your server' : 'Music on a file share'}</p>
        <p className={stateStyles.detail}>Connect it in Settings, Audio Quality, Addons.</p>
        <PrefetchLink to="/settings/addons" className={stateStyles.button}>
          Open Settings
        </PrefetchLink>
      </div>
    );
  }
  return <Library key={kind} kind={kind} />;
}

function Library({ kind }: { kind: NetworkKind }) {
  const [params, setParams] = useSearchParams();
  const { songs, error, loading, refresh } = useNetworkSongs(kind);
  const [words, setWords] = useState('');
  const searched = useDeferredValue(words);
  const all = useMemo(() => sortTracks((songs ?? []).map(trackOf)), [songs]);
  const found = useMemo(() => matching(all, searched), [all, searched]);
  const tab = TABS.find(({ id }) => id === params.get('by'))?.id ?? 'songs';
  const groups = useMemo(() => (tab === 'albums' ? albumsOf(found) : tab === 'artists' ? artistsOf(found) : []), [found, tab]);
  const name = KIND_NAMES[kind];

  const opened = params.get('open');
  const group = opened === null ? null : (tab === 'albums' ? albumsOf(all) : artistsOf(all)).find((one) => one.name === opened);
  if (group) return <Group group={group} kind={kind} album={tab === 'albums'} />;

  if (!songs) return error ? <LoadError error={error} onRetry={refresh} /> : <PlainSkeleton />;

  const source = { title: name, type: 'other' as const };
  return (
    <>
      <PageHeader title={name} />
      <div className="mx-(--body-gutter) mt-5 flex flex-wrap items-center gap-3">
        <button className={detailButton.pill} disabled={!found.length} onClick={() => playList(found, 0, { source })}>
          <PlayIcon size={18} />
          <span>Play</span>
        </button>
        <button className={detailButton.circle} disabled={!found.length} onClick={() => shuffleList(found, { source })} aria-label="Shuffle" title="Shuffle">
          <Shuffle size={18} strokeWidth={2.2} />
        </button>
        <div role="tablist" aria-label={name} className="inline-flex items-center gap-0.5 rounded-pill bg-quinary p-[3px] shadow-[inset_0_0_0_0.75px_var(--systemQuaternary)]">
          {TABS.map(({ id, label }) => (
            <button
              key={id}
              type="button"
              role="tab"
              aria-selected={tab === id}
              onClick={() => setParams(id === 'songs' ? {} : { by: id }, { replace: true })}
              className={`rounded-pill px-4 py-1.5 type-callout-emphasized transition-[background-color,color,box-shadow] duration-150 ${
                tab === id ? 'bg-page text-primary shadow-[0_1px_4px_rgb(0_0_0/0.25)]' : 'text-secondary hover:text-primary'
              }`}
            >
              {label}
            </button>
          ))}
        </div>
        <label className="ms-auto flex h-9 w-[min(240px,100%)] items-center gap-1.5 rounded-pill bg-quinary px-3 shadow-[inset_0_0_0_0.75px_var(--systemQuaternary)]">
          <Search size={15} strokeWidth={2.2} className="flex-none text-secondary" aria-hidden="true" />
          <input
            type="text"
            value={words}
            onChange={(event) => setWords(event.currentTarget.value)}
            placeholder="Find in this library"
            aria-label="Find in this library"
            spellCheck={false}
            className="m-0 min-w-0 flex-1 appearance-none border-0 bg-transparent p-0 type-body text-primary outline-none placeholder:text-tertiary"
          />
        </label>
        <button className={detailButton.circle} disabled={loading} onClick={refresh} aria-label="Refresh" title="Refresh">
          <RefreshCw size={16} strokeWidth={2.1} className={loading ? 'animate-spin' : undefined} />
        </button>
      </div>
      <p className="mx-(--body-gutter) mt-3 type-callout text-secondary" role="status">
        {error ? `Shown as last seen. ${error.message}` : `${all.length} ${all.length === 1 ? 'song' : 'songs'}`}
      </p>
      {!found.length ? (
        <EmptyState
          title={all.length ? 'Nothing here with these words' : 'No audio files found'}
          detail={all.length ? undefined : 'Check the address and the folder in Settings, Audio Quality, Addons.'}
        />
      ) : tab === 'songs' ? (
        <div className={seeAllTracks}>
          <TrackList tracks={found} variant="playlist" source={source} />
        </div>
      ) : (
        <Cards key={tab} groups={groups} round={tab === 'artists'} href={(one) => `/network/${kind}?by=${tab}&open=${encodeURIComponent(one)}`} />
      )}
    </>
  );
}

function Cards({ groups, round, href }: { groups: NetworkGroup[]; round: boolean; href: (name: string) => string }) {
  const [shown, setShown] = useState(CARDS);
  const [end, setEnd] = useState<HTMLElement | null>(null);
  useEffect(() => {
    if (!end) return;
    const observer = new IntersectionObserver((entries) => entries.some((e) => e.isIntersecting) && setShown((n) => n + CARDS), { rootMargin: '800px 0px' });
    observer.observe(end);
    return () => observer.disconnect();
  }, [end, shown]);
  return (
    <>
      <ul className={seeAllGrid}>
        {groups.slice(0, shown).map(({ name, detail, thumbnail, tracks }) => (
          <li key={name} className="min-w-0">
            <PrefetchLink to={href(name)} className={`flex min-w-0 flex-col ${round ? 'items-center text-center' : ''}`}>
              <Artwork src={thumbnail} displayWidth={280} radius={round ? '9999px' : 'var(--radius-artwork-medium)'} />
              <span className="mt-2 w-full truncate type-body text-primary">{name}</span>
              <span className="w-full truncate type-callout text-secondary">{detail ?? `${tracks.length} ${tracks.length === 1 ? 'song' : 'songs'}`}</span>
            </PrefetchLink>
          </li>
        ))}
      </ul>
      {shown < groups.length && <div ref={setEnd} aria-hidden="true" />}
    </>
  );
}

function Group({ group, kind, album }: { group: NetworkGroup; kind: NetworkKind; album: boolean }) {
  const source = { title: group.name, type: 'other' as const };
  return (
    <>
      <PageHeader title={group.name} back fallback={`/network/${kind}?by=${album ? 'albums' : 'artists'}`} />
      <div className="mx-(--body-gutter) mt-5 flex items-center gap-3">
        <button className={detailButton.pill} onClick={() => playList(group.tracks, 0, { source })}>
          <PlayIcon size={18} />
          <span>Play</span>
        </button>
        <button className={detailButton.circle} onClick={() => shuffleList(group.tracks, { source })} aria-label="Shuffle" title="Shuffle">
          <Shuffle size={18} strokeWidth={2.2} />
        </button>
        <span className="type-callout text-secondary">
          {[group.detail, `${group.tracks.length} ${group.tracks.length === 1 ? 'song' : 'songs'}`].filter(Boolean).join(' · ')}
        </span>
      </div>
      <div className={seeAllTracks}>
        <TrackList tracks={group.tracks} variant="playlist" source={source} />
      </div>
    </>
  );
}

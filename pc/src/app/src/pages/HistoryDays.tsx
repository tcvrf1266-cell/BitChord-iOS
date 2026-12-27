import { useState } from 'react';
import { ListSearchField } from '@/components/music/ListSearchField';
import { playList, type ListContext } from '@/components/music/play';
import { EmptyState } from '@/components/music/States';
import { TrackList } from '@/components/music/TrackList';
import { historyQueue, matchingDays, type HistoryDay } from '@/data/music/historyDays';

/** The listening history under the days YouTube Music gives it, with a search over it, as on the iPhone. */
export function HistoryDays({ days, source }: { days: HistoryDay[]; source: ListContext['source'] }) {
  const [query, setQuery] = useState('');
  const found = matchingDays(days, query);
  return (
    <>
      <div className="mx-(--body-gutter) mt-5 max-w-[492px]">
        <ListSearchField value={query} onChange={setQuery} placeholder="Find a song or artist" />
      </div>
      {!found.length && <EmptyState title="No Results" />}
      {found.map((day, i) => (
        <section key={`${day.title}-${i}`} className="pt-6" aria-label={day.title}>
          <h2 className="mx-(--body-gutter) mb-1.5 type-title-2-emphasized">{day.title}</h2>
          <TrackList
            tracks={day.tracks}
            variant="playlist"
            header={i === 0}
            source={source}
            // A search narrows what is shown, not what plays after it: the queue is the whole history.
            onPlayTrack={(track) => {
              const queue = historyQueue(days, track);
              playList(queue.tracks, queue.index, { source });
            }}
          />
        </section>
      ))}
    </>
  );
}

import { PageHeader } from '@/components/PageHeader';
import { SquareLockup } from '@/components/music/Lockups';
import { ShelfView } from '@/components/music/ShelfView';
import { EmptyState, LoadError, NeedsExtension } from '@/components/music/States';
import { useMixes, useSignedIn, useYouTubeReady } from '@/data/music/queries';
import { groupMixes } from '@/data/music/mixes';
import type { MusicItem, Shelf } from '@/data/music/types';
import { useYtAuth } from '@/extension/useYtAuth';
import { PlainSkeleton } from '@/skeletons/PageSkeletons';

const shelf = (title: string, items: MusicItem[]): Shelf => ({ title, strapline: null, layout: 'square', items, seeAll: null });

const stationGrid = 'mx-(--body-gutter) mt-3 mb-8 grid grid-cols-6 gap-5 max-lg:grid-cols-4 max-[607px]:grid-cols-3 max-[607px]:gap-2.5';

/** Radio, as on the phone: the mixes YouTube Music makes from what the account listens to. */
export default function RadioPage() {
  const { missing } = useYouTubeReady();
  const auth = useYtAuth();
  const signedIn = useSignedIn();
  const mixes = useMixes();

  if (missing) return <NeedsExtension />;
  if (auth.state === 'ready' && !signedIn) {
    return (
      <>
        <PageHeader title="Radio" />
        <EmptyState title="Sign in to see your mixes" detail="YouTube Music makes them from what you listen to." />
      </>
    );
  }
  if (mixes.isError && !mixes.data) return <LoadError error={mixes.error} onRetry={() => void mixes.refetch()} />;
  if (!mixes.data) return <PlainSkeleton />;

  const { stations, yours, moods } = groupMixes(mixes.data);
  return (
    <>
      <PageHeader title="Radio" />
      {!mixes.data.length && <EmptyState title="No mixes yet" detail="Keep listening and YouTube Music will make some for you." />}
      {stations.length > 0 && (
        <ul className={stationGrid}>
          {stations.map((item) => (
            <li key={item.id}>
              <SquareLockup item={item} />
            </li>
          ))}
        </ul>
      )}
      {yours.length > 0 && <ShelfView shelf={shelf('Your Mixes', yours)} />}
      {moods.map(({ name, items }) => (
        <ShelfView key={name} shelf={shelf(name, items)} />
      ))}
    </>
  );
}

import { useEffect } from 'react';
import { PageHeader } from '@/components/PageHeader';
import { CategoryTiles } from '@/components/music/CategoryTiles';
import { LoadError, NeedsExtension } from '@/components/music/States';
import { useCategories, useYouTubeReady } from '@/data/music/queries';
import { arranged, useLayout } from '@/state/layout';
import { PlainSkeleton } from '@/skeletons/PageSkeletons';

/** Explore, as on the phone: YouTube Music's moods and genres. */
export default function ExplorePage() {
  const { missing } = useYouTubeReady();
  const categories = useCategories();
  const order = useLayout((s) => s.explore);
  const { data } = categories;
  useEffect(() => {
    if (data) useLayout.getState().noteExplore(data.map((group) => group.title));
  }, [data]);
  if (!missing && !categories.isError && !categories.data) return <PlainSkeleton />;
  return (
    <>
      <PageHeader title="Explore" />
      {missing ? (
        <NeedsExtension />
      ) : categories.data ? (
        <CategoryTiles groups={arranged(categories.data, (group) => group.title, order)} />
      ) : (
        <LoadError error={categories.error} onRetry={() => void categories.refetch()} />
      )}
    </>
  );
}

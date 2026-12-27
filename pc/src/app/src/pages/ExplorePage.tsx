import { PageHeader } from '@/components/PageHeader';
import { CategoryTiles } from '@/components/music/CategoryTiles';
import { LoadError, NeedsExtension } from '@/components/music/States';
import { useCategories, useYouTubeReady } from '@/data/music/queries';
import { PlainSkeleton } from '@/skeletons/PageSkeletons';

/** Explore, as on the phone: YouTube Music's moods and genres. */
export default function ExplorePage() {
  const { missing } = useYouTubeReady();
  const categories = useCategories();
  if (!missing && !categories.isError && !categories.data) return <PlainSkeleton />;
  return (
    <>
      <PageHeader title="Explore" />
      {missing ? (
        <NeedsExtension />
      ) : categories.data ? (
        <CategoryTiles groups={categories.data} />
      ) : (
        <LoadError error={categories.error} onRetry={() => void categories.refetch()} />
      )}
    </>
  );
}

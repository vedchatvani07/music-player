import React, { useMemo } from 'react';
import { useHomeShelves, useHistory, usePlayerStore, TrackCard } from '@melo/ui';
import { useParams, useRouter } from '../../../../packages/ui/src/shims/navigation';
import { ChevronLeft, Play, Shuffle, Sparkles } from 'lucide-react';
import { motion } from 'framer-motion';

export function SectionPage() {
  const params = useParams();
  const router = useRouter();
  const sectionId = (params?.id as string) || '';

  const { data: shelves, isLoading: isShelvesLoading } = useHomeShelves(true);
  const { data: history, isLoading: isHistoryLoading } = useHistory();
  const { setQueue } = usePlayerStore();

  const sectionData = useMemo(() => {
    if (sectionId === 'history' || sectionId === 'recently-played') {
      return {
        id: 'history',
        title: 'Recently Played',
        items: history || [],
      };
    }
    const found = shelves?.find((s) => s.id === sectionId);
    if (found) return found;

    return {
      id: sectionId,
      title: 'Featured Collection',
      items: (shelves && shelves[0]?.items) || [],
    };
  }, [sectionId, shelves, history]);

  const items = sectionData.items || [];

  return (
    <motion.div 
      initial={{ opacity: 0, y: 15 }} 
      animate={{ opacity: 1, y: 0 }} 
      exit={{ opacity: 0 }} 
      transition={{ duration: 0.25 }}
      className="p-6 sm:p-10 pb-36 max-w-7xl mx-auto space-y-8 select-none"
    >
      <div>
        <button
          onClick={() => router.back()}
          className="inline-flex w-fit px-3.5 py-1.5 bg-white/5 hover:bg-white/10 rounded-full transition-colors text-white items-center gap-2 text-xs font-semibold cursor-pointer"
        >
          <ChevronLeft className="w-4 h-4" />
          <span>Back</span>
        </button>
      </div>

      <div className="flex flex-col sm:flex-row items-center sm:items-end justify-between gap-4 pb-4 border-b border-white/5">
        <div>
          <div className="flex items-center gap-2 text-primary font-bold text-xs uppercase tracking-wider mb-1">
            <Sparkles className="w-4 h-4" />
            <span>Curated Section</span>
          </div>
          <h1 className="text-3xl sm:text-5xl font-black text-white tracking-tight">{sectionData.title}</h1>
          <p className="text-xs text-zinc-400 mt-1">{items.length} tracks</p>
        </div>

        {items.length > 0 && (
          <div className="flex items-center gap-3">
            <button
              onClick={() => setQueue(items, 0, { type: 'custom', name: sectionData.title })}
              className="px-6 py-2.5 rounded-full bg-primary hover:bg-accent text-white font-bold text-xs flex items-center gap-2 shadow-lg shadow-primary/30 transition-all active:scale-95 cursor-pointer"
            >
              <Play className="w-4 h-4 fill-current" />
              <span>Play All</span>
            </button>
            <button
              onClick={() => {
                const shuffled = [...items].sort(() => Math.random() - 0.5);
                setQueue(shuffled, 0, { type: 'custom', name: sectionData.title });
              }}
              className="p-2.5 rounded-full bg-white/10 hover:bg-white/20 text-white transition-all active:scale-95 cursor-pointer"
              title="Shuffle"
            >
              <Shuffle className="w-4 h-4" />
            </button>
          </div>
        )}
      </div>

      {isShelvesLoading && items.length === 0 ? (
        <div className="grid grid-cols-2 sm:grid-cols-3 md:grid-cols-4 lg:grid-cols-5 xl:grid-cols-6 gap-4">
          {[1, 2, 3, 4, 5, 6].map((i) => (
            <div key={i} className="h-64 bg-white/5 animate-pulse rounded-2xl" />
          ))}
        </div>
      ) : (
        <div className="grid grid-cols-2 sm:grid-cols-3 md:grid-cols-4 lg:grid-cols-5 xl:grid-cols-6 gap-4">
          {items.map((track, idx) => (
            <TrackCard
              key={`${track.providerTrackId || track.id}-${idx}`}
              track={track}
              contextQueue={items}
              trackIndex={idx}
              queueSource={{ type: 'custom', name: sectionData.title }}
            />
          ))}
        </div>
      )}
    </motion.div>
  );
}

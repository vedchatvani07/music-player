import React from 'react';
import { useHistory, TrackCard } from '@melo/ui';
import { Clock, Play, History as HistoryIcon } from 'lucide-react';
import { motion } from 'framer-motion';

export function HistoryPage() {
  const { data: history, isLoading } = useHistory();

  return (
    <motion.div 
      initial={{ opacity: 0, y: 15 }} 
      animate={{ opacity: 1, y: 0 }} 
      exit={{ opacity: 0 }} 
      transition={{ duration: 0.25 }}
      className="p-6 sm:p-10 pb-36 max-w-7xl mx-auto space-y-8 select-none"
    >
      <div className="flex items-center gap-3.5">
        <div className="w-12 h-12 rounded-2xl bg-primary/20 border border-primary/30 flex items-center justify-center shadow-lg shadow-primary/20">
          <Clock className="w-6 h-6 text-primary" />
        </div>
        <div>
          <h1 className="text-3xl sm:text-4xl font-black text-white tracking-tight">Recently Played</h1>
          <p className="text-xs text-zinc-400 mt-0.5">Your streaming timeline and recent listening history</p>
        </div>
      </div>

      {isLoading ? (
        <div className="grid grid-cols-2 sm:grid-cols-3 md:grid-cols-4 lg:grid-cols-5 xl:grid-cols-6 gap-4">
          {[1, 2, 3, 4, 5, 6, 7, 8, 9, 10].map((i) => (
            <div key={i} className="h-64 bg-white/5 animate-pulse rounded-2xl" />
          ))}
        </div>
      ) : history?.length ? (
        <div className="grid grid-cols-2 sm:grid-cols-3 md:grid-cols-4 lg:grid-cols-5 xl:grid-cols-6 gap-4">
          {history.map((track, idx) => (
            <TrackCard
              key={`${track.providerTrackId || track.id}-${idx}`}
              track={track}
              contextQueue={history}
              trackIndex={idx}
              queueSource={{ type: 'history' as any, name: 'Recently Played' }}
            />
          ))}
        </div>
      ) : (
        <div className="p-16 rounded-3xl border border-dashed border-white/10 flex flex-col items-center justify-center text-center space-y-3 bg-white/[0.02]">
          <div className="w-16 h-16 rounded-full bg-white/5 flex items-center justify-center text-zinc-500">
            <HistoryIcon className="w-8 h-8 opacity-40" />
          </div>
          <h3 className="text-xl font-bold text-white">No listening history yet</h3>
          <p className="text-xs text-zinc-400 max-w-sm">
            Play any song from Home or Search, and your playback timeline will automatically appear here!
          </p>
        </div>
      )}
    </motion.div>
  );
}

'use client';

import React, { useEffect, useRef } from 'react';
import {
  Compass,
  Loader2,
  Play,
  RefreshCw,
  Shuffle,
  SlidersHorizontal,
} from 'lucide-react';
import { useDiscoveryStore, readDigWarmCache } from '../../store/useDiscoveryStore';
import { usePlayerStore, type Track } from '../../store/usePlayerStore';
import { useNavigationStore } from '../../store/useNavigationStore';
import { useFavorites, usePlaylists } from '../../hooks/queries';
import { CarouselShelf } from '../ui/CarouselShelf';
import { TrackCard } from '../ui/TrackCard';
import {
  buildDiscoveryExclusions,
  buildUnheardQueryCacheKey,
  runUnheardDiscovery,
  UNHEARD_LANGUAGE_OPTIONS,
  type UnheardEra,
  type UnheardLanguage,
} from '../../lib/unheardDiscovery';

interface QuickPill {
  id: string;
  label: string;
  era: UnheardEra;
  moods: string[];
}

const QUICK_VIBE_PILLS: ReadonlyArray<QuickPill> = [
  { id: 'instant', label: 'Instant Mix', era: 'any', moods: [] },
  { id: 'fresh', label: 'Fresh <90d', era: 'fresh', moods: [] },
  { id: 'deep', label: 'Deep Cuts', era: 'deepCuts', moods: [] },
  { id: 'late-night', label: 'Late Night', era: 'any', moods: ['Late Night'] },
  { id: 'indie', label: 'Indie', era: 'any', moods: ['Indie'] },
  { id: 'dhh', label: 'DHH', era: 'any', moods: ['DHH'] },
  { id: 'drive', label: 'Drive', era: 'any', moods: ['Drive'] },
  { id: 'weekly', label: 'Weekly', era: 'fresh', moods: ['Indie'] },
];

interface UnheardDiscoverySectionProps {
  favoriteArtists: string[];
  historyTracks: Track[];
  disabled?: boolean;
}

export function UnheardDiscoverySection({
  favoriteArtists,
  historyTracks,
  disabled = false,
}: UnheardDiscoverySectionProps) {
  const {
    query,
    candidates,
    loading,
    refreshNonce,
    penalizedArtists,
    setQuery,
    setCandidates,
    setLoading,
    setTunerOpen,
    triggerRefresh,
  } = useDiscoveryStore();

  const { data: favorites } = useFavorites();
  const { data: playlists } = usePlaylists();
  const setQueue = usePlayerStore((s) => s.setQueue);
  const navigate = useNavigationStore((s) => s.navigate);
  const abortRef = useRef<AbortController | null>(null);
  const queryKey = buildUnheardQueryCacheKey(query);

  useEffect(() => {
    if (disabled) return;
    const playlistTracks = (playlists || []).flatMap((p: any) =>
      Array.isArray(p?.tracks) ? p.tracks : []
    );
    const exclusions = buildDiscoveryExclusions({
      favorites: (favorites || []) as Track[],
      playlists: playlistTracks as Track[],
      history: historyTracks,
    });

    if (refreshNonce === 0) {
      const warm = readDigWarmCache(query, exclusions);
      if (warm.length > 0 && candidates.length === 0) {
        setCandidates(warm);
      }
    }

    abortRef.current?.abort();
    const controller = new AbortController();
    abortRef.current = controller;
    let active = true;
    setLoading(true);

    runUnheardDiscovery({
      query,
      fallbackSeeds: favoriteArtists.slice(0, 3),
      penalizedArtists,
      exclusions,
      rotation: Math.floor(Date.now() / 60000) + refreshNonce,
      signal: controller.signal,
    })
      .then((results) => {
        if (!active || controller.signal.aborted) return;
        if (results.length > 0 || refreshNonce > 0) {
          setCandidates(results);
        }
      })
      .finally(() => {
        if (active && !controller.signal.aborted) setLoading(false);
      });

    return () => {
      active = false;
      controller.abort();
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [disabled, queryKey, refreshNonce]);

  if (disabled) return null;

  const tracks = candidates.map((c) => c.track);

  const handlePlayAll = () => {
    if (tracks.length === 0) return;
    setQueue(tracks, 0, { type: 'custom', name: 'Unheard Discovery' });
  };

  const handleShuffle = () => {
    if (tracks.length === 0) return;
    const copy = [...tracks];
    for (let i = copy.length - 1; i > 0; i--) {
      const j = Math.floor(Math.random() * (i + 1));
      [copy[i], copy[j]] = [copy[j], copy[i]];
    }
    setQueue(copy, 0, { type: 'custom', name: 'Unheard Discovery' });
  };

  const isPillActive = (pill: QuickPill) => {
    if (pill.id === 'instant') return query.era === 'any' && query.moods.length === 0;
    if (pill.id === 'weekly') return query.era === 'fresh' && query.moods.includes('Indie');
    if (pill.moods.length > 0) return pill.moods.every((m) => query.moods.includes(m));
    return query.era === pill.era && query.moods.length === 0;
  };

  return (
    <section className="space-y-3.5 melo-scroll-section">
      <div className="flex items-center justify-between gap-3 flex-wrap">
        <div className="flex items-center gap-2.5">
          <Compass className="w-5 h-5 text-white/75" />
          <div>
            <h2 className="text-xl sm:text-2xl font-bold text-white tracking-tight">
              Unheard Discovery
            </h2>
            <p className="text-xs text-zinc-400">
              Live picks you haven&apos;t heard yet — synced with Dig
            </p>
          </div>
        </div>

        <div className="flex items-center gap-1.5 flex-wrap">
          <button
            type="button"
            onClick={() => setTunerOpen(true)}
            className="flex items-center gap-1.5 px-3 py-1.5 rounded-full bg-zinc-900 hover:bg-zinc-800 border border-white/10 text-white text-xs font-semibold transition-colors cursor-pointer"
          >
            <SlidersHorizontal className="w-3.5 h-3.5" />
            <span>Filters</span>
          </button>
          <button
            type="button"
            onClick={triggerRefresh}
            disabled={loading}
            className="flex items-center gap-1.5 px-3 py-1.5 rounded-full bg-white/[0.06] hover:bg-white/[0.12] border border-white/10 text-white/75 hover:text-white text-xs font-medium disabled:opacity-40 cursor-pointer"
          >
            {loading ? (
              <Loader2 className="w-3.5 h-3.5 animate-spin" />
            ) : (
              <RefreshCw className="w-3.5 h-3.5" />
            )}
            <span>Refresh</span>
          </button>
          <button
            type="button"
            onClick={() => navigate('/dig')}
            className="flex items-center gap-1.5 px-3 py-1.5 rounded-full bg-white/[0.06] hover:bg-white/[0.12] border border-white/10 text-white text-xs font-semibold transition-colors cursor-pointer"
          >
            <Compass className="w-3.5 h-3.5" />
            <span>Open in Dig</span>
          </button>
          {tracks.length > 0 && (
            <>
              <button
                type="button"
                onClick={handleShuffle}
                className="flex items-center gap-1.5 px-3 py-1.5 rounded-full bg-white/[0.06] hover:bg-white/[0.12] border border-white/10 text-white text-xs font-semibold transition-colors cursor-pointer"
              >
                <Shuffle className="w-3.5 h-3.5" />
                <span>Shuffle</span>
              </button>
              <button
                type="button"
                onClick={handlePlayAll}
                className="flex items-center gap-1.5 px-3.5 py-1.5 rounded-full bg-[#F5F5F4] hover:bg-white text-[#090A0E] text-xs font-bold transition-all active:scale-95 cursor-pointer"
              >
                <Play className="w-3.5 h-3.5 fill-current" />
                <span>Play All</span>
              </button>
            </>
          )}
        </div>
      </div>

      {/* Single-row inline controls */}
      <div className="flex items-center gap-1.5 overflow-x-auto no-scrollbar pb-0.5">
        {UNHEARD_LANGUAGE_OPTIONS.map((lang) => {
          const active = query.language === lang.id;
          return (
            <button
              key={lang.id}
              type="button"
              onClick={() => setQuery({ language: lang.id as UnheardLanguage })}
              className={`px-3 py-1 rounded-full text-xs font-semibold border whitespace-nowrap shrink-0 transition-colors cursor-pointer ${
                active
                  ? 'bg-[#F5F5F4] text-[#090A0E] border-transparent'
                  : 'bg-white/[0.06] text-white/60 border-white/10 hover:bg-white/[0.10] hover:text-white'
              }`}
            >
              {lang.label}
            </button>
          );
        })}
        <span className="w-px h-4 bg-white/15 mx-1 shrink-0" />
        {QUICK_VIBE_PILLS.map((pill) => {
          const active = isPillActive(pill);
          return (
            <button
              key={pill.id}
              type="button"
              onClick={() => setQuery({ era: pill.era, moods: pill.moods })}
              className={`px-3 py-1 rounded-full text-xs font-medium border whitespace-nowrap shrink-0 transition-colors cursor-pointer ${
                active
                  ? 'bg-white/18 text-white border-white/25 font-semibold'
                  : 'bg-white/[0.05] text-white/55 border-white/10 hover:bg-white/[0.10] hover:text-white'
              }`}
            >
              {pill.label}
            </button>
          );
        })}
      </div>

      {tracks.length > 0 ? (
        <CarouselShelf
          title=""
          endCardTitle="Open Dig Reels"
          endCardSubtitle="Endless unheard previews"
          onEndCardClick={() => navigate('/dig')}
        >
          {tracks.map((track, idx) => (
            <div
              key={`unheard-${track.providerTrackId || track.id}-${idx}`}
              className="w-[180px] sm:w-[210px] shrink-0 snap-start"
            >
              <TrackCard
                track={track}
                contextQueue={tracks}
                trackIndex={idx}
                queueSource={{ type: 'custom', name: 'Unheard Discovery' }}
              />
            </div>
          ))}
        </CarouselShelf>
      ) : loading ? (
        <div className="py-10 flex items-center justify-center gap-2 text-xs text-zinc-400">
          <Loader2 className="w-4 h-4 animate-spin text-white" />
          <span>Finding unheard tracks...</span>
        </div>
      ) : (
        <div className="py-8 px-5 rounded-2xl bg-zinc-900/50 border border-white/10 flex items-center justify-between gap-4">
          <p className="text-xs text-zinc-400">
            No unheard tracks matched those dials yet. Try adjusting Filters or tapping Refresh.
          </p>
          <button
            type="button"
            onClick={() => setTunerOpen(true)}
            className="px-3 py-1.5 rounded-full bg-white text-zinc-950 text-xs font-bold shrink-0 cursor-pointer"
          >
            Open Filters
          </button>
        </div>
      )}
    </section>
  );
}

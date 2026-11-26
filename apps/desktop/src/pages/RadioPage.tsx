import React, { useState, useEffect, useCallback } from 'react';
import { motion } from 'framer-motion';
import { Radio, Search, Play, Pause, Globe, RefreshCcw, Volume2, Sparkles, X } from 'lucide-react';
import { useAudioPlayer, usePlayerStore, Track } from '@melo/ui';

interface RadioStationItem {
  stationuuid: string;
  name: string;
  url_resolved: string;
  favicon?: string;
  tags?: string;
  country?: string;
  countrycode?: string;
  bitrate?: number;
  codec?: string;
  votes?: number;
}

const GENRE_PILLS = [
  { id: 'all', label: 'All Stations' },
  { id: 'india', label: 'India', country: 'IN' },
  { id: 'hindi', label: 'Hindi', tag: 'hindi' },
  { id: 'lofi', label: 'Lo-Fi', tag: 'lofi' },
  { id: 'chill', label: 'Chill', tag: 'chillout' },
  { id: 'pop', label: 'Popular', tag: 'pop' },
  { id: 'english', label: 'English', tag: 'english' },
  { id: 'retro', label: 'Retro', tag: 'retro' },
  { id: 'electronic', label: 'Electronic', tag: 'electronic' },
  { id: 'classical', label: 'Classical', tag: 'classical' },
];

export function RadioPage() {
  const [stations, setStations] = useState<RadioStationItem[]>([]);
  const [searchQuery, setSearchQuery] = useState('');
  const [selectedPill, setSelectedPill] = useState('all');
  const [isLoading, setIsLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);

  const { togglePlay } = useAudioPlayer();
  const { currentTrack, isPlaying, setQueue, setIsPlaying } = usePlayerStore();

  const fetchStations = useCallback(async (query?: string, pillId = 'all') => {
    setIsLoading(true);
    setError(null);
    try {
      const isTauri = typeof window !== 'undefined' && Boolean((window as any).__TAURI_INTERNALS__ || (window as any).__TAURI__);
      if (!isTauri) {
        setError('Live Radio requires the MELØ desktop application.');
        setIsLoading(false);
        return;
      }

      const { invoke } = await import('@tauri-apps/api/core');
      const activePill = GENRE_PILLS.find((p) => p.id === pillId);

      const params: any = {
        limit: 48,
        query: query?.trim() ? query.trim() : null,
        tag: activePill?.tag || null,
        country: activePill?.country || null,
      };

      const res = await invoke<RadioStationItem[]>('search_radio_stations', params);
      setStations(res || []);
    } catch (err: any) {
      console.error('Failed to load radio stations:', err);
      setError(err?.message || 'Failed to connect to radio network.');
    } finally {
      setIsLoading(false);
    }
  }, []);

  useEffect(() => {
    fetchStations('', selectedPill);
  }, [fetchStations, selectedPill]);

  const handleSearchSubmit = (e: React.FormEvent) => {
    e.preventDefault();
    fetchStations(searchQuery, selectedPill);
  };

  const handlePillClick = (pillId: string) => {
    setSelectedPill(pillId);
    setSearchQuery('');
  };

  const handlePlayStation = async (station: RadioStationItem) => {
    const stationId = station.stationuuid;
    const isThisPlaying = currentTrack?.id === `radio:${stationId}` && isPlaying;

    if (isThisPlaying) {
      togglePlay();
      return;
    }

    try {
      const isTauri = typeof window !== 'undefined' && Boolean((window as any).__TAURI_INTERNALS__ || (window as any).__TAURI__);
      if (isTauri) {
        const { invoke } = await import('@tauri-apps/api/core');
        invoke('register_radio_click', { stationId }).catch(() => {});
      }

      const radioTrack: Track = {
        id: `radio:${stationId}`,
        providerTrackId: stationId,
        title: station.name,
        artist: station.country ? `${station.country} • Live Radio` : 'Live Radio Broadcast',
        album: 'Live Radio',
        albumArt: station.favicon || undefined,
        streamUrl: station.url_resolved,
        audioUrl: station.url_resolved,
        duration: 0,
        provider: 'radio',
        isLiveRadio: true,
        isStreamable: true,
      };

      usePlayerStore.getState().setActiveStreamSource('Live Radio');
      setQueue([radioTrack], 0, { type: 'radio', name: station.name, id: stationId });
      setIsPlaying(true);
    } catch (err) {
      console.error('Failed to play radio station:', err);
    }
  };

  return (
    <div className="flex flex-col h-full overflow-y-auto px-4 sm:px-8 py-6 select-none bg-black text-white">
      {/* Header Banner */}
      <div className="relative mb-6 p-6 sm:p-8 rounded-3xl overflow-hidden border border-white/10 bg-gradient-to-br from-emerald-950/40 via-zinc-900/60 to-black backdrop-blur-2xl">
        <div className="absolute top-0 right-0 -mt-8 -mr-8 w-64 h-64 rounded-full bg-emerald-500/10 blur-3xl pointer-events-none" />
        <div className="relative z-10 flex flex-col sm:flex-row sm:items-center justify-between gap-4">
          <div className="space-y-1.5">
            <div className="flex items-center gap-2">
              <span className="p-2 rounded-xl bg-emerald-500/20 text-emerald-400 border border-emerald-500/30">
                <Radio className="w-5 h-5 animate-pulse" />
              </span>
              <h1 className="text-2xl sm:text-3xl font-black tracking-tight text-white font-heading">Live Radio</h1>
            </div>
            <p className="text-xs sm:text-sm text-zinc-400 max-w-xl">
              Listen to thousands of free, uninterrupted live radio broadcasts from across the globe with zero ads or accounts.
            </p>
          </div>

          <button
            onClick={() => fetchStations(searchQuery, selectedPill)}
            disabled={isLoading}
            className="self-start sm:self-auto flex items-center gap-2 px-3.5 py-2 rounded-xl bg-white/5 hover:bg-white/10 border border-white/10 text-xs font-semibold text-zinc-300 hover:text-white transition-all cursor-pointer"
          >
            <RefreshCcw className={`w-3.5 h-3.5 ${isLoading ? 'animate-spin text-emerald-400' : ''}`} />
            <span>Refresh</span>
          </button>
        </div>
      </div>

      {/* Search & Genre Controls */}
      <div className="space-y-4 mb-6">
        <form onSubmit={handleSearchSubmit} className="relative w-full max-w-xl">
          <Search className="absolute left-3.5 top-1/2 -translate-y-1/2 w-4 h-4 text-zinc-400" />
          <input
            type="text"
            value={searchQuery}
            onChange={(e) => setSearchQuery(e.target.value)}
            placeholder="Search stations by name, genre, or country..."
            className="w-full pl-10 pr-10 py-2.5 rounded-2xl bg-zinc-900/80 border border-white/10 text-white text-xs placeholder-zinc-500 focus:outline-none focus:border-emerald-500/50 backdrop-blur-md transition-all shadow-inner"
          />
          {searchQuery && (
            <button
              type="button"
              onClick={() => {
                setSearchQuery('');
                fetchStations('', selectedPill);
              }}
              className="absolute right-3.5 top-1/2 -translate-y-1/2 text-zinc-400 hover:text-white cursor-pointer"
            >
              <X className="w-3.5 h-3.5" />
            </button>
          )}
        </form>

        {/* Genre Pills */}
        <div className="flex items-center gap-2 overflow-x-auto pb-1 scrollbar-none">
          {GENRE_PILLS.map((pill) => {
            const isSelected = selectedPill === pill.id;
            return (
              <button
                key={pill.id}
                onClick={() => handlePillClick(pill.id)}
                className={`px-3 py-1.5 rounded-full text-xs font-medium shrink-0 transition-all cursor-pointer border ${
                  isSelected
                    ? 'bg-emerald-500/20 border-emerald-500/40 text-emerald-300 shadow-sm'
                    : 'bg-white/5 border-white/5 text-zinc-400 hover:text-white hover:bg-white/10'
                }`}
              >
                {pill.label}
              </button>
            );
          })}
        </div>
      </div>

      {/* Stations Grid */}
      {isLoading ? (
        <div className="grid grid-cols-1 sm:grid-cols-2 md:grid-cols-3 lg:grid-cols-4 gap-3.5">
          {Array.from({ length: 12 }).map((_, i) => (
            <div
              key={i}
              className="p-3.5 rounded-2xl border border-white/5 bg-white/[0.02] animate-pulse flex items-center gap-3"
            >
              <div className="w-12 h-12 rounded-xl bg-white/5 shrink-0" />
              <div className="space-y-2 flex-1">
                <div className="h-3 bg-white/10 rounded w-3/4" />
                <div className="h-2 bg-white/5 rounded w-1/2" />
              </div>
            </div>
          ))}
        </div>
      ) : error ? (
        <div className="p-8 rounded-2xl border border-rose-500/20 bg-rose-500/10 text-center space-y-3">
          <p className="text-sm font-semibold text-rose-300">{error}</p>
          <button
            onClick={() => fetchStations(searchQuery, selectedPill)}
            className="px-4 py-2 rounded-xl bg-rose-500/20 hover:bg-rose-500/30 text-rose-200 text-xs font-bold border border-rose-500/30 transition-all cursor-pointer"
          >
            Try Again
          </button>
        </div>
      ) : stations.length === 0 ? (
        <div className="p-12 text-center border border-white/5 rounded-2xl bg-white/[0.02] space-y-2">
          <Globe className="w-8 h-8 text-zinc-600 mx-auto mb-2" />
          <p className="text-sm font-semibold text-zinc-300">No radio stations found</p>
          <p className="text-xs text-zinc-500">Try searching for a different station name or select another genre.</p>
        </div>
      ) : (
        <div className="grid grid-cols-1 sm:grid-cols-2 md:grid-cols-3 lg:grid-cols-4 gap-3.5 pb-24">
          {stations.map((station) => {
            const isCurrent = currentTrack?.id === `radio:${station.stationuuid}`;
            const isCurrentlyPlaying = isCurrent && isPlaying;

            return (
              <motion.div
                key={station.stationuuid}
                whileHover={{ y: -2 }}
                onClick={() => handlePlayStation(station)}
                className={`group relative p-3.5 rounded-2xl border transition-all duration-200 cursor-pointer flex items-center justify-between gap-3 ${
                  isCurrent
                    ? 'bg-emerald-500/15 border-emerald-500/40 ring-1 ring-emerald-500/30 shadow-lg shadow-emerald-950/40'
                    : 'bg-white/[0.03] hover:bg-white/[0.07] border-white/5 hover:border-white/15'
                }`}
              >
                <div className="flex items-center gap-3 min-w-0">
                  {/* Station Icon / Favicon */}
                  <div className="relative w-12 h-12 rounded-xl overflow-hidden shrink-0 bg-zinc-900 border border-white/10 flex items-center justify-center">
                    {station.favicon ? (
                      <img
                        src={station.favicon}
                        alt={station.name}
                        onError={(e) => {
                          (e.target as HTMLElement).style.display = 'none';
                        }}
                        className="w-full h-full object-cover"
                      />
                    ) : (
                      <Radio className="w-5 h-5 text-zinc-400 group-hover:text-emerald-400 transition-colors" />
                    )}
                    {isCurrentlyPlaying && (
                      <div className="absolute inset-0 bg-black/60 backdrop-blur-[2px] flex items-center justify-center">
                        <Volume2 className="w-5 h-5 text-emerald-400 animate-pulse" />
                      </div>
                    )}
                  </div>

                  {/* Station Info */}
                  <div className="min-w-0 flex-1">
                    <p className="text-xs font-bold text-white truncate group-hover:text-emerald-300 transition-colors">
                      {station.name}
                    </p>
                    <div className="flex items-center gap-1.5 mt-0.5 text-[10px] text-zinc-400 truncate">
                      {station.country && <span className="truncate">{station.country}</span>}
                      {station.bitrate && station.bitrate > 0 && (
                        <>
                          <span>•</span>
                          <span className="font-mono">{station.bitrate}k</span>
                        </>
                      )}
                    </div>
                  </div>
                </div>

                {/* Play / Pause Action Button */}
                <button
                  onClick={(e) => {
                    e.stopPropagation();
                    handlePlayStation(station);
                  }}
                  className={`w-8 h-8 rounded-full flex items-center justify-center shrink-0 transition-transform cursor-pointer ${
                    isCurrent
                      ? 'bg-emerald-400 text-black shadow-md'
                      : 'bg-white/10 hover:bg-white/20 text-white group-hover:scale-105'
                  }`}
                >
                  {isCurrentlyPlaying ? (
                    <Pause className="w-3.5 h-3.5 fill-current" />
                  ) : (
                    <Play className="w-3.5 h-3.5 fill-current ml-0.5" />
                  )}
                </button>
              </motion.div>
            );
          })}
        </div>
      )}
    </div>
  );
}

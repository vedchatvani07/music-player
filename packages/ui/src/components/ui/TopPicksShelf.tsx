'use client';

import React, { useRef, useState, useEffect, useCallback } from 'react';
import {
  Play,
  RefreshCw,
  ChevronLeft,
  ChevronRight,
  Sparkles,
  Disc,
  ListMusic,
  Music2,
} from 'lucide-react';
import { Track, getTrackId, usePlayerStore } from '../../store/usePlayerStore';
import {
  TopPickItem,
  getTopPicksPlayableTracks,
  patchTopPickCachedArtwork,
} from '../../lib/topPicks';
import {
  isOfficialSquareArtworkUrl,
  selfHealTrackArtwork,
  upgradeSquareCdnUrl,
} from '../../lib/artworkUtils';
import { rememberAlbumMetadata } from '../../lib/albumNavigationCache';
import { TrackMenu } from './TrackMenu';
import { PlaylistMenu } from './PlaylistMenu';

export interface TopPicksShelfProps {
  items: TopPickItem[];
  isRefreshing?: boolean;
  onRefresh: () => void;
  onPlayAll: (tracks: Track[]) => void;
  onPlayTrack: (track: Track, queue: Track[]) => void;
  onNavigate?: (path: string) => void;
}

export const TopPicksShelf: React.FC<TopPicksShelfProps> = ({
  items,
  isRefreshing = false,
  onRefresh,
  onPlayAll,
  onPlayTrack,
  onNavigate,
}) => {
  const scrollRef = useRef<HTMLDivElement>(null);
  const currentTrack = usePlayerStore((s) => s.currentTrack);
  const isPlaying = usePlayerStore((s) => s.isPlaying);
  const [canScrollLeft, setCanScrollLeft] = useState(false);
  const [canScrollRight, setCanScrollRight] = useState(false);
  const [healedArts, setHealedArts] = useState<Record<string, string>>({});
  const [brokenIds, setBrokenIds] = useState<Record<string, boolean>>({});
  const healingAttemptedRef = useRef<Set<string>>(new Set());

  const triggerHealForItem = useCallback((item: TopPickItem, force = false) => {
    const queryTitle = item.albumName || item.title;
    const queryArtist = item.artistName || item.track?.artist || item.subtitle;
    if (!queryTitle) return;
    if (!force && healingAttemptedRef.current.has(item.id)) return;
    healingAttemptedRef.current.add(item.id);
    void selfHealTrackArtwork(queryTitle, queryArtist, force ? null : item.artwork, {
      force,
    }).then((verified) => {
      if (verified && isOfficialSquareArtworkUrl(verified)) {
        setBrokenIds((prev) => {
          if (!prev[item.id]) return prev;
          const next = { ...prev };
          delete next[item.id];
          return next;
        });
        setHealedArts((prev) => ({ ...prev, [item.id]: verified }));
        patchTopPickCachedArtwork(item.id, verified);
      }
    });
  }, []);

  useEffect(() => {
    if (!items || items.length === 0) return;
    for (const item of items) {
      if (!isOfficialSquareArtworkUrl(item.artwork)) {
        triggerHealForItem(item, true);
      }
    }
  }, [items, triggerHealForItem]);

  const checkScroll = useCallback(() => {
    const el = scrollRef.current;
    if (!el) return;
    setCanScrollLeft(el.scrollLeft > 12);
    setCanScrollRight(el.scrollLeft + el.clientWidth < el.scrollWidth - 16);
  }, []);

  useEffect(() => {
    const el = scrollRef.current;
    if (!el) return;
    checkScroll();
    el.addEventListener('scroll', checkScroll, { passive: true });
    window.addEventListener('resize', checkScroll);
    return () => {
      el.removeEventListener('scroll', checkScroll);
      window.removeEventListener('resize', checkScroll);
    };
  }, [items.length, checkScroll]);

  const scrollByColumns = (direction: 'left' | 'right') => {
    const el = scrollRef.current;
    if (!el) return;
    const distance = Math.max(300, el.clientWidth * 0.72);
    el.scrollBy({
      left: direction === 'left' ? -distance : distance,
      behavior: 'smooth',
    });
  };

  if (!items || items.length === 0) {
    return null;
  }

  const playableAll = getTopPicksPlayableTracks(items);
  const currentTrackId = currentTrack ? getTrackId(currentTrack) : '';

  const handlePlayItemDirect = (item: TopPickItem) => {
    if (item.kind === 'track' && item.track) {
      const queue = playableAll.length > 0 ? playableAll : [item.track];
      onPlayTrack(item.track, queue);
      return;
    }
    if (item.tracks && item.tracks.length > 0) {
      onPlayTrack(item.tracks[0], item.tracks);
      return;
    }
    if (item.track) {
      onPlayTrack(item.track, [item.track]);
    }
  };

  const handleRowClick = (item: TopPickItem) => {
    if (item.kind === 'album' && item.albumId && onNavigate) {
      rememberAlbumMetadata({
        id: item.albumId,
        title: item.albumName || item.title,
        artist: item.artistName || '',
        coverUrl: item.artwork,
      });
      onNavigate(`/album/${encodeURIComponent(item.albumId)}`);
      return;
    }
    if (item.kind === 'playlist' && item.playlistId && onNavigate) {
      onNavigate(`/playlist/${encodeURIComponent(item.playlistId)}`);
      return;
    }
    handlePlayItemDirect(item);
  };

  return (
    <section className="space-y-4 melo-scroll-section">
      {/* Header */}
      <div className="flex items-center justify-between gap-4">
        <div className="flex items-center gap-2.5 min-w-0">
          <div className="w-8 h-8 rounded-xl bg-white/10 border border-white/15 flex items-center justify-center shrink-0">
            <Sparkles className="w-4 h-4 text-primary" />
          </div>
          <div className="min-w-0">
            <h2 className="text-xl sm:text-2xl font-bold text-white tracking-tight truncate">
              Top Picks
            </h2>
            <p className="text-xs text-zinc-400 truncate">
              Your favorites &amp; fresh finds
            </p>
          </div>
        </div>

        <div className="flex items-center gap-2 shrink-0">
          {playableAll.length > 0 && (
            <button
              type="button"
              onClick={() => onPlayAll(playableAll)}
              className="flex items-center gap-1.5 px-3.5 py-1.5 rounded-full bg-white/10 hover:bg-white/15 border border-white/15 text-white text-xs font-semibold backdrop-blur-md transition-all active:scale-95 cursor-pointer"
            >
              <Play className="w-3.5 h-3.5 fill-current" />
              <span>Play All</span>
            </button>
          )}

          <button
            type="button"
            onClick={onRefresh}
            disabled={isRefreshing}
            title="Refresh Top Picks"
            aria-label="Refresh Top Picks"
            className="w-8 h-8 rounded-full bg-white/[0.06] hover:bg-white/15 border border-white/10 text-zinc-300 hover:text-white flex items-center justify-center transition-all active:scale-90 disabled:opacity-50 cursor-pointer"
          >
            <RefreshCw className={`w-3.5 h-3.5 ${isRefreshing ? 'animate-spin' : ''}`} />
          </button>

          <div className="hidden sm:flex items-center gap-1 pl-1">
            <button
              type="button"
              onClick={() => scrollByColumns('left')}
              disabled={!canScrollLeft}
              aria-label="Scroll Top Picks left"
              className={`w-7 h-7 rounded-full border border-white/10 flex items-center justify-center transition-all ${
                canScrollLeft
                  ? 'bg-white/[0.06] hover:bg-white/15 text-white cursor-pointer'
                  : 'bg-transparent text-zinc-600 opacity-40 cursor-not-allowed'
              }`}
            >
              <ChevronLeft className="w-4 h-4" />
            </button>
            <button
              type="button"
              onClick={() => scrollByColumns('right')}
              disabled={!canScrollRight}
              aria-label="Scroll Top Picks right"
              className={`w-7 h-7 rounded-full border border-white/10 flex items-center justify-center transition-all ${
                canScrollRight
                  ? 'bg-white/[0.06] hover:bg-white/15 text-white cursor-pointer'
                  : 'bg-transparent text-zinc-600 opacity-40 cursor-not-allowed'
              }`}
            >
              <ChevronRight className="w-4 h-4" />
            </button>
          </div>
        </div>
      </div>

      {/* Compact 4-Row Horizontal Multi-Column Grid */}
      <div
        ref={scrollRef}
        className="grid grid-rows-4 grid-flow-col auto-cols-[265px] sm:auto-cols-[310px] lg:auto-cols-[340px] gap-x-4 gap-y-1.5 overflow-x-auto pb-2 no-scrollbar scroll-smooth snap-x snap-mandatory"
        style={{
          scrollbarWidth: 'none',
          msOverflowStyle: 'none',
        }}
      >
        {items.map((item) => {
          const itemTrackId = item.track ? getTrackId(item.track) : '';
          const isCurrent = Boolean(item.kind === 'track' && itemTrackId && itemTrackId === currentTrackId);
          const menuTrack = item.track || item.tracks?.[0];

          return (
            <div
              key={item.id}
              onClick={() => handleRowClick(item)}
              className={`group flex items-center gap-3 p-2 rounded-xl border transition-all duration-150 cursor-pointer snap-start select-none ${
                isCurrent
                  ? 'bg-white/12 border-white/20 shadow-sm'
                  : 'bg-white/[0.02] hover:bg-white/[0.08] border-transparent hover:border-white/10'
              }`}
            >
              {/* Square Artwork + Hover Play Overlay */}
              <button
                type="button"
                onClick={(e) => {
                  e.stopPropagation();
                  handlePlayItemDirect(item);
                }}
                aria-label={`Play ${item.title}`}
                className="relative w-12 h-12 rounded-lg overflow-hidden bg-zinc-900/80 border border-white/10 shrink-0 cursor-pointer"
              >
                {(() => {
                  const candidate = healedArts[item.id] || item.artwork;
                  const resolvedArt =
                    !brokenIds[item.id] && isOfficialSquareArtworkUrl(candidate)
                      ? upgradeSquareCdnUrl(candidate)
                      : '';
                  return resolvedArt ? (
                    <img
                      src={resolvedArt}
                      alt=""
                      loading="lazy"
                      decoding="async"
                      onError={() => {
                        setBrokenIds((prev) => ({ ...prev, [item.id]: true }));
                        triggerHealForItem(item, true);
                      }}
                      className="w-full h-full object-cover transition-transform duration-300 group-hover:scale-105"
                    />
                  ) : (
                    <div className="w-full h-full flex items-center justify-center text-zinc-500">
                      {item.kind === 'album' ? (
                        <Disc className="w-5 h-5" />
                      ) : item.kind === 'playlist' ? (
                        <ListMusic className="w-5 h-5" />
                      ) : (
                        <Music2 className="w-5 h-5" />
                      )}
                    </div>
                  );
                })()}

                <div
                  className={`absolute inset-0 bg-black/55 flex items-center justify-center transition-opacity duration-150 ${
                    isCurrent && isPlaying
                      ? 'opacity-100'
                      : 'opacity-0 group-hover:opacity-100'
                  }`}
                >
                  <Play className="w-4 h-4 text-white fill-current translate-x-0.5" />
                </div>
              </button>

              {/* Title + Subtitle */}
              <div className="min-w-0 flex-1">
                <p
                  className={`text-sm font-semibold truncate ${
                    isCurrent ? 'text-primary' : 'text-white'
                  }`}
                >
                  {item.title}
                </p>
                <p className="text-xs text-zinc-400 truncate mt-0.5">
                  {item.subtitle}
                </p>
              </div>

              {/* Contextual 3-dot Menu */}
              <div
                className="shrink-0 opacity-0 group-hover:opacity-100 focus-within:opacity-100 transition-opacity"
                onClick={(e) => e.stopPropagation()}
              >
                {item.kind === 'playlist' && item.playlistId ? (
                  <PlaylistMenu
                    tracks={item.tracks || []}
                    playlistName={item.title}
                    playlistId={item.playlistId}
                    type="playlist"
                    triggerClassName="bg-transparent border-transparent hover:bg-white/10"
                  />
                ) : menuTrack ? (
                  <TrackMenu
                    track={menuTrack}
                    triggerClassName="bg-transparent border-transparent hover:bg-white/10"
                  />
                ) : null}
              </div>
            </div>
          );
        })}
      </div>
    </section>
  );
};

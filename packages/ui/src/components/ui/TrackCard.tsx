'use client';

import React, { useEffect, useState } from 'react';
import Link from '../../shims/link';
import { Play, Pause, Disc3, CornerDownRight, ListPlus } from 'lucide-react';
import { usePlayerStore, Track, QueueSource, getTrackId } from '../../store/usePlayerStore';
import { useListenTogetherStore } from '../../store/useListenTogetherStore';
import { TrackMenu } from './TrackMenu';
import { EqualizerBars } from './EqualizerBars';
import { DownloadProgressRing } from './DownloadProgressRing';
import { useDownloadProgressStore } from '../../store/useDownloadProgressStore';
import { warmupStandbyTrack } from '../../hooks/useAudioPlayer';
import { fetchFastItunesArtwork, getCachedArtwork } from '../../lib/itunes';
import { isSameTrack } from '../../lib/trackDeduplication';

interface TrackCardProps {
  track: Track;
  contextQueue?: Track[];
  trackIndex?: number;
  queueSource?: QueueSource;
  onRemoveFromPlaylist?: () => void;
  className?: string;
}

export const TrackCard = React.memo(function TrackCard({
  track,
  contextQueue,
  trackIndex,
  queueSource,
  onRemoveFromPlaylist,
  className = '',
}: TrackCardProps) {
  const isCurrentTrack = usePlayerStore((s) =>
    Boolean(s.currentTrack && isSameTrack(s.currentTrack, track))
  );
  const trackKey = getTrackId(track) || track.providerTrackId || track.id;
  const activeDownload = useDownloadProgressStore((s) =>
    trackKey
      ? s.activeDownloads[trackKey] ||
        (track.id ? s.activeDownloads[track.id] : undefined) ||
        (track.providerTrackId ? s.activeDownloads[track.providerTrackId] : undefined)
      : undefined
  );
  const isPlaying = usePlayerStore((s) => (isCurrentTrack ? s.isPlaying : false));
  const setCurrentTrack = usePlayerStore((s) => s.setCurrentTrack);
  const setQueue = usePlayerStore((s) => s.setQueue);
  const setIsPlaying = usePlayerStore((s) => s.setIsPlaying);
  const playNext = usePlayerStore((s) => s.playNext);
  const addToQueue = usePlayerStore((s) => s.addToQueue);

  const handlePlay = (e: React.MouseEvent) => {
    e.stopPropagation();

    const jamState = useListenTogetherStore.getState();
    if (jamState.isInRoom && !jamState.isHost && !jamState.allowGuestControl && jamState.controlMode !== 'shared') {
      import('sonner').then(({ toast }) => toast.info('Host-only control is active in this Wavelength room')).catch(() => {});
      return;
    }

    // If this track is already loaded as the active track, toggle Play / Pause directly!
    if (isCurrentTrack) {
      setIsPlaying(!isPlaying);
      return;
    }

    const sanitizeAudio = (t: Track) => {
      const isPrev = t.audioUrl && (
        t.audioUrl.includes('mzstatic') ||
        t.audioUrl.includes('apple.com') ||
        t.audioUrl.includes('/preview') ||
        t.audioUrl.includes('audio-ssl.itunes')
      );
      return isPrev ? { ...t, audioUrl: undefined, previewUrl: undefined } : t;
    };

    if (contextQueue && contextQueue.length > 0) {
      const sanitizedQueue = contextQueue.map(sanitizeAudio);
      const startIndex =
        typeof trackIndex === 'number' && trackIndex >= 0
          ? trackIndex
          : contextQueue.findIndex((t) => isSameTrack(t, track));
      setQueue(sanitizedQueue, startIndex !== -1 ? startIndex : 0, queueSource);
    } else {
      setCurrentTrack(sanitizeAudio(track), queueSource);
    }
  };

  const handlePointerDown = () => {
    if (!isCurrentTrack) {
      warmupStandbyTrack(track, { isSoleStandby: false });
    }
  };

  let rawCover = track.albumArt || (track as any).thumbnail || '';
  if (rawCover.startsWith('//')) {
    rawCover = `https:${rawCover}`;
  }

  const [coverUrl, setCoverUrl] = useState<string>(() => {
    const isYt = !rawCover || rawCover.includes('ytimg.com') || rawCover.includes('youtube.com');
    if (isYt && track.title) {
      const cached = getCachedArtwork(track.title, track.artist);
      if (cached) return cached;
    }
    return rawCover;
  });

  useEffect(() => {
    let active = true;
    const isYt = !rawCover || rawCover.includes('ytimg.com') || rawCover.includes('youtube.com');
    if (isYt && track.title) {
      const cached = getCachedArtwork(track.title, track.artist);
      if (cached) {
        setCoverUrl(cached);
      } else {
        fetchFastItunesArtwork(track.title, track.artist).then((upgraded) => {
          if (active && upgraded) {
            setCoverUrl(upgraded);
          }
        }).catch(() => {});
      }
    } else {
      setCoverUrl(rawCover);
    }
    return () => { active = false; };
  }, [track.title, track.artist, rawCover]);

  return (
    <div
      onClick={handlePlay}
      onPointerDown={handlePointerDown}
      onTouchStart={handlePointerDown}
      role="button"
      tabIndex={0}
      onKeyDown={(e) => {
        if (e.key === 'Enter' || e.key === ' ') {
          e.preventDefault();
          handlePlay(e as any);
        }
      }}
      data-vinyl-card="true"
      className={`group/album relative flex flex-col w-full cursor-pointer select-none hover:z-30 ${className}`}
    >
      {/* ── 1. The Vinyl Gatefold Stage (LP Jacket + Pull-Out Grooved Vinyl Disc) ── */}
      <div className="vinyl-stage-3d relative w-full aspect-square flex items-center justify-start overflow-hidden rounded-xl">
        {/* ── 1A. Physical Grooved Vinyl Disc (Slides smoothly to card edge on hover / when playing) ── */}
        <div
          className={`absolute top-[7%] bottom-[7%] right-0 w-[78%] aspect-square rounded-full transition-[transform,opacity] duration-500 ease-[cubic-bezier(0.34,1.56,0.64,1)] transform-gpu z-10 pointer-events-none ${
            isCurrentTrack && isPlaying
              ? 'translate-x-0 scale-100 opacity-100 shadow-[0_14px_45px_rgba(0,0,0,0.85),0_0_25px_var(--primary-glow)]'
              : '-translate-x-[18%] scale-[0.94] opacity-80 group-hover/album:translate-x-0 group-hover/album:scale-100 group-hover/album:opacity-100 group-hover/album:shadow-[0_14px_40px_rgba(0,0,0,0.85)]'
          }`}
          style={{
            background:
              'radial-gradient(circle at 50% 50%, #1c1917 0%, #0c0a09 100%)',
            border: '1px solid rgba(255, 255, 255, 0.18)',
          }}
        >
          {/* Concentric Sound Micro-Grooves Layer with GPU Accelerated Continuous Spin */}
          <div
            className={`w-full h-full rounded-full relative flex items-center justify-center transform-gpu ${
              isCurrentTrack && isPlaying
                ? 'animate-spin-vinyl'
                : 'group-hover/album:animate-spin-vinyl'
            }`}
            style={{
              contain: 'paint',
              background:
                'repeating-radial-gradient(circle at 50% 50%, rgba(255,255,255,0.065) 0px, rgba(255,255,255,0.065) 1px, transparent 1px, transparent 4px), linear-gradient(135deg, rgba(255,255,255,0.18) 0%, transparent 40%, rgba(255,255,255,0.12) 60%, transparent 100%)',
            }}
          >
            {/* Center Vinyl Paper Label (Mini Album Art) */}
            <div className="w-[38%] h-[38%] rounded-full overflow-hidden border-2 border-white/40 shadow-inner relative flex items-center justify-center bg-zinc-900">
              {coverUrl ? (
                <img
                  src={coverUrl}
                  alt={track.title}
                  loading="lazy"
                  decoding="async"
                  referrerPolicy="no-referrer"
                  className="w-full h-full object-cover scale-110 select-none pointer-events-none"
                />
              ) : (
                <Disc3 className="w-6 h-6 text-zinc-400" />
              )}

              {/* Center Spindle Hole */}
              <div className="absolute top-1/2 left-1/2 -translate-x-1/2 -translate-y-1/2 w-4 h-4 rounded-full bg-black/95 border border-white/50 shadow-inner flex items-center justify-center z-10">
                {isCurrentTrack && isPlaying ? (
                  <div className="w-1.5 h-1.5 rounded-full bg-primary animate-ping" />
                ) : (
                  <div className="w-1 h-1 rounded-full bg-primary/80" />
                )}
              </div>
            </div>
          </div>
        </div>

        {/* ── 1B. Cardboard Gatefold LP Sleeve (Front Layer) ── */}
        <div
          className={`relative z-20 w-[80%] aspect-square rounded-xl overflow-hidden transition-all duration-300 transform-gpu shadow-xl group-hover/album:shadow-2xl ${
            isCurrentTrack
              ? 'border-2 border-primary/70 shadow-[0_12px_35px_rgba(0,0,0,0.8),0_0_20px_var(--primary-glow-subtle)]'
              : 'border border-white/12 border-t-white/20 group-hover/album:border-primary/50'
          }`}
          style={{
            borderLeft: '4px solid var(--primary-glow-subtle, rgba(255, 255, 255, 0.2))',
          }}
        >
          {/* High-Resolution Album Artwork */}
          <div className="absolute inset-0 bg-zinc-950">
            {coverUrl ? (
              <img
                src={coverUrl}
                alt={track.title}
                loading="lazy"
                decoding="async"
                referrerPolicy="no-referrer"
                className="w-full h-full object-cover scale-100 group-hover/album:scale-105 transition-transform duration-500 ease-out transform-gpu"
              />
            ) : (
              <div className="w-full h-full flex items-center justify-center bg-zinc-900">
                <Disc3 className="w-12 h-12 text-zinc-600" />
              </div>
            )}
          </div>

          {/* Cardboard Crease & Diagonal Gloss Reflection Overlay */}
          <div
            className="absolute inset-0 pointer-events-none z-10"
            style={{
              background:
                'linear-gradient(135deg, rgba(255,255,255,0.14) 0%, transparent 45%, rgba(0,0,0,0.2) 100%), linear-gradient(to right, rgba(0,0,0,0.3) 0px, transparent 10px)',
            }}
          />

          {/* Dynamic 3D Specular Light Sweep on Hover */}
          <div className="vinyl-sheen-sweep absolute inset-0 pointer-events-none z-20" />

          {/* Right Die-Cut Thumb Notch */}
          <div className="absolute right-0 top-1/2 -translate-y-1/2 w-2 h-7 rounded-l-full bg-black/75 border-l border-y border-white/20 z-20 pointer-events-none shadow-inner" />

          {/* ── Status Badges Overlay (Top-Left) ── */}
          {isCurrentTrack && (
            <div className="absolute top-2 left-2 z-30 flex items-center gap-1.5 px-2 py-0.5 rounded-full bg-zinc-950/85 border border-primary/50 text-primary text-[10px] font-bold backdrop-blur-md shadow-md pointer-events-none">
              <EqualizerBars isPlaying={isPlaying} size="xs" />
              <span className="tracking-wider uppercase text-[9px] text-primary">
                {isPlaying ? 'Playing' : 'Paused'}
              </span>
            </div>
          )}

          {/* ── 3-Dot Track Context Menu (Top-Right) ── */}
          <div
            className="absolute top-2 right-2 z-30 opacity-80 hover:opacity-100 transition-opacity"
            onClick={(e) => e.stopPropagation()}
          >
            <TrackMenu track={track} onRemoveFromPlaylist={onRemoveFromPlaylist} />
          </div>

          {/* ── Hover Quick Actions: Play Next / Add to Queue ── */}
          <div
            className="absolute bottom-2.5 left-2.5 z-30 flex items-center gap-1 opacity-0 group-hover/album:opacity-100 transition-opacity"
            onClick={(e) => e.stopPropagation()}
          >
            <button
              type="button"
              data-testid="track-quick-play-next"
              aria-label="Play Next"
              title="Play Next"
              onClick={(e) => {
                e.stopPropagation();
                playNext(track);
              }}
              className="w-7 h-7 rounded-full bg-zinc-950/85 hover:bg-zinc-950 border border-white/20 text-white flex items-center justify-center backdrop-blur-md transition-colors cursor-pointer"
            >
              <CornerDownRight className="w-3.5 h-3.5" />
            </button>
            <button
              type="button"
              data-testid="track-quick-add-queue"
              aria-label="Add to Queue"
              title="Add to Queue"
              onClick={(e) => {
                e.stopPropagation();
                addToQueue(track);
              }}
              className="w-7 h-7 rounded-full bg-zinc-950/85 hover:bg-zinc-950 border border-white/20 text-white flex items-center justify-center backdrop-blur-md transition-colors cursor-pointer"
            >
              <ListPlus className="w-3.5 h-3.5" />
            </button>
          </div>

          {/* ── Live Download Progress Pill (Bottom-Left) ── */}
          {activeDownload && (
            <div className="absolute bottom-2 left-2 z-30 pointer-events-none max-w-[calc(100%-3.5rem)]">
              <DownloadProgressRing progress={activeDownload} compact />
            </div>
          )}

          {/* ── Tactile Floating Play / Pause Button (Bottom-Right of Sleeve) ── */}
          {!activeDownload && (
            <div className="absolute bottom-2.5 right-2.5 z-30 pointer-events-none">
              <button
                type="button"
                aria-label={isCurrentTrack && isPlaying ? 'Pause' : 'Play'}
                onClick={handlePlay}
                onPointerDown={(e) => e.stopPropagation()}
                className={`w-10 h-10 rounded-full bg-white hover:bg-zinc-100 text-zinc-950 flex items-center justify-center shadow-lg transition-all duration-200 pointer-events-auto cursor-pointer active:scale-90 ${
                  isCurrentTrack
                    ? 'opacity-100 scale-100 ring-2 ring-white/40'
                    : 'opacity-0 scale-75 group-hover/album:opacity-100 group-hover/album:scale-100 shadow-md hover:scale-110'
                }`}
              >
                {isCurrentTrack && isPlaying ? (
                  <Pause className="w-4 h-4 fill-current text-zinc-950" />
                ) : (
                  <Play className="w-4 h-4 fill-current ml-0.5 text-zinc-950" />
                )}
              </button>
            </div>
          )}
        </div>
      </div>

      {/* ── 2. Editorial Typography & Collector Catalog Metadata ── */}
      <div className="mt-2.5 px-0.5 flex flex-col min-w-0">
        <h3
          className={`font-bold truncate text-xs sm:text-sm transition-colors ${
            isCurrentTrack
              ? 'text-primary font-extrabold'
              : 'text-zinc-200 group-hover/album:text-white'
          }`}
          title={track.title}
        >
          {track.title}
        </h3>

        <div className="flex items-center gap-1.5 mt-0.5 text-[11px] sm:text-xs text-zinc-400">
          <span className="px-1.5 py-0.2 rounded bg-white/5 border border-white/10 text-[9px] font-mono font-bold uppercase text-zinc-300 tracking-wider">
            TRACK
          </span>
          <p className="truncate hover:text-zinc-200 transition-colors" title={track.artist}>
            {track.artist ? (
              <Link
                href={`/artist/${encodeURIComponent(track.artist.split(/[,&]/)[0].trim())}`}
                onClick={(e: React.MouseEvent) => e.stopPropagation()}
                className="hover:text-white hover:underline transition-colors"
              >
                {track.artist}
              </Link>
            ) : (
              'Unknown Artist'
            )}
          </p>
        </div>
      </div>
    </div>
  );
});

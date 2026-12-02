'use client';

import React, { useState } from 'react';
import { useRouter } from '../../shims/navigation';
import Image from '../../shims/image';
import { Disc3, Play, Pause, Loader2, Heart } from 'lucide-react';
import { usePlayerStore } from '../../store/usePlayerStore';
import { useUIStore } from '../../store/useUIStore';
import { EqualizerBars } from './EqualizerBars';
import api from '../../lib/api';
import { rememberAlbumMetadata } from '../../lib/albumNavigationCache';

interface AlbumCardProps {
  album: {
    id: string;
    title: string;
    artist?: string;
    artistId?: string;
    year?: string;
    thumbnail?: string;
    type?: string;
  };
  className?: string;
}

export const AlbumCard: React.FC<AlbumCardProps> = ({ album, className = '' }) => {
  const router = useRouter();
  const currentTrack = usePlayerStore((s) => s.currentTrack);
  const isPlaying = usePlayerStore((s) => s.isPlaying);
  const queueSource = usePlayerStore((s) => s.queueSource);
  const setQueue = usePlayerStore((s) => s.setQueue);
  const setIsPlaying = usePlayerStore((s) => s.setIsPlaying);
  const isSaved = useUIStore((s) => s.isAlbumSaved(album.id, album.title, album.artist));
  const toggleSaveAlbum = useUIStore((s) => s.toggleSaveAlbum);
  const [isLoading, setIsLoading] = useState(false);

  const getKnownMeta = () => ({
    id: album.id,
    title: album.title,
    artist: album.artist,
    coverUrl: album.thumbnail,
    thumbnail: album.thumbnail,
    year: album.year,
    provider: album.id?.startsWith('itunes')
      ? 'itunes'
      : album.id?.startsWith('deezer')
        ? 'deezer'
        : album.id?.startsWith('jio')
          ? 'jiosaavn'
          : undefined,
  });

  const handleMouseEnter = () => {
    rememberAlbumMetadata(getKnownMeta());
    api.get(`/music/album/${encodeURIComponent(album.id)}`).catch(() => {});
  };

  const isThisAlbumLoaded = Boolean(
    currentTrack &&
      ((queueSource?.type === 'album' &&
        (queueSource.id === album.id ||
          queueSource.name?.toLowerCase() === album.title?.toLowerCase())) ||
        (album.title && currentTrack.album?.toLowerCase() === album.title.toLowerCase()) ||
        (album.id && (currentTrack as any)?.albumId === album.id))
  );

  const isThisAlbumPlaying = isThisAlbumLoaded && isPlaying;

  const handlePlayClick = async (e: React.MouseEvent) => {
    e.preventDefault();
    e.stopPropagation();

    // If this album is already loaded in the player, toggle Play / Pause directly!
    if (isThisAlbumLoaded) {
      setIsPlaying(!isPlaying);
      return;
    }

    const knownMeta = getKnownMeta();
    rememberAlbumMetadata(knownMeta);

    try {
      setIsLoading(true);
      let albumData: any = null;
      try {
        const res = await api.get(`/music/album/${encodeURIComponent(album.id)}`);
        albumData = res.data?.data;
      } catch {}

      if (!albumData || !albumData.tracks?.length) {
        const { DirectMusicProvider } = await import('../../lib/providers/DirectMusicProvider');
        albumData = await DirectMusicProvider.getAlbum(album.id, knownMeta);
      }

      if (albumData?.tracks?.length > 0) {
        setQueue(albumData.tracks, 0, {
          type: 'album',
          name: album.title || albumData.title,
          id: album.id,
        });
      }
    } catch (err) {
      console.error('Failed to play album tracks:', err);
    } finally {
      setIsLoading(false);
    }
  };

  const handleCardClick = () => {
    const knownMeta = getKnownMeta();
    rememberAlbumMetadata(knownMeta);
    router.push(`/album/${encodeURIComponent(album.id)}`, { album: knownMeta });
  };

  return (
    <div
      onClick={handleCardClick}
      onMouseEnter={handleMouseEnter}
      role="button"
      tabIndex={0}
      onKeyDown={(e) => {
        if (e.key === 'Enter' || e.key === ' ') {
          e.preventDefault();
          handleCardClick();
        }
      }}
      data-vinyl-card="true"
      className={`group/album relative flex flex-col w-full cursor-pointer select-none hover:z-30 ${className}`}
    >
      {/* ── 1. The Vinyl Gatefold Stage (LP Jacket + Pull-Out Grooved Vinyl Disc) ── */}
      <div className="vinyl-stage-3d relative w-full aspect-square flex items-center justify-start overflow-visible">
        {/* ── 1A. Physical Grooved Vinyl Disc (Slides out on hover / when playing) ── */}
        <div
          className={`absolute top-[4%] bottom-[4%] right-0 w-[92%] aspect-square rounded-full transition-[transform,opacity] duration-500 ease-[cubic-bezier(0.34,1.56,0.64,1)] transform-gpu z-10 pointer-events-none ${
            isThisAlbumPlaying
              ? 'translate-x-[36%] scale-100 opacity-100 shadow-[0_14px_45px_rgba(0,0,0,0.85),0_0_25px_var(--primary-glow)]'
              : 'translate-x-[5%] scale-[0.96] opacity-80 group-hover/album:translate-x-[36%] group-hover/album:scale-100 group-hover/album:opacity-100 group-hover/album:shadow-[0_14px_40px_rgba(0,0,0,0.85)]'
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
              isThisAlbumPlaying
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
              {album.thumbnail ? (
                <Image
                  src={album.thumbnail}
                  alt={album.title}
                  fill
                  sizes="64px"
                  unoptimized
                  className="object-cover scale-110 select-none pointer-events-none"
                />
              ) : (
                <Disc3 className="w-6 h-6 text-zinc-400" />
              )}

              {/* Center Spindle Hole */}
              <div className="absolute top-1/2 left-1/2 -translate-x-1/2 -translate-y-1/2 w-4 h-4 rounded-full bg-black/95 border border-white/50 shadow-inner flex items-center justify-center z-10">
                {isThisAlbumPlaying ? (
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
          className={`relative z-20 w-[88%] aspect-square rounded-xl overflow-hidden transition-all duration-300 transform-gpu shadow-xl group-hover/album:shadow-2xl ${
            isThisAlbumLoaded
              ? 'border-2 border-primary/70 shadow-[0_12px_35px_rgba(0,0,0,0.8),0_0_20px_var(--primary-glow-subtle)]'
              : 'border border-white/12 border-t-white/20 group-hover/album:border-primary/50'
          }`}
          style={{
            borderLeft: '4px solid var(--primary-glow-subtle, rgba(255, 255, 255, 0.2))',
          }}
        >
          {/* High-Resolution Album Artwork */}
          <div className="absolute inset-0 bg-zinc-950">
            {album.thumbnail ? (
              <Image
                src={album.thumbnail}
                alt={album.title}
                fill
                sizes="(max-width: 768px) 180px, 240px"
                unoptimized
                className="object-cover scale-100 group-hover/album:scale-105 transition-transform duration-500 ease-out transform-gpu"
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

          {/* Playing / Paused Status Badge (Top-Left) */}
          {isThisAlbumLoaded && (
            <div className="absolute top-2 left-2 z-30 flex items-center gap-1.5 px-2 py-0.5 rounded-full bg-zinc-950/85 border border-primary/50 text-primary text-[10px] font-bold backdrop-blur-md shadow-md pointer-events-none">
              <EqualizerBars isPlaying={isThisAlbumPlaying} size="xs" />
              <span className="tracking-wider uppercase text-[9px] text-primary">
                {isThisAlbumPlaying ? 'Playing' : 'Paused'}
              </span>
            </div>
          )}

          {/* Quick Save / Like Album Heart Button (Top-Right) */}
          <div className="absolute top-2 right-2 z-30">
            <button
              type="button"
              aria-label={isSaved ? `Remove ${album.title} from library` : `Save ${album.title} to library`}
              onClick={(e) => {
                e.stopPropagation();
                e.preventDefault();
                toggleSaveAlbum({
                  id: album.id,
                  title: album.title,
                  artist: album.artist || 'Various Artists',
                  thumbnail: album.thumbnail || '',
                  year: album.year,
                });
              }}
              onPointerDown={(e) => e.stopPropagation()}
              className={`w-7 h-7 rounded-full flex items-center justify-center transition-all duration-200 cursor-pointer backdrop-blur-md ${
                isSaved
                  ? 'opacity-100 bg-black/60 text-primary shadow-sm ring-1 ring-primary/40'
                  : 'opacity-0 group-hover/album:opacity-100 bg-black/50 hover:bg-black/70 text-zinc-300 hover:text-white'
              }`}
            >
              <Heart className={`w-3.5 h-3.5 ${isSaved ? 'fill-current text-primary' : ''}`} />
            </button>
          </div>

          {/* Tactile Floating Play / Pause Button (Bottom-Right of Sleeve) */}
          <div className="absolute bottom-2.5 right-2.5 z-30 pointer-events-none">
            <button
              type="button"
              aria-label={isThisAlbumPlaying ? `Pause ${album.title}` : `Play ${album.title}`}
              onClick={handlePlayClick}
              onPointerDown={(e) => e.stopPropagation()}
              className={`w-10 h-10 rounded-full bg-white hover:bg-zinc-100 text-zinc-950 flex items-center justify-center shadow-lg transition-all duration-200 pointer-events-auto cursor-pointer active:scale-90 ${
                isThisAlbumLoaded || isLoading
                  ? 'opacity-100 scale-100 ring-2 ring-white/40'
                  : 'opacity-0 scale-75 group-hover/album:opacity-100 group-hover/album:scale-100 shadow-md hover:scale-110'
              }`}
            >
              {isLoading ? (
                <Loader2 className="w-4 h-4 animate-spin text-zinc-950" />
              ) : isThisAlbumPlaying ? (
                <Pause className="w-4 h-4 fill-current text-zinc-950" />
              ) : (
                <Play className="w-4 h-4 fill-current ml-0.5 text-zinc-950" />
              )}
            </button>
          </div>
        </div>
      </div>

      {/* ── 2. Editorial Typography & Collector Catalog Metadata ── */}
      <div className="mt-2.5 px-0.5 flex flex-col min-w-0">
        <h3
          className={`font-bold truncate text-xs sm:text-sm transition-colors ${
            isThisAlbumLoaded
              ? 'text-primary font-extrabold'
              : 'text-zinc-200 group-hover/album:text-white'
          }`}
          title={album.title}
        >
          {album.title}
        </h3>

        <div className="flex items-center gap-1.5 mt-0.5 text-[11px] sm:text-xs text-zinc-400">
          <span className="px-1.5 py-0.2 rounded bg-white/5 border border-white/10 text-[9px] font-mono font-bold uppercase text-zinc-300 tracking-wider">
            {album.type || 'LP'}
          </span>
          {album.year && (
            <span className="font-medium text-zinc-400">{album.year}</span>
          )}
          {album.year && album.artist && <span>•</span>}
          {album.artist && (
            <span className="truncate max-w-[130px] hover:text-zinc-200 transition-colors">
              {album.artist}
            </span>
          )}
        </div>
      </div>
    </div>
  );
};

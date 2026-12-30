'use client';

import React, { useState, useRef, useEffect } from 'react';
import { createPortal } from 'react-dom';
import {
  MoreVertical,
  CornerDownRight,
  ListPlus,
  Heart,
  Plus,
  Trash2,
  Sliders,
  Moon,
  Download,
  DownloadCloud,
  Disc,
  Radio,
  Ban,
} from 'lucide-react';
import { usePlayerStore, getTrackId, Track } from '../../store/usePlayerStore';
import { useListenTogetherStore } from '../../store/useListenTogetherStore';
import {
  startTrackRadio,
  markTrackNotInterested,
  undoTrackNotInterested,
} from '../../lib/recEngine';
import {
  useDownloadProgressStore,
  getActiveDownloadForTrack,
  matchLocalFlacEntry,
  formatDownloadMegabytes,
} from '../../store/useDownloadProgressStore';
import { downloadTrackAsFlac, normalizeExternalAddonBaseUrl } from '../../lib/externalLosslessAddon';
import { useFavorites, useAddFavorite, useRemoveFavorite } from '../../hooks/queries';
import { useUIStore } from '../../store/useUIStore';
import { useEqualizerStore } from '../../store/useEqualizerStore';
import { useSleepTimerStore } from '../../store/useSleepTimerStore';
import { useNavigationStore } from '../../store/useNavigationStore';
import { useOfflineSync } from '../../hooks/useOfflineSync';
import { isSameTrack } from '../../lib/trackDeduplication';
import { rememberAlbumMetadata } from '../../lib/albumNavigationCache';
import { toast } from 'sonner';

interface TrackMenuProps {
  track: Track;
  className?: string;
  triggerClassName?: string;
  onRemoveFromPlaylist?: () => void;
  onWrongLanguage?: () => void;
  onNotInterested?: () => void;
}

export const TrackMenu: React.FC<TrackMenuProps> = React.memo(({
  track,
  className = '',
  triggerClassName = '',
  onRemoveFromPlaylist,
  onWrongLanguage,
  onNotInterested,
}) => {
  const [isOpen, setIsOpen] = useState(false);
  const triggerRef = useRef<HTMLButtonElement>(null);

  return (
    <div className={`relative inline-block text-left ${className}`}>
      <button
        ref={triggerRef}
        type="button"
        onClick={(e) => {
          e.stopPropagation();
          setIsOpen((prev) => !prev);
        }}
        className={`p-1.5 rounded-full bg-zinc-950/80 hover:bg-zinc-900 border border-white/15 text-white/80 hover:text-white transition-colors duration-150 active:scale-95 cursor-pointer ${triggerClassName}`}
        title="More options"
        aria-label="More options"
      >
        <MoreVertical className="w-4 h-4" />
      </button>

      {isOpen && (
        <TrackMenuPortal
          track={track}
          triggerRef={triggerRef}
          onClose={() => setIsOpen(false)}
          onRemoveFromPlaylist={onRemoveFromPlaylist}
          onWrongLanguage={onWrongLanguage}
          onNotInterested={onNotInterested}
        />
      )}
    </div>
  );
});

function TrackMenuPortal({
  track,
  triggerRef,
  onClose,
  onRemoveFromPlaylist,
  onWrongLanguage,
  onNotInterested,
}: {
  track: Track;
  triggerRef: React.RefObject<HTMLButtonElement | null>;
  onClose: () => void;
  onRemoveFromPlaylist?: () => void;
  onWrongLanguage?: () => void;
  onNotInterested?: () => void;
}) {
  const [coords, setCoords] = useState<{ top: number; left: number } | null>(null);
  const menuRef = useRef<HTMLDivElement>(null);

  const playNext = usePlayerStore((s) => s.playNext);
  const addToQueue = usePlayerStore((s) => s.addToQueue);
  const { isInRoom: isJamInRoom, isHost: isJamHost, allowGuestControl: isJamShared } =
    useListenTogetherStore();
  const canModifyJamQueue = !isJamInRoom || isJamHost || isJamShared;
  const { data: favorites } = useFavorites();
  const addFavorite = useAddFavorite();
  const removeFavorite = useRemoveFavorite();
  const openPlaylistModal = useUIStore((s) => s.openPlaylistModal);
  const navigate = useNavigationStore((s) => s.navigate);

  const { isDownloaded, isDownloading, downloadTrack, removeTrack } = useOfflineSync();
  const activeDownloads = useDownloadProgressStore((s) => s.activeDownloads);
  const downloadedFlacs = useDownloadProgressStore((s) => s.downloadedFlacs);
  const externalLosslessUrl = useUIStore((s) => s.externalLosslessUrl);
  const hasLosslessServer = Boolean(normalizeExternalAddonBaseUrl(externalLosslessUrl));
  const trackId = getTrackId(track) || track?.providerTrackId || track?.id || '';
  const downloaded = isDownloaded(trackId);
  const activeProgress = getActiveDownloadForTrack(activeDownloads, track);
  const downloadingStandard = isDownloading(trackId) || activeProgress?.kind === 'standard';
  const downloadingFlac = activeProgress?.kind === 'flac';
  const localFlacEntry = matchLocalFlacEntry(track, downloadedFlacs);

  const isFavorite = Boolean(trackId && favorites?.some((f) => isSameTrack(f, track)));

  useEffect(() => {
    const updateCoords = () => {
      if (!triggerRef.current) return;
      const rect = triggerRef.current.getBoundingClientRect();
      const menuWidth = 196;
      const menuHeight = 220;

      let top = rect.bottom + 6;
      if (top + menuHeight > window.innerHeight && rect.top - menuHeight > 0) {
        top = rect.top - menuHeight - 6;
      }

      let left = rect.right - menuWidth;
      if (left < 8) left = 8;
      if (left + menuWidth > window.innerWidth - 8) {
        left = window.innerWidth - menuWidth - 8;
      }

      setCoords({ top, left });
    };

    updateCoords();

    const handleScroll = (e: Event) => {
      if (menuRef.current && menuRef.current.contains(e.target as Node)) return;
      onClose();
    };

    const handleClickOutside = (e: MouseEvent) => {
      if (
        menuRef.current &&
        !menuRef.current.contains(e.target as Node) &&
        triggerRef.current &&
        !triggerRef.current.contains(e.target as Node)
      ) {
        onClose();
      }
    };

    const handleKeyDown = (e: KeyboardEvent) => {
      if (e.key === 'Escape') onClose();
    };

    window.addEventListener('scroll', handleScroll, true);
    window.addEventListener('resize', updateCoords);
    document.addEventListener('mousedown', handleClickOutside);
    document.addEventListener('keydown', handleKeyDown);

    return () => {
      window.removeEventListener('scroll', handleScroll, true);
      window.removeEventListener('resize', updateCoords);
      document.removeEventListener('mousedown', handleClickOutside);
      document.removeEventListener('keydown', handleKeyDown);
    };
  }, [onClose, triggerRef]);

  if (!coords || typeof document === 'undefined') return null;

  const triggerFly = (e: React.MouseEvent) => {
    if (typeof window !== 'undefined' && useUIStore.getState().areAnimationsEnabled) {
      window.dispatchEvent(
        new CustomEvent('melo_fly_to_queue', {
          detail: {
            x: e.clientX,
            y: e.clientY,
            art: track.albumArt || (track as any).thumbnail || '',
          },
        })
      );
    }
  };

  return createPortal(
    <div
      ref={menuRef}
      style={{
        position: 'fixed',
        top: `${coords.top}px`,
        left: `${coords.left}px`,
      }}
      onClick={(e) => e.stopPropagation()}
      className="w-52 rounded-2xl bg-zinc-950/95 backdrop-blur-xl py-1.5 z-[9999] overflow-hidden shadow-2xl border border-white/15 select-none"
    >
      <button
        onClick={(e) => {
          e.stopPropagation();
          triggerFly(e);
          playNext(track);
          if (canModifyJamQueue) {
            toast.success(isJamInRoom ? 'Playing next in Wavelength Queue' : 'Playing next');
          }
          onClose();
        }}
        className="flex items-center gap-2.5 w-full px-3 py-2 text-xs font-medium text-zinc-300 hover:text-white hover:bg-white/10 transition-colors text-left group cursor-pointer"
      >
        <CornerDownRight className="w-3.5 h-3.5 text-primary" />
        <span>{isJamInRoom ? 'Play Next in Wavelength' : 'Play Next'}</span>
      </button>

      <button
        onClick={(e) => {
          e.stopPropagation();
          triggerFly(e);
          addToQueue(track);
          if (canModifyJamQueue) {
            toast.success(isJamInRoom ? 'Added to Wavelength Queue' : 'Added to queue');
          }
          onClose();
        }}
        className="flex items-center gap-2.5 w-full px-3 py-2 text-xs font-medium text-zinc-300 hover:text-white hover:bg-white/10 transition-colors text-left cursor-pointer"
      >
        <ListPlus className="w-3.5 h-3.5 text-zinc-400" />
        <span>{isJamInRoom ? 'Add to Wavelength Queue' : 'Add to Queue'}</span>
      </button>

      {!isJamInRoom && (
        <button
          onClick={(e) => {
            e.stopPropagation();
            onClose();
            void startTrackRadio(track);
          }}
          className="flex items-center gap-2.5 w-full px-3 py-2 text-xs font-medium text-zinc-300 hover:text-white hover:bg-white/10 transition-colors text-left cursor-pointer"
        >
          <Radio className="w-3.5 h-3.5 text-cyan-400" />
          <span>Start Radio</span>
        </button>
      )}

      {(track.albumId || (track.album && typeof track.album === 'object' && (track.album as any).id)) && (
        <button
          onClick={(e) => {
            e.stopPropagation();
            onClose();
            const albumId = track.albumId || (track.album as any)?.id;
            if (albumId) {
              rememberAlbumMetadata({
                id: albumId,
                title: typeof track.album === 'string' ? track.album : (track.album as any)?.name || '',
                artist: track.artist,
                coverUrl: track.albumArt,
                provider: track.provider,
              });
              navigate(`/album/${encodeURIComponent(albumId)}`);
            }
          }}
          className="flex items-center gap-2.5 w-full px-3 py-2 text-xs font-medium text-zinc-300 hover:text-white hover:bg-white/10 transition-colors text-left cursor-pointer"
        >
          <Disc className="w-3.5 h-3.5 text-zinc-400" />
          <span>Open Album</span>
        </button>
      )}

      <div className="my-1 border-t border-white/10" />

      <button
        onClick={async (e) => {
          e.stopPropagation();
          onClose();
          if (!trackId) return;
          if (downloaded) await removeTrack(trackId);
          else await downloadTrack(track);
        }}
        disabled={downloadingStandard}
        className="flex items-center gap-2.5 w-full px-3 py-2 text-xs font-medium text-zinc-300 hover:text-white hover:bg-white/10 transition-colors text-left disabled:opacity-50 cursor-pointer"
      >
        {downloaded ? (
          <>
            <DownloadCloud className="w-3.5 h-3.5 text-cyan-400" />
            <span className="text-cyan-400">Remove Download</span>
          </>
        ) : (
          <>
            <Download className="w-3.5 h-3.5 text-zinc-400" />
            <span className="truncate">
              {downloadingStandard
                ? activeProgress?.kind === 'standard'
                  ? `Offline ${formatDownloadMegabytes(activeProgress.bytesDownloaded, activeProgress.totalBytes)}`
                  : 'Downloading...'
                : 'Download Offline'}
            </span>
          </>
        )}
      </button>

      {(hasLosslessServer || localFlacEntry) && (
        <button
          onClick={async (e) => {
            e.stopPropagation();
            onClose();
            if (!trackId || downloadingFlac) return;
            if (localFlacEntry) {
              toast.success('Already saved as Local FLAC');
              return;
            }
            const progressStore = useDownloadProgressStore.getState();
            progressStore.setProgress({
              trackId,
              kind: 'flac',
              bytesDownloaded: 0,
              totalBytes: 0,
              percent: 0,
            });
            try {
              const res = await downloadTrackAsFlac(track);
              if (res.ok) {
                await progressStore.refreshFlacIndex();
                toast.success('Saved FLAC to Downloads');
              } else {
                toast.error(res.error || 'Could not download FLAC for this song');
              }
            } finally {
              progressStore.clearProgress(trackId);
            }
          }}
          disabled={downloadingFlac}
          className="flex items-center gap-2.5 w-full px-3 py-2 text-xs font-medium text-zinc-300 hover:text-white hover:bg-white/10 transition-colors text-left disabled:opacity-50 cursor-pointer"
        >
          <Disc className={`w-3.5 h-3.5 ${localFlacEntry ? 'text-emerald-400' : 'text-emerald-300'}`} />
          <span className={`truncate ${localFlacEntry ? 'text-emerald-400' : ''}`}>
            {downloadingFlac
              ? `FLAC ${formatDownloadMegabytes(activeProgress.bytesDownloaded, activeProgress.totalBytes)}`
              : localFlacEntry
              ? 'Local FLAC Saved'
              : 'Download FLAC'}
          </span>
        </button>
      )}

      <div className="my-1 border-t border-white/10" />

      <button
        onClick={(e) => {
          e.stopPropagation();
          if (isFavorite) {
            const matchedFav = favorites?.find((f) => isSameTrack(f, track));
            const favIdToRemove = matchedFav?.providerTrackId || matchedFav?.id || trackId;
            removeFavorite.mutate(favIdToRemove, {
              onSuccess: () => toast.success('Removed from favorites'),
            });
          } else {
            addFavorite.mutate(track, {
              onSuccess: () => toast.success('Added to favorites'),
            });
          }
          onClose();
        }}
        className="flex items-center gap-2.5 w-full px-3 py-2 text-xs font-medium text-zinc-300 hover:text-white hover:bg-white/10 transition-colors text-left cursor-pointer"
      >
        <Heart className={`w-3.5 h-3.5 ${isFavorite ? 'text-primary fill-primary' : 'text-zinc-400'}`} />
        <span>{isFavorite ? 'Remove from Favorites' : 'Add to Favorites'}</span>
      </button>

      <button
        onClick={(e) => {
          e.stopPropagation();
          openPlaylistModal(track);
          onClose();
        }}
        className="flex items-center gap-2.5 w-full px-3 py-2 text-xs font-medium text-zinc-300 hover:text-white hover:bg-white/10 transition-colors text-left cursor-pointer"
      >
        <Plus className="w-3.5 h-3.5 text-zinc-400" />
        <span>Add to Playlist</span>
      </button>

      {onWrongLanguage && (
        <button
          onClick={(e) => {
            e.stopPropagation();
            onWrongLanguage();
            onClose();
          }}
          className="flex items-center gap-2.5 w-full px-3 py-2 text-xs font-medium text-zinc-300 hover:text-white hover:bg-white/10 transition-colors text-left cursor-pointer"
        >
          <Ban className="w-3.5 h-3.5 text-zinc-400" />
          <span>Wrong Language / Hide</span>
        </button>
      )}

      <button
        onClick={(e) => {
          e.stopPropagation();
          const { undo } = markTrackNotInterested(track);
          usePlayerStore.getState().dismissTrackFromQueue(track);
          onNotInterested?.();
          onClose();
          toast('Removed from recommendations', {
            action: {
              label: 'Undo',
              onClick: () => {
                undoTrackNotInterested(undo);
              },
            },
          });
        }}
        className="flex items-center gap-2.5 w-full px-3 py-2 text-xs font-medium text-zinc-300 hover:text-rose-300 hover:bg-rose-500/10 transition-colors text-left cursor-pointer"
      >
        <Ban className="w-3.5 h-3.5 text-zinc-400" />
        <span>Not Interested</span>
      </button>

      <div className="my-1 border-t border-white/10" />

      <button
        onClick={(e) => {
          e.stopPropagation();
          useEqualizerStore.getState().setIsModalOpen(true);
          onClose();
        }}
        className="flex items-center gap-2.5 w-full px-3 py-2 text-xs font-medium text-zinc-300 hover:text-white hover:bg-white/10 transition-colors text-left cursor-pointer"
      >
        <Sliders className="w-3.5 h-3.5 text-zinc-400" />
        <span>Equalizer & FX</span>
      </button>

      <button
        onClick={(e) => {
          e.stopPropagation();
          useSleepTimerStore.getState().setIsModalOpen(true);
          onClose();
        }}
        className="flex items-center gap-2.5 w-full px-3 py-2 text-xs font-medium text-zinc-300 hover:text-white hover:bg-white/10 transition-colors text-left cursor-pointer"
      >
        <Moon className="w-3.5 h-3.5 text-zinc-400" />
        <span>Sleep Timer</span>
      </button>

      {onRemoveFromPlaylist && (
        <>
          <div className="my-1 border-t border-white/10" />
          <button
            onClick={(e) => {
              e.stopPropagation();
              onRemoveFromPlaylist();
              onClose();
            }}
            className="flex items-center gap-2.5 w-full px-3 py-2 text-xs font-medium text-red-400 hover:text-red-300 hover:bg-red-500/10 transition-colors text-left cursor-pointer"
          >
            <Trash2 className="w-3.5 h-3.5 text-red-400" />
            <span>Remove from playlist</span>
          </button>
        </>
      )}
    </div>,
    document.body
  );
}

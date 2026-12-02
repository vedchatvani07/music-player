'use client';

import React, { useState, useEffect, useRef, useMemo } from 'react';
import { createPortal } from 'react-dom';
import {
  Search,
  Play,
  Pause,
  SkipForward,
  Shuffle,
  Repeat,
  Sliders,
  Moon,
  Compass,
  Library,
  BarChart3,
  Home,
  Heart,
  Settings,
  Music2,
  User,
  Disc,
  CornerDownLeft,
  X,
  Loader2,
} from 'lucide-react';
import { motion, AnimatePresence } from 'framer-motion';
import { useUIStore } from '../../store/useUIStore';
import { usePlayerStore, Track } from '../../store/usePlayerStore';
import { useEqualizerStore } from '../../store/useEqualizerStore';
import { rememberAlbumMetadata } from '../../lib/albumNavigationCache';
import { useSleepTimerStore } from '../../store/useSleepTimerStore';
import { useRouter } from '../../shims/navigation';
import { useCategorizedSearch } from '../../hooks/queries';
import { warmupStandbyTrack } from '../../hooks/useAudioPlayer';

function useDebounce<T>(value: T, delay: number): T {
  const [debounced, setDebounced] = useState<T>(value);
  useEffect(() => {
    const timer = setTimeout(() => setDebounced(value), delay);
    return () => clearTimeout(timer);
  }, [value, delay]);
  return debounced;
}

interface SpotlightActionItem {
  id: string;
  kind: 'command' | 'song' | 'artist' | 'album';
  title: string;
  subtitle: string;
  icon?: React.ComponentType<{ className?: string }>;
  thumbnail?: string;
  shortcut?: string;
  onSelect: () => void;
  track?: Track;
}

export function SpotlightModal() {
  const {
    isSpotlightOpen,
    closeSpotlight,
    openSettingsModal,
    toggleSpotlight,
  } = useUIStore();

  const {
    currentTrack,
    isPlaying,
    setIsPlaying,
    nextTrack,
    toggleShuffle,
    toggleRepeatMode,
    setQueue,
  } = usePlayerStore();

  const { toggleModal: toggleEqualizerModal } = useEqualizerStore();
  const { toggleModal: toggleSleepTimerModal } = useSleepTimerStore();
  const router = useRouter();

  const [query, setQuery] = useState('');
  const [selectedIndex, setSelectedIndex] = useState(0);
  const inputRef = useRef<HTMLInputElement>(null);
  const listRef = useRef<HTMLDivElement>(null);

  const debouncedQuery = useDebounce(query.trim(), 220);
  const { data: searchResults, isLoading } = useCategorizedSearch(
    debouncedQuery.length >= 2 ? debouncedQuery : '',
    'all'
  );

  // Global Ctrl+K / Cmd+K shortcut listener
  useEffect(() => {
    const handleGlobalKeyDown = (e: KeyboardEvent) => {
      if ((e.ctrlKey || e.metaKey) && e.key.toLowerCase() === 'k') {
        e.preventDefault();
        toggleSpotlight();
      } else if (e.key === 'Escape' && isSpotlightOpen) {
        e.preventDefault();
        closeSpotlight();
      }
    };
    window.addEventListener('keydown', handleGlobalKeyDown);
    return () => window.removeEventListener('keydown', handleGlobalKeyDown);
  }, [isSpotlightOpen, toggleSpotlight, closeSpotlight]);

  // Focus input when opened
  useEffect(() => {
    if (isSpotlightOpen) {
      setQuery('');
      setSelectedIndex(0);
      setTimeout(() => {
        inputRef.current?.focus();
      }, 30);
    }
  }, [isSpotlightOpen]);

  // Quick Commands List
  const quickCommands: SpotlightActionItem[] = useMemo(() => {
    const cmds: SpotlightActionItem[] = [
      {
        id: 'cmd-play-pause',
        kind: 'command',
        title: isPlaying ? 'Pause Playback' : 'Resume Playback',
        subtitle: currentTrack ? `${currentTrack.title} • ${currentTrack.artist}` : 'Toggle current audio playback',
        icon: isPlaying ? Pause : Play,
        shortcut: 'Space',
        onSelect: () => {
          if (currentTrack) setIsPlaying(!isPlaying);
          closeSpotlight();
        },
      },
      {
        id: 'cmd-next',
        kind: 'command',
        title: 'Skip to Next Track',
        subtitle: 'Advance to the next song in queue',
        icon: SkipForward,
        onSelect: () => {
          nextTrack();
          closeSpotlight();
        },
      },
      {
        id: 'cmd-eq',
        kind: 'command',
        title: 'Open 10-Band Equalizer & DSP',
        subtitle: 'Adjust frequency bands, bass boost, and preamp',
        icon: Sliders,
        onSelect: () => {
          closeSpotlight();
          toggleEqualizerModal();
        },
      },
      {
        id: 'cmd-sleep',
        kind: 'command',
        title: 'Sleep Timer',
        subtitle: 'Schedule exponential audio fade-out',
        icon: Moon,
        onSelect: () => {
          closeSpotlight();
          toggleSleepTimerModal();
        },
      },
      {
        id: 'cmd-shuffle',
        kind: 'command',
        title: 'Toggle Shuffle Queue',
        subtitle: 'Randomize upcoming tracks in queue',
        icon: Shuffle,
        onSelect: () => {
          toggleShuffle();
          closeSpotlight();
        },
      },
      {
        id: 'cmd-repeat',
        kind: 'command',
        title: 'Cycle Repeat Mode',
        subtitle: 'Switch between Repeat Off, Repeat All, and Repeat One',
        icon: Repeat,
        onSelect: () => {
          toggleRepeatMode();
          closeSpotlight();
        },
      },
      {
        id: 'nav-home',
        kind: 'command',
        title: 'Go to Home',
        subtitle: 'Daily mixes, trending shelves, and recently played',
        icon: Home,
        onSelect: () => {
          router.push('/');
          closeSpotlight();
        },
      },
      {
        id: 'nav-discover',
        kind: 'command',
        title: 'Go to Discover & Search',
        subtitle: 'Explore songs, artists, albums, and playlists',
        icon: Compass,
        onSelect: () => {
          if (query.trim()) {
            router.push(`/search?q=${encodeURIComponent(query.trim())}`);
          } else {
            router.push('/search');
          }
          closeSpotlight();
        },
      },
      {
        id: 'nav-library',
        kind: 'command',
        title: 'Go to Your Library',
        subtitle: 'Playlists, downloads, and local music',
        icon: Library,
        onSelect: () => {
          router.push('/library');
          closeSpotlight();
        },
      },
      {
        id: 'nav-favorites',
        kind: 'command',
        title: 'Go to Favorites',
        subtitle: 'Play your liked songs collection',
        icon: Heart,
        onSelect: () => {
          router.push('/favorites');
          closeSpotlight();
        },
      },
      {
        id: 'nav-stats',
        kind: 'command',
        title: 'Go to Stats & MELØ Wrapped',
        subtitle: 'Sonic persona, top tracks, and mastery badges',
        icon: BarChart3,
        onSelect: () => {
          router.push('/stats');
          closeSpotlight();
        },
      },
      {
        id: 'cmd-settings',
        kind: 'command',
        title: 'Open App Settings',
        subtitle: 'Configure themes, username, and system tray',
        icon: Settings,
        onSelect: () => {
          closeSpotlight();
          openSettingsModal();
        },
      },
    ];

    if (!query.trim()) return cmds;
    const q = query.toLowerCase().trim();
    return cmds.filter(
      (c) =>
        c.title.toLowerCase().includes(q) ||
        c.subtitle.toLowerCase().includes(q)
    );
  }, [
    query,
    isPlaying,
    currentTrack,
    setIsPlaying,
    nextTrack,
    toggleEqualizerModal,
    toggleSleepTimerModal,
    toggleShuffle,
    toggleRepeatMode,
    router,
    openSettingsModal,
    closeSpotlight,
  ]);

  // Combine Live Catalog Search Results + Filtered Commands
  const allItems: SpotlightActionItem[] = useMemo(() => {
    const items: SpotlightActionItem[] = [];

    if (debouncedQuery.length >= 2 && searchResults) {
      const songs = (searchResults as any).songs?.slice(0, 5) || [];
      songs.forEach((song: any, idx: number) => {
        items.push({
          id: `song-${song.providerTrackId || song.id || idx}`,
          kind: 'song',
          title: song.title,
          subtitle: `Song • ${song.artist}`,
          thumbnail: song.albumArt || (song as any).thumbnail || '',
          track: song,
          onSelect: () => {
            setQueue(songs, idx, { type: 'search', name: `Spotlight: ${debouncedQuery}` });
            closeSpotlight();
          },
        });
      });

      const artists = (searchResults as any).artists?.slice(0, 2) || [];
      artists.forEach((artist: any, idx: number) => {
        items.push({
          id: `artist-${artist.id || idx}`,
          kind: 'artist',
          title: artist.name,
          subtitle: 'Artist Profile',
          thumbnail: artist.thumbnail || '',
          onSelect: () => {
            router.push(`/artist/${encodeURIComponent(artist.id || artist.name)}`);
            closeSpotlight();
          },
        });
      });

      const albums = (searchResults as any).albums?.slice(0, 2) || [];
      albums.forEach((album: any, idx: number) => {
        items.push({
          id: `album-${album.id || idx}`,
          kind: 'album',
          title: album.title,
          subtitle: `Album • ${album.artist || ''}`,
          thumbnail: album.thumbnail || '',
          onSelect: () => {
            const meta = {
              id: String(album.id),
              title: album.title,
              artist: album.artist,
              coverUrl: album.thumbnail,
              thumbnail: album.thumbnail,
              year: album.year,
            };
            rememberAlbumMetadata(meta);
            router.push(`/album/${encodeURIComponent(album.id)}`, { album: meta });
            closeSpotlight();
          },
        });
      });
    }

    items.push(...quickCommands);
    return items;
  }, [debouncedQuery, searchResults, quickCommands, setQueue, router, closeSpotlight]);

  // Reset selection index on results change
  useEffect(() => {
    setSelectedIndex(0);
  }, [allItems.length, debouncedQuery]);

  // Preheat top song stream URL into cache when results arrive
  useEffect(() => {
    const firstSong = allItems.find((i) => i.kind === 'song' && i.track)?.track;
    if (firstSong) {
      warmupStandbyTrack(firstSong, { isSoleStandby: false });
    }
  }, [allItems]);

  const handleKeyDown = (e: React.KeyboardEvent) => {
    if (allItems.length === 0) return;

    if (e.key === 'ArrowDown') {
      e.preventDefault();
      const next = (selectedIndex + 1) % allItems.length;
      setSelectedIndex(next);
      const el = listRef.current?.querySelector(`[data-spotlight-idx="${next}"]`);
      el?.scrollIntoView({ block: 'nearest' });
    } else if (e.key === 'ArrowUp') {
      e.preventDefault();
      const prev = (selectedIndex - 1 + allItems.length) % allItems.length;
      setSelectedIndex(prev);
      const el = listRef.current?.querySelector(`[data-spotlight-idx="${prev}"]`);
      el?.scrollIntoView({ block: 'nearest' });
    } else if (e.key === 'Enter') {
      e.preventDefault();
      const target = allItems[selectedIndex];
      if (target) {
        target.onSelect();
      } else if (query.trim()) {
        router.push(`/search?q=${encodeURIComponent(query.trim())}`);
        closeSpotlight();
      }
    }
  };

  if (!isSpotlightOpen || typeof document === 'undefined') return null;

  return createPortal(
    <AnimatePresence>
      <div className="fixed inset-0 z-[9999] flex items-start justify-center pt-[12vh] px-4 select-none">
        {/* Pure Transparent Blur Backdrop — Zero Gradients, Zero Color Tint */}
        <motion.div
          initial={{ opacity: 0 }}
          animate={{ opacity: 1 }}
          exit={{ opacity: 0 }}
          transition={{ duration: 0.15 }}
          onClick={closeSpotlight}
          className="fixed inset-0 bg-black/45 backdrop-blur-2xl"
        />

        {/* Spotlight Container — Pure Neutral Glass, No Gradients */}
        <motion.div
          initial={{ opacity: 0, scale: 0.96, y: -10 }}
          animate={{ opacity: 1, scale: 1, y: 0 }}
          exit={{ opacity: 0, scale: 0.96, y: -10 }}
          transition={{ duration: 0.16, ease: 'easeOut' }}
          className="relative z-10 w-full max-w-xl rounded-2xl bg-zinc-950/75 backdrop-blur-3xl border border-white/10 shadow-[0_25px_70px_rgba(0,0,0,0.85)] overflow-hidden flex flex-col"
        >
          {/* Search Input Box — Focus strictly uses selected theme (--color-primary) */}
          <div className="p-3.5 border-b border-white/10">
            <div className="relative flex items-center">
              <Search className="w-4 h-4 text-zinc-400 absolute left-3.5 pointer-events-none" />
              <input
                ref={inputRef}
                type="text"
                value={query}
                onChange={(e) => setQuery(e.target.value)}
                onKeyDown={handleKeyDown}
                placeholder="Search songs, artists, albums, or type a command..."
                className="w-full pl-10 pr-20 py-2.5 rounded-xl bg-white/[0.04] border border-white/10 text-sm text-white placeholder-zinc-500 focus:outline-none focus:border-primary focus:ring-1 focus:ring-primary transition-all"
              />
              <div className="absolute right-3 flex items-center gap-1.5">
                {isLoading && <Loader2 className="w-3.5 h-3.5 text-primary animate-spin" />}
                {query ? (
                  <button
                    onClick={() => {
                      setQuery('');
                      inputRef.current?.focus();
                    }}
                    className="p-1 text-zinc-400 hover:text-white transition-colors cursor-pointer"
                  >
                    <X className="w-3.5 h-3.5" />
                  </button>
                ) : (
                  <span className="px-1.5 py-0.5 rounded bg-white/5 border border-white/10 text-[10px] font-mono text-zinc-400">
                    ESC
                  </span>
                )}
              </div>
            </div>
          </div>

          {/* Results & Commands List */}
          <div
            ref={listRef}
            className="max-h-[380px] overflow-y-auto p-2 space-y-1 scrollbar-thin scrollbar-thumb-white/10"
          >
            {allItems.length === 0 ? (
              <div className="py-10 text-center text-xs text-zinc-500">
                No matching songs or commands found. Press Enter to search catalog.
              </div>
            ) : (
              allItems.map((item, idx) => {
                const isSelected = idx === selectedIndex;
                const Icon = item.icon;

                return (
                  <div
                    key={item.id}
                    data-spotlight-idx={idx}
                    onMouseEnter={() => setSelectedIndex(idx)}
                    onClick={item.onSelect}
                    className={`flex items-center justify-between px-3 py-2.5 rounded-xl cursor-pointer transition-colors ${
                      isSelected
                        ? 'bg-white/10 text-white border border-primary/40'
                        : 'text-zinc-300 hover:bg-white/[0.05] border border-transparent'
                    }`}
                  >
                    <div className="flex items-center gap-3 min-w-0 flex-1">
                      {item.thumbnail ? (
                        <img
                          src={item.thumbnail}
                          alt={item.title}
                          referrerPolicy="no-referrer"
                          className={`w-9 h-9 object-cover shrink-0 bg-zinc-900 border border-white/10 ${
                            item.kind === 'artist' ? 'rounded-full' : 'rounded-lg'
                          }`}
                        />
                      ) : (
                        <div className="w-9 h-9 rounded-lg bg-white/5 border border-white/10 flex items-center justify-center shrink-0">
                          {Icon ? (
                            <Icon className={`w-4 h-4 ${isSelected ? 'text-primary' : 'text-zinc-400'}`} />
                          ) : item.kind === 'song' ? (
                            <Music2 className={`w-4 h-4 ${isSelected ? 'text-primary' : 'text-zinc-400'}`} />
                          ) : item.kind === 'artist' ? (
                            <User className={`w-4 h-4 ${isSelected ? 'text-primary' : 'text-zinc-400'}`} />
                          ) : (
                            <Disc className={`w-4 h-4 ${isSelected ? 'text-primary' : 'text-zinc-400'}`} />
                          )}
                        </div>
                      )}

                      <div className="min-w-0 flex-1">
                        <p className={`text-xs font-semibold truncate ${isSelected ? 'text-primary' : 'text-white'}`}>
                          {item.title}
                        </p>
                        <p className="text-[11px] text-zinc-400 truncate">
                          {item.subtitle}
                        </p>
                      </div>
                    </div>

                    <div className="flex items-center gap-2 ml-3 shrink-0">
                      {item.shortcut && (
                        <span className="px-1.5 py-0.5 rounded bg-white/5 border border-white/10 text-[10px] font-mono text-zinc-400">
                          {item.shortcut}
                        </span>
                      )}
                      {isSelected && (
                        <CornerDownLeft className="w-3.5 h-3.5 text-primary" />
                      )}
                    </div>
                  </div>
                );
              })
            )}
          </div>

          {/* Footer Hints */}
          <div className="px-4 py-2 border-t border-white/10 flex items-center justify-between text-[10px] text-zinc-500">
            <div className="flex items-center gap-3">
              <span>↑↓ Navigate</span>
              <span>↵ Select</span>
              <span>ESC Close</span>
            </div>
            <span className="font-mono">Ctrl + K</span>
          </div>
        </motion.div>
      </div>
    </AnimatePresence>,
    document.body
  );
}

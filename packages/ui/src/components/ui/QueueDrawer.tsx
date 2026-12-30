'use client';

import React, { useEffect, useRef, useState } from 'react';
import { motion, AnimatePresence } from 'framer-motion';
import {
  X,
  Shuffle,
  Infinity as InfinityIcon,
  Trash2,
  Play,
  Music2,
  ListMusic,
  CornerDownRight,
  Radio,
  ChevronUp,
  ChevronDown,
  GripVertical,
  Bookmark,
  CheckSquare,
  Square,
  Save,
  RotateCcw,
  Plus,
  Sparkles,
  ArrowUp,
} from 'lucide-react';
import { usePlayerStore, getTrackId, getTrackArt, Track } from '../../store/usePlayerStore';
import { useUIStore, SavedQueueSession } from '../../store/useUIStore';
import { MarqueeText } from './MarqueeText';
import { WINDOW_AHEAD } from '../../lib/queueWindow';
import { useListenTogetherStore } from '../../store/useListenTogetherStore';
import { listenTogetherRelay } from '../../lib/listenTogetherRelay';
import { getCurrentAudioTime } from '../../hooks/useAudioPlayer';
import { steerDesktopRadioVibe } from '../../hooks/useAutoplay';
import {
  formatVibeSteeringPill,
  VIBE_STEERING_QUICK_SUGGESTIONS,
} from '../../lib/recEngine/vibeSteerer';
import { EqualizerBars } from './EqualizerBars';
import { useSolsticeStore } from '../../store/useSolsticeStore';
import { resolveSolsticeQueueMixBridge } from '../../lib/solsticeMixTelemetry';
import { toast } from 'sonner';

function formatDuration(seconds?: number): string {
  if (!seconds || isNaN(seconds)) return '0:00';
  const mins = Math.floor(seconds / 60);
  const secs = Math.floor(seconds % 60);
  return `${mins}:${secs.toString().padStart(2, '0')}`;
}

export interface UpcomingQueueTrackRowProps {
  track: Track;
  actualIndex: number;
  displayIndex?: number;
  isSelected?: boolean;
  isDragOver?: boolean;
  canMoveUp?: boolean;
  canMoveDown?: boolean;
  onSelectToggle?: (e: React.MouseEvent) => void;
  onRowClick?: () => void;
  onMoveUp?: () => void;
  onMoveDown?: () => void;
  onPlayNext?: () => void;
  onRemove: () => void;
  onDragStart?: (e: React.DragEvent) => void;
  onDragOver?: (e: React.DragEvent) => void;
  onDrop?: (e: React.DragEvent) => void;
  onDragEnd?: () => void;
  /** True only when this row is the currently playing track (enables marquee). */
  isActive?: boolean;
}

/**
 * Shared upcoming queue row used by QueueDrawer for both manual Up Next and Autoplay tracks.
 */
export const UpcomingQueueTrackRow: React.FC<UpcomingQueueTrackRowProps> = ({
  track,
  displayIndex,
  isSelected = false,
  isDragOver = false,
  canMoveUp = false,
  canMoveDown = false,
  onSelectToggle,
  onRowClick,
  onMoveUp,
  onMoveDown,
  onPlayNext,
  onRemove,
  onDragStart,
  onDragOver,
  onDrop,
  onDragEnd,
  isActive = false,
}) => {
  return (
    <div
      draggable={displayIndex !== undefined}
      onDragStart={onDragStart}
      onDragOver={onDragOver}
      onDrop={onDrop}
      onDragEnd={onDragEnd}
      onClick={onRowClick}
      className={`group flex items-center justify-between p-2 rounded-xl transition-all border cursor-pointer select-none ${
        isDragOver ? 'border-primary bg-primary/10' : ''
      } ${
        isSelected
          ? 'bg-primary/15 border-primary/40'
          : 'hover:bg-white/[0.06] border-transparent hover:border-white/5'
      }`}
    >
      <div className="flex items-center gap-2.5 min-w-0 flex-1">
        {displayIndex !== undefined && (
          <div
            className="flex items-center gap-1 shrink-0"
            onClick={(e) => e.stopPropagation()}
          >
            <button
              type="button"
              onClick={onSelectToggle}
              className={`p-0.5 rounded transition-colors ${
                isSelected
                  ? 'text-primary'
                  : 'text-zinc-600 hover:text-zinc-300 opacity-0 group-hover:opacity-100'
              }`}
              title={isSelected ? 'Deselect track' : 'Select track for batch action'}
            >
              {isSelected ? <CheckSquare className="w-3.5 h-3.5" /> : <Square className="w-3.5 h-3.5" />}
            </button>
            <div
              className="cursor-grab active:cursor-grabbing text-zinc-600 hover:text-zinc-300 p-0.5"
              title="Drag to reorder"
            >
              <GripVertical className="w-3.5 h-3.5" />
            </div>
          </div>
        )}

        {displayIndex !== undefined ? (
          <>
            <div className="w-5 text-center text-xs text-muted-foreground group-hover:hidden font-mono">
              {displayIndex}
            </div>
            <div className="w-5 text-center hidden group-hover:flex items-center justify-center text-white">
              <Play className="w-3.5 h-3.5 fill-white" />
            </div>
          </>
        ) : (
          <div className="w-5 text-center flex items-center justify-center text-muted-foreground group-hover:text-white">
            <Play className="w-3.5 h-3.5 group-hover:fill-current opacity-70 group-hover:opacity-100" />
          </div>
        )}

        {getTrackArt(track) ? (
          <img
            src={getTrackArt(track)}
            alt={track.title}
            className="w-10 h-10 rounded-lg object-cover flex-shrink-0"
          />
        ) : (
          <div className="w-10 h-10 rounded-lg bg-white/10 flex items-center justify-center flex-shrink-0">
            <Music2 className="w-4 h-4 text-white/30" />
          </div>
        )}

        <div className="min-w-0 flex-1">
          <MarqueeText
            text={track.title}
            active={isActive}
            className="text-xs font-semibold text-white group-hover:text-primary transition-colors"
          />
          <p className="text-[11px] text-zinc-400 truncate">{track.artist}</p>
        </div>
      </div>

      {/* Right actions: Duration, Up/Down, Play Next, Remove */}
      <div className="flex items-center gap-1.5 ml-2 shrink-0">
        <span className="text-xs text-muted-foreground">
          {formatDuration(track.duration)}
        </span>

        <div className="hidden group-hover:flex items-center gap-1">
          {displayIndex !== undefined && (
            <>
              <button
                onClick={(e) => {
                  e.stopPropagation();
                  onMoveUp?.();
                }}
                disabled={!canMoveUp}
                className="p-1 rounded-md hover:bg-white/10 text-muted-foreground hover:text-white disabled:opacity-25 transition-colors cursor-pointer"
                title="Move Up in Queue"
              >
                <ChevronUp className="w-3.5 h-3.5" />
              </button>
              <button
                onClick={(e) => {
                  e.stopPropagation();
                  onMoveDown?.();
                }}
                disabled={!canMoveDown}
                className="p-1 rounded-md hover:bg-white/10 text-muted-foreground hover:text-white disabled:opacity-25 transition-colors cursor-pointer"
                title="Move Down in Queue"
              >
                <ChevronDown className="w-3.5 h-3.5" />
              </button>
            </>
          )}
          {onPlayNext && (
            <button
              onClick={(e) => {
                e.stopPropagation();
                onPlayNext();
              }}
              className="p-1 rounded-md hover:bg-white/10 text-muted-foreground hover:text-white transition-colors cursor-pointer"
              title="Play Immediately Next"
            >
              <CornerDownRight className="w-3.5 h-3.5" />
            </button>
          )}
        </div>
        <button
          onClick={(e) => {
            e.stopPropagation();
            onRemove();
          }}
          className="p-1.5 rounded-md opacity-70 group-hover:opacity-100 hover:bg-rose-500/20 text-muted-foreground hover:text-rose-400 transition-colors cursor-pointer"
          title="Remove from Queue"
          aria-label="Remove from Queue"
        >
          <X className="w-3.5 h-3.5" />
        </button>
      </div>
    </div>
  );
};

export const QueueDrawer: React.FC = () => {
  const {
    queue,
    currentIndex,
    currentTrack,
    isPlaying,
    isShuffle,
    isAutoplayEnabled,
    queueSource,
    vibeDirective,
    isQueueOpen,
    setIsQueueOpen,
    toggleShuffle,
    toggleAutoplay,
    jumpToIndex,
    removeFromQueue,
    clearQueue,
    playNext,
    reorderQueue,
    setQueue,
    queueWindowEnd,
    ensureQueueWindow,
  } = usePlayerStore();

  const {
    isInRoom: isJamInRoom,
    isHost: isJamHost,
    allowGuestControl: isJamShared,
    jamQueue,
  } = useListenTogetherStore();

  const {
    openPlaylistModal,
    savedSessions,
    saveQueueSession,
    deleteQueueSession,
    setQueuePanelOpen,
  } = useUIStore();

  const [activeTab, setActiveTab] = useState<'queue' | 'sessions'>('queue');
  const [selectedIndices, setSelectedIndices] = useState<Set<number>>(new Set());
  const [isSavingSession, setIsSavingSession] = useState(false);
  const [newSessionName, setNewSessionName] = useState('');
  const [dragOverIdx, setDragOverIdx] = useState<number | null>(null);
  const [showVibeBar, setShowVibeBar] = useState(false);
  const [vibePrompt, setVibePrompt] = useState('');
  const [isSteeringVibe, setIsSteeringVibe] = useState(false);
  const [extraWindow, setExtraWindow] = useState(0);

  // Pause expensive CSS blur/ambient canvas effects while the queue drawer is open
  useEffect(() => {
    setQueuePanelOpen(isQueueOpen);
    return () => setQueuePanelOpen(false);
  }, [isQueueOpen, setQueuePanelOpen]);

  useEffect(() => {
    setExtraWindow(0);
  }, [currentIndex]);

  useEffect(() => {
    if (isQueueOpen) ensureQueueWindow();
  }, [isQueueOpen, currentIndex, queue.length, queueWindowEnd, ensureQueueWindow]);

  const handleSubmitVibe = async (rawPrompt: string) => {
    const clean = rawPrompt.trim();
    if (!clean || isSteeringVibe) return;
    setIsSteeringVibe(true);
    try {
      const count = await steerDesktopRadioVibe(clean);
      setVibePrompt('');
      setShowVibeBar(false);
      if (count > 0) {
        toast.success(`Steered upcoming Radio (${count} tracks)`);
      }
    } finally {
      setIsSteeringVibe(false);
    }
  };

  const handleClearVibe = async () => {
    if (isSteeringVibe) return;
    setIsSteeringVibe(true);
    try {
      await steerDesktopRadioVibe(null);
      toast.success('Reset to seed Radio');
    } finally {
      setIsSteeringVibe(false);
    }
  };

  const drawerRef = useRef<HTMLDivElement>(null);
  const draggedIdxRef = useRef<number | null>(null);

  // Close on Escape key
  useEffect(() => {
    const handleKeyDown = (e: KeyboardEvent) => {
      if (e.key === 'Escape' && isQueueOpen) {
        setIsQueueOpen(false);
      }
    };
    window.addEventListener('keydown', handleKeyDown);
    return () => window.removeEventListener('keydown', handleKeyDown);
  }, [isQueueOpen, setIsQueueOpen]);

  // Clear selections when queue shrinks or changes
  useEffect(() => {
    setSelectedIndices(new Set());
  }, [queue.length]);

  // Segregate upcoming queue into User Queue and Autoplay within the bounded active window (WINDOW_AHEAD = 25)
  const allUpcoming = queue
    .map((track, idx) => ({ track, actualIndex: idx }))
    .slice(currentIndex + 1);
  const effectiveWindowEnd =
    queueWindowEnd < 0
      ? Math.min(queue.length - 1, currentIndex + WINDOW_AHEAD)
      : Math.min(queue.length - 1, queueWindowEnd);
  const baseVisibleAhead = Math.max(0, effectiveWindowEnd - currentIndex);
  const visibleAhead = Math.min(allUpcoming.length, baseVisibleAhead + extraWindow);
  const upcomingWithIndex = allUpcoming.slice(0, visibleAhead);
  const hiddenUpcomingCount = Math.max(0, allUpcoming.length - upcomingWithIndex.length);

  const userQueueItems = upcomingWithIndex.filter(({ track }) => !track.isAutoplay);
  const autoplayItems = upcomingWithIndex.filter(({ track }) => !!track.isAutoplay);
  const totalUserCount = allUpcoming.filter(({ track }) => !track.isAutoplay).length;
  const totalAutoplayCount = allUpcoming.filter(({ track }) => !!track.isAutoplay).length;
  const activeSolsticeMixTelemetry = useSolsticeStore((s) => s.activeSolsticeMixTelemetry);
  const solsticeQueueBridge = resolveSolsticeQueueMixBridge(
    activeSolsticeMixTelemetry,
    currentTrack,
    queue[currentIndex + 1] || null
  );

  // Batch Selection Handlers
  const toggleSelectIndex = (idx: number, e?: React.MouseEvent) => {
    if (e) e.stopPropagation();
    setSelectedIndices((prev) => {
      const next = new Set(prev);
      if (next.has(idx)) {
        next.delete(idx);
      } else {
        next.add(idx);
      }
      return next;
    });
  };

  const selectAllUserItems = () => {
    const all = new Set(userQueueItems.map((u) => u.actualIndex));
    setSelectedIndices(all);
  };

  const clearSelection = () => {
    setSelectedIndices(new Set());
  };

  const handleBatchRemove = () => {
    if (selectedIndices.size === 0) return;
    const sortedDesc = Array.from(selectedIndices).sort((a, b) => b - a);
    sortedDesc.forEach((idx) => {
      removeFromQueue(idx);
    });
    setSelectedIndices(new Set());
    toast.success(`Removed ${sortedDesc.length} tracks from queue`);
  };

  const handleBatchSavePlaylist = () => {
    if (selectedIndices.size === 0) return;
    const selectedTracks = Array.from(selectedIndices)
      .map((i) => queue[i])
      .filter(Boolean);
    openPlaylistModal(selectedTracks);
    setSelectedIndices(new Set());
  };

  // Drag and Drop handlers
  const handleDragStart = (idx: number, e: React.DragEvent) => {
    draggedIdxRef.current = idx;
    e.dataTransfer.effectAllowed = 'move';
    e.dataTransfer.setData('text/plain', String(idx));
  };

  const handleDragOver = (idx: number, e: React.DragEvent) => {
    e.preventDefault();
    e.dataTransfer.dropEffect = 'move';
    if (dragOverIdx !== idx) {
      setDragOverIdx(idx);
    }
  };

  const handleDrop = (targetIdx: number, e: React.DragEvent) => {
    e.preventDefault();
    setDragOverIdx(null);
    const sourceIdx = draggedIdxRef.current;
    if (sourceIdx !== null && sourceIdx !== targetIdx) {
      reorderQueue(sourceIdx, targetIdx);
      toast.success('Queue order updated');
    }
    draggedIdxRef.current = null;
  };

  // Save Session Handler
  const handleCreateSession = (e: React.FormEvent) => {
    e.preventDefault();
    if (queue.length === 0) {
      toast.error('Queue is currently empty');
      return;
    }
    const name = newSessionName.trim() || `Queue ${new Date().toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' })}`;
    const progress = getCurrentAudioTime();
    saveQueueSession(name, queue, currentIndex, progress);
    setNewSessionName('');
    setIsSavingSession(false);
    toast.success(`Saved snapshot "${name}"`);
  };

  const handleRestoreSession = (session: SavedQueueSession) => {
    if (!session.tracks || session.tracks.length === 0) return;
    setQueue(session.tracks, Math.min(session.currentIndex, session.tracks.length - 1), {
      type: 'custom',
      name: session.name,
    });
    toast.success(`Restored session "${session.name}"`);
    setActiveTab('queue');
  };

  const renderTrackItem = (track: Track, actualIndex: number, displayIndex?: number) => (
    <UpcomingQueueTrackRow
      key={`${getTrackId(track)}-${actualIndex}`}
      track={track}
      actualIndex={actualIndex}
      displayIndex={displayIndex}
      isSelected={selectedIndices.has(actualIndex)}
      isDragOver={dragOverIdx === actualIndex}
      canMoveUp={actualIndex > currentIndex + 1}
      canMoveDown={actualIndex < queue.length - 1}
      onSelectToggle={(e) => toggleSelectIndex(actualIndex, e)}
      onRowClick={() => {
        if (selectedIndices.size > 0) {
          toggleSelectIndex(actualIndex);
        } else {
          jumpToIndex(actualIndex);
        }
      }}
      onMoveUp={() => {
        if (actualIndex > currentIndex + 1) {
          reorderQueue(actualIndex, actualIndex - 1);
        }
      }}
      onMoveDown={() => {
        if (actualIndex < queue.length - 1) {
          reorderQueue(actualIndex, actualIndex + 1);
        }
      }}
      onPlayNext={() => playNext(track)}
      onRemove={() => removeFromQueue(actualIndex)}
      onDragStart={(e) => handleDragStart(actualIndex, e)}
      onDragOver={(e) => handleDragOver(actualIndex, e)}
      onDrop={(e) => handleDrop(actualIndex, e)}
      onDragEnd={() => setDragOverIdx(null)}
    />
  );

  return (
    <AnimatePresence>
      {isQueueOpen && (
        <>
          {/* Backdrop overlay */}
          <motion.div
            key="queue-backdrop"
            initial={{ opacity: 0 }}
            animate={{ opacity: 1 }}
            exit={{ opacity: 0 }}
            transition={{ duration: 0.18 }}
            className="fixed inset-0 bg-black/55 backdrop-blur-sm z-40"
            onClick={() => setIsQueueOpen(false)}
          />

          {/* Spring-Damped Drawer Container */}
          <motion.aside
            key="queue-panel"
            ref={drawerRef}
            aria-label="Playback Queue"
            initial={{ x: '100%', opacity: 0.6 }}
            animate={{ x: 0, opacity: 1 }}
            exit={{ x: '100%', opacity: 0.6 }}
            transition={{ type: 'spring', stiffness: 440, damping: 36, mass: 0.75 }}
            className="melo-queue-panel fixed inset-y-0 right-0 z-50 w-full sm:w-[450px] liquid-glass-panel border-l border-white/10 shadow-[0_0_50px_rgba(0,0,0,0.85)] flex flex-col select-none transform-gpu will-change-transform"
            style={{
              WebkitBackdropFilter: 'blur(28px) saturate(135%)',
              backdropFilter: 'blur(28px) saturate(135%)',
            }}
          >
            {/* Header with Dual Tabs */}
            <div className="p-4 border-b border-white/10 space-y-3">
              <div className="flex items-center justify-between">
                <div className="flex items-center gap-1.5 p-1 rounded-xl bg-black/40 border border-white/10">
                  <button
                    onClick={() => setActiveTab('queue')}
                    className={`px-3 py-1 rounded-lg text-xs font-bold transition-colors cursor-pointer flex items-center gap-1.5 ${
                      activeTab === 'queue'
                        ? 'bg-primary text-zinc-950 shadow-sm'
                        : 'text-zinc-400 hover:text-white'
                    }`}
                  >
                    <ListMusic className="w-3.5 h-3.5" />
                    <span>Queue ({queue.length})</span>
                  </button>
                  <button
                    onClick={() => setActiveTab('sessions')}
                    className={`px-3 py-1 rounded-lg text-xs font-bold transition-colors cursor-pointer flex items-center gap-1.5 ${
                      activeTab === 'sessions'
                        ? 'bg-primary text-zinc-950 shadow-sm'
                        : 'text-zinc-400 hover:text-white'
                    }`}
                  >
                    <Bookmark className="w-3.5 h-3.5" />
                    <span>Sessions ({savedSessions.length})</span>
                  </button>
                </div>

                <div className="flex items-center gap-1">
                  {/* Shuffle Button */}
                  <button
                    onClick={toggleShuffle}
                    className={`p-2 rounded-lg transition-all duration-200 hover:scale-105 active:scale-95 cursor-pointer ${
                      isShuffle
                        ? 'text-white bg-white/15 ring-1 ring-white/25'
                        : 'text-muted-foreground hover:text-white hover:bg-white/5'
                    }`}
                    title={isShuffle ? 'Shuffle is ON' : 'Shuffle is OFF'}
                  >
                    <Shuffle className="w-4 h-4" />
                  </button>

                  {/* Autoplay Button */}
                  <button
                    onClick={toggleAutoplay}
                    className={`flex items-center gap-1 px-2.5 py-1.5 rounded-lg text-xs font-semibold transition-all duration-200 hover:scale-105 active:scale-95 cursor-pointer ${
                      isAutoplayEnabled
                        ? 'text-cyan-400 bg-cyan-500/15 ring-1 ring-cyan-500/30'
                        : 'text-muted-foreground hover:text-white hover:bg-white/5'
                    }`}
                    title={isAutoplayEnabled ? 'Infinite Autoplay is ON' : 'Infinite Autoplay is OFF'}
                  >
                    <InfinityIcon className="w-4 h-4" />
                  </button>

                  {/* Clear Queue Button */}
                  {(userQueueItems.length > 0 || autoplayItems.length > 0) && (
                    <button
                      onClick={clearQueue}
                      className="p-2 rounded-lg text-muted-foreground hover:text-rose-400 hover:bg-rose-500/10 transition-colors cursor-pointer"
                      title="Clear upcoming queue"
                    >
                      <Trash2 className="w-4 h-4" />
                    </button>
                  )}

                  {/* Close Button */}
                  <button
                    onClick={() => setIsQueueOpen(false)}
                    className="p-2 rounded-lg text-muted-foreground hover:text-white hover:bg-white/10 transition-colors ml-1 cursor-pointer"
                    title="Close Queue (Esc)"
                  >
                    <X className="w-5 h-5" />
                  </button>
                </div>
              </div>

              {/* Radio Mode Header Indicator + Natural-Language Vibe Steering (Auto-hidden in Wavelength Rooms) */}
              {!isJamInRoom && activeTab === 'queue' && currentTrack && (
                <div className="space-y-2">
                  {queueSource?.type === 'radio' && (
                    <div className="flex items-center justify-between px-3 py-2 rounded-xl bg-cyan-500/10 border border-cyan-500/25 text-xs">
                      <div className="flex items-center gap-2 min-w-0">
                        <Radio className="w-3.5 h-3.5 text-cyan-400 shrink-0" />
                        <span className="font-semibold text-cyan-200 truncate">
                          Radio · {queueSource.name || 'Mix Active'}
                        </span>
                      </div>
                      <span className="text-[10px] font-medium text-cyan-300/80 shrink-0">
                        Cohort Locked
                      </span>
                    </div>
                  )}

                  <div className="flex items-center gap-2 flex-wrap">
                    <button
                      type="button"
                      onClick={() => setShowVibeBar((v) => !v)}
                      className="flex items-center gap-1.5 px-2.5 py-1 rounded-full bg-white/[0.08] hover:bg-white/[0.14] border border-white/15 text-[11px] font-semibold text-white transition-colors cursor-pointer"
                    >
                      <Sparkles className="w-3 h-3 text-cyan-300" />
                      <span>{showVibeBar ? 'Hide Vibe' : 'Steer Vibe'}</span>
                    </button>

                    {vibeDirective && (
                      <span className="inline-flex items-center gap-1.5 px-2.5 py-1 rounded-full bg-cyan-500/15 border border-cyan-400/35 text-[11px] font-semibold text-cyan-200 max-w-full">
                        <span className="truncate">✦ {formatVibeSteeringPill(vibeDirective)}</span>
                        <button
                          type="button"
                          onClick={handleClearVibe}
                          disabled={isSteeringVibe}
                          className="hover:text-white cursor-pointer shrink-0"
                          title="Reset Vibe Steering"
                        >
                          <X className="w-3 h-3" />
                        </button>
                      </span>
                    )}
                  </div>

                  {showVibeBar && (
                    <div className="space-y-2 pt-0.5">
                      <form
                        onSubmit={(e) => {
                          e.preventDefault();
                          void handleSubmitVibe(vibePrompt);
                        }}
                        className="flex items-center gap-1.5 px-2.5 py-1.5 rounded-xl bg-black/50 border border-white/15"
                      >
                        <input
                          type="text"
                          autoFocus
                          disabled={isSteeringVibe}
                          value={vibePrompt}
                          onChange={(e) => setVibePrompt(e.target.value)}
                          placeholder="e.g. keep it Punjabi but slower & acoustic"
                          className="flex-1 bg-transparent text-xs text-white placeholder-zinc-500 focus:outline-none"
                        />
                        <button
                          type="submit"
                          disabled={isSteeringVibe || !vibePrompt.trim()}
                          className="p-1.5 rounded-lg bg-white/15 hover:bg-white/25 text-white disabled:opacity-40 transition-colors cursor-pointer"
                          title="Apply Vibe Steering"
                        >
                          <ArrowUp className="w-3.5 h-3.5" />
                        </button>
                      </form>
                      <div className="flex flex-wrap gap-1.5">
                        {VIBE_STEERING_QUICK_SUGGESTIONS.map((chip) => (
                          <button
                            key={chip}
                            type="button"
                            disabled={isSteeringVibe}
                            onClick={() => void handleSubmitVibe(chip)}
                            className="px-2.5 py-1 rounded-full bg-white/[0.07] hover:bg-white/[0.14] border border-white/10 text-[11px] font-medium text-zinc-200 transition-colors cursor-pointer"
                          >
                            {chip}
                          </button>
                        ))}
                      </div>
                    </div>
                  )}
                </div>
              )}

              {/* Batch Action Bar (Appears when tracks are multi-selected) */}
              {selectedIndices.size > 0 && activeTab === 'queue' && (
                <div className="flex items-center justify-between p-2 rounded-xl bg-primary/10 border border-primary/25 text-xs">
                  <div className="flex items-center gap-2">
                    <span className="font-bold text-primary">
                      {selectedIndices.size} selected
                    </span>
                    <button
                      onClick={selectAllUserItems}
                      className="text-[11px] text-zinc-300 hover:text-white underline cursor-pointer"
                    >
                      Select All ({userQueueItems.length})
                    </button>
                  </div>
                  <div className="flex items-center gap-1.5">
                    <button
                      onClick={handleBatchSavePlaylist}
                      className="px-2.5 py-1 rounded-lg bg-white/10 hover:bg-white/20 text-white font-medium cursor-pointer"
                      title="Save selection as a playlist"
                    >
                      Save Playlist
                    </button>
                    <button
                      onClick={handleBatchRemove}
                      className="px-2.5 py-1 rounded-lg bg-rose-500/20 hover:bg-rose-500/30 text-rose-300 font-medium cursor-pointer"
                      title="Remove selection from queue"
                    >
                      Remove
                    </button>
                    <button
                      onClick={clearSelection}
                      className="p-1 rounded-lg text-zinc-400 hover:text-white cursor-pointer"
                      title="Cancel selection"
                    >
                      <X className="w-3.5 h-3.5" />
                    </button>
                  </div>
                </div>
              )}
            </div>

            {/* Content Area */}
            {activeTab === 'queue' ? (
              <div className="flex-1 overflow-y-auto p-5 space-y-6 scrollbar-thin scrollbar-thumb-white/10">
                {/* Save Current Session Quick Prompt */}
                <div className="flex items-center justify-between p-3 rounded-2xl bg-white/[0.03] border border-white/10">
                  <div className="min-w-0 pr-2">
                    <p className="text-xs font-bold text-white truncate">Session Snapshot</p>
                    <p className="text-[10px] text-zinc-400">Save current queue & progress</p>
                  </div>
                  {isSavingSession ? (
                    <form onSubmit={handleCreateSession} className="flex items-center gap-1.5">
                      <input
                        type="text"
                        autoFocus
                        value={newSessionName}
                        onChange={(e) => setNewSessionName(e.target.value)}
                        placeholder="Session name..."
                        className="px-2.5 py-1 rounded-lg bg-black/60 border border-white/20 text-xs text-white placeholder-zinc-500 focus:outline-none focus:border-primary w-32"
                      />
                      <button
                        type="submit"
                        className="p-1.5 rounded-lg bg-primary text-zinc-950 hover:brightness-110 cursor-pointer"
                        title="Save Snapshot"
                      >
                        <Save className="w-3.5 h-3.5" />
                      </button>
                      <button
                        type="button"
                        onClick={() => setIsSavingSession(false)}
                        className="p-1.5 rounded-lg bg-white/10 text-zinc-400 hover:text-white cursor-pointer"
                      >
                        <X className="w-3.5 h-3.5" />
                      </button>
                    </form>
                  ) : (
                    <button
                      onClick={() => setIsSavingSession(true)}
                      className="px-3 py-1.5 rounded-xl bg-white/10 hover:bg-white/15 border border-white/10 text-xs font-semibold text-white flex items-center gap-1.5 transition-colors cursor-pointer"
                    >
                      <Save className="w-3.5 h-3.5 text-primary" />
                      <span>Save Session</span>
                    </button>
                  )}
                </div>

                {/* SECTION 1: NOW PLAYING */}
                <div>
                  <div className="text-[11px] font-bold uppercase tracking-wider text-muted-foreground mb-3">
                    Now Playing
                  </div>
                  {currentTrack ? (
                    <div className="flex items-center gap-3.5 p-3 rounded-2xl bg-white/[0.07] border border-white/15 relative overflow-hidden group">
                      <div className="absolute left-0 top-0 bottom-0 w-1 bg-white" />

                      {getTrackArt(currentTrack) ? (
                        <img
                          src={getTrackArt(currentTrack)}
                          alt={currentTrack.title}
                          className="w-14 h-14 rounded-xl object-cover shadow-md flex-shrink-0"
                        />
                      ) : (
                        <div className="w-14 h-14 rounded-xl bg-white/10 flex items-center justify-center flex-shrink-0">
                          <Music2 className="w-6 h-6 text-white/30" />
                        </div>
                      )}

                      <div className="flex-1 min-w-0">
                        <h4 className="text-sm font-bold text-white truncate group-hover:text-primary transition-colors">
                          {currentTrack.title}
                        </h4>
                        <p className="text-xs text-zinc-400 truncate mt-0.5">{currentTrack.artist}</p>
                      </div>

                      <div className="flex items-center gap-2 pr-1">
                        <EqualizerBars isPlaying={isPlaying} size="sm" />
                      </div>
                    </div>
                  ) : (
                    <div className="p-4 rounded-xl bg-white/5 text-xs text-muted-foreground text-center">
                      No track currently playing
                    </div>
                  )}
                </div>

                {/* Solstice mix bridge pill — strictly between current track and next track */}
                {solsticeQueueBridge && (
                  <div className="flex items-center justify-center -my-2">
                    <span
                      data-testid="queue-solstice-mix-bridge"
                      title={solsticeQueueBridge.label}
                      className="inline-flex items-center gap-1.5 px-2.5 py-0.5 rounded-full bg-white/[0.06] border border-white/15 text-[10px] font-semibold uppercase tracking-wider text-zinc-200"
                    >
                      <span className="w-1 h-1 rounded-full bg-white/80" />
                      {solsticeQueueBridge.label}
                    </span>
                  </div>
                )}

                {/* WAVELENGTH COLLABORATIVE QUEUE (ACTIVE SESSION) */}
                {isJamInRoom && (
                  <div className="space-y-3">
                    <div className="flex items-center justify-between text-[11px] font-bold uppercase tracking-wider text-emerald-300">
                      <span className="flex items-center gap-1.5">
                        <Radio className="w-3.5 h-3.5" />
                        Wavelength Queue ({jamQueue.length})
                      </span>
                      {(isJamHost || isJamShared) && jamQueue.length > 0 && (
                        <span className="text-[10px] font-medium normal-case text-zinc-400">
                          Click track to play
                        </span>
                      )}
                    </div>

                    {jamQueue.length === 0 ? (
                      <div className="p-3 rounded-xl bg-white/[0.03] border border-white/5 text-xs text-zinc-400">
                        Wavelength Queue is empty. Use a track menu to add songs for everyone.
                      </div>
                    ) : (
                      <div className="space-y-1.5">
                        {jamQueue.map((item, idx) => (
                          <div
                            key={item.queueItemId}
                            onClick={() => {
                              if (isJamHost || isJamShared) {
                                listenTogetherRelay.playFromJamQueue(idx);
                              }
                            }}
                            className={`group flex items-center justify-between gap-2.5 p-2 rounded-xl bg-white/[0.04] border border-white/5 transition-colors ${
                              isJamHost || isJamShared
                                ? 'hover:bg-white/[0.08] hover:border-white/15 cursor-pointer'
                                : ''
                            }`}
                          >
                            <div className="flex items-center gap-2 min-w-0 flex-1">
                              {(isJamHost || isJamShared) && (
                                <Play className="w-3 h-3 text-zinc-400 group-hover:text-white shrink-0 fill-current" />
                              )}
                              <div className="min-w-0 flex-1">
                                <p className="text-xs font-semibold text-white truncate">{item.track.title}</p>
                                <p className="text-[11px] text-zinc-400 truncate">
                                  {item.track.artist} · Added by {item.addedByName}
                                </p>
                              </div>
                            </div>
                            {(isJamHost || isJamShared) && (
                              <div
                                className="flex items-center gap-1 shrink-0"
                                onClick={(e) => e.stopPropagation()}
                              >
                                <button
                                  type="button"
                                  disabled={idx === 0}
                                  onClick={() => listenTogetherRelay.reorderJamQueue(idx, idx - 1)}
                                  className="p-1 rounded text-zinc-400 hover:text-white hover:bg-white/10 disabled:opacity-30 cursor-pointer"
                                  title="Move Up"
                                >
                                  <ChevronUp className="w-3.5 h-3.5" />
                                </button>
                                <button
                                  type="button"
                                  disabled={idx === jamQueue.length - 1}
                                  onClick={() => listenTogetherRelay.reorderJamQueue(idx, idx + 1)}
                                  className="p-1 rounded text-zinc-400 hover:text-white hover:bg-white/10 disabled:opacity-30 cursor-pointer"
                                  title="Move Down"
                                >
                                  <ChevronDown className="w-3.5 h-3.5" />
                                </button>
                                <button
                                  type="button"
                                  onClick={() => listenTogetherRelay.removeFromJamQueue(item.queueItemId)}
                                  className="p-1 rounded text-zinc-400 hover:text-rose-400 hover:bg-rose-500/10 cursor-pointer"
                                  title="Remove"
                                >
                                  <Trash2 className="w-3.5 h-3.5" />
                                </button>
                              </div>
                            )}
                          </div>
                        ))}
                      </div>
                    )}

                    <div className="p-3 rounded-xl bg-white/[0.02] border border-white/5 text-[11px] text-zinc-400">
                      Personal queue is paused during Wavelength. Queuing any song adds it to the Wavelength Queue.
                    </div>
                  </div>
                )}

                {/* SECTION 2: UP NEXT (USER-ADDED QUEUE) */}
                {!isJamInRoom && userQueueItems.length > 0 && (
                  <div>
                    <div className="flex items-center justify-between text-[11px] font-bold uppercase tracking-wider text-muted-foreground mb-3">
                      <span>Up Next ({totalUserCount})</span>
                      {isShuffle && <span className="text-primary font-semibold">Shuffled</span>}
                    </div>

                    <div className="space-y-1.5">
                      {userQueueItems.map(({ track, actualIndex }, relIdx) =>
                        renderTrackItem(track, actualIndex, relIdx + 1)
                      )}
                    </div>
                  </div>
                )}

                {/* SECTION 3: AUTOPLAY (RECOMMENDED RADIO TRACKS) */}
                {!isJamInRoom && autoplayItems.length > 0 && (
                  <div>
                    <div className="flex items-center justify-between text-[11px] font-bold uppercase tracking-wider text-muted-foreground mb-3">
                      <div className="flex items-center gap-1.5 text-cyan-400">
                        <Radio className="w-3.5 h-3.5 animate-pulse" />
                        <span>Infinite DJ • Autoplay ({totalAutoplayCount})</span>
                      </div>
                      <span className="text-[10px] text-muted-foreground lowercase">similar to current</span>
                    </div>

                    <div className="space-y-1.5">
                      {autoplayItems.map(({ track, actualIndex }) =>
                        renderTrackItem(track, actualIndex)
                      )}
                    </div>
                  </div>
                )}

                {/* Bounded queue window: reveal more upcoming tracks on demand */}
                {!isJamInRoom && hiddenUpcomingCount > 0 && (
                  <button
                    type="button"
                    onClick={() => {
                      ensureQueueWindow();
                      setExtraWindow((v) => v + WINDOW_AHEAD);
                    }}
                    className="w-full py-2.5 rounded-xl bg-white/[0.04] hover:bg-white/[0.08] border border-white/10 text-[11px] font-semibold text-zinc-300 hover:text-white transition-colors cursor-pointer"
                  >
                    Show {Math.min(WINDOW_AHEAD, hiddenUpcomingCount)} more ({hiddenUpcomingCount} in queue)
                  </button>
                )}

                {/* EMPTY QUEUE STATE */}
                {!isJamInRoom && userQueueItems.length === 0 && autoplayItems.length === 0 && (
                  <div className="p-8 rounded-2xl bg-white/[0.03] border border-white/5 text-center flex flex-col items-center">
                    <InfinityIcon className="w-8 h-8 text-cyan-400/50 mb-2" />
                    <p className="text-xs font-medium text-white mb-1">Queue is running low</p>
                    <p className="text-[11px] text-muted-foreground max-w-xs">
                      {isAutoplayEnabled
                        ? 'Infinite Autoplay is active. Similar radio tracks will be automatically fetched for non-stop music!'
                        : 'Turn on Autoplay above to continuously fetch similar tracks.'}
                    </p>
                  </div>
                )}
              </div>
            ) : (
              /* TAB: SAVED QUEUE SESSIONS */
              <div className="flex-1 overflow-y-auto p-5 space-y-4 scrollbar-thin scrollbar-thumb-white/10">
                <div className="flex items-center justify-between">
                  <span className="text-xs font-bold text-white uppercase tracking-wider">
                    Past Snapshots ({savedSessions.length}/8)
                  </span>
                  <button
                    onClick={() => {
                      if (queue.length === 0) {
                        toast.error('Queue is empty');
                        return;
                      }
                      const name = `Session ${savedSessions.length + 1} (${new Date().toLocaleDateString()})`;
                      saveQueueSession(name, queue, currentIndex, getCurrentAudioTime());
                      toast.success(`Saved snapshot "${name}"`);
                    }}
                    className="text-xs font-bold text-primary hover:underline flex items-center gap-1 cursor-pointer"
                  >
                    <Plus className="w-3.5 h-3.5" />
                    <span>Snapshot Current</span>
                  </button>
                </div>

                {savedSessions.length > 0 ? (
                  <div className="space-y-3">
                    {savedSessions.map((session) => (
                      <div
                        key={session.id}
                        className="p-3.5 rounded-2xl bg-white/[0.04] border border-white/10 hover:border-white/20 transition-all flex items-center justify-between gap-3 group"
                      >
                        <div className="min-w-0 flex-1">
                          <h4 className="text-xs font-bold text-white truncate">{session.name}</h4>
                          <p className="text-[10px] text-zinc-400 mt-0.5 truncate">
                            {session.tracks.length} songs • Track #{session.currentIndex + 1} • {new Date(session.createdAt).toLocaleDateString()}
                          </p>
                        </div>

                        <div className="flex items-center gap-1.5 shrink-0">
                          <button
                            onClick={() => handleRestoreSession(session)}
                            className="px-3 py-1.5 rounded-xl bg-primary text-zinc-950 font-bold text-xs flex items-center gap-1.5 hover:brightness-110 active:scale-95 transition-all cursor-pointer shadow-sm"
                            title="Restore this queue snapshot"
                          >
                            <RotateCcw className="w-3.5 h-3.5" />
                            <span>Restore</span>
                          </button>
                          <button
                            onClick={() => {
                              deleteQueueSession(session.id);
                              toast.info('Deleted session snapshot');
                            }}
                            className="p-1.5 rounded-lg text-zinc-500 hover:text-rose-400 hover:bg-rose-500/10 transition-colors cursor-pointer"
                            title="Delete snapshot"
                          >
                            <Trash2 className="w-3.5 h-3.5" />
                          </button>
                        </div>
                      </div>
                    ))}
                  </div>
                ) : (
                  <div className="p-12 rounded-2xl bg-white/[0.02] border border-dashed border-white/10 text-center flex flex-col items-center">
                    <Bookmark className="w-8 h-8 text-zinc-600 mb-2" />
                    <p className="text-xs font-bold text-white mb-1">No saved sessions yet</p>
                    <p className="text-[11px] text-zinc-400 max-w-xs">
                      Snapshot your active listening queue with 1 click to resume it anytime later!
                    </p>
                  </div>
                )}
              </div>
            )}
          </motion.aside>
        </>
      )}
    </AnimatePresence>
  );
};

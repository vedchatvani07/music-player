import React, {
  useEffect,
  useMemo,
  useRef,
  useState,
  Component,
  ErrorInfo,
  ReactNode,
} from 'react';
import {
  Sparkles,
  Tv,
  Plus,
  Minus,
  Music2,
} from 'lucide-react';
import { LyricsPayload } from '../types/lyrics';
import { LyricTimeline, PlaybackSnapshot } from './types';
import { parseTimelineFromLrc, getPlaybackSnapshot } from './wordTimeline';
import { getLyricStyle } from './styles';
import { LyricsMeshBackdrop } from './LyricsMeshBackdrop';
import { LyricStylePicker } from './LyricStylePicker';
import { AuroCinemaPage } from './AuroCinemaPage';
import { useLyricsStyleStore } from './useLyricsStyleStore';
import { getCurrentAudioTime } from '../hooks/useAudioPlayer';

// React ErrorBoundary to prevent any style rendering exception from breaking UI
interface ErrorBoundaryProps {
  fallback: ReactNode;
  children: ReactNode;
}
interface ErrorBoundaryState {
  hasError: boolean;
}

class LyricsErrorBoundary extends Component<ErrorBoundaryProps, ErrorBoundaryState> {
  constructor(props: ErrorBoundaryProps) {
    super(props);
    this.state = { hasError: false };
  }

  static getDerivedStateFromError(): ErrorBoundaryState {
    return { hasError: true };
  }

  componentDidCatch(error: Error, errorInfo: ErrorInfo) {
    console.warn('[LyricsErrorBoundary] Caught error in lyric style renderer:', error, errorInfo);
  }

  render() {
    if (this.state.hasError) {
      return this.props.fallback;
    }
    return this.props.children;
  }
}

export interface AnimatedLyricsStageProps {
  lyricsData?: LyricsPayload | any;
  timeline?: LyricTimeline;
  currentTrack?: {
    id?: string;
    title?: string;
    artist?: string;
    albumArt?: string;
    duration?: number;
  } | null;
  isPlaying?: boolean;
  onSeek?: (seconds: number) => void;
  className?: string;
  enableHeaderControls?: boolean;
  isLoading?: boolean;
}

export const AnimatedLyricsStage: React.FC<AnimatedLyricsStageProps> = ({
  lyricsData,
  timeline: propTimeline,
  currentTrack,
  isPlaying = false,
  onSeek,
  className,
  enableHeaderControls = true,
  isLoading = false,
}) => {
  const [isPickerOpen, setIsPickerOpen] = useState(false);

  const {
    selectionMode,
    viewMode,
    setViewMode,
    timingOffsets,
    nudgeTimingOffset,
    resetTimingOffset,
    setCinemaFullscreen,
    resolveStyleForTrack,
  } = useLyricsStyleStore();

  const trackId = currentTrack?.id || currentTrack?.title || 'default';
  const timingOffset = timingOffsets[trackId] || 0;

  // Universal timeline parser: normalizes raw lyrics data, objects, LRC strings, and arrays
  const timeline: LyricTimeline = useMemo(() => {
    if (propTimeline) return propTimeline;
    if (lyricsData) {
      return parseTimelineFromLrc(lyricsData);
    }
    return {
      mode: 'unsynced',
      lines: [],
      plainLines: [],
    };
  }, [propTimeline, lyricsData]);

  // Current style configuration
  const currentStyleId = resolveStyleForTrack(currentTrack?.id);
  const styleDef = useMemo(() => getLyricStyle(currentStyleId), [currentStyleId]);
  const StyleComponent = styleDef.component;

  // High-frequency playback snapshot tracking
  const [snapshot, setSnapshot] = useState<PlaybackSnapshot>(() =>
    getPlaybackSnapshot(timeline, getCurrentAudioTime(), timingOffset)
  );

  const currentTimeRef = useRef<number>(0);
  const classicContainerRef = useRef<HTMLDivElement | null>(null);
  const lineRefs = useRef<(HTMLDivElement | null)[]>([]);
  const lastScrolledLineRef = useRef<number>(-2);

  // RAF snapshot update loop (60fps during play)
  useEffect(() => {
    let animId: number;
    let lastUpdate = 0;

    const tick = (now: number) => {
      if (now - lastUpdate >= 16) {
        lastUpdate = now;
        const audioTime = getCurrentAudioTime();
        currentTimeRef.current = audioTime;
        const snap = getPlaybackSnapshot(timeline, audioTime, timingOffset);
        setSnapshot(snap);
      }
      if (isPlaying) {
        animId = requestAnimationFrame(tick);
      }
    };

    const initialTime = getCurrentAudioTime();
    currentTimeRef.current = initialTime;
    setSnapshot(getPlaybackSnapshot(timeline, initialTime, timingOffset));

    if (isPlaying) {
      animId = requestAnimationFrame(tick);
    }

    return () => {
      if (animId) cancelAnimationFrame(animId);
    };
  }, [isPlaying, timeline, timingOffset]);

  // Smooth scroll for Classic View
  useEffect(() => {
    if (viewMode !== 'classic') return;
    const targetIdx = snapshot.activeLineIndex;
    if (targetIdx >= 0 && targetIdx !== lastScrolledLineRef.current) {
      lastScrolledLineRef.current = targetIdx;
      lineRefs.current[targetIdx]?.scrollIntoView({
        behavior: 'smooth',
        block: 'center',
      });
    }
  }, [viewMode, snapshot.activeLineIndex]);

  const hasLyrics = timeline.lines.length > 0 || timeline.plainLines.length > 0;

  // Classic scrollable lyrics render function (default in normal side-box)
  const renderClassicView = () => {
    const linesToRender =
      timeline.lines.length > 0
        ? timeline.lines
        : timeline.plainLines.map((text, idx) => ({
            id: `plain-${idx}`,
            text,
            startMs: idx * 4000,
            endMs: (idx + 1) * 4000,
            words: [],
            clusters: [],
          }));

    if (linesToRender.length === 0) {
      return (
        <div className="flex-1 min-h-0 w-full flex flex-col items-center justify-center p-8 text-center select-none">
          {isLoading ? (
            <div className="flex flex-col items-center gap-3">
              <Music2 className="w-8 h-8 text-white/60 animate-pulse" />
              <p className="text-white/80 font-medium text-sm">Finding synchronized lyrics...</p>
            </div>
          ) : (
            <div className="flex flex-col items-center gap-3">
              <div className="w-14 h-14 rounded-2xl bg-white/5 border border-white/10 flex items-center justify-center text-white/40">
                <Music2 className="w-7 h-7" />
              </div>
              <p className="text-white/80 font-medium text-base">No lyrics available for this song</p>
              <p className="text-white/40 text-xs max-w-sm">
                Enjoy the music or try selecting another song to view synchronized lyrics.
              </p>
            </div>
          )}
        </div>
      );
    }

    return (
      <div
        ref={classicContainerRef}
        className="flex-1 min-h-0 w-full overflow-y-auto px-5 py-6 flex flex-col items-center gap-4 scroll-smooth select-none scrollbar-thin scrollbar-thumb-white/10"
      >
        {snapshot.isInstrumental && snapshot.activeLineIndex === -1 && (
          <div className="py-2 px-4 rounded-full bg-white/[0.05] border border-white/10 text-white/60 text-xs font-medium tracking-wide flex items-center gap-2 animate-pulse my-2">
            <Music2 className="w-3.5 h-3.5 text-white/60" />
            <span>Instrumental Intro</span>
          </div>
        )}

        {linesToRender.map((line, idx) => {
          const isActive = idx === snapshot.activeLineIndex;
          const isPast = idx < snapshot.activeLineIndex;

          return (
            <div
              key={line.id || idx}
              ref={(el) => {
                lineRefs.current[idx] = el;
              }}
              onClick={() => onSeek && onSeek(line.startMs / 1000)}
              className={`w-full max-w-xl text-center cursor-pointer transition-all duration-300 py-2 px-4 rounded-xl ${
                isActive
                  ? 'text-white text-xl md:text-2xl font-bold bg-white/[0.08] border border-white/10 shadow-lg scale-[1.02]'
                  : isPast
                  ? 'text-white/45 text-base md:text-lg font-medium hover:text-white/70'
                  : 'text-white/30 text-base md:text-lg font-medium hover:text-white/60'
              }`}
            >
              {line.text}
            </div>
          );
        })}
      </div>
    );
  };

  return (
    <div
      className={`relative w-full h-full flex-1 min-h-0 overflow-hidden select-none flex flex-col rounded-2xl ${
        className || ''
      }`}
    >
      {/* 1. Backdrop: Living Album Mesh strictly as an isolated absolute backdrop */}
      <div className="absolute inset-0 z-0 pointer-events-none overflow-hidden">
        <LyricsMeshBackdrop
          coverUrl={currentTrack?.albumArt}
          className="w-full h-full"
        />
      </div>

      {/* 2. Clean Top Control Bar: Strictly FIRST child at the TOP of the LYRICS box */}
      {enableHeaderControls && (
        <div className="shrink-0 relative z-20 border-b border-white/10 px-3 py-2 flex items-center justify-between gap-2 bg-[#090A0E]/80 backdrop-blur-md">
          {/* Left: Classic | Animated segmented toggle + Style pill */}
          <div className="flex items-center gap-2">
            <div className="flex items-center p-0.5 rounded-full bg-white/[0.06] border border-white/10 text-xs">
              <button
                onClick={() => setViewMode('classic')}
                className={`px-2.5 py-1 rounded-full text-xs font-semibold transition-all cursor-pointer ${
                  viewMode === 'classic'
                    ? 'bg-white text-[#090A0E] shadow-sm'
                    : 'text-white/70 hover:text-white'
                }`}
              >
                Classic
              </button>
              <button
                onClick={() => setViewMode('animated')}
                className={`px-2.5 py-1 rounded-full text-xs font-semibold transition-all cursor-pointer ${
                  viewMode === 'animated'
                    ? 'bg-white text-[#090A0E] shadow-sm'
                    : 'text-white/70 hover:text-white'
                }`}
              >
                Animated
              </button>
            </div>

            {/* Style Selector Pill (opens full-window Portal LyricStylePicker) */}
            <button
              onClick={() => setIsPickerOpen(true)}
              className="flex items-center gap-1.5 px-3 py-1 rounded-full bg-white/[0.06] hover:bg-white/[0.12] text-white/90 border border-white/10 text-xs font-medium shadow-sm transition-all hover:scale-105 active:scale-95 cursor-pointer"
              title="Pick Lyric Animation Style"
            >
              <Sparkles className="w-3 h-3 text-white/70" />
              <span className="max-w-[80px] sm:max-w-[110px] truncate">
                {selectionMode === 'auto' ? `Auto: ${styleDef.name}` : styleDef.name}
              </span>
            </button>
          </div>

          {/* Right: Timing Nudge + Monochrome AURØ Cinema Mode Button */}
          <div className="flex items-center gap-2">
            {hasLyrics && (
              <div className="flex items-center rounded-full bg-white/[0.06] border border-white/10 p-0.5 text-xs text-white">
                <button
                  onClick={() => nudgeTimingOffset(trackId, -0.1)}
                  className="px-1.5 py-0.5 hover:bg-white/15 rounded-full text-white/70 hover:text-white transition-colors cursor-pointer"
                  title="Earlier (-0.1s)"
                >
                  <Minus className="w-3 h-3" />
                </button>
                <button
                  onClick={() => resetTimingOffset(trackId)}
                  className="px-1.5 py-0.5 font-mono text-[11px] text-white/90 hover:text-white cursor-pointer"
                  title="Click to reset timing offset to 0.0s"
                >
                  {timingOffset > 0 ? `+${timingOffset.toFixed(1)}s` : `${timingOffset.toFixed(1)}s`}
                </button>
                <button
                  onClick={() => nudgeTimingOffset(trackId, 0.1)}
                  className="px-1.5 py-0.5 hover:bg-white/15 rounded-full text-white/70 hover:text-white transition-colors cursor-pointer"
                  title="Later (+0.1s)"
                >
                  <Plus className="w-3 h-3" />
                </button>
              </div>
            )}

            {/* Monochrome Cinema Mode Button (Zero AI Slop Gradient) */}
            <button
              onClick={() => setCinemaFullscreen(true)}
              className="flex items-center gap-1.5 px-3 py-1 rounded-full text-xs font-semibold backdrop-blur-md border border-white/15 bg-white/[0.08] hover:bg-white/[0.15] text-white shadow-sm hover:scale-105 active:scale-95 transition-all cursor-pointer"
              title="Launch AURØ Cinema Fullscreen"
            >
              <Tv className="w-3.5 h-3.5 text-white/90" />
              <span>Cinema</span>
            </button>
          </div>
        </div>
      )}

      {/* 3. Main Stage Content: Fills 100% of remaining vertical height */}
      <div className="relative z-10 flex-1 min-h-0 w-full overflow-hidden flex flex-col">
        {isLoading && !hasLyrics ? (
          <div className="flex-1 w-full flex flex-col items-center justify-center gap-3 text-center p-8 select-none">
            <Music2 className="w-8 h-8 text-white/60 animate-pulse" />
            <p className="text-white/80 font-medium text-sm">Finding synchronized lyrics...</p>
          </div>
        ) : !hasLyrics ? (
          <div className="flex-1 w-full flex flex-col items-center justify-center gap-3 text-center p-8 select-none">
            <div className="w-14 h-14 rounded-2xl bg-white/5 border border-white/10 flex items-center justify-center text-white/40">
              <Music2 className="w-7 h-7" />
            </div>
            <p className="text-white/80 font-medium text-base">No lyrics available for this song</p>
            <p className="text-white/40 text-xs max-w-sm">
              Enjoy the music or try selecting another song to view synchronized lyrics.
            </p>
          </div>
        ) : viewMode === 'classic' || timeline.mode === 'unsynced' ? (
          renderClassicView()
        ) : (
          <LyricsErrorBoundary fallback={renderClassicView()}>
            <div className="w-full h-full flex items-center justify-center p-4">
              <StyleComponent
                timeline={timeline}
                currentTimeRef={currentTimeRef}
                activeSnapshot={snapshot}
                onSeek={onSeek}
                showIcons={styleDef.showIcons}
              />
            </div>
          </LyricsErrorBoundary>
        )}
      </div>

      {/* 4. Full-Window Portal LyricStylePicker */}
      <LyricStylePicker
        isOpen={isPickerOpen}
        onClose={() => setIsPickerOpen(false)}
        currentTrackId={currentTrack?.id}
      />

      {/* 5. Dedicated Fullscreen AURØ Cinema Page Portal */}
      <AuroCinemaPage lyricsData={lyricsData} timeline={timeline} />
    </div>
  );
};

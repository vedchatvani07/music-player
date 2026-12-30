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
  Music2,
} from 'lucide-react';
import { LyricsPayload } from '../types/lyrics';
import { LyricTimeline, PlaybackSnapshot } from './types';
import { parseTimelineFromLrc, getPlaybackSnapshot } from './wordTimeline';
import { computeInstrumentalGaps } from '../lib/ttmlKaraoke';
import { LYRICS_SOURCE_LABELS } from '../lib/lyricsWaterfall';
import {
  KaraokeLineContent,
  BackingVocals,
  InstrumentalGapDots,
  karaokeAlignClasses,
} from './KaraokeLineContent';
import { getLyricStyle, getSpiderManEra } from './styles';
import { LyricStylePicker } from './LyricStylePicker';
import { useLyricsStyleStore } from './useLyricsStyleStore';
import { getCurrentAudioTime } from '../hooks/useAudioPlayer';

// React ErrorBoundary to prevent any style rendering exception from breaking UI
interface ErrorBoundaryProps {
  fallback: ReactNode;
  children: ReactNode;
  resetKey?: string;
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

  componentDidUpdate(prevProps: ErrorBoundaryProps) {
    if (this.state.hasError && prevProps.resetKey !== this.props.resetKey) {
      this.setState({ hasError: false });
    }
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
  const currentStyleId = resolveStyleForTrack(currentTrack?.id, {
    title: currentTrack?.title,
    artist: currentTrack?.artist,
    album: (currentTrack as any)?.album,
  });
  const styleDef = useMemo(() => getLyricStyle(currentStyleId), [currentStyleId]);
  const StyleComponent = styleDef.component;
  const spiderManEra = useMemo(
    () => getSpiderManEra(currentTrack?.title, currentTrack?.artist, (currentTrack as any)?.album),
    [currentTrack?.title, currentTrack?.artist, (currentTrack as any)?.album]
  );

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
            bg: [] as string[],
            align: 'center' as const,
          }));

    const instrumentalGaps = computeInstrumentalGaps(
      linesToRender.map((l) => ({ startMs: l.startMs, endMs: l.endMs }))
    );
    const gapAfter = new Map<number, (typeof instrumentalGaps)[number]>();
    instrumentalGaps.forEach((gap) => gapAfter.set(gap.afterLineIndex, gap));
    const audioMs = Math.round(currentTimeRef.current * 1000) + Math.round(timingOffset * 1000);
    const activeGap = instrumentalGaps.find((g) => audioMs >= g.startMs && audioMs < g.endMs) || null;
    const activeGapProgress = activeGap
      ? Math.max(0, Math.min(1, (audioMs - activeGap.startMs) / Math.max(1, activeGap.durationMs)))
      : null;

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
        className="flex-1 min-h-0 w-full overflow-y-auto px-6 sm:px-10 py-10 flex flex-col items-center gap-6 scroll-smooth select-none scrollbar-thin scrollbar-thumb-white/10"
        style={{
          maskImage: 'linear-gradient(to bottom, transparent 0%, black 12%, black 88%, transparent 100%)',
          WebkitMaskImage: 'linear-gradient(to bottom, transparent 0%, black 12%, black 88%, transparent 100%)',
        }}
      >
        {gapAfter.has(-1) && (
          <div className="w-full max-w-xl self-center">
            <InstrumentalGapDots
              compact
              active={activeGap?.afterLineIndex === -1}
              progress={activeGap?.afterLineIndex === -1 ? activeGapProgress : null}
            />
          </div>
        )}

        {linesToRender.map((line, idx) => {
          const isActive = idx === snapshot.activeLineIndex;
          const effectiveCenterIdx = snapshot.activeLineIndex >= 0 ? snapshot.activeLineIndex : 0;
          const distance = Math.abs(idx - effectiveCenterIdx);
          const isPast = idx < effectiveCenterIdx;
          const align = karaokeAlignClasses(line.align);
          const gap = gapAfter.get(idx);
          const gapActive = Boolean(gap && activeGap && activeGap.afterLineIndex === idx);

          let blurClass = '';
          if (!isActive) {
            if (distance === 1) blurClass = 'blur-[0.8px]';
            else if (distance >= 2) blurClass = 'blur-[2px]';
          }

          return (
            <React.Fragment key={line.id || idx}>
              <div
                ref={(el) => {
                  lineRefs.current[idx] = el;
                }}
                onClick={() => onSeek && onSeek(line.startMs / 1000)}
                className={`w-full max-w-xl ${align.self} ${align.text} cursor-pointer transition-[transform,opacity,filter] duration-500 ease-out transform-gpu py-1.5 px-4 font-bold tracking-tight text-2xl sm:text-3xl ${
                  isActive
                    ? 'scale-[1.04] -translate-y-0.5 opacity-100 text-white drop-shadow-[0_4px_20px_rgba(255,255,255,0.22)]'
                    : isPast
                    ? `scale-[0.97] translate-y-1 opacity-30 hover:opacity-65 text-zinc-500 ${blurClass}`
                    : `scale-[0.96] translate-y-1.5 opacity-25 hover:opacity-65 text-zinc-500 ${blurClass}`
                }`}
              >
                <KaraokeLineContent line={line} isActive={isActive} currentMs={audioMs} />
                {line.bg && line.bg.length > 0 && (
                  <BackingVocals
                    lines={line.bg}
                    align={line.align}
                    className={`mt-0.5 ${isActive ? '' : 'opacity-70'}`}
                  />
                )}
              </div>
              {gap && (
                <div className={`w-full max-w-xl ${align.self}`}>
                  <InstrumentalGapDots
                    compact
                    active={gapActive}
                    progress={gapActive ? activeGapProgress : null}
                  />
                </div>
              )}
            </React.Fragment>
          );
        })}
      </div>
    );
  };

  return (
    <div
      className={`relative w-full h-full flex-1 min-h-0 overflow-hidden select-none flex flex-col bg-transparent ${
        className || ''
      }`}
    >
      {/* 1. Clean Top Control Bar over Transparent Smoked Glass Container */}
      {enableHeaderControls && (
        <div className="shrink-0 relative z-20 border-b border-white/[0.08] px-3 py-2 flex items-center justify-between gap-2 bg-transparent">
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

          {/* Right: Monochrome AURØ Cinema Mode Button */}
          <div className="flex items-center gap-2">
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
          <LyricsErrorBoundary
            resetKey={`${currentTrack?.id || ''}:${currentStyleId}`}
            fallback={renderClassicView()}
          >
            <div
              className="w-full h-full flex items-center justify-center p-4 bg-transparent"
              style={{
                maskImage: 'linear-gradient(to bottom, transparent 0%, black 12%, black 88%, transparent 100%)',
                WebkitMaskImage: 'linear-gradient(to bottom, transparent 0%, black 12%, black 88%, transparent 100%)',
              }}
            >
              <StyleComponent
                timeline={timeline}
                currentTimeRef={currentTimeRef}
                activeSnapshot={snapshot}
                onSeek={onSeek}
                showIcons={styleDef.showIcons}
                trackTitle={currentTrack?.title}
                trackArtist={currentTrack?.artist}
                trackAlbum={(currentTrack as any)?.album}
                spiderManEra={spiderManEra}
              />
            </div>
          </LyricsErrorBoundary>
        )}
      </div>

      {/* Subtle attribution + +/-0.5s sync offset footer */}
      {(hasLyrics || (lyricsData as any)?.source) && (
        <div className="shrink-0 relative z-20 border-t border-white/[0.08] px-3 py-1.5 flex items-center justify-between gap-3 text-[11px] text-white/45">
          <span className="truncate">
            {(() => {
              const labels: Record<string, string> = LYRICS_SOURCE_LABELS as unknown as Record<string, string>;
              const src = (lyricsData as any)?.source as string | undefined;
              const submitter = (lyricsData as any)?.submitter as string | undefined;
              if (!src) return '';
              const label = labels[src] || src;
              return `Source: ${label}${submitter ? ` · ${submitter}` : ''}`;
            })()}
          </span>
          <div className="flex items-center gap-1 shrink-0">
            <button
              type="button"
              onClick={() => nudgeTimingOffset(trackId, -0.5)}
              disabled={timingOffset <= -3}
              title="Sync lyrics -0.5s"
              className="px-2 py-0.5 rounded-full bg-white/[0.06] hover:bg-white/[0.12] border border-white/10 text-white/60 hover:text-white disabled:opacity-30 text-[11px] cursor-pointer"
            >
              -0.5s
            </button>
            <span className="min-w-[46px] text-center tabular-nums text-white/50">
              {timingOffset > 0 ? '+' : ''}{timingOffset.toFixed(1)}s
            </span>
            <button
              type="button"
              onClick={() => nudgeTimingOffset(trackId, 0.5)}
              disabled={timingOffset >= 3}
              title="Sync lyrics +0.5s"
              className="px-2 py-0.5 rounded-full bg-white/[0.06] hover:bg-white/[0.12] border border-white/10 text-white/60 hover:text-white disabled:opacity-30 text-[11px] cursor-pointer"
            >
              +0.5s
            </button>
            {timingOffset !== 0 && (
              <button
                type="button"
                onClick={() => resetTimingOffset(trackId)}
                title="Reset sync offset"
                className="px-2 py-0.5 rounded-full bg-white/[0.06] hover:bg-white/[0.12] border border-white/10 text-white/60 hover:text-white text-[11px] cursor-pointer"
              >
                Reset
              </button>
            )}
          </div>
        </div>
      )}

      {/* 4. Full-Window Portal LyricStylePicker */}
      <LyricStylePicker
        isOpen={isPickerOpen}
        onClose={() => setIsPickerOpen(false)}
        currentTrackId={currentTrack?.id}
      />
    </div>
  );
};

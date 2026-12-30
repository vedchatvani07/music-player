'use client';

import React, { useEffect, useMemo, useRef, useState } from 'react';
import { Share2 } from 'lucide-react';
import { LyricsPayload } from '../../types/lyrics';
import { getCurrentAudioTime } from '../../hooks/useAudioPlayer';
import { usePlayerStore } from '../../store/usePlayerStore';
import { LyricQuoteModal } from './LyricQuoteModal';
import { parseTimelineFromLrc } from '../../lyrics/wordTimeline';
import { computeInstrumentalGaps } from '../../lib/ttmlKaraoke';
import {
  KaraokeLineContent,
  BackingVocals,
  InstrumentalGapDots,
  karaokeAlignClasses,
} from '../../lyrics/KaraokeLineContent';

interface LyricsViewProps {
  lyricsData: LyricsPayload;
  isPlaying?: boolean;
  onSeek?: (timestampInSeconds: number) => void;
}

export const LyricsView: React.FC<LyricsViewProps> = ({
  lyricsData,
  isPlaying = false,
  onSeek,
}) => {
  const { lyrics, isLineSynced } = lyricsData;
  const currentTrack = usePlayerStore((s) => s.currentTrack);
  const [quoteLineIdx, setQuoteLineIdx] = useState<number | null>(null);

  const timeline = useMemo(() => parseTimelineFromLrc(lyricsData), [lyricsData]);
  const timelineLines = timeline.lines;
  const isWordSynced = timeline.mode === 'word_synced' || Boolean(lyricsData.isWordSynced);

  // Throttled clock: 60fps ONLY if word-synced; otherwise ~11fps to save CPU.
  const [smoothTimeMs, setSmoothTimeMs] = useState<number>(() => Math.round(getCurrentAudioTime() * 1000));
  const lineRefs = useRef<(HTMLDivElement | null)[]>([]);
  const containerRef = useRef<HTMLDivElement>(null);
  const lastScrolledIdxRef = useRef<number>(-2);

  useEffect(() => {
    if (!isLineSynced) return;
    let animId: number;
    let lastStateUpdate = 0;
    const minIntervalMs = isWordSynced ? 16 : 90;

    const frame = (now: number) => {
      if (now - lastStateUpdate >= minIntervalMs) {
        lastStateUpdate = now;
        const realMs = Math.round(getCurrentAudioTime() * 1000);
        setSmoothTimeMs((prev) => (Math.abs(prev - realMs) > 40 ? realMs : prev));
      }
      if (isPlaying) {
        animId = requestAnimationFrame(frame);
      }
    };

    setSmoothTimeMs(Math.round(getCurrentAudioTime() * 1000));
    if (isPlaying) {
      animId = requestAnimationFrame(frame);
    }
    return () => cancelAnimationFrame(animId);
  }, [isPlaying, isLineSynced, isWordSynced]);

  // Derived active line index
  const activeLineIdx = useMemo(() => {
    if (!isLineSynced || timelineLines.length === 0) return -1;
    for (let i = 0; i < timelineLines.length; i++) {
      if (smoothTimeMs >= timelineLines[i].startMs && smoothTimeMs < timelineLines[i].endMs) {
        return i;
      }
    }
    return -1;
  }, [smoothTimeMs, timelineLines, isLineSynced]);

  const instrumentalGaps = useMemo(
    () =>
      computeInstrumentalGaps(
        timelineLines.map((l) => ({ startMs: l.startMs, endMs: l.endMs }))
      ),
    [timelineLines]
  );
  const gapAfter = useMemo(() => {
    const map = new Map<number, (typeof instrumentalGaps)[number]>();
    instrumentalGaps.forEach((gap) => map.set(gap.afterLineIndex, gap));
    return map;
  }, [instrumentalGaps]);
  const activeGap = useMemo(
    () => instrumentalGaps.find((g) => smoothTimeMs >= g.startMs && smoothTimeMs < g.endMs) || null,
    [instrumentalGaps, smoothTimeMs]
  );
  const activeGapProgress = activeGap
    ? Math.max(0, Math.min(1, (smoothTimeMs - activeGap.startMs) / Math.max(1, activeGap.durationMs)))
    : null;

  // Smoothly center active line in view ONLY when activeLineIdx changes
  useEffect(() => {
    const targetIdx = activeLineIdx !== -1 ? activeLineIdx : activeGap?.afterLineIndex ?? -1;
    if (targetIdx >= 0 && targetIdx !== lastScrolledIdxRef.current) {
      lastScrolledIdxRef.current = targetIdx;
      lineRefs.current[targetIdx]?.scrollIntoView({
        behavior: 'smooth',
        block: 'center',
      });
    }
  }, [activeLineIdx, activeGap?.afterLineIndex]);

  if (!lyrics || lyrics.length === 0 || timelineLines.length === 0) {
    return (
      <div className="flex h-full items-center justify-center text-muted-foreground font-medium">
        No lyrics available for this track
      </div>
    );
  }

  return (
    <div
      ref={containerRef}
      className="relative h-full w-full overflow-y-auto px-6 py-20 space-y-7 scrollbar-none select-none"
      style={{
        maskImage: 'linear-gradient(to bottom, transparent 0%, black 12%, black 88%, transparent 100%)',
        WebkitMaskImage: 'linear-gradient(to bottom, transparent 0%, black 12%, black 88%, transparent 100%)',
      }}
    >
      {/* Instrumental Intro Breather Dots before Line 0 */}
      {gapAfter.has(-1) && (
        <InstrumentalGapDots
          compact
          active={activeGap?.afterLineIndex === -1}
          progress={activeGap?.afterLineIndex === -1 ? activeGapProgress : null}
        />
      )}

      {timelineLines.map((line, lIdx) => {
        const isLineActive = lIdx === activeLineIdx;
        const effectiveCenterIdx = activeLineIdx !== -1 ? activeLineIdx : (activeGap?.afterLineIndex ?? 0);
        const distance = Math.abs(lIdx - effectiveCenterIdx);
        const isLinePassed = lIdx < effectiveCenterIdx;
        const align = karaokeAlignClasses(line.align);
        const gap = gapAfter.get(lIdx);

        let blurClass = '';
        if (!isLineActive) {
          if (distance === 1) blurClass = 'blur-[0.8px]';
          else if (distance >= 2) blurClass = 'blur-[2px]';
        }

        return (
          <React.Fragment key={lIdx}>
            <div
              ref={(el) => {
                lineRefs.current[lIdx] = el;
              }}
              onClick={() => onSeek && isLineSynced && onSeek(line.startMs / 1000)}
              className={`group/lyric relative pr-10 cursor-pointer transition-[transform,opacity] duration-500 ease-out transform-gpu origin-left font-bold tracking-tight text-2xl sm:text-3xl md:text-4xl ${
                align.self === 'self-end' ? 'ml-auto origin-right' : align.self === 'self-center' ? 'mx-auto' : ''
              } ${align.text} ${
                isLineActive
                  ? 'scale-[1.03] opacity-100 text-white'
                  : isLinePassed
                  ? `opacity-30 hover:opacity-65 scale-[0.98] text-zinc-500 ${blurClass}`
                  : `opacity-25 hover:opacity-65 scale-[0.97] text-zinc-500 ${blurClass}`
              }`}
            >
              <KaraokeLineContent line={line} isActive={isLineActive} currentMs={smoothTimeMs} />
              {line.bg && line.bg.length > 0 && (
                <BackingVocals
                  lines={line.bg}
                  align={line.align}
                  className={`mt-0.5 ${isLineActive ? '' : 'opacity-70'}`}
                />
              )}

              <button
                type="button"
                onClick={(e) => {
                  e.stopPropagation();
                  setQuoteLineIdx(lIdx);
                }}
                className="opacity-0 group-hover/lyric:opacity-100 absolute right-1 top-1/2 -translate-y-1/2 p-2 rounded-full bg-white/10 hover:bg-primary hover:text-zinc-950 text-zinc-300 transition-all text-xs cursor-pointer z-10"
                title="Create Shareable Lyric Quote Card"
              >
                <Share2 className="w-3.5 h-3.5" />
              </button>
            </div>

            {/* Mid-Song Instrumental Solo Breather Dots */}
            {gap && (
              <InstrumentalGapDots
                compact
                active={activeGap?.afterLineIndex === lIdx}
                progress={activeGap?.afterLineIndex === lIdx ? activeGapProgress : null}
              />
            )}
          </React.Fragment>
        );
      })}

      <LyricQuoteModal
        isOpen={quoteLineIdx !== null}
        onClose={() => setQuoteLineIdx(null)}
        track={currentTrack}
        allLyrics={lyrics}
        initialLineIndex={quoteLineIdx ?? 0}
      />
    </div>
  );
};

'use client';

import React, { useEffect, useMemo, useRef, useState } from 'react';
import { Share2 } from 'lucide-react';
import { LyricsPayload } from '../../types/lyrics';
import { getCurrentAudioTime } from '../../hooks/useAudioPlayer';
import { usePlayerStore } from '../../store/usePlayerStore';
import { LyricQuoteModal } from './LyricQuoteModal';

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
  const { lyrics, isWordSynced, isLineSynced } = lyricsData;
  const currentTrack = usePlayerStore((s) => s.currentTrack);
  const [quoteLineIdx, setQuoteLineIdx] = useState<number | null>(null);

  // Throttled clock: updates at 60fps ONLY if word-synced; otherwise updates at 10fps to save 85% CPU!
  const [smoothTime, setSmoothTime] = useState<number>(() => getCurrentAudioTime());
  const lineRefs = useRef<(HTMLDivElement | null)[]>([]);
  const containerRef = useRef<HTMLDivElement>(null);
  const lastScrolledIdxRef = useRef<number>(-2);

  useEffect(() => {
    if (!isLineSynced) return;
    let animId: number;
    let lastStateUpdate = 0;
    const minIntervalMs = isWordSynced ? 16 : 90; // 90ms (~11fps) is instantaneous for line sync & dots with near-0% CPU

    const frame = (now: number) => {
      if (now - lastStateUpdate >= minIntervalMs) {
        lastStateUpdate = now;
        const realAudioTime = getCurrentAudioTime();
        setSmoothTime((prev) => (Math.abs(prev - realAudioTime) > 0.04 ? realAudioTime : prev));
      }
      if (isPlaying) {
        animId = requestAnimationFrame(frame);
      }
    };

    setSmoothTime(getCurrentAudioTime());
    if (isPlaying) {
      animId = requestAnimationFrame(frame);
    }
    return () => cancelAnimationFrame(animId);
  }, [isPlaying, isLineSynced, isWordSynced]);

  // Derived active line index
  const activeLineIdx = useMemo(() => {
    if (!isLineSynced || !lyrics || lyrics.length === 0) return -1;
    for (let i = 0; i < lyrics.length; i++) {
      if (smoothTime >= lyrics[i].start && smoothTime < lyrics[i].end) {
        return i;
      }
    }
    return -1;
  }, [smoothTime, lyrics, isLineSynced]);

  // Detect Instrumental Intro or Mid-Song Instrumental Solo Gap (>= 5s gap)
  const instrumentalGap = useMemo(() => {
    if (!isLineSynced || !lyrics || lyrics.length === 0) return null;
    const firstStart = lyrics[0].start;
    if (firstStart >= 5 && smoothTime >= 0 && smoothTime < firstStart) {
      return {
        afterLineIdx: -1,
        progress: Math.max(0, Math.min(1, smoothTime / firstStart)),
      };
    }
    for (let i = 0; i < lyrics.length - 1; i++) {
      const gapStart = lyrics[i].end;
      const gapEnd = lyrics[i + 1].start;
      const gapDuration = gapEnd - gapStart;
      if (gapDuration >= 6 && smoothTime >= gapStart && smoothTime < gapEnd) {
        return {
          afterLineIdx: i,
          progress: Math.max(0, Math.min(1, (smoothTime - gapStart) / gapDuration)),
        };
      }
    }
    return null;
  }, [smoothTime, lyrics, isLineSynced]);

  // Smoothly center active line in view ONLY when activeLineIdx changes
  useEffect(() => {
    const targetIdx = activeLineIdx !== -1 ? activeLineIdx : instrumentalGap?.afterLineIdx ?? -1;
    if (targetIdx >= 0 && targetIdx !== lastScrolledIdxRef.current) {
      lastScrolledIdxRef.current = targetIdx;
      lineRefs.current[targetIdx]?.scrollIntoView({
        behavior: 'smooth',
        block: 'center',
      });
    }
  }, [activeLineIdx, instrumentalGap?.afterLineIdx]);

  if (!lyrics || lyrics.length === 0) {
    return (
      <div className="flex h-full items-center justify-center text-muted-foreground font-medium">
        No lyrics available for this track
      </div>
    );
  }

  const renderBreathingDots = (progress: number) => {
    return (
      <div className="flex items-center gap-3 py-3 my-2 select-none" aria-label="Instrumental break">
        {[0, 1, 2].map((dotIdx) => {
          const threshold = (dotIdx + 1) / 3;
          const prevThreshold = dotIdx / 3;
          const dotFill = Math.max(0, Math.min(1, (progress - prevThreshold) / (threshold - prevThreshold)));
          const isLit = dotFill > 0.15;
          return (
            <span
              key={dotIdx}
              className="w-3.5 h-3.5 rounded-full transition-transform duration-300 transform-gpu"
              style={{
                backgroundColor: isLit ? 'var(--color-primary, #ffffff)' : 'rgba(255,255,255,0.22)',
                opacity: 0.35 + dotFill * 0.65,
                transform: `scale(${0.85 + dotFill * 0.35})`,
                boxShadow: dotFill > 0.6 ? '0 0 12px var(--primary-glow, rgba(255,255,255,0.5))' : 'none',
              }}
            />
          );
        })}
      </div>
    );
  };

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
      {instrumentalGap && instrumentalGap.afterLineIdx === -1 && renderBreathingDots(instrumentalGap.progress)}

      {lyrics.map((line, lIdx) => {
        const isLineActive = lIdx === activeLineIdx;
        const effectiveCenterIdx = activeLineIdx !== -1 ? activeLineIdx : (instrumentalGap?.afterLineIdx ?? 0);
        const distance = Math.abs(lIdx - effectiveCenterIdx);
        const isLinePassed = lIdx < effectiveCenterIdx;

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
              onClick={() => onSeek && isLineSynced && onSeek(line.start)}
              className={`group/lyric relative pr-10 cursor-pointer transition-[transform,opacity] duration-500 ease-out transform-gpu origin-left font-bold tracking-tight text-2xl sm:text-3xl md:text-4xl ${
                isLineActive
                  ? 'scale-[1.03] opacity-100 text-white'
                  : isLinePassed
                  ? `opacity-30 hover:opacity-65 scale-[0.98] text-zinc-500 ${blurClass}`
                  : `opacity-25 hover:opacity-65 scale-[0.97] text-zinc-500 ${blurClass}`
              }`}
            >
              {isWordSynced && line.words && line.words.length > 0 ? (
                <span className="inline-flex flex-wrap gap-x-2">
                  {line.words.map((wordObj, wIdx) => {
                    const isWordActive = smoothTime >= wordObj.start && smoothTime < wordObj.end;
                    const isWordPassed = smoothTime >= wordObj.end;
                    return (
                      <span
                        key={wIdx}
                        onClick={(e) => {
                          e.stopPropagation();
                          onSeek && onSeek(wordObj.start);
                        }}
                        className={`transition-transform duration-150 inline-block cursor-pointer ${
                          isWordActive
                            ? 'text-white font-black scale-105 -translate-y-0.5'
                            : isWordPassed
                            ? 'text-white'
                            : isLineActive
                            ? 'text-white/35'
                            : 'text-current'
                        }`}
                      >
                        {wordObj.word}
                      </span>
                    );
                  })}
                </span>
              ) : (
                <span className={isLineActive ? 'text-white' : 'text-current'}>
                  {line.text}
                </span>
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
            {instrumentalGap && instrumentalGap.afterLineIdx === lIdx && renderBreathingDots(instrumentalGap.progress)}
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

import React, { useEffect, useLayoutEffect, useMemo, useRef, useState } from 'react';
import { LyricLine, LyricStyleProps, LyricWord } from '../types';
import { useLyricsStyleStore } from '../useLyricsStyleStore';
import { matchWordIcon } from '../wordIcons';

function getWordsForLine(line: LyricLine): LyricWord[] {
  if (line.words && line.words.length > 0) return line.words;
  return line.text
    .split(/\s+/)
    .filter(Boolean)
    .map((text, idx) => ({
      text,
      cleanText: text,
      startMs: line.startMs,
      endMs: line.endMs,
      isEmphatic: false,
      iconMatch: null,
      wordIndex: idx,
      lineIndex: 0,
      clusterIndex: 0,
    }));
}

/**
 * Picks up to 2 distinct word-anchored inline emojis per bubble using the shared wordIcons matcher.
 */
function pickInlineWordEmojis(words: LyricWord[]): Map<number, string> {
  const result = new Map<number, string>();
  const usedEmojis = new Set<string>();

  for (let i = 0; i < words.length && result.size < 2; i++) {
    const w = words[i];
    const token = (w.cleanText || w.text || '').replace(/[^\p{L}\p{N}]/gu, '');
    if (token.length < 3) continue;
    const hit = w.iconMatch || matchWordIcon(token);
    if (hit?.emoji && !usedEmojis.has(hit.emoji)) {
      usedEmojis.add(hit.emoji);
      result.set(i, hit.emoji);
    }
  }
  return result;
}

export const NativeDesignStyle: React.FC<LyricStyleProps> = ({
  timeline,
  activeSnapshot,
  onSeek,
  className,
  trackTitle,
  trackArtist,
}) => {
  const cinemaFullscreen = useLyricsStyleStore((s) => s.cinemaFullscreen);
  const { activeLineIndex, activeWordIndex, wordProgress, lineProgress, isInstrumental, activeLine } =
    activeSnapshot;

  const stackRef = useRef<HTMLDivElement | null>(null);
  const lastBubbleRef = useRef<HTMLDivElement | null>(null);
  const prevLineIndexRef = useRef<number>(activeLineIndex);

  const [clockText, setClockText] = useState<string>(() => {
    const now = new Date();
    return `${String(now.getHours()).padStart(2, '0')}:${String(now.getMinutes()).padStart(2, '0')}`;
  });
  const [dateText, setDateText] = useState<string>(() =>
    new Intl.DateTimeFormat(undefined, { weekday: 'long', month: 'short', day: 'numeric' }).format(new Date())
  );

  useEffect(() => {
    const updateClock = () => {
      const now = new Date();
      setClockText(
        `${String(now.getHours()).padStart(2, '0')}:${String(now.getMinutes()).padStart(2, '0')}`
      );
      setDateText(
        new Intl.DateTimeFormat(undefined, { weekday: 'long', month: 'short', day: 'numeric' }).format(now)
      );
    };
    const timer = setInterval(updateClock, 15000);
    return () => clearInterval(timer);
  }, []);

  const visibleLines = useMemo(() => {
    if (!timeline.lines.length) return [];
    const safeIdx = Math.max(0, activeLineIndex);
    const startIdx = Math.max(0, safeIdx - 4);
    const endIdx = Math.min(timeline.lines.length, safeIdx + 1);

    return timeline.lines.slice(startIdx, endIdx).map((line, idx) => {
      const actualIndex = startIdx + idx;
      return {
        line,
        actualIndex,
        isCurrent: actualIndex === safeIdx,
        isPassed: actualIndex < safeIdx,
      };
    });
  }, [timeline.lines, activeLineIndex]);

  // Smooth upward stack push whenever a new bubble arrives at the bottom
  useLayoutEffect(() => {
    const stackEl = stackRef.current;
    const newestEl = lastBubbleRef.current;
    const prevIdx = prevLineIndexRef.current;
    prevLineIndexRef.current = activeLineIndex;

    if (!stackEl || !newestEl || activeLineIndex <= prevIdx) return;

    const pushPx = newestEl.getBoundingClientRect().height + 12;
    stackEl.style.transition = 'none';
    stackEl.style.transform = `translateY(${pushPx}px)`;
    void stackEl.offsetHeight;
    stackEl.style.transition = 'transform 360ms cubic-bezier(0.22, 1, 0.36, 1)';
    stackEl.style.transform = 'translateY(0px)';
  }, [activeLineIndex]);

  const isWordSynced = timeline.mode === 'word_synced';

  const renderBubbleContent = (line: LyricLine, isCurrent: boolean) => {
    const words = getWordsForLine(line);
    const inlineEmojis = pickInlineWordEmojis(words);

    if (!isCurrent) {
      return (
        <span className="inline-flex flex-wrap items-baseline gap-x-[0.3em] leading-snug">
          {words.map((w, idx) => {
            const emoji = inlineEmojis.get(idx);
            return (
              <span key={`${line.id}-p-${idx}`}>
                {w.text}
                {emoji ? <span className="ml-1 inline-block">{emoji}</span> : null}
              </span>
            );
          })}
        </span>
      );
    }

    const estimatedWordIdx = isWordSynced
      ? activeWordIndex
      : Math.min(words.length - 1, Math.floor(lineProgress * words.length));

    return (
      <span className="inline-flex flex-wrap items-baseline gap-x-[0.34em] leading-snug">
        {words.map((w, idx) => {
          const isSpoken = idx < estimatedWordIdx;
          const isActive = idx === estimatedWordIdx;
          const highlightOpacity = isActive ? 0.65 + wordProgress * 0.35 : isSpoken ? 1 : 0.52;
          const emoji = inlineEmojis.get(idx);

          return (
            <span
              key={`${line.id}-w-${idx}`}
              className="inline-flex items-baseline gap-1 transition-all duration-150"
              style={{
                opacity: highlightOpacity,
                fontWeight: isActive || isSpoken ? 600 : 500,
                transform: isActive ? 'translateY(-0.5px)' : 'none',
              }}
            >
              <span>{w.text}</span>
              {emoji && (
                <span
                  className="inline-block transition-transform duration-200"
                  style={{
                    transform: isActive || isSpoken ? 'scale(1.06)' : 'scale(0.95)',
                  }}
                >
                  {emoji}
                </span>
              )}
            </span>
          );
        })}
      </span>
    );
  };

  return (
    <div
      className={`w-full h-full flex flex-col justify-between items-center relative overflow-hidden select-none ${
        cinemaFullscreen ? 'bg-transparent px-6 py-8' : 'bg-transparent px-4 py-4'
      } ${className || ''}`}
      style={{
        fontFamily: "-apple-system, BlinkMacSystemFont, 'SF Pro Display', 'SF Pro Text', system-ui, sans-serif",
      }}
    >
      <style>{`
        @keyframes iosBubblePop {
          0% {
            opacity: 0;
            transform: translateY(28px) scale(0.28);
          }
          55% {
            opacity: 1;
            transform: translateY(-4px) scale(1.05);
          }
          80% {
            transform: translateY(1px) scale(0.985);
          }
          100% {
            opacity: 1;
            transform: translateY(0) scale(1);
          }
        }
      `}</style>

      {/* Top iOS Lock-Screen Header */}
      <div className="w-full max-w-[540px] flex flex-col items-center text-center shrink-0 pt-1">
        <div
          className={`flex items-center gap-1.5 font-medium tracking-tight text-white/55 ${
            cinemaFullscreen ? 'text-xs' : 'text-[10px]'
          }`}
        >
          <span className="w-1.5 h-1.5 rounded-full bg-[#30D158]" />
          <span>{dateText}</span>
          {trackTitle ? <span className="text-white/35">· {trackTitle}</span> : null}
        </div>
        <div
          className={`font-semibold text-white/95 tracking-[-0.03em] leading-none mt-1 ${
            cinemaFullscreen ? 'text-[52px] md:text-[64px]' : 'text-[26px]'
          }`}
          style={{ fontVariantNumeric: 'tabular-nums' }}
        >
          {clockText}
        </div>
      </div>

      {/* Center Conversational Message Stack with Top Fade Mask & Bubble-Birth Physics */}
      <div
        className="w-full max-w-[540px] flex-1 flex flex-col justify-end overflow-hidden py-3 px-3"
        style={{
          maskImage: 'linear-gradient(to bottom, transparent 0%, black 22%, black 100%)',
          WebkitMaskImage: 'linear-gradient(to bottom, transparent 0%, black 22%, black 100%)',
        }}
      >
        {isInstrumental ? (
          <div className="self-start flex items-center gap-1.5 px-4 py-3 rounded-[18px] rounded-bl-[6px] bg-white/[0.13] backdrop-blur-[18px] border border-white/[0.08]">
            <span className="w-1.5 h-1.5 rounded-full bg-white/50 animate-pulse" />
            <span className="w-1.5 h-1.5 rounded-full bg-white/50 animate-pulse [animation-delay:150ms]" />
            <span className="w-1.5 h-1.5 rounded-full bg-white/50 animate-pulse [animation-delay:300ms]" />
            <span className="ml-2 text-xs font-medium text-white/60">Instrumental</span>
          </div>
        ) : (
          <div ref={stackRef} className="w-full flex flex-col gap-3 will-change-transform">
            {visibleLines.map(({ line, actualIndex, isCurrent, isPassed }) => {
              const isOutgoing = actualIndex % 2 === 1;
              const rowOpacity = isCurrent ? 1 : isPassed ? 0.45 : 0.45;

              return (
                <div
                  key={`msg-${actualIndex}-${line.id || actualIndex}`}
                  ref={isCurrent ? lastBubbleRef : undefined}
                  onClick={() => onSeek?.(line.startMs / 1000)}
                  className={`flex flex-col max-w-[82%] cursor-pointer ${
                    isOutgoing ? 'self-end items-end' : 'self-start items-start'
                  }`}
                  style={{
                    opacity: rowOpacity,
                    transformOrigin: isOutgoing ? 'bottom right' : 'bottom left',
                    transition:
                      'transform 360ms cubic-bezier(0.22, 1, 0.36, 1), opacity 360ms ease',
                    animation: isCurrent
                      ? 'iosBubblePop 440ms cubic-bezier(0.22, 1.45, 0.36, 1) both'
                      : undefined,
                  }}
                >
                  <div className="relative">
                    <div
                      className={`relative ${
                        cinemaFullscreen ? 'px-4 py-2.5 text-[17px]' : 'px-3.5 py-2 text-[14px]'
                      } rounded-[18px] ${
                        isOutgoing
                          ? 'bg-[#0A84FF] text-white rounded-br-[6px]'
                          : 'bg-white/[0.13] backdrop-blur-[18px] text-white rounded-bl-[6px] border border-white/[0.08]'
                      }`}
                    >
                      {renderBubbleContent(line, isCurrent)}
                    </div>

                    {/* Authentic iMessage Corner Tail */}
                    {isOutgoing ? (
                      <svg
                        aria-hidden
                        viewBox="0 0 12 16"
                        className="pointer-events-none absolute -right-[5px] bottom-0 w-3 h-4 text-[#0A84FF]"
                        fill="currentColor"
                      >
                        <path d="M0 16C5.5 16 9.5 13 12 15.5C9 12.2 8.2 7.5 8 0H0V16Z" />
                      </svg>
                    ) : (
                      <svg
                        aria-hidden
                        viewBox="0 0 12 16"
                        className="pointer-events-none absolute -left-[5px] bottom-0 w-3 h-4"
                        fill="rgba(255,255,255,0.13)"
                      >
                        <path d="M12 16C6.5 16 2.5 13 0 15.5C3 12.2 3.8 7.5 4 0H12V16Z" />
                      </svg>
                    )}
                  </div>

                  {isCurrent && (
                    <div className="mt-1 px-1 text-[10px] font-medium text-white/40 tracking-tight">
                      {isOutgoing ? 'Delivered' : trackArtist || 'Incoming'}
                      {activeLine && !isOutgoing ? ' · Now' : ''}
                    </div>
                  )}
                </div>
              );
            })}
          </div>
        )}
      </div>

      {/* Subtle iOS Lock-Screen Home Bar */}
      <div className="w-full max-w-[540px] flex justify-center pb-1 shrink-0">
        <div className="w-28 h-1 rounded-full bg-white/25" />
      </div>
    </div>
  );
};

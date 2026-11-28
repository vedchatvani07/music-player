import React, { useEffect, useRef } from 'react';
import { LyricStyleProps, LyricWord } from '../types';

export const NativeDesignStyle: React.FC<LyricStyleProps> = ({
  timeline,
  activeSnapshot,
  className,
}) => {
  const containerRef = useRef<HTMLDivElement | null>(null);
  const { activeLineIndex, activeWordIndex, wordProgress, isInstrumental, activeLine } =
    activeSnapshot;

  // Keep latest 4 lines visible in conversational stack
  const visibleLines = React.useMemo(() => {
    if (!timeline.lines.length) return [];
    const startIdx = Math.max(0, activeLineIndex - 3);
    const endIdx = Math.min(timeline.lines.length, activeLineIndex + 1);
    return timeline.lines.slice(startIdx, endIdx).map((line, idx) => ({
      line,
      actualIndex: startIdx + idx,
      isCurrent: startIdx + idx === activeLineIndex,
    }));
  }, [timeline.lines, activeLineIndex]);

  useEffect(() => {
    if (containerRef.current) {
      containerRef.current.scrollTop = containerRef.current.scrollHeight;
    }
  }, [activeLineIndex]);

  if (isInstrumental) {
    return (
      <div className={`w-full h-full flex items-center justify-center ${className || ''}`}>
        <div className="px-4 py-2 rounded-full bg-white/10 backdrop-blur-md text-white/60 text-xs tracking-wider uppercase font-medium">
          Instrumental
        </div>
      </div>
    );
  }

  const [timeStr, setTimeStr] = React.useState<string>(() => {
    const now = new Date();
    return `Today ${new Intl.DateTimeFormat(undefined, { hour: 'numeric', minute: '2-digit' }).format(now)}`;
  });

  useEffect(() => {
    const updateTime = () => {
      const now = new Date();
      setTimeStr(`Today ${new Intl.DateTimeFormat(undefined, { hour: 'numeric', minute: '2-digit' }).format(now)}`);
    };
    const timer = setInterval(updateTime, 30000);
    return () => clearInterval(timer);
  }, []);

  return (
    <div
      className={`w-full h-full flex flex-col items-center justify-center p-4 md:p-6 select-none ${
        className || ''
      }`}
    >
      <div className="w-full max-w-md flex flex-col items-center gap-3">
        {/* Chat Header with Live System Clock */}
        <div className="text-white/40 text-xs tracking-wide font-medium select-none mb-1">
          {timeStr}
        </div>

        {/* Message Thread */}
        <div
          ref={containerRef}
          className="w-full flex flex-col gap-2.5 overflow-hidden transition-all duration-300"
        >
          {visibleLines.map(({ line, actualIndex, isCurrent }) => {
            const isRight = actualIndex % 2 === 1;

            return (
              <div
                key={line.id || actualIndex}
                className={`flex w-full ${isRight ? 'justify-end' : 'justify-start'} animate-in fade-in slide-in-from-bottom-2 duration-200`}
              >
                <div
                  className={`max-w-[85%] px-4 py-2.5 shadow-lg backdrop-blur-md transition-all duration-200 text-sm md:text-base leading-relaxed ${
                    isRight
                      ? 'bg-[#1A84FF] text-white rounded-[20px] rounded-br-[4px]'
                      : 'bg-zinc-800/90 text-white rounded-[20px] rounded-bl-[4px] border border-white/10'
                  }`}
                  style={{
                    opacity: isCurrent ? 1.0 : 0.65,
                    transform: isCurrent ? 'scale(1.02)' : 'scale(0.98)',
                  }}
                >
                  {isCurrent ? (
                    <div className="flex flex-wrap gap-x-1.5 gap-y-0.5">
                      {line.words.map((w, wIdx) => {
                        const isWordActive = wIdx === activeWordIndex;
                        const isWordPast = wIdx < activeWordIndex;

                        return (
                          <span
                            key={wIdx}
                            className={`transition-all duration-150 ${
                              isWordActive
                                ? 'font-bold underline decoration-white/60 decoration-2 underline-offset-2 scale-105 inline-block'
                                : isWordPast
                                ? 'font-normal opacity-95'
                                : 'opacity-40'
                            }`}
                          >
                            {w.text}
                          </span>
                        );
                      })}
                    </div>
                  ) : (
                    <span>{line.text}</span>
                  )}
                </div>
              </div>
            );
          })}
        </div>
      </div>
    </div>
  );
};

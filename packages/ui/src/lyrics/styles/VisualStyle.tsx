import React from 'react';
import { LyricStyleProps } from '../types';

export const VisualStyle: React.FC<LyricStyleProps> = ({
  activeSnapshot,
  className,
}) => {
  const { activeCluster, activeWordIndex, isInstrumental, gapProgress } = activeSnapshot;

  if (isInstrumental) {
    return (
      <div className={`w-full h-full flex items-center justify-center ${className || ''}`}>
        <div className="flex items-center gap-3">
          {[0, 1, 2].map((idx) => {
            const phase = (gapProgress * 3 - idx + 3) % 3;
            const scale = 0.8 + Math.sin(phase * Math.PI) * 0.4;
            const opacity = 0.3 + Math.sin(phase * Math.PI) * 0.6;
            return (
              <div
                key={idx}
                className="w-3 h-3 rounded-full bg-white transition-all duration-300"
                style={{ transform: `scale(${scale})`, opacity }}
              />
            );
          })}
        </div>
      </div>
    );
  }

  if (!activeCluster || activeCluster.length === 0) {
    return null;
  }

  const horizontalStaggers = [-18, 14, -10, 16, -14, 12];

  return (
    <div
      className={`w-full h-full flex flex-col items-center justify-center overflow-hidden p-8 select-none ${
        className || ''
      }`}
    >
      <div className="flex flex-col items-center gap-2.5 md:gap-4 max-w-2xl w-full">
        {activeCluster.map((word, idx) => {
          const isCurrent = word.wordIndex === activeWordIndex;
          const isPast = word.wordIndex < activeWordIndex;
          const isFuture = word.wordIndex > activeWordIndex;

          if (isFuture) return null;

          const IconComp = word.iconMatch ? word.iconMatch.icon : null;
          const xOffset = horizontalStaggers[idx % horizontalStaggers.length];

          return (
            <div
              key={word.wordIndex}
              className="flex items-center gap-3 transition-all duration-260 ease-out will-change-transform"
              style={{
                transform: `translateX(${xOffset}px) scale(${isCurrent ? 1.0 : 0.84})`,
                opacity: isCurrent ? 1.0 : isPast ? 0.72 : 0,
              }}
            >
              {/* Crisp Full-Color Emoji or Icon */}
              {word.iconMatch?.emoji ? (
                <span
                  className={`inline-flex items-center justify-center shrink-0 select-none leading-none transition-all duration-200 ${
                    isCurrent
                      ? 'text-3xl md:text-5xl scale-110 drop-shadow-[0_4px_16px_rgba(0,0,0,0.6)] animate-in zoom-in-75'
                      : 'text-2xl md:text-3xl opacity-75'
                  }`}
                >
                  {word.iconMatch.emoji}
                </span>
              ) : IconComp ? (
                <div className="flex items-center justify-center shrink-0 animate-in zoom-in-75 duration-200">
                  <IconComp
                    className={
                      isCurrent
                        ? 'w-7 h-7 md:w-9 md:h-9'
                        : 'w-5 h-5 md:w-6 md:h-6 opacity-80'
                    }
                    style={{
                      color: word.iconMatch?.accentColor || '#FFFFFF',
                      filter: isCurrent ? 'drop-shadow(0 0 8px rgba(255,255,255,0.4))' : undefined,
                    }}
                  />
                </div>
              ) : null}

              {/* Word Text or White Cut-Out Box */}
              {word.isEmphatic ? (
                <span className="inline-block px-3 py-0.5 rounded-[2px] bg-white text-zinc-950 font-bold tracking-tight shadow-xl text-[clamp(2.0rem,4.4vw,3.4rem)] leading-tight animate-in zoom-in-90 duration-200">
                  {word.text}
                </span>
              ) : (
                <span
                  className={`font-medium tracking-tight transition-all text-[clamp(2.0rem,4.4vw,3.4rem)] leading-tight ${
                    isCurrent
                      ? 'text-white drop-shadow-[0_2px_18px_rgba(255,255,255,0.4)]'
                      : 'text-white/75'
                  }`}
                >
                  {word.text}
                </span>
              )}
            </div>
          );
        })}
      </div>
    </div>
  );
};

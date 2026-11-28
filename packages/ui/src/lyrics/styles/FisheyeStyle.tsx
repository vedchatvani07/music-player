import React from 'react';
import { LyricStyleProps, LyricWord } from '../types';

export const FisheyeStyle: React.FC<LyricStyleProps> = ({
  timeline,
  activeSnapshot,
  showIcons = false,
  className,
}) => {
  const { activeLine, activeWordIndex, isInstrumental, gapProgress } = activeSnapshot;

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

  if (!activeLine || !activeLine.words || activeLine.words.length === 0) {
    return null;
  }

  const words = activeLine.words;
  const currentWord: LyricWord | undefined = words[activeWordIndex];
  const prevWord: LyricWord | undefined = words[activeWordIndex - 1];
  const nextWord: LyricWord | undefined = words[activeWordIndex + 1];

  const renderSlot = (word: LyricWord | undefined, slotType: 'top' | 'center' | 'bottom') => {
    if (!word) {
      return (
        <div className="h-12 md:h-16 flex items-center justify-center pointer-events-none opacity-0 select-none">
          &nbsp;
        </div>
      );
    }

    const isCenter = slotType === 'center';
    const isTop = slotType === 'top';

    const IconComp = showIcons && word.iconMatch ? word.iconMatch.icon : null;

    return (
      <div
        key={`${word.wordIndex}-${slotType}`}
        className="flex items-center justify-center gap-3 md:gap-4 transition-all duration-210 ease-out will-change-transform text-center"
        style={{
          transform: isCenter
            ? 'scale(1.12) translateZ(36px)'
            : isTop
            ? 'rotateX(26deg) scale(0.84) translateY(-6px)'
            : 'rotateX(-26deg) scale(0.80) translateY(6px)',
          opacity: isCenter ? 1.0 : isTop ? 0.58 : 0.50,
        }}
      >
        {/* Leading Full-Color Emoji or Icon (if present) */}
        {showIcons && word.iconMatch?.emoji ? (
          <span
            className={`inline-flex items-center justify-center select-none leading-none transition-all duration-200 ${
              isCenter
                ? 'text-4xl md:text-6xl scale-110 drop-shadow-[0_4px_20px_rgba(0,0,0,0.6)]'
                : 'text-2xl md:text-3xl opacity-60'
            }`}
          >
            {word.iconMatch.emoji}
          </span>
        ) : IconComp ? (
          <div
            className={`flex items-center justify-center transition-all ${
              isCenter ? 'scale-110 drop-shadow-lg' : 'scale-75 opacity-70'
            }`}
          >
            <IconComp
              className={isCenter ? 'w-8 h-8 md:w-11 md:h-11' : 'w-5 h-5 md:w-6 md:h-6'}
              style={{ color: '#FFFFFF' }}
            />
          </div>
        ) : null}

        {/* Word Text or White Cut-Out Box */}
        {isCenter && word.isEmphatic ? (
          <span className="inline-block px-3.5 py-0.5 rounded-[2px] bg-white text-zinc-950 font-bold tracking-tight shadow-2xl text-[clamp(2.4rem,5.6vw,4.8rem)] leading-none animate-in zoom-in-95 duration-150">
            {word.text}
          </span>
        ) : (
          <span
            className={`font-semibold tracking-tight transition-all ${
              isCenter
                ? 'text-white text-[clamp(2.6rem,6.4vw,5.2rem)] leading-none drop-shadow-[0_4px_24px_rgba(255,255,255,0.4)]'
                : 'text-white/80 text-[clamp(1.5rem,3.4vw,2.6rem)] leading-tight'
            }`}
          >
            {word.text}
          </span>
        )}
      </div>
    );
  };

  return (
    <div
      className={`w-full h-full flex flex-col items-center justify-center overflow-hidden perspective-[700px] select-none p-6 ${
        className || ''
      }`}
    >
      <div className="transform-style-preserve-3d flex flex-col items-center justify-center gap-4 md:gap-6 w-full max-w-4xl py-6">
        {/* Top Slot (Previous Word) */}
        {renderSlot(prevWord, 'top')}

        {/* Center Slot (Active Focal Word) */}
        {renderSlot(currentWord, 'center')}

        {/* Bottom Slot (Upcoming Word) */}
        {renderSlot(nextWord, 'bottom')}
      </div>
    </div>
  );
};

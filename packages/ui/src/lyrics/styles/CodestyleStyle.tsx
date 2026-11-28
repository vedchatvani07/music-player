import React, { useMemo } from 'react';
import { LyricStyleProps, LyricWord } from '../types';

export const CodestyleStyle: React.FC<LyricStyleProps> = ({
  timeline,
  activeSnapshot,
  showIcons = false,
  className,
}) => {
  const { activeLineIndex, activeWordIndex, wordProgress, isInstrumental, gapProgress, activeLine } =
    activeSnapshot;

  if (isInstrumental) {
    return (
      <div className={`w-full h-full flex items-center justify-center font-mono ${className || ''}`}>
        <div className="flex items-center gap-2 text-zinc-500 text-sm md:text-base">
          <span className="text-zinc-600">// instrumental break</span>
          <span className="inline-block w-2 h-4 bg-[#FF2A1F] animate-pulse shadow-[0_0_8px_#FF2A1F]" />
        </div>
      </div>
    );
  }

  if (!activeLine || !activeLine.words || activeLine.words.length === 0) {
    return null;
  }

  // Preceding lines for macro-blur history
  const prevLine1 = activeLineIndex > 0 ? timeline.lines[activeLineIndex - 1] : null;
  const prevLine2 = activeLineIndex > 1 ? timeline.lines[activeLineIndex - 2] : null;

  const words = activeLine.words;
  const currentWord: LyricWord | undefined = words[activeWordIndex];

  // Calculate typed progress across current line
  const typedWordCount = Math.max(0, activeWordIndex);
  const activeWordText = currentWord?.text || '';
  const partialChars = Math.floor(activeWordText.length * Math.min(1, Math.max(0, wordProgress)));
  const typedPartial = activeWordText.slice(0, partialChars);

  // Icon for visual variant
  const IconComp = showIcons && currentWord?.iconMatch ? currentWord.iconMatch.icon : null;
  const iconColor = currentWord?.iconMatch?.accentColor || '#38BDF8';

  return (
    <div
      className={`w-full h-full flex flex-col items-center justify-center p-6 select-none font-mono ${
        className || ''
      }`}
      style={{ perspective: '900px' }}
    >
      <div
        className="w-full max-w-2xl flex flex-col items-start gap-3 transition-transform duration-300"
        style={{
          transform: 'rotateX(6deg) rotateY(-3deg)',
        }}
      >
        {/* Receding line 2 (deepest blur) */}
        {prevLine2 && (
          <div
            className="text-white/25 text-sm md:text-base tracking-wide transition-all duration-300 pointer-events-none line-clamp-1"
            style={{
              filter: 'blur(4.2px)',
              transform: 'scale(0.92) translateY(-4px)',
            }}
          >
            <span className="text-zinc-600 mr-2 select-none">&gt;</span>
            <span>{prevLine2.text}</span>
          </div>
        )}

        {/* Receding line 1 (mild blur) */}
        {prevLine1 && (
          <div
            className="text-white/45 text-base md:text-lg tracking-wide transition-all duration-300 pointer-events-none line-clamp-1"
            style={{
              filter: 'blur(2.0px)',
              transform: 'scale(0.96) translateY(-2px)',
            }}
          >
            <span className="text-zinc-500 mr-2 select-none">&gt;</span>
            <span>{prevLine1.text}</span>
          </div>
        )}

        {/* Active Typing Code Line */}
        <div className="w-full flex items-center gap-3 pt-2">
          {/* Optional inline glowing emoji or icon for Codestyle Visual */}
          {showIcons && currentWord?.iconMatch?.emoji ? (
            <span className="flex-shrink-0 text-xl md:text-2xl select-none leading-none drop-shadow-[0_2px_8px_rgba(0,0,0,0.6)] animate-in zoom-in-75 duration-200">
              {currentWord.iconMatch.emoji}
            </span>
          ) : IconComp ? (
            <div
              className="flex-shrink-0 flex items-center justify-center w-8 h-8 rounded-lg bg-white/10 backdrop-blur-md shadow-lg border border-white/15 animate-in zoom-in-75 duration-200"
              style={{
                boxShadow: `0 0 16px ${iconColor}40`,
              }}
            >
              <IconComp className="w-5 h-5" style={{ color: iconColor }} />
            </div>
          ) : null}

          <div className="text-white text-xl md:text-3xl font-medium tracking-tight flex flex-wrap items-center drop-shadow-[0_2px_12px_rgba(255,255,255,0.3)]">
            <span className="text-cyan-400/80 mr-2 select-none font-normal text-base md:text-xl">
              //
            </span>

            {/* Already typed words */}
            {words.slice(0, typedWordCount).map((w, i) => (
              <span key={i} className="text-white/90 mr-2.5">
                {w.text}
              </span>
            ))}

            {/* Currently typing word */}
            {currentWord && (
              <span className="relative text-white font-semibold mr-1">
                {currentWord.isEmphatic ? (
                  <span className="px-1.5 py-0.5 rounded bg-white text-zinc-950 font-bold shadow-md">
                    {typedPartial}
                  </span>
                ) : (
                  <span>{typedPartial}</span>
                )}
              </span>
            )}

            {/* Solid red block caret */}
            <span
              className="inline-block w-2.5 h-6 md:h-8 bg-[#FF2A1F] align-middle animate-pulse ml-0.5"
              style={{
                boxShadow: '0 0 10px #FF2A1F, 0 0 20px rgba(255, 42, 31, 0.5)',
              }}
            />
          </div>
        </div>
      </div>
    </div>
  );
};

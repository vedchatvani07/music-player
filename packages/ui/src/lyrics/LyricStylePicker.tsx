import React, { useEffect, useState } from 'react';
import { createPortal } from 'react-dom';
import { X, Sparkles, Pin } from 'lucide-react';
import { LYRIC_STYLES, LyricStyleDefinition } from './styles';
import { LyricStyleId } from './types';
import { useLyricsStyleStore } from './useLyricsStyleStore';

interface LyricStylePickerProps {
  isOpen: boolean;
  onClose: () => void;
  currentTrackId?: string;
}

export const LyricStylePicker: React.FC<LyricStylePickerProps> = ({
  isOpen,
  onClose,
  currentTrackId,
}) => {
  const [mounted, setMounted] = useState(false);

  const {
    selectionMode,
    setSelectionMode,
    fixedStyleId,
    setFixedStyleId,
    pinnedTrackStyles,
    pinTrackStyle,
    unpinTrackStyle,
    resolveStyleForTrack,
  } = useLyricsStyleStore();

  useEffect(() => {
    setMounted(true);
  }, []);

  useEffect(() => {
    if (!isOpen) return;
    const handleKeyDown = (e: KeyboardEvent) => {
      if (e.key === 'Escape') {
        onClose();
      }
    };
    window.addEventListener('keydown', handleKeyDown);
    return () => window.removeEventListener('keydown', handleKeyDown);
  }, [isOpen, onClose]);

  if (!isOpen || !mounted || typeof document === 'undefined') return null;

  const currentEffectiveStyle = resolveStyleForTrack(currentTrackId);
  const isPinnedForCurrent = !!(currentTrackId && pinnedTrackStyles[currentTrackId]);

  const handleSelectStyle = (id: LyricStyleId) => {
    if (selectionMode === 'auto') {
      if (currentTrackId) {
        pinTrackStyle(currentTrackId, id);
      }
    } else {
      setFixedStyleId(id);
    }
  };

  const togglePinForCurrent = () => {
    if (!currentTrackId) return;
    if (isPinnedForCurrent) {
      unpinTrackStyle(currentTrackId);
    } else {
      pinTrackStyle(currentTrackId, currentEffectiveStyle);
    }
  };

  const modalContent = (
    <div
      className="fixed inset-0 z-[120] bg-black/80 backdrop-blur-md flex items-center justify-center p-6 select-none animate-in fade-in duration-200"
      onClick={onClose}
    >
      {/* Widescreen 2-Column Container */}
      <div
        className="relative w-[92vw] max-w-[1080px] h-[82vh] max-h-[680px] rounded-[28px] overflow-hidden flex flex-row bg-[#090A0E] border border-white/10 shadow-2xl"
        onClick={(e) => e.stopPropagation()}
      >
        {/* Subtle Obsidian Vignette (Monochrome, Zero Artificial Gradients) */}
        <div className="absolute inset-0 bg-gradient-to-b from-white/[0.03] to-transparent pointer-events-none" />

        {/* Close Button */}
        <button
          onClick={onClose}
          className="absolute top-5 right-5 z-30 p-2.5 rounded-full text-white/50 hover:text-white hover:bg-white/10 transition-colors"
          title="Close (Esc)"
        >
          <X className="w-5 h-5" />
        </button>

        {/* ── LEFT COLUMN: Typography & Action Controls (~34%) ── */}
        <div className="w-[34%] min-w-[280px] p-8 md:p-10 flex flex-col justify-between border-r border-white/5 relative z-10 shrink-0">
          <div>
            {/* 3-Dash Indicator */}
            <div className="flex items-center gap-2 mb-6">
              <span className="w-8 h-1 rounded-full bg-white shadow-[0_0_8px_rgba(255,255,255,0.4)]" />
              <span className="w-8 h-1 rounded-full bg-white/20" />
              <span className="w-8 h-1 rounded-full bg-white/20" />
            </div>

            {/* Headline */}
            <h1 className="text-3xl md:text-4xl font-semibold tracking-tight text-white leading-tight">
              Pick how the lyrics look
            </h1>

            {/* Subtitle */}
            <p className="text-sm text-zinc-400 mt-3 leading-relaxed">
              Sixteen styles. You can change it any time, here or from the tray menu.
            </p>

            {/* Selection Mode & Pinning Controls */}
            <div className="flex flex-col gap-2.5 mt-6">
              <div className="flex items-center p-1 rounded-xl bg-white/[0.05] border border-white/10 w-fit">
                <button
                  onClick={() => setSelectionMode('auto')}
                  className={`flex items-center gap-1.5 px-3 py-1.5 rounded-lg text-xs font-medium transition-all ${
                    selectionMode === 'auto'
                      ? 'bg-white text-[#090A0E] font-semibold shadow'
                      : 'text-zinc-400 hover:text-white'
                  }`}
                >
                  <Sparkles className="w-3.5 h-3.5" />
                  <span>Auto-Variety</span>
                </button>
                <button
                  onClick={() => setSelectionMode('fixed')}
                  className={`flex items-center gap-1.5 px-3 py-1.5 rounded-lg text-xs font-medium transition-all ${
                    selectionMode === 'fixed'
                      ? 'bg-white text-[#090A0E] font-semibold shadow'
                      : 'text-zinc-400 hover:text-white'
                  }`}
                >
                  <span>Fixed Style</span>
                </button>
              </div>

              {currentTrackId && (
                <button
                  onClick={togglePinForCurrent}
                  className={`flex items-center gap-1.5 px-3 py-1.5 rounded-xl border text-xs font-medium w-fit transition-all ${
                    isPinnedForCurrent
                      ? 'bg-white/15 text-white border-white/30 shadow-sm'
                      : 'bg-white/[0.04] text-zinc-400 border-white/10 hover:text-white'
                  }`}
                >
                  <Pin className="w-3.5 h-3.5" />
                  <span>{isPinnedForCurrent ? 'Pinned to this song' : 'Pin to this song'}</span>
                </button>
              )}
            </div>
          </div>

          {/* Action Buttons: Continue & Back */}
          <div className="flex items-center gap-3 pt-6">
            <button
              onClick={onClose}
              className="px-7 py-3 rounded-full bg-white text-[#090A0E] font-semibold text-sm hover:bg-zinc-200 transition-all shadow-xl hover:scale-105 active:scale-95 cursor-pointer"
            >
              Continue
            </button>
            <button
              onClick={onClose}
              className="px-5 py-3 rounded-full bg-white/10 hover:bg-white/15 text-white/70 hover:text-white font-medium text-sm transition-all cursor-pointer"
            >
              Back
            </button>
          </div>
        </div>

        {/* ── RIGHT COLUMN: 4-Column Style Preview Grid ── */}
        <div className="flex-1 p-6 md:p-8 overflow-y-auto relative z-10 scrollbar-thin scrollbar-thumb-white/10">
          <div className="min-h-full flex items-center">
            <div className="grid grid-cols-4 gap-4 w-full py-1">
            {LYRIC_STYLES.map((style: LyricStyleDefinition) => {
              const isSelected =
                selectionMode === 'auto'
                  ? currentEffectiveStyle === style.id
                  : fixedStyleId === style.id;

              return (
                <div
                  key={style.id}
                  onClick={() => handleSelectStyle(style.id)}
                  className="group flex flex-col items-start cursor-pointer select-none"
                >
                  {/* Visual Card Container */}
                  <div
                    className={`relative w-full aspect-[16/10] rounded-xl overflow-hidden p-2 flex items-center justify-center transition-all duration-200 border ${
                      isSelected
                        ? 'border-2 border-white ring-2 ring-white/20 shadow-[0_0_24px_rgba(255,255,255,0.25)] scale-[1.02]'
                        : 'border-white/10 hover:border-white/30 hover:scale-[1.01]'
                    }`}
                    style={{
                      background: style.previewBg,
                    }}
                  >
                    {/* Rendered Preview Snippet */}
                    <div className="relative z-10 w-full h-full flex items-center justify-center pointer-events-none">
                      {style.previewRender()}
                    </div>
                  </div>

                  {/* Card Label Underneath (Left-Aligned matching reference) */}
                  <div className="flex items-center justify-between mt-2 px-0.5 w-full">
                    <span
                      className={`text-xs truncate font-medium transition-colors text-left ${
                        isSelected ? 'text-white font-semibold' : 'text-zinc-400 group-hover:text-zinc-200'
                      }`}
                    >
                      {style.name}
                    </span>

                    {isSelected && (
                      <span className="w-1.5 h-1.5 rounded-full bg-white shadow-[0_0_6px_#FFFFFF] shrink-0" />
                    )}
                  </div>
                </div>
              );
            })}
            </div>
          </div>
        </div>
      </div>
    </div>
  );

  return createPortal(modalContent, document.body);
};

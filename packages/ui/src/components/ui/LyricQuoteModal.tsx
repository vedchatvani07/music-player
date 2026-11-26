'use client';

import React, { useEffect, useRef, useState } from 'react';
import { createPortal } from 'react-dom';
import { X, Download, Copy, Check, Quote } from 'lucide-react';
import { Track } from '../../store/usePlayerStore';
import { toast } from 'sonner';

interface LyricQuoteModalProps {
  isOpen: boolean;
  onClose: () => void;
  track: Track | null;
  allLyrics: Array<{ text: string; start: number; end: number }>;
  initialLineIndex: number;
}

type CardStyle = 'theme' | 'obsidian' | 'crimson';

export function LyricQuoteModal({
  isOpen,
  onClose,
  track,
  allLyrics,
  initialLineIndex,
}: LyricQuoteModalProps) {
  const canvasRef = useRef<HTMLCanvasElement>(null);
  const [lineCount, setLineCount] = useState<number>(2);
  const [cardStyle, setCardStyle] = useState<CardStyle>('theme');
  const [copied, setCopied] = useState(false);

  const selectedLines = React.useMemo(() => {
    if (!allLyrics || allLyrics.length === 0) return [];
    const start = Math.max(0, initialLineIndex);
    return allLyrics
      .slice(start, start + lineCount)
      .map((l) => l.text)
      .filter(Boolean);
  }, [allLyrics, initialLineIndex, lineCount]);

  useEffect(() => {
    if (!isOpen || !track || !canvasRef.current) return;
    let cancelled = false;

    const renderCard = async () => {
      const canvas = canvasRef.current;
      if (!canvas) return;
      const ctx = canvas.getContext('2d');
      if (!ctx) return;

      const W = 1080;
      const H = 1350;
      canvas.width = W;
      canvas.height = H;

      // Safely read --color-primary and validate it using an offscreen fillStyle test
      const rootStyle = getComputedStyle(document.documentElement);
      const rawPrimary = rootStyle.getPropertyValue('--color-primary').trim() || '#f59e0b';
      ctx.fillStyle = '#f59e0b';
      ctx.fillStyle = rawPrimary;
      const safePrimary = ctx.fillStyle || '#f59e0b';

      // 1. Base Dark Studio Canvas Fill
      ctx.fillStyle = '#09090b';
      ctx.fillRect(0, 0, W, H);

      // 2. Load Album Art First (so we can also use it for ambient card lighting!)
      let imgLoaded: HTMLImageElement | null = null;
      if (track.albumArt) {
        try {
          const img = new Image();
          img.crossOrigin = 'anonymous';
          await new Promise<void>((resolve, reject) => {
            img.onload = () => resolve();
            img.onerror = () => reject();
            img.src = track.albumArt!;
          });
          imgLoaded = img;
        } catch {}
      }
      if (cancelled) return;

      // 3. Draw Backdrop Style using safe globalAlpha (NEVER string concatenation like `${color}44`!)
      if (cardStyle === 'theme') {
        ctx.save();
        const bgGrad = ctx.createLinearGradient(0, 0, W, H);
        bgGrad.addColorStop(0, '#09090b');
        bgGrad.addColorStop(0.5, '#121216');
        bgGrad.addColorStop(1, safePrimary);
        ctx.globalAlpha = 0.85;
        ctx.fillStyle = bgGrad;
        ctx.fillRect(0, 0, W, H);
        ctx.restore();

        // Top-right ambient theme orb using globalAlpha
        ctx.save();
        ctx.globalAlpha = 0.28;
        const orbGrad = ctx.createRadialGradient(W * 0.82, H * 0.18, 20, W * 0.82, H * 0.18, 620);
        orbGrad.addColorStop(0, safePrimary);
        orbGrad.addColorStop(1, 'transparent');
        ctx.fillStyle = orbGrad;
        ctx.fillRect(0, 0, W, H);
        ctx.restore();
      } else if (cardStyle === 'crimson') {
        const bgGrad = ctx.createLinearGradient(0, 0, W, H);
        bgGrad.addColorStop(0, '#09090b');
        bgGrad.addColorStop(0.55, '#1e1024');
        bgGrad.addColorStop(1, '#581c87');
        ctx.fillStyle = bgGrad;
        ctx.fillRect(0, 0, W, H);
      } else {
        const bgGrad = ctx.createLinearGradient(0, 0, W, H);
        bgGrad.addColorStop(0, '#09090b');
        bgGrad.addColorStop(0.6, '#141417');
        bgGrad.addColorStop(1, '#27272a');
        ctx.fillStyle = bgGrad;
        ctx.fillRect(0, 0, W, H);
      }

      // 4. Inner Glass Card Surface & Specular Border
      ctx.save();
      ctx.fillStyle = 'rgba(9, 9, 11, 0.55)';
      ctx.strokeStyle = 'rgba(255, 255, 255, 0.16)';
      ctx.lineWidth = 3;
      ctx.beginPath();
      ctx.roundRect(64, 64, W - 128, H - 128, 48);
      ctx.fill();
      ctx.stroke();
      ctx.restore();

      // 5. Draw Header: High-Res Album Cover + Clean Song Title & Artist
      const artX = 130;
      const artY = 140;
      const artSize = 164;

      ctx.save();
      ctx.beginPath();
      ctx.roundRect(artX, artY, artSize, artSize, 28);
      ctx.clip();
      if (imgLoaded) {
        ctx.drawImage(imgLoaded, artX, artY, artSize, artSize);
      } else {
        ctx.fillStyle = '#27272a';
        ctx.fillRect(artX, artY, artSize, artSize);
      }
      ctx.restore();

      // Subtle border around album cover
      ctx.strokeStyle = 'rgba(255, 255, 255, 0.2)';
      ctx.lineWidth = 2;
      ctx.beginPath();
      ctx.roundRect(artX, artY, artSize, artSize, 28);
      ctx.stroke();

      // Clean Parenthetical Movie/Series suffixes if too long so title looks crisp
      const cleanTrackTitle = track.title.replace(/\s*\(From\s+[^)]+\)/i, '').trim() || track.title;
      ctx.fillStyle = '#ffffff';
      ctx.font = '800 46px Inter, system-ui, sans-serif';
      const titleText = cleanTrackTitle.length > 24 ? `${cleanTrackTitle.slice(0, 24)}…` : cleanTrackTitle;
      ctx.fillText(titleText, artX + artSize + 38, artY + 76);

      ctx.fillStyle = 'rgba(255, 255, 255, 0.68)';
      ctx.font = '600 32px Inter, system-ui, sans-serif';
      const artistText = (track.artist || 'Unknown Artist').slice(0, 32);
      ctx.fillText(artistText, artX + artSize + 38, artY + 126);

      // Divider line below header
      ctx.fillStyle = 'rgba(255, 255, 255, 0.1)';
      ctx.fillRect(130, artY + artSize + 54, W - 260, 2);

      // 6. Opening Quote Mark
      ctx.save();
      ctx.fillStyle = cardStyle === 'theme' ? safePrimary : '#ffffff';
      ctx.globalAlpha = cardStyle === 'theme' ? 0.9 : 0.35;
      ctx.font = '900 130px Georgia, serif';
      ctx.fillText('“', 124, 490);
      ctx.restore();

      // 7. Draw Wrapped Lyric Lines
      const maxTextWidth = W - 260;
      const fontSize = selectedLines.length === 1 ? 68 : selectedLines.length === 2 ? 60 : 52;
      const lineHeight = Math.round(fontSize * 1.38);
      ctx.fillStyle = '#ffffff';
      ctx.font = `800 ${fontSize}px Inter, system-ui, sans-serif`;

      let cursorY = 560;
      for (const rawLine of selectedLines) {
        const words = rawLine.split(' ');
        let currentLine = '';
        for (const word of words) {
          const testLine = currentLine ? `${currentLine} ${word}` : word;
          if (ctx.measureText(testLine).width > maxTextWidth && currentLine) {
            ctx.fillText(currentLine, 130, cursorY);
            currentLine = word;
            cursorY += lineHeight;
          } else {
            currentLine = testLine;
          }
        }
        if (currentLine) {
          ctx.fillText(currentLine, 130, cursorY);
          cursorY += lineHeight + 28;
        }
      }

      // 8. Footer Branding Bar
      ctx.fillStyle = 'rgba(255, 255, 255, 0.1)';
      ctx.fillRect(130, H - 190, W - 260, 2);

      ctx.save();
      ctx.fillStyle = cardStyle === 'theme' ? safePrimary : '#ffffff';
      ctx.beginPath();
      ctx.arc(146, H - 132, 10, 0, Math.PI * 2);
      ctx.fill();
      ctx.restore();

      ctx.fillStyle = 'rgba(255, 255, 255, 0.75)';
      ctx.font = '800 26px Inter, system-ui, sans-serif';
      ctx.fillText('MELØ STUDIO', 172, H - 123);

      ctx.fillStyle = 'rgba(255, 255, 255, 0.45)';
      ctx.font = '600 24px Inter, system-ui, sans-serif';
      ctx.fillText('•   HIGH-FIDELITY AUDIO', 365, H - 123);
    };

    renderCard();
    return () => {
      cancelled = true;
    };
  }, [isOpen, track, selectedLines, cardStyle]);

  if (!isOpen || !track || typeof document === 'undefined') return null;

  const handleDownload = () => {
    const canvas = canvasRef.current;
    if (!canvas) return;
    const url = canvas.toDataURL('image/png');
    const a = document.createElement('a');
    a.href = url;
    a.download = `MELO-Lyrics-${track.title.replace(/[^a-z0-9]/gi, '_')}.png`;
    a.click();
    toast.success('Lyric Quote Card downloaded!');
  };

  const handleCopyImage = async () => {
    const canvas = canvasRef.current;
    if (!canvas) return;
    try {
      const blob = await new Promise<Blob | null>((res) => canvas.toBlob(res, 'image/png'));
      if (blob && navigator.clipboard && (window as any).ClipboardItem) {
        await navigator.clipboard.write([new ClipboardItem({ 'image/png': blob })]);
        setCopied(true);
        toast.success('Lyric Card copied to clipboard!');
        setTimeout(() => setCopied(false), 2000);
      } else {
        handleDownload();
      }
    } catch {
      handleDownload();
    }
  };

  return createPortal(
    <div
      onClick={onClose}
      className="fixed inset-0 z-[9999] flex items-center justify-center p-4 bg-black/75 backdrop-blur-md select-none"
    >
      <div
        onClick={(e) => e.stopPropagation()}
        className="relative w-full max-w-2xl rounded-3xl bg-zinc-950 border border-white/15 shadow-2xl p-6 flex flex-col md:flex-row gap-6 items-center"
      >
        <button
          onClick={onClose}
          className="absolute top-4 right-4 p-2 rounded-full bg-white/5 hover:bg-white/10 text-zinc-400 hover:text-white transition-colors cursor-pointer"
        >
          <X className="w-4 h-4" />
        </button>

        {/* Live Canvas Preview */}
        <div className="w-60 sm:w-64 aspect-[4/5] rounded-2xl overflow-hidden border border-white/15 shadow-2xl bg-zinc-900 shrink-0">
          <canvas ref={canvasRef} className="w-full h-full object-contain" />
        </div>

        {/* Customization Controls */}
        <div className="flex-1 flex flex-col justify-between w-full space-y-5 pr-4">
          <div>
            <div className="flex items-center gap-2 text-primary text-xs font-bold uppercase tracking-wider">
              <Quote className="w-3.5 h-3.5" />
              <span>Lyric Quote Studio</span>
            </div>
            <h3 className="text-lg font-extrabold text-white mt-1 line-clamp-2">{track.title}</h3>
            <p className="text-xs text-zinc-400 truncate mt-0.5">{track.artist}</p>
          </div>

          {/* Number of Lines Selector */}
          <div className="space-y-2">
            <label className="text-xs font-semibold text-zinc-300">Lines to Include</label>
            <div className="flex gap-2">
              {[1, 2, 3].map((n) => (
                <button
                  key={n}
                  onClick={() => setLineCount(n)}
                  className={`flex-1 py-2 rounded-xl text-xs font-bold border transition-colors cursor-pointer ${
                    lineCount === n
                      ? 'bg-primary text-zinc-950 border-primary'
                      : 'bg-white/5 text-zinc-300 border-white/10 hover:bg-white/10'
                  }`}
                >
                  {n} {n === 1 ? 'Line' : 'Lines'}
                </button>
              ))}
            </div>
          </div>

          {/* Card Aesthetic Selector */}
          <div className="space-y-2">
            <label className="text-xs font-semibold text-zinc-300">Backdrop Style</label>
            <div className="flex gap-2">
              {(
                [
                  { id: 'theme', label: 'Theme Glow' },
                  { id: 'obsidian', label: 'Obsidian' },
                  { id: 'crimson', label: 'Midnight' },
                ] as const
              ).map((st) => (
                <button
                  key={st.id}
                  onClick={() => setCardStyle(st.id)}
                  className={`flex-1 py-2 rounded-xl text-xs font-bold border transition-colors cursor-pointer ${
                    cardStyle === st.id
                      ? 'bg-white text-zinc-950 border-white'
                      : 'bg-white/5 text-zinc-300 border-white/10 hover:bg-white/10'
                  }`}
                >
                  {st.label}
                </button>
              ))}
            </div>
          </div>

          {/* Export Buttons */}
          <div className="flex items-center gap-2.5 pt-2">
            <button
              onClick={handleCopyImage}
              className="flex-1 py-2.5 px-4 rounded-xl bg-white/10 hover:bg-white/15 border border-white/15 text-xs font-bold text-white flex items-center justify-center gap-2 transition-transform active:scale-95 cursor-pointer"
            >
              {copied ? <Check className="w-4 h-4 text-emerald-400" /> : <Copy className="w-4 h-4" />}
              <span>{copied ? 'Copied!' : 'Copy Card'}</span>
            </button>
            <button
              onClick={handleDownload}
              className="flex-1 py-2.5 px-4 rounded-xl bg-primary hover:brightness-110 text-zinc-950 text-xs font-bold flex items-center justify-center gap-2 shadow-lg transition-transform active:scale-95 cursor-pointer"
            >
              <Download className="w-4 h-4" />
              <span>Save PNG</span>
            </button>
          </div>
        </div>
      </div>
    </div>,
    document.body
  );
}

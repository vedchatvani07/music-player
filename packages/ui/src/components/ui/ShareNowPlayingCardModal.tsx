import React, { useEffect, useState } from 'react';
import { Check, Copy, Download, Share2, X } from 'lucide-react';
import { toast } from 'sonner';
import { Track, getTrackArt } from '../../store/usePlayerStore';

interface ShareNowPlayingCardModalProps {
  isOpen: boolean;
  onClose: () => void;
  track: Track | null;
  activeLyric?: string | null;
}

async function loadImageSafe(url: string): Promise<HTMLImageElement | null> {
  if (!url) return null;

  // Attempt Tauri-safe binary fetch first so cross-origin artwork never taints canvas export
  try {
    const { fetch: tauriFetch } = await import('@tauri-apps/plugin-http');
    if (typeof tauriFetch === 'function') {
      const res = await tauriFetch(url);
      if (res.ok) {
        const blob = await res.blob();
        const objUrl = URL.createObjectURL(blob);
        return await new Promise<HTMLImageElement | null>((resolve) => {
          const img = new Image();
          img.onload = () => resolve(img);
          img.onerror = () => resolve(null);
          img.src = objUrl;
        });
      }
    }
  } catch {}

  return await new Promise<HTMLImageElement | null>((resolve) => {
    const img = new Image();
    img.crossOrigin = 'anonymous';
    img.onload = () => resolve(img);
    img.onerror = () => resolve(null);
    img.src = url;
  });
}

function drawRoundedRectPath(
  ctx: CanvasRenderingContext2D,
  x: number,
  y: number,
  w: number,
  h: number,
  r: number
) {
  ctx.beginPath();
  ctx.moveTo(x + r, y);
  ctx.lineTo(x + w - r, y);
  ctx.quadraticCurveTo(x + w, y, x + w, y + r);
  ctx.lineTo(x + w, y + h - r);
  ctx.quadraticCurveTo(x + w, y + h, x + w - r, y + h);
  ctx.lineTo(x + r, y + h);
  ctx.quadraticCurveTo(x, y + h, x, y + h - r);
  ctx.lineTo(x, y + r);
  ctx.quadraticCurveTo(x, y, x + r, y);
  ctx.closePath();
}

function wrapTextLines(
  ctx: CanvasRenderingContext2D,
  text: string,
  maxWidth: number,
  maxLines: number
): string[] {
  const words = text.trim().split(/\s+/).filter(Boolean);
  if (words.length === 0) return [];
  const lines: string[] = [];
  let cur = '';
  for (const word of words) {
    const cand = cur ? `${cur} ${word}` : word;
    if (!cur || ctx.measureText(cand).width <= maxWidth) {
      cur = cand;
    } else {
      lines.push(cur);
      cur = word;
      if (lines.length === maxLines - 1) break;
    }
  }
  if (cur && lines.length < maxLines) {
    lines.push(cur);
  }
  if (lines.length === maxLines && words.join(' ').length > lines.join(' ').length) {
    lines[maxLines - 1] = lines[maxLines - 1].replace(/\s*\S*$/, '') + '…';
  }
  return lines;
}

export const ShareNowPlayingCardModal: React.FC<ShareNowPlayingCardModalProps> = ({
  isOpen,
  onClose,
  track,
  activeLyric,
}) => {
  const [previewUrl, setPreviewUrl] = useState<string>('');
  const [isGenerating, setIsGenerating] = useState(false);
  const [copied, setCopied] = useState(false);
  const [cardBlob, setCardBlob] = useState<Blob | null>(null);

  useEffect(() => {
    if (!isOpen || !track) return;

    let cancelled = false;
    setIsGenerating(true);

    const buildCard = async () => {
      const W = 1080;
      const H = 1350;
      const canvas = document.createElement('canvas');
      canvas.width = W;
      canvas.height = H;
      const ctx = canvas.getContext('2d');
      if (!ctx) return;

      // Base matte obsidian background
      ctx.fillStyle = '#07070B';
      ctx.fillRect(0, 0, W, H);

      const artUrl = getTrackArt(track);
      const artImg = await loadImageSafe(artUrl);
      if (cancelled) return;

      if (artImg) {
        // Blurred ambient backdrop
        ctx.save();
        ctx.globalAlpha = 0.42;
        ctx.filter = 'blur(84px) saturate(135%)';
        const scale = Math.max(W / artImg.width, H / artImg.height) * 1.18;
        const dw = artImg.width * scale;
        const dh = artImg.height * scale;
        ctx.drawImage(artImg, (W - dw) * 0.5, (H - dh) * 0.45, dw, dh);
        ctx.restore();
      }

      // Matte-obsidian editorial vignette scrim
      const scrim = ctx.createLinearGradient(0, 0, 0, H);
      scrim.addColorStop(0, 'rgba(7, 7, 11, 0.55)');
      scrim.addColorStop(0.5, 'rgba(7, 7, 11, 0.72)');
      scrim.addColorStop(1, 'rgba(5, 5, 8, 0.94)');
      ctx.fillStyle = scrim;
      ctx.fillRect(0, 0, W, H);

      // Hairline outer inset frame
      ctx.strokeStyle = 'rgba(255, 255, 255, 0.1)';
      ctx.lineWidth = 2;
      drawRoundedRectPath(ctx, 44, 44, W - 88, H - 88, 44);
      ctx.stroke();

      // Album Artwork Card (620x620)
      const coverSize = 620;
      const coverX = (W - coverSize) * 0.5;
      const coverY = 148;

      ctx.save();
      ctx.shadowColor = 'rgba(0, 0, 0, 0.65)';
      ctx.shadowBlur = 48;
      ctx.shadowOffsetY = 24;
      drawRoundedRectPath(ctx, coverX, coverY, coverSize, coverSize, 36);
      ctx.fillStyle = '#121218';
      ctx.fill();
      ctx.restore();

      if (artImg) {
        ctx.save();
        drawRoundedRectPath(ctx, coverX, coverY, coverSize, coverSize, 36);
        ctx.clip();
        ctx.drawImage(artImg, coverX, coverY, coverSize, coverSize);
        ctx.restore();
      }

      ctx.strokeStyle = 'rgba(255, 255, 255, 0.16)';
      ctx.lineWidth = 2;
      drawRoundedRectPath(ctx, coverX, coverY, coverSize, coverSize, 36);
      ctx.stroke();

      // Track Title & Artist
      ctx.textAlign = 'center';
      ctx.fillStyle = '#FFFFFF';
      ctx.font = '800 50px "Inter", "SF Pro Display", system-ui, sans-serif';
      const titleLines = wrapTextLines(ctx, track.title || 'Unknown Song', W - 180, 2);
      let cursorY = coverY + coverSize + 92;
      for (const ln of titleLines) {
        ctx.fillText(ln, W * 0.5, cursorY);
        cursorY += 62;
      }

      ctx.fillStyle = 'rgba(255, 255, 255, 0.62)';
      ctx.font = '500 32px "Inter", "SF Pro Display", system-ui, sans-serif';
      const artistLines = wrapTextLines(ctx, track.artist || 'Unknown Artist', W - 200, 1);
      if (artistLines[0]) {
        ctx.fillText(artistLines[0], W * 0.5, cursorY + 4);
        cursorY += 56;
      }

      // Active Lyric Quote (when available)
      if (activeLyric && activeLyric.trim()) {
        ctx.fillStyle = 'rgba(255, 255, 255, 0.86)';
        ctx.font = '600 30px "Inter", "SF Pro Display", system-ui, sans-serif';
        const lyricLines = wrapTextLines(ctx, `“${activeLyric.trim()}”`, W - 200, 2);
        let lyY = Math.max(cursorY + 34, 1085);
        for (const lLine of lyricLines) {
          ctx.fillText(lLine, W * 0.5, lyY);
          lyY += 42;
        }
      }

      // Footer MELØ Branding
      ctx.strokeStyle = 'rgba(255, 255, 255, 0.1)';
      ctx.lineWidth = 1.5;
      ctx.beginPath();
      ctx.moveTo(120, H - 135);
      ctx.lineTo(W - 120, H - 135);
      ctx.stroke();

      ctx.fillStyle = 'rgba(255, 255, 255, 0.72)';
      ctx.font = '800 28px "Inter", "SF Pro Display", system-ui, sans-serif';
      ctx.fillText('MELØ', W * 0.5, H - 82);

      const dataUrl = canvas.toDataURL('image/png');
      canvas.toBlob((blob) => {
        if (!cancelled) {
          setPreviewUrl(dataUrl);
          setCardBlob(blob);
          setIsGenerating(false);
        }
      }, 'image/png');
    };

    buildCard().catch(() => {
      if (!cancelled) setIsGenerating(false);
    });

    return () => {
      cancelled = true;
    };
  }, [isOpen, track, activeLyric]);

  if (!isOpen || !track) return null;

  const handleCopyImage = async () => {
    if (!cardBlob) return;
    try {
      const ClipboardItemCtor = (window as any).ClipboardItem;
      if (ClipboardItemCtor && navigator.clipboard?.write) {
        await navigator.clipboard.write([new ClipboardItemCtor({ 'image/png': cardBlob })]);
        setCopied(true);
        toast.success('Song card copied to clipboard');
        setTimeout(() => setCopied(false), 2000);
        return;
      }
      toast.info('Use Save PNG to download your card');
    } catch {
      toast.error('Could not copy image to clipboard');
    }
  };

  const handleDownloadPng = () => {
    if (!previewUrl) return;
    const safeName = (track.title || 'melo-track')
      .replace(/[^a-zA-Z0-9 _-]+/g, '')
      .trim()
      .replace(/\s+/g, '-');
    const link = document.createElement('a');
    link.href = previewUrl;
    link.download = `${safeName || 'now-playing'}-melo.png`;
    document.body.appendChild(link);
    link.click();
    document.body.removeChild(link);
    toast.success('Song card saved');
  };

  return (
    <div
      className="fixed inset-0 z-[110] bg-black/80 backdrop-blur-md flex items-center justify-center p-4 select-none animate-in fade-in duration-200"
      onClick={onClose}
    >
      <div
        className="relative w-full max-w-[430px] max-w-[92vw] max-h-[85vh] overflow-y-auto rounded-3xl bg-[#0A0A0F] border border-white/10 p-5 shadow-2xl space-y-4"
        onClick={(e) => e.stopPropagation()}
      >
        <div className="flex items-center justify-between">
          <div className="flex items-center gap-2">
            <Share2 className="w-4 h-4 text-primary" />
            <h2 className="text-sm font-bold text-white tracking-tight">Share Song Card</h2>
          </div>
          <button
            type="button"
            onClick={onClose}
            className="p-1.5 rounded-full text-zinc-400 hover:text-white hover:bg-white/10 transition-colors cursor-pointer"
          >
            <X className="w-4 h-4" />
          </button>
        </div>

        <div className="relative aspect-[4/5] w-full rounded-2xl overflow-hidden bg-zinc-950 border border-white/10 flex items-center justify-center">
          {isGenerating || !previewUrl ? (
            <div className="text-xs text-zinc-400 animate-pulse">Creating card...</div>
          ) : (
            <img
              src={previewUrl}
              alt={`${track.title} song card`}
              className="w-full h-full object-contain"
            />
          )}
        </div>

        <div className="grid grid-cols-2 gap-2.5">
          <button
            type="button"
            disabled={!cardBlob || isGenerating}
            onClick={handleCopyImage}
            className="flex items-center justify-center gap-2 py-2.5 px-4 rounded-xl bg-white/10 hover:bg-white/15 text-white text-xs font-semibold transition-all disabled:opacity-50 cursor-pointer"
          >
            {copied ? <Check className="w-3.5 h-3.5 text-emerald-400" /> : <Copy className="w-3.5 h-3.5" />}
            <span>{copied ? 'Copied' : 'Copy Image'}</span>
          </button>

          <button
            type="button"
            disabled={!previewUrl || isGenerating}
            onClick={handleDownloadPng}
            className="flex items-center justify-center gap-2 py-2.5 px-4 rounded-xl bg-white text-zinc-950 hover:bg-zinc-200 text-xs font-bold transition-all disabled:opacity-50 cursor-pointer"
          >
            <Download className="w-3.5 h-3.5" />
            <span>Save PNG</span>
          </button>
        </div>
      </div>
    </div>
  );
};

'use client';

import React from 'react';
import {
  ActiveDownloadEntry,
  formatDownloadMegabytes,
} from '../../store/useDownloadProgressStore';

interface DownloadProgressRingProps {
  progress: ActiveDownloadEntry;
  compact?: boolean;
  className?: string;
}

export const DownloadProgressRing: React.FC<DownloadProgressRingProps> = ({
  progress,
  compact = false,
  className = '',
}) => {
  const size = compact ? 18 : 22;
  const strokeWidth = 2.4;
  const radius = (size - strokeWidth) / 2;
  const circumference = 2 * Math.PI * radius;
  const hasKnownTotal = progress.totalBytes > 0;
  const pct = hasKnownTotal ? Math.min(100, Math.max(2, progress.percent)) : 35;
  const dashOffset = circumference - (pct / 100) * circumference;

  const isFlac = progress.kind === 'flac';
  const ringColor = isFlac ? '#34d399' : '#22d3ee';
  const mbText = formatDownloadMegabytes(progress.bytesDownloaded, progress.totalBytes);

  return (
    <div
      className={`inline-flex items-center gap-1.5 px-2 py-0.5 rounded-full bg-zinc-950/90 border border-white/15 backdrop-blur-md text-[10px] font-mono text-zinc-200 shadow-sm ${className}`}
      title={`Downloading ${isFlac ? 'FLAC' : 'Offline'}: ${mbText}`}
    >
      <svg
        width={size}
        height={size}
        viewBox={`0 0 ${size} ${size}`}
        className={`shrink-0 ${!hasKnownTotal ? 'animate-spin' : '-rotate-90'}`}
      >
        <circle
          cx={size / 2}
          cy={size / 2}
          r={radius}
          fill="none"
          stroke="rgba(255,255,255,0.16)"
          strokeWidth={strokeWidth}
        />
        <circle
          cx={size / 2}
          cy={size / 2}
          r={radius}
          fill="none"
          stroke={ringColor}
          strokeWidth={strokeWidth}
          strokeLinecap="round"
          strokeDasharray={circumference}
          strokeDashoffset={dashOffset}
          style={{ transition: 'stroke-dashoffset 120ms linear' }}
        />
      </svg>
      <span className="whitespace-nowrap leading-none">{mbText}</span>
    </div>
  );
};

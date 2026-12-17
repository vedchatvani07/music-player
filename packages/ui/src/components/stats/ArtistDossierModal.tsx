'use client';

import React from 'react';
import { createPortal } from 'react-dom';
import { Calendar, Disc, ExternalLink, Flame, Play, SkipForward, Trophy, X } from 'lucide-react';
import type { Track } from '../../store/usePlayerStore';
import type { ArtistDossierStats } from '../../lib/hardcoreStatsEngine';

export function ArtistDossierModal({
  isOpen,
  onClose,
  dossier,
  onPlayTrack,
  onOpenArtistPage,
}: {
  isOpen: boolean;
  onClose: () => void;
  dossier: ArtistDossierStats | null;
  onPlayTrack: (track: Track) => void;
  onOpenArtistPage: (artistName: string) => void;
}) {
  if (!isOpen || !dossier || typeof document === 'undefined') return null;

  const formatDate = (ms: number | null) => {
    if (!ms) return '—';
    try {
      return new Date(ms).toLocaleDateString(undefined, {
        month: 'short',
        day: 'numeric',
        year: 'numeric',
      });
    } catch {
      return '—';
    }
  };

  return createPortal(
    <div className="fixed inset-0 z-[9999] bg-black/80 backdrop-blur-sm flex items-center justify-center p-4 select-none">
      <div className="w-full max-w-xl rounded-2xl bg-zinc-900 border border-white/10 p-6 space-y-5 shadow-2xl max-h-[86vh] flex flex-col">
        <div className="flex items-start justify-between gap-4">
          <div className="flex items-center gap-3.5 min-w-0">
            <div className="w-14 h-14 rounded-full overflow-hidden bg-zinc-800 border border-white/15 shrink-0">
              {dossier.thumbnail ? (
                <img
                  src={dossier.thumbnail}
                  alt={dossier.name}
                  className="w-full h-full object-cover"
                />
              ) : (
                <div className="w-full h-full flex items-center justify-center">
                  <Disc className="w-6 h-6 text-zinc-500" />
                </div>
              )}
            </div>
            <div className="min-w-0">
              <p className="text-[11px] font-bold uppercase tracking-widest text-amber-400">
                Artist Telemetry
              </p>
              <h2 className="text-xl font-black text-white truncate">{dossier.name}</h2>
            </div>
          </div>
          <button
            type="button"
            onClick={onClose}
            className="p-1.5 rounded-full hover:bg-white/10 text-zinc-400 hover:text-white cursor-pointer"
            aria-label="Close artist dossier"
          >
            <X className="w-4 h-4" />
          </button>
        </div>

        <div className="grid grid-cols-2 sm:grid-cols-4 gap-2.5">
          <div className="p-3 rounded-xl bg-zinc-950 border border-white/10">
            <p className="text-[10px] font-semibold uppercase text-zinc-400">Listened</p>
            <p className="text-lg font-black text-white tabular-nums mt-0.5">
              {dossier.totalMinutes}m
            </p>
          </div>
          <div className="p-3 rounded-xl bg-zinc-950 border border-white/10">
            <p className="text-[10px] font-semibold uppercase text-zinc-400">Streams</p>
            <p className="text-lg font-black text-amber-300 tabular-nums mt-0.5">
              {dossier.totalPlays}x
            </p>
          </div>
          <div className="p-3 rounded-xl bg-zinc-950 border border-white/10">
            <p className="text-[10px] font-semibold uppercase text-zinc-400">Completion</p>
            <p className="text-lg font-black text-emerald-400 tabular-nums mt-0.5">
              {dossier.completionRatePct !== null ? `${dossier.completionRatePct}%` : '—'}
            </p>
          </div>
          <div className="p-3 rounded-xl bg-zinc-950 border border-white/10">
            <p className="text-[10px] font-semibold uppercase text-zinc-400">Early Skip</p>
            <p className="text-lg font-black text-zinc-200 tabular-nums mt-0.5 flex items-center gap-1">
              <SkipForward className="w-3.5 h-3.5 text-zinc-400" />
              {dossier.skipRatePct !== null ? `${dossier.skipRatePct}%` : '—'}
            </p>
          </div>
        </div>

        <div className="flex flex-wrap items-center justify-between gap-2 px-3.5 py-2.5 rounded-xl bg-zinc-950/70 border border-white/10 text-xs text-zinc-400">
          <span className="inline-flex items-center gap-1.5">
            <Calendar className="w-3.5 h-3.5 text-amber-400" />
            First heard: <strong className="text-zinc-200">{formatDate(dossier.firstHeardAtMs)}</strong>
          </span>
          <span className="inline-flex items-center gap-1.5">
            <Flame className="w-3.5 h-3.5 text-emerald-400" />
            Latest spin: <strong className="text-zinc-200">{formatDate(dossier.lastHeardAtMs)}</strong>
          </span>
        </div>

        <div className="space-y-2 flex-1 overflow-y-auto pr-1">
          <div className="flex items-center justify-between text-xs font-bold text-zinc-300">
            <span className="inline-flex items-center gap-1.5">
              <Trophy className="w-3.5 h-3.5 text-amber-400" />
              Top Tracks From {dossier.name}
            </span>
            <span className="text-[11px] text-zinc-500">Plays · Minutes</span>
          </div>
          {dossier.topTracks.map((row, idx) => (
            <button
              key={`${row.trackId}-${idx}`}
              type="button"
              onClick={() => onPlayTrack(row.track)}
              className="w-full flex items-center justify-between gap-3 p-2.5 rounded-xl bg-zinc-950/80 hover:bg-zinc-800/80 border border-white/5 text-left transition-colors cursor-pointer group"
            >
              <div className="flex items-center gap-3 min-w-0">
                <span className="text-xs font-bold text-zinc-500 w-5 text-center tabular-nums">
                  {idx + 1}
                </span>
                {row.track.albumArt ? (
                  <img
                    src={row.track.albumArt}
                    alt={row.track.title}
                    className="w-9 h-9 rounded-lg object-cover shrink-0"
                  />
                ) : (
                  <div className="w-9 h-9 rounded-lg bg-zinc-800 shrink-0" />
                )}
                <div className="min-w-0">
                  <p className="text-xs font-bold text-white truncate group-hover:text-amber-300">
                    {row.track.title}
                  </p>
                  <p className="text-[11px] text-zinc-400 truncate">
                    {row.track.album || row.track.artist}
                  </p>
                </div>
              </div>
              <div className="flex items-center gap-2.5 shrink-0 text-xs font-semibold tabular-nums text-zinc-300">
                <span>{row.plays}x</span>
                <span className="text-emerald-400">{row.minutes}m</span>
                <Play className="w-3.5 h-3.5 text-zinc-400 group-hover:text-white fill-current" />
              </div>
            </button>
          ))}
        </div>

        <div className="flex items-center justify-between gap-2 pt-2 border-t border-white/10">
          <button
            type="button"
            onClick={() => {
              onClose();
              onOpenArtistPage(dossier.name);
            }}
            className="px-4 py-2 rounded-full bg-white/10 hover:bg-white/20 text-xs font-semibold text-white inline-flex items-center gap-1.5 cursor-pointer"
          >
            <ExternalLink className="w-3.5 h-3.5" />
            <span>Open Artist Page</span>
          </button>
          <button
            type="button"
            onClick={onClose}
            className="px-5 py-2 rounded-full bg-amber-400 text-zinc-950 font-bold text-xs cursor-pointer"
          >
            Done
          </button>
        </div>
      </div>
    </div>,
    document.body
  );
}

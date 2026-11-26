'use client';

import React from 'react';
import { Search, LayoutGrid, List, Pin, X, ArrowUpDown } from 'lucide-react';

export type CollectionSortBy = 'default' | 'title' | 'artist' | 'duration';
export type CollectionViewMode = 'grid' | 'table';

interface CollectionToolbarProps {
  filterQuery: string;
  onFilterChange: (q: string) => void;
  sortBy: CollectionSortBy;
  onSortChange: (sort: CollectionSortBy) => void;
  viewMode: CollectionViewMode;
  onViewModeChange: (mode: CollectionViewMode) => void;
  isPinned?: boolean;
  onTogglePin?: () => void;
  totalCount: number;
}

export function CollectionToolbar({
  filterQuery,
  onFilterChange,
  sortBy,
  onSortChange,
  viewMode,
  onViewModeChange,
  isPinned,
  onTogglePin,
  totalCount,
}: CollectionToolbarProps) {
  return (
    <div className="flex flex-wrap items-center justify-between gap-3 py-2.5 px-3.5 rounded-2xl bg-white/[0.03] border border-white/10">
      {/* Left: Instant Filter Input */}
      <div className="relative flex items-center flex-1 min-w-[200px] max-w-xs">
        <Search className="w-3.5 h-3.5 text-zinc-400 absolute left-3 pointer-events-none" />
        <input
          type="text"
          value={filterQuery}
          onChange={(e) => onFilterChange(e.target.value)}
          placeholder={`Filter ${totalCount} tracks by title or artist...`}
          className="w-full pl-8 pr-7 py-1.5 rounded-xl bg-black/40 border border-white/10 text-xs text-white placeholder-zinc-500 focus:outline-none focus:border-primary transition-colors"
        />
        {filterQuery && (
          <button
            onClick={() => onFilterChange('')}
            className="absolute right-2 text-zinc-400 hover:text-white cursor-pointer"
          >
            <X className="w-3.5 h-3.5" />
          </button>
        )}
      </div>

      {/* Right: Sort Pills, Pin Button, and Grid/Table View Switcher */}
      <div className="flex items-center gap-2 flex-wrap">
        <div className="flex items-center gap-1 bg-black/40 border border-white/10 rounded-xl p-1">
          <ArrowUpDown className="w-3 h-3 text-zinc-400 ml-1.5 mr-0.5" />
          {(
            [
              { id: 'default', label: 'Default' },
              { id: 'title', label: 'Title' },
              { id: 'artist', label: 'Artist' },
              { id: 'duration', label: 'Length' },
            ] as const
          ).map((s) => (
            <button
              key={s.id}
              onClick={() => onSortChange(s.id)}
              className={`px-2.5 py-1 rounded-lg text-[11px] font-semibold transition-colors cursor-pointer ${
                sortBy === s.id
                  ? 'bg-primary text-zinc-950 font-bold'
                  : 'text-zinc-400 hover:text-white'
              }`}
            >
              {s.label}
            </button>
          ))}
        </div>

        {onTogglePin && (
          <button
            onClick={onTogglePin}
            className={`px-3 py-1.5 rounded-xl border text-xs font-semibold flex items-center gap-1.5 transition-colors cursor-pointer ${
              isPinned
                ? 'bg-primary/20 border-primary text-primary'
                : 'bg-black/40 border-white/10 text-zinc-300 hover:text-white'
            }`}
            title={isPinned ? 'Unpin from Sidebar' : 'Pin to Sidebar'}
          >
            <Pin className="w-3.5 h-3.5" />
            <span>{isPinned ? 'Pinned' : 'Pin'}</span>
          </button>
        )}

        <div className="flex items-center bg-black/40 border border-white/10 rounded-xl p-1">
          <button
            onClick={() => onViewModeChange('grid')}
            className={`p-1.5 rounded-lg transition-colors cursor-pointer ${
              viewMode === 'grid' ? 'bg-white/15 text-white' : 'text-zinc-400 hover:text-white'
            }`}
            title="Vinyl Gatefold Grid"
          >
            <LayoutGrid className="w-3.5 h-3.5" />
          </button>
          <button
            onClick={() => onViewModeChange('table')}
            className={`p-1.5 rounded-lg transition-colors cursor-pointer ${
              viewMode === 'table' ? 'bg-white/15 text-white' : 'text-zinc-400 hover:text-white'
            }`}
            title="Compact Studio Table"
          >
            <List className="w-3.5 h-3.5" />
          </button>
        </div>
      </div>
    </div>
  );
}

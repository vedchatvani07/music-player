/* Hallmark · genre: atmospheric · macrostructure: Asymmetrical Shelf · design-system: design.md · designed-as-app */
import React, { useState, useEffect, useRef } from 'react';
import {
  useSuggestMusic,
  useCategorizedSearch,
  type MusicSuggestion,
  TrackCard,
  TrackMenu,
  ArtistCard,
  AlbumCard,
  usePlayerStore,
  Track,
  useOfflineModeStore,
  useNavigationStore,
  warmupStandbyTrack,
  rememberAlbumMetadata,
  useFavorites,
  usePlaylists,
  buildLibraryFirstSeeds,
  sqliteGetHistory,
  isTauriEnvironment,
  selectTopResult,
  resolveSpellingSuggestion,
  matchLocalLibrarySuggestions,
  buildLocalSearchSuggestions,
  loadRecentSearchQueries,
  recordRecentSearchQuery,
  SEARCH_SUGGEST_DEBOUNCE_MS,
  SEARCH_SUGGEST_MAX_ITEMS,
  startTrackRadio,
} from '@melo/ui';
import Link from '../../../../packages/ui/src/shims/link';
import { useRouter, useSearchParams } from '../../../../packages/ui/src/shims/navigation';
import {
  Search as SearchIcon,
  X,
  Loader2,
  Music2,
  ArrowUpLeft,
  ChevronRight,
  Disc3,
  ListMusic,
  Play,
  Sparkles,
  TrendingUp,
  History,
  Radio,
  WifiOff,
} from 'lucide-react';
import { motion, AnimatePresence } from 'framer-motion';

type SearchCategory = 'all' | 'songs' | 'albums' | 'artists' | 'playlists' | 'song' | 'album' | 'artist' | 'playlist';

const CATEGORIES: { id: SearchCategory; label: string }[] = [
  { id: 'all', label: 'All' },
  { id: 'songs', label: 'Songs' },
  { id: 'albums', label: 'Albums' },
  { id: 'artists', label: 'Artists' },
  { id: 'playlists', label: 'Community Playlists' },
];

function useDebounce<T>(value: T, delay: number): T {
  const [debouncedValue, setDebouncedValue] = useState<T>(value);
  useEffect(() => {
    const timer = setTimeout(() => setDebouncedValue(value), delay);
    return () => clearTimeout(timer);
  }, [value, delay]);
  return debouncedValue;
}

export function SearchPage() {
  const searchParams = useSearchParams();
  const initialQuery = searchParams.get('q') || '';
  const router = useRouter();

  const [query, setQuery] = useState(initialQuery);
  const [searchTrigger, setSearchTrigger] = useState(initialQuery);
  const [suppressedSpellingQueries, setSuppressedSpellingQueries] = useState<Record<string, boolean>>({});
  const [category, setCategory] = useState<SearchCategory>('all');
  const [showSuggestions, setShowSuggestions] = useState(false);
  const [selectedIndex, setSelectedIndex] = useState<number>(-1);
  const inputRef = useRef<HTMLInputElement>(null);
  const suggestionsRef = useRef<HTMLDivElement>(null);

  const { setQueue } = usePlayerStore();
  const effectiveOfflineMode = useOfflineModeStore((s) => s.effectiveOfflineMode);
  const { data: favoritesList } = useFavorites();
  const { data: playlistsList } = usePlaylists();
  const [recentHistory, setRecentHistory] = useState<Track[]>([]);

  useEffect(() => {
    if (!isTauriEnvironment()) return;
    sqliteGetHistory(60)
      .then((hist) => {
        if (Array.isArray(hist)) setRecentHistory(hist);
      })
      .catch(() => {});
  }, []);

  const discoverySeeds = React.useMemo(
    () =>
      buildLibraryFirstSeeds({
        history: recentHistory,
        favorites: favoritesList || [],
        playlists: playlistsList || [],
        fallbackArtists: ['Arijit Singh', 'Punjabi Hits', 'Lo-Fi Chill', 'Global Top 50', 'Hip Hop'],
        maxArtists: 5,
      }),
    [recentHistory, favoritesList, playlistsList]
  );

  const debouncedQuery = useDebounce(query, SEARCH_SUGGEST_DEBOUNCE_MS);
  const { data: suggestions, isLoading: isSuggestionsLoading } = useSuggestMusic(debouncedQuery);
  const { data: submittedSuggest } = useSuggestMusic(searchTrigger);
  const { data: results, isLoading: isResultsLoading } = useCategorizedSearch(searchTrigger, category);

  const localDropdownEntries = React.useMemo(() => {
    const matchedTracks = matchLocalLibrarySuggestions(query, favoritesList || [], recentHistory, 2);
    const localExtra = buildLocalSearchSuggestions({
      query,
      favorites: favoritesList || [],
      history: recentHistory,
      playlists: playlistsList || [],
      recentSearches: loadRecentSearchQueries(),
      limit: 3,
    });
    return { matchedTracks, localExtra };
  }, [query, favoritesList, recentHistory, playlistsList, searchTrigger]);

  type DropdownSuggestionItem =
    | { kind: 'local'; track: Track }
    | { kind: 'remote'; suggestion: MusicSuggestion };

  const combinedSuggestions = React.useMemo<DropdownSuggestionItem[]>(() => {
    if (query.trim().length < 2) return [];
    const items: DropdownSuggestionItem[] = [];
    const seenTexts = new Set<string>();

    for (const track of localDropdownEntries.matchedTracks.slice(0, 2)) {
      const label = (track.title || '').toLowerCase().trim();
      if (label && !seenTexts.has(label)) {
        seenTexts.add(label);
        items.push({ kind: 'local', track });
      }
    }

    for (const extra of localDropdownEntries.localExtra) {
      if (items.length >= SEARCH_SUGGEST_MAX_ITEMS) break;
      const key = extra.text.toLowerCase().trim();
      if (!key || seenTexts.has(key)) continue;
      seenTexts.add(key);
      if (extra.track) {
        items.push({ kind: 'local', track: extra.track });
      } else {
        items.push({ kind: 'remote', suggestion: { type: 'query', text: extra.text } });
      }
    }

    for (const suggestion of suggestions || []) {
      if (items.length >= SEARCH_SUGGEST_MAX_ITEMS) break;
      const label = (suggestion.type === 'query' ? suggestion.text : suggestion.title || '').toLowerCase().trim();
      if (!label || seenTexts.has(label)) continue;
      seenTexts.add(label);
      items.push({ kind: 'remote', suggestion });
    }

    return items.slice(0, SEARCH_SUGGEST_MAX_ITEMS);
  }, [query, localDropdownEntries, suggestions]);

  const topSubmittedAutoTerm = React.useMemo(() => {
    if (!submittedSuggest || submittedSuggest.length === 0) return null;
    const first = submittedSuggest[0];
    return first.type === 'query' ? first.text : first.title;
  }, [submittedSuggest]);

  const rawSpellingFix = React.useMemo(() => {
    if (!searchTrigger || isResultsLoading || !results) return null;
    return resolveSpellingSuggestion(searchTrigger, topSubmittedAutoTerm, results.artists || []);
  }, [searchTrigger, isResultsLoading, results, topSubmittedAutoTerm]);

  const isSpellingSuppressed = Boolean(
    searchTrigger && suppressedSpellingQueries[searchTrigger.toLowerCase().trim()]
  );

  const correctedQueryToFetch =
    rawSpellingFix && !isSpellingSuppressed && rawSpellingFix.suggestedQuery.toLowerCase() !== searchTrigger.toLowerCase()
      ? rawSpellingFix.suggestedQuery
      : '';

  const { data: correctedResults, isLoading: isCorrectedLoading } = useCategorizedSearch(
    correctedQueryToFetch,
    category
  );

  const usingCorrectedResults = Boolean(
    correctedQueryToFetch &&
      correctedResults &&
      ((correctedResults.artists?.length || 0) > 0 || (correctedResults.songs?.length || 0) > 0)
  );

  const activeResults = usingCorrectedResults ? correctedResults : results;
  const activeSearchQuery = usingCorrectedResults ? correctedQueryToFetch : searchTrigger;

  // Speculative prefetching: immediate top result stream preheating (<15ms instant play)
  useEffect(() => {
    if (!activeResults) return;

    // 1. Identify primary top target track (song topResult or songs[0])
    const isTopResultSong =
      activeResults.topResult &&
      (activeResults.topResult.type === 'song' || activeResults.topResult.providerTrackId);

    const primaryTarget: any = isTopResultSong
      ? activeResults.topResult
      : activeResults.songs?.[0];

    if (primaryTarget) {
      // Exclusively preheat standby audio element for the #1 top match!
      warmupStandbyTrack(primaryTarget, { isSoleStandby: true });
    }

    // 2. Silently preheat backend RAM buffer for secondary songs without touching standby element
    if (activeResults.songs && activeResults.songs.length > 1) {
      activeResults.songs.slice(1, 4).forEach((track) => {
        warmupStandbyTrack(track, { isSoleStandby: false });
      });
    }
  }, [activeResults]);

  useEffect(() => {
    if (initialQuery && initialQuery !== searchTrigger) {
      setQuery(initialQuery);
      setSearchTrigger(initialQuery);
    }
  }, [initialQuery]);

  useEffect(() => {
    function handleClickOutside(e: MouseEvent) {
      if (
        suggestionsRef.current &&
        !suggestionsRef.current.contains(e.target as Node) &&
        inputRef.current &&
        !inputRef.current.contains(e.target as Node)
      ) {
        setShowSuggestions(false);
      }
    }
    document.addEventListener('mousedown', handleClickOutside);
    return () => document.removeEventListener('mousedown', handleClickOutside);
  }, []);

  const handleSearchSubmit = (searchTerm: string) => {
    const trimmed = searchTerm.trim();
    if (!trimmed) return;
    recordRecentSearchQuery(trimmed);
    setSearchTrigger(trimmed);
    setShowSuggestions(false);
    setSelectedIndex(-1);
    router.push(`/search?q=${encodeURIComponent(trimmed)}`);
  };

  const handleSelectDropdownItem = (entry: DropdownSuggestionItem) => {
    if (entry.kind === 'local') {
      const title = entry.track.title;
      setQuery(title);
      handleSearchSubmit(title);
      return;
    }
    const item = entry.suggestion;
    const val = item.type === 'query' ? item.text : item.title;
    setQuery(val);
    handleSearchSubmit(val);
  };

  const handleKeyDown = (e: React.KeyboardEvent) => {
    const list = combinedSuggestions;
    if (!showSuggestions || list.length === 0) {
      if (e.key === 'Enter') {
        e.preventDefault();
        handleSearchSubmit(query);
      }
      return;
    }

    if (e.key === 'ArrowDown' || e.key === 'ArrowUp') {
      e.preventDefault();
      const nextIdx = e.key === 'ArrowDown'
        ? (selectedIndex < list.length - 1 ? selectedIndex + 1 : 0)
        : (selectedIndex > 0 ? selectedIndex - 1 : list.length - 1);
      setSelectedIndex(nextIdx);

      const entry = list[nextIdx];
      if (!effectiveOfflineMode) {
        if (entry?.kind === 'local') {
          warmupStandbyTrack(entry.track, { isSoleStandby: true });
        } else if (
          entry?.kind === 'remote' &&
          entry.suggestion.type !== 'query' &&
          ((entry.suggestion as any).providerTrackId || (entry.suggestion as any).id)
        ) {
          warmupStandbyTrack({
            ...entry.suggestion,
            providerTrackId: (entry.suggestion as any).providerTrackId || (entry.suggestion as any).id,
          } as any, { isSoleStandby: true });
        }
      }
    } else if (e.key === 'Enter') {
      e.preventDefault();
      if (selectedIndex >= 0 && selectedIndex < list.length) {
        handleSelectDropdownItem(list[selectedIndex]);
      } else {
        handleSearchSubmit(query);
      }
    } else if (e.key === 'Escape') {
      setShowSuggestions(false);
      setSelectedIndex(-1);
    }
  };

  const songs = activeResults?.songs || [];
  const albums = activeResults?.albums || [];
  const artists = activeResults?.artists || [];
  const playlists = activeResults?.playlists || [];

  const rankedTop = React.useMemo(() => {
    if (category !== 'all') return null;
    const selected = selectTopResult({
      query: activeSearchQuery,
      songs,
      artists,
      albums,
      playlists,
      fallbackTopResult: activeResults?.topResult
        ? {
            type: (activeResults.topResult.type as 'song' | 'artist' | 'album' | 'playlist') || 'song',
            data: activeResults.topResult,
          }
        : null,
    });
    if (!selected) return null;
    return {
      ...selected.data,
      type: selected.type,
    };
  }, [category, activeSearchQuery, songs, artists, albums, playlists, activeResults]);

  const topResult = rankedTop;

  const handleTopResultClick = () => {
    if (!topResult) return;
    const isArtist = topResult.type === 'artist' || (!topResult.providerTrackId && !topResult.albumArt && (topResult.subscribers || topResult.name));
    
    if (isArtist) {
      const artistKey = topResult.name || topResult.id || topResult.title;
      if (artistKey) {
        router.push(`/artist/${encodeURIComponent(artistKey)}`);
      }
    } else if (topResult.type === 'album') {
      const albumKey = topResult.id || (topResult as any).browseId;
      if (albumKey) {
        const meta = {
          id: albumKey,
          title: topResult.title || topResult.name || '',
          artist: topResult.artist,
          coverUrl: topResult.thumbnail || topResult.albumArt,
          thumbnail: topResult.thumbnail || topResult.albumArt,
        };
        rememberAlbumMetadata(meta);
        router.push(`/album/${encodeURIComponent(albumKey)}`, { album: meta });
      }
    } else if (topResult.type === 'playlist') {
      const plKey = topResult.id || (topResult as any).browseId;
      if (plKey) {
        router.push(`/library/${encodeURIComponent(plKey)}`);
      }
    } else if (topResult.providerTrackId || topResult.type === 'song') {
      if (songs.length > 0) {
        setQueue(songs, 0, { type: 'custom', name: `Search: ${searchTrigger}` });
      }
    } else {
      const fallbackKey = topResult.name || topResult.title;
      if (fallbackKey) {
        router.push(`/artist/${encodeURIComponent(fallbackKey)}`);
      }
    }
  };

  return (
    <motion.div 
      initial={{ opacity: 0, y: 15 }} 
      animate={{ opacity: 1, y: 0 }} 
      exit={{ opacity: 0 }} 
      transition={{ duration: 0.25 }}
      className="p-4 sm:p-8 lg:p-10 pb-36 max-w-7xl mx-auto space-y-8 select-none"
    >
      {/* ── Search Bar Section ────────────────────────────────────────── */}
      <div className="relative max-w-3xl">
        <div className="relative flex items-center">
          <SearchIcon className="absolute left-4 w-5 h-5 text-zinc-400 pointer-events-none" />
          <input
            ref={inputRef}
            type="text"
            value={query}
            onChange={(e) => {
              setQuery(e.target.value);
              setShowSuggestions(true);
            }}
            onFocus={() => setShowSuggestions(true)}
            onKeyDown={handleKeyDown}
            placeholder="Search songs, artists, albums, or playlists..."
            className="w-full pl-12 pr-12 py-3.5 bg-white/10 border border-white/15 rounded-2xl text-white placeholder-zinc-400 focus:outline-none focus:border-primary/70 focus:bg-white/15 text-base shadow-xl transition-all"
          />
          {query && (
            <button
              onClick={() => {
                setQuery('');
                setSearchTrigger('');
                inputRef.current?.focus();
              }}
              className="absolute right-4 p-1 text-zinc-400 hover:text-white transition-colors"
            >
              <X className="w-4 h-4" />
            </button>
          )}
        </div>

        {effectiveOfflineMode && (
          <div className="mt-2.5 inline-flex items-center gap-2 px-3 py-1 rounded-full bg-white/[0.06] border border-white/10 text-xs text-zinc-300">
            <WifiOff className="w-3.5 h-3.5 text-zinc-300 shrink-0" />
            <span>Offline · Showing matching downloaded and local tracks</span>
          </div>
        )}

        {/* Live Suggestions Dropdown (Up to 6 Autocomplete + 2 Local Library Matches) */}
        <AnimatePresence>
          {showSuggestions && combinedSuggestions.length > 0 && (
            <motion.div
              ref={suggestionsRef}
              initial={{ opacity: 0, y: -5 }}
              animate={{ opacity: 1, y: 0 }}
              exit={{ opacity: 0, y: -5 }}
              className="absolute left-0 right-0 top-full mt-2 bg-zinc-950/95 border border-white/15 rounded-2xl shadow-2xl backdrop-blur-2xl overflow-hidden z-50 p-2 space-y-1"
            >
              {combinedSuggestions.map((entry, idx) => {
                const isSelected = selectedIndex === idx;

                if (entry.kind === 'local') {
                  const track = entry.track;
                  return (
                    <div
                      key={`local-${track.id}-${idx}`}
                      onMouseEnter={() => {
                        setSelectedIndex(idx);
                        if (!effectiveOfflineMode) {
                          warmupStandbyTrack(track, { isSoleStandby: true });
                        }
                      }}
                      onClick={() => handleSelectDropdownItem(entry)}
                      className={`flex items-center justify-between px-3 py-2.5 rounded-xl cursor-pointer text-sm transition-all ${
                        isSelected ? 'bg-primary/20 text-white' : 'text-zinc-200 hover:bg-white/10 hover:text-white'
                      }`}
                    >
                      <div className="flex items-center gap-3 min-w-0">
                        <History className="w-4 h-4 text-primary shrink-0" />
                        <span className="truncate font-medium">
                          {track.title} {track.artist ? `• ${track.artist}` : ''}
                        </span>
                      </div>
                      <span className="text-[10px] uppercase tracking-wider font-semibold text-primary/90 bg-primary/10 px-2 py-0.5 rounded-full shrink-0 ml-2">
                        In Library
                      </span>
                    </div>
                  );
                }

                const item = entry.suggestion;
                const displayText = item.type === 'query' ? item.text : `${item.title} • ${item.artist}`;
                return (
                  <div
                    key={`remote-${idx}`}
                    onMouseEnter={() => {
                      setSelectedIndex(idx);
                      if (!effectiveOfflineMode && item.type !== 'query' && ((item as any).providerTrackId || (item as any).id)) {
                        warmupStandbyTrack({
                          ...item,
                          providerTrackId: (item as any).providerTrackId || (item as any).id,
                        } as any, { isSoleStandby: true });
                      }
                    }}
                    onClick={() => handleSelectDropdownItem(entry)}
                    className={`flex items-center justify-between px-3 py-2.5 rounded-xl cursor-pointer text-sm transition-all ${
                      isSelected ? 'bg-primary/20 text-white' : 'text-zinc-300 hover:bg-white/10 hover:text-white'
                    }`}
                  >
                    <div className="flex items-center gap-3 truncate">
                      {item.type === 'query' ? (
                        <SearchIcon className="w-4 h-4 text-zinc-500 shrink-0" />
                      ) : (
                        <Music2 className="w-4 h-4 text-primary shrink-0" />
                      )}
                      <span className="truncate">{displayText}</span>
                    </div>
                    <button
                      type="button"
                      onClick={(e) => {
                        e.stopPropagation();
                        const fillText = item.type === 'query' ? item.text : item.title;
                        setQuery(fillText);
                        setShowSuggestions(true);
                        inputRef.current?.focus();
                      }}
                      className="p-1 rounded-md text-zinc-500 hover:text-white hover:bg-white/10 transition-colors cursor-pointer shrink-0"
                      title="Fill search box"
                      aria-label={`Fill search box with ${displayText}`}
                    >
                      <ArrowUpLeft className="w-3.5 h-3.5" />
                    </button>
                  </div>
                );
              })}
            </motion.div>
          )}
        </AnimatePresence>
      </div>

      {/* ── Category Filter Pills ──────────────────────────────────────── */}
      <div className="flex items-center gap-2 overflow-x-auto pb-2 scrollbar-none">
        {CATEGORIES.map((cat) => {
          const isActive = category === cat.id;
          return (
            <button
              key={cat.id}
              onClick={() => setCategory(cat.id)}
              className={`px-4 py-1.5 rounded-full text-xs font-semibold whitespace-nowrap transition-all duration-200 active:scale-95 ${
                isActive
                  ? 'bg-primary text-zinc-950 font-bold shadow-lg shadow-primary/20'
                  : 'bg-white/5 border border-white/10 text-zinc-400 hover:text-white hover:bg-white/10'
              }`}
            >
              {cat.label}
            </button>
          );
        })}
      </div>

      {/* ── Results Container ─────────────────────────────────────────── */}
      {isResultsLoading || (correctedQueryToFetch && isCorrectedLoading && !correctedResults) ? (
        <div className="flex items-center justify-center py-20">
          <Loader2 className="w-8 h-8 animate-spin text-primary" />
        </div>
      ) : searchTrigger && (
        <div className="space-y-10">
          {/* Spelling Correction Banner (auto-surfaced or one-click) */}
          {rawSpellingFix && (
            <div className="flex flex-wrap items-center gap-x-4 gap-y-1.5 px-4 py-2.5 rounded-2xl bg-white/[0.04] border border-white/10 text-sm">
              {usingCorrectedResults ? (
                <>
                  <span className="text-zinc-300">
                    Showing results for{' '}
                    <span className="font-bold text-white">{rawSpellingFix.suggestedQuery}</span>
                  </span>
                  <button
                    type="button"
                    onClick={() =>
                      setSuppressedSpellingQueries((prev) => ({
                        ...prev,
                        [searchTrigger.toLowerCase().trim()]: true,
                      }))
                    }
                    className="text-xs text-primary hover:underline cursor-pointer"
                  >
                    Search instead for &ldquo;{searchTrigger}&rdquo;
                  </button>
                </>
              ) : (
                <div className="flex items-center gap-2">
                  <span className="text-zinc-400">Did you mean:</span>
                  <button
                    type="button"
                    onClick={() => {
                      setSuppressedSpellingQueries((prev) => ({
                        ...prev,
                        [searchTrigger.toLowerCase().trim()]: false,
                      }));
                      setQuery(rawSpellingFix.suggestedQuery);
                      handleSearchSubmit(rawSpellingFix.suggestedQuery);
                    }}
                    className="font-bold text-primary hover:underline cursor-pointer"
                  >
                    {rawSpellingFix.suggestedQuery}
                  </button>
                </div>
              )}
            </div>
          )}
          {/* 1. Top Result + Quick Songs Grid (ONLY on 'all' or 'songs' tab) */}
          {(category === 'all' || category === 'songs' || category === 'song') && (songs.length > 0 || topResult) && (
            <div className="grid grid-cols-1 lg:grid-cols-3 gap-6">
              {topResult && (
                <div 
                  onClick={handleTopResultClick}
                  className="lg:col-span-1 p-6 rounded-3xl bg-white/5 hover:bg-white/10 border border-white/10 hover:border-primary/40 flex flex-col justify-between group transition-all duration-300 shadow-xl cursor-pointer hover:scale-[1.01] active:scale-[0.99] relative overflow-hidden"
                >
                  <div className="space-y-4">
                    <div className="flex items-center justify-between">
                      <span className="px-3 py-1 rounded-full bg-primary/15 text-primary text-[11px] font-bold uppercase tracking-wider border border-primary/25">
                        Top Result
                      </span>
                      <span className="text-[11px] text-zinc-400 capitalize px-2.5 py-0.5 rounded-full bg-white/5 border border-white/10">
                        {topResult.type || (topResult.providerTrackId ? 'Song' : 'Artist')}
                      </span>
                    </div>

                    <div className="flex items-center gap-4">
                      <div className={`overflow-hidden shadow-2xl relative shrink-0 ${
                        topResult.type === 'artist' || (!topResult.providerTrackId && !topResult.albumArt)
                          ? 'w-20 h-20 sm:w-24 sm:h-24 rounded-full border-2 border-primary/40'
                          : 'w-20 h-20 sm:w-24 sm:h-24 rounded-2xl border border-white/15'
                      }`}>
                        <img
                          src={topResult.thumbnail || topResult.albumArt || ''}
                          alt={topResult.title || topResult.name || 'Cover'}
                          className="w-full h-full object-cover group-hover:scale-105 transition-transform duration-500"
                        />
                      </div>

                      <div className="min-w-0 flex-1">
                        <h3 className="text-xl sm:text-2xl font-black text-white truncate group-hover:text-primary transition-colors">
                          {topResult.title || topResult.name}
                        </h3>
                        <p className="text-xs sm:text-sm text-zinc-400 truncate mt-0.5">
                          {topResult.artist || topResult.subscribers || (topResult.type === 'artist' ? 'Artist' : 'Music')}
                        </p>
                      </div>
                    </div>
                  </div>

                  <div className="pt-6 flex items-center justify-between gap-3">
                    {topResult.type === 'artist' || (!topResult.providerTrackId && !topResult.albumArt) ? (
                      <button
                        onClick={(e) => {
                          e.stopPropagation();
                          handleTopResultClick();
                        }}
                        className="w-fit px-5 py-2.5 rounded-full bg-primary hover:brightness-110 text-zinc-950 font-bold text-xs flex items-center gap-2 shadow-lg transition-all active:scale-95 cursor-pointer"
                      >
                        <span>View Artist</span>
                        <ChevronRight className="w-3.5 h-3.5" />
                      </button>
                    ) : topResult.type === 'album' ? (
                      <button
                        onClick={(e) => {
                          e.stopPropagation();
                          handleTopResultClick();
                        }}
                        className="w-fit px-5 py-2.5 rounded-full bg-white/15 hover:bg-white/25 text-white font-bold text-xs flex items-center gap-2 transition-all active:scale-95 cursor-pointer"
                      >
                        <span>View Album</span>
                        <ChevronRight className="w-3.5 h-3.5" />
                      </button>
                    ) : (
                      <>
                        <button
                          onClick={(e) => {
                            e.stopPropagation();
                            handleTopResultClick();
                          }}
                          className="w-fit px-5 py-2.5 rounded-full bg-primary hover:bg-accent text-white font-bold text-xs flex items-center gap-2 shadow-lg shadow-primary/30 transition-all active:scale-95 cursor-pointer"
                        >
                          <Play className="w-3.5 h-3.5 fill-current" />
                          <span>Play Now</span>
                        </button>
                        <button
                          onClick={(e) => {
                            e.stopPropagation();
                            void startTrackRadio(topResult as Track);
                          }}
                          className="w-fit px-4 py-2.5 rounded-full bg-cyan-500/15 hover:bg-cyan-500/25 border border-cyan-500/30 text-cyan-200 font-bold text-xs flex items-center gap-1.5 transition-all active:scale-95 cursor-pointer"
                          title="Start Radio from this song"
                        >
                          <Radio className="w-3.5 h-3.5 text-cyan-400" />
                          <span>Start Radio</span>
                        </button>
                        <div
                          onClick={(e) => e.stopPropagation()}
                          className="shrink-0 opacity-85 group-hover:opacity-100 transition-opacity"
                        >
                          <TrackMenu track={topResult as Track} />
                        </div>
                      </>
                    )}
                  </div>
                </div>
              )}

              {songs.length > 0 && (
                <div className={`space-y-2 ${topResult ? 'lg:col-span-2' : 'lg:col-span-3'}`}>
                  <h3 className="text-lg font-bold text-white mb-3">Songs</h3>
                  <div className="grid grid-cols-1 sm:grid-cols-2 gap-3">
                    {songs.slice(0, 6).map((track, idx) => (
                      <div
                        key={track.id || idx}
                        onClick={() => setQueue(songs, idx, { type: 'custom', name: `Search: ${activeSearchQuery}` })}
                        className="flex items-center gap-3 p-2.5 rounded-2xl bg-white/5 hover:bg-white/10 border border-white/5 transition-all cursor-pointer group"
                      >
                        <img
                          src={track.albumArt || (track as any).thumbnail || ''}
                          alt={track.title}
                          className="w-12 h-12 rounded-xl object-cover shrink-0"
                        />
                        <div className="min-w-0 flex-1">
                          <p className="text-sm font-semibold text-white truncate group-hover:text-primary transition-colors">{track.title}</p>
                          <p className="text-xs text-zinc-400 truncate">{track.artist}</p>
                        </div>
                        <div className="flex items-center gap-1 shrink-0">
                          <Play className="w-4 h-4 text-white opacity-0 group-hover:opacity-100 transition-opacity shrink-0" />
                          <div
                            onClick={(e) => e.stopPropagation()}
                            className="shrink-0 opacity-75 group-hover:opacity-100 transition-opacity"
                          >
                            <TrackMenu track={track} />
                          </div>
                        </div>
                      </div>
                    ))}
                  </div>
                </div>
              )}
            </div>
          )}

          {/* 2. Artists Section (Appears immediately below Top Result on 'all' tab, or exclusively on 'artists' tab) */}
          {(category === 'all' || category === 'artists' || category === 'artist') && artists.length > 0 && (
            <div className="space-y-4">
              <h3 className="text-xl font-bold text-white">Artists</h3>
              <div className="grid grid-cols-2 sm:grid-cols-3 md:grid-cols-4 lg:grid-cols-6 gap-4">
                {artists.map((artist, idx) => (
                  <div
                    key={idx}
                    onClick={() => router.push(`/artist/${encodeURIComponent(artist.name || artist.id)}`)}
                    className="cursor-pointer"
                  >
                    <ArtistCard artist={artist} />
                  </div>
                ))}
              </div>
            </div>
          )}

          {/* 3. Albums Section (Appears below Artists on 'all' tab, or exclusively on 'albums' tab) */}
          {(category === 'all' || category === 'albums' || category === 'album') && albums.length > 0 && (
            <div className="space-y-4">
              <h3 className="text-xl font-bold text-white">Albums</h3>
              <div className="grid grid-cols-2 sm:grid-cols-3 md:grid-cols-4 lg:grid-cols-5 gap-4">
                {albums.map((album, idx) => (
                  <AlbumCard key={idx} album={album} />
                ))}
              </div>
            </div>
          )}

          {/* 4. Community Playlists (Appears below Albums on 'all' tab, or exclusively on 'playlists' tab) */}
          {(category === 'all' || category === 'playlists' || category === 'playlist') && playlists.length > 0 && (
            <div className="space-y-4">
              <h3 className="text-xl font-bold text-white">Community Playlists</h3>
              <div className="grid grid-cols-2 sm:grid-cols-3 md:grid-cols-4 lg:grid-cols-5 gap-4">
                {playlists.map((pl, idx) => (
                  <div
                    key={idx}
                    onClick={() => router.push(`/library/${encodeURIComponent(pl.id)}`)}
                    className="p-4 rounded-2xl bg-white/[0.03] hover:bg-white/[0.08] border border-white/5 hover:border-primary/40 transition-all cursor-pointer group"
                  >
                    <div className="w-full aspect-square rounded-xl overflow-hidden mb-3 bg-zinc-800 relative">
                      {pl.thumbnail ? (
                        <img src={pl.thumbnail} alt={pl.title} className="w-full h-full object-cover group-hover:scale-105 transition-transform" />
                      ) : (
                        <div className="w-full h-full flex items-center justify-center text-zinc-500">
                          <ListMusic className="w-8 h-8" />
                        </div>
                      )}
                    </div>
                    <h4 className="text-sm font-bold text-white truncate group-hover:text-primary transition-colors">{pl.title}</h4>
                    <p className="text-xs text-zinc-400 truncate mt-0.5">{pl.author} • {pl.itemCount}</p>
                  </div>
                ))}
              </div>
            </div>
          )}

          {/* 5. All Matching Songs (Strictly guarded: ONLY on 'all' or 'songs' tab, at the bottom!) */}
          {(category === 'all' || category === 'songs' || category === 'song') && (category === 'all' ? songs.length > 6 : songs.length > 0) && (
            <div className="space-y-4">
              <h3 className="text-xl font-bold text-white">All Matching Songs</h3>
              <div className="grid grid-cols-2 sm:grid-cols-3 md:grid-cols-4 lg:grid-cols-5 xl:grid-cols-6 gap-4">
                {(category === 'all' ? songs.slice(6) : songs).map((track, idx) => (
                  <TrackCard
                    key={`${track.providerTrackId || track.id}-${idx}`}
                    track={track}
                    contextQueue={songs}
                    trackIndex={category === 'all' ? idx + 6 : idx}
                    queueSource={{ type: 'custom', name: `Search: ${searchTrigger}` }}
                  />
                ))}
              </div>
            </div>
          )}
        </div>
      )}

      {/* ── Asymmetrical Left-Aligned Discovery Grid (Anti-AI-Slop Empty State) ── */}
      {!searchTrigger && (
        <div className="pt-4 space-y-8">
          <div>
            <div className="flex items-center gap-2 text-primary font-bold text-xs uppercase tracking-wider mb-1.5">
              <Sparkles className="w-3.5 h-3.5" />
              <span>Explore & Discover</span>
            </div>
            <h2 className="font-heading text-2xl sm:text-3xl font-black text-white tracking-tight">
              Browse Catalogs & Trending Tags
            </h2>
            <p className="font-data text-xs sm:text-sm text-zinc-400 mt-1 max-w-xl">
              Tap any curated genre, artist spotlight, or mood station to launch instant speculative playback.
            </p>
          </div>

          <div className="grid grid-cols-1 md:grid-cols-3 gap-5">
            {/* Left Large Spotlight Card (Library-First Anchor) */}
            <div 
              onClick={() => handleSearchSubmit(discoverySeeds.primaryArtist)}
              className="md:col-span-1 p-6 rounded-3xl bg-zinc-900/80 hover:bg-zinc-800/90 border border-white/10 border-t-white/20 flex flex-col justify-between group transition-all duration-300 shadow-2xl cursor-pointer hover:-translate-y-0.5"
            >
              <div>
                <span className="px-3 py-1 rounded-full bg-primary/15 text-primary text-[10px] font-bold uppercase tracking-wider border border-primary/25">
                  Library Pick
                </span>
                <h3 className="font-heading text-xl font-bold text-white mt-4 group-hover:text-primary transition-colors">
                  {discoverySeeds.primaryArtist}
                </h3>
                <p className="font-data text-xs text-zinc-400 mt-1.5 leading-relaxed">
                  Seeded from your recently played tracks, favorites, and personal playlists.
                </p>
              </div>

              <div className="mt-8 flex items-center justify-between text-xs font-semibold text-primary">
                <span>Explore Selection</span>
                <ChevronRight className="w-4 h-4 transform group-hover:translate-x-1 transition-transform" />
              </div>
            </div>

            {/* Right 2x2 Dense Discovery Tiles */}
            <div className="md:col-span-2 grid grid-cols-1 sm:grid-cols-2 gap-4">
              {[
                {
                  tag: discoverySeeds.secondaryArtist,
                  desc: 'Recommended from your favorites & listening history',
                  query: discoverySeeds.secondaryArtist,
                },
                { tag: 'Punjabi Hits', desc: 'High-energy beats & drill rhythm', query: 'Punjabi Hits' },
                { tag: 'Lo-Fi Chill Beats', desc: 'Focus, late night work, & study sessions', query: 'Lo-Fi Chill' },
                { tag: 'Global Top 50', desc: 'The most streamed tracks worldwide', query: 'Global Top 50' },
              ].map((item, i) => (
                <div
                  key={i}
                  onClick={() => handleSearchSubmit(item.query)}
                  className="p-5 rounded-2xl bg-zinc-900/60 hover:bg-zinc-800/80 border border-white/10 border-t-white/15 transition-all duration-200 cursor-pointer group shadow-lg hover:-translate-y-0.5"
                >
                  <div className="flex items-center justify-between">
                    <h4 className="font-heading text-sm font-bold text-white group-hover:text-primary transition-colors">
                      {item.tag}
                    </h4>
                    <ChevronRight className="w-3.5 h-3.5 text-zinc-500 group-hover:text-primary transition-colors" />
                  </div>
                  <p className="font-data text-[11px] text-zinc-400 mt-1">
                    {item.desc}
                  </p>
                </div>
              ))}
            </div>
          </div>
        </div>
      )}
    </motion.div>
  );
}

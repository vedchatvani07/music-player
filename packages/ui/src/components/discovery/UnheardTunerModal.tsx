'use client';

import React, { useEffect, useRef, useState } from 'react';
import { createPortal } from 'react-dom';
import {
  ChevronDown,
  Compass,
  Loader2,
  Play,
  Plus,
  Check,
  Search,
  SlidersHorizontal,
  X,
} from 'lucide-react';
import { useDiscoveryStore } from '../../store/useDiscoveryStore';
import { usePlayerStore, type Track } from '../../store/usePlayerStore';
import { useNavigationStore } from '../../store/useNavigationStore';
import { useFavorites, usePlaylists } from '../../hooks/queries';
import { sqliteGetHistory, sqliteGetSetting } from '../../lib/sqliteBridge';
import { TrackMenu } from '../ui/TrackMenu';
import {
  buildDiscoveryExclusions,
  unheardCanonicalArtistKey,
  runUnheardDiscovery,
  searchDiscoveryArtists,
  UNHEARD_ERA_OPTIONS,
  UNHEARD_LANGUAGE_OPTIONS,
  UNHEARD_MOODS,
  UNHEARD_SCOPE_OPTIONS,
  type DiscoveryArtistHit,
  type UnheardDiscoveryCandidate,
} from '../../lib/unheardDiscovery';
import { toast } from 'sonner';

interface UnheardTunerModalProps {
  libraryArtists?: string[];
  historyTracks?: Track[];
}

export function UnheardTunerModal({
  libraryArtists = [],
  historyTracks = [],
}: UnheardTunerModalProps) {
  const {
    query,
    candidates,
    loading,
    tunerOpen,
    filtersExpanded,
    setQuery,
    setCandidates,
    setLoading,
    setTunerOpen,
    setFiltersExpanded,
    dismissCandidate,
  } = useDiscoveryStore();

  const { data: favorites } = useFavorites();
  const { data: playlists } = usePlaylists();
  const setQueue = usePlayerStore((s) => s.setQueue);
  const navigate = useNavigationStore((s) => s.navigate);

  const [artistInput, setArtistInput] = useState('');
  const [searchingArtists, setSearchingArtists] = useState(false);
  const [suggestions, setSuggestions] = useState<DiscoveryArtistHit[]>([]);
  const [artistArtByKey, setArtistArtByKey] = useState<Record<string, string>>({});
  const [autoHistory, setAutoHistory] = useState<Track[]>([]);
  const [autoArtists, setAutoArtists] = useState<string[]>([]);
  const abortRef = useRef<AbortController | null>(null);
  const debounceRef = useRef<ReturnType<typeof setTimeout> | null>(null);

  useEffect(() => {
    if (!tunerOpen) return;
    if (historyTracks.length === 0) {
      sqliteGetHistory(60).then((rows) => setAutoHistory(rows || [])).catch(() => {});
    }
    if (libraryArtists.length === 0) {
      sqliteGetSetting('melo_user_preferences')
        .then((raw) => {
          if (!raw) return;
          const parsed = JSON.parse(raw);
          const names: string[] = (parsed?.favoriteArtists || [])
            .map((a: any) => (typeof a === 'string' ? a : a?.name))
            .filter(Boolean);
          const artMap: Record<string, string> = {};
          for (const a of parsed?.favoriteArtists || []) {
            if (a?.name && a?.thumbnail) artMap[unheardCanonicalArtistKey(a.name)] = a.thumbnail;
          }
          if (names.length > 0) setAutoArtists(names);
          if (Object.keys(artMap).length > 0) {
            setArtistArtByKey((prev) => ({ ...artMap, ...prev }));
          }
        })
        .catch(() => {});
    }
  }, [tunerOpen, historyTracks.length, libraryArtists.length]);

  const effectiveHistory = historyTracks.length > 0 ? historyTracks : autoHistory;
  const effectiveLibraryArtists = libraryArtists.length > 0 ? libraryArtists : autoArtists;

  useEffect(() => {
    if (!tunerOpen) return;
    const onKeyDown = (e: KeyboardEvent) => {
      if (e.key === 'Escape') setTunerOpen(false);
    };
    window.addEventListener('keydown', onKeyDown);
    return () => window.removeEventListener('keydown', onKeyDown);
  }, [tunerOpen, setTunerOpen]);

  useEffect(() => {
    return () => {
      if (debounceRef.current) clearTimeout(debounceRef.current);
      abortRef.current?.abort();
    };
  }, []);

  if (!tunerOpen || typeof document === 'undefined') return null;

  const handleArtistQueryChange = (value: string) => {
    setArtistInput(value);
    if (debounceRef.current) clearTimeout(debounceRef.current);
    abortRef.current?.abort();
    const trimmed = value.trim();
    if (!trimmed) {
      setSearchingArtists(false);
      setSuggestions([]);
      return;
    }
    setSearchingArtists(true);
    debounceRef.current = setTimeout(async () => {
      const controller = new AbortController();
      abortRef.current = controller;
      const hits = await searchDiscoveryArtists(trimmed, controller.signal);
      if (controller.signal.aborted) return;
      setArtistArtByKey((prev) => {
        const next = { ...prev };
        for (const h of hits) {
          if (h.artworkUrl) next[unheardCanonicalArtistKey(h.name)] = h.artworkUrl;
        }
        return next;
      });
      setSuggestions(hits);
      setSearchingArtists(false);
    }, 250);
  };

  const isSeedSelected = (name: string) => {
    const key = unheardCanonicalArtistKey(name);
    return query.seedArtists.some((s) => unheardCanonicalArtistKey(s) === key);
  };

  const toggleSeedArtist = (name: string, artworkUrl?: string, forceAdd = false) => {
    const clean = name.trim();
    if (!clean) return;
    const key = unheardCanonicalArtistKey(clean);
    if (artworkUrl) {
      setArtistArtByKey((prev) => ({ ...prev, [key]: artworkUrl }));
    }
    const existingIdx = query.seedArtists.findIndex((s) => unheardCanonicalArtistKey(s) === key);
    if (existingIdx >= 0) {
      if (!forceAdd) {
        setQuery({ seedArtists: query.seedArtists.filter((_, i) => i !== existingIdx) });
      }
      return;
    }
    const nextSeeds =
      query.seedArtists.length < 3
        ? [...query.seedArtists, clean]
        : [...query.seedArtists.slice(1), clean];
    setQuery({ seedArtists: nextSeeds });
  };

  const handleSelectSuggestion = (hit: DiscoveryArtistHit) => {
    toggleSeedArtist(hit.name, hit.artworkUrl, true);
    if (debounceRef.current) clearTimeout(debounceRef.current);
    abortRef.current?.abort();
    setArtistInput('');
    setSuggestions([]);
    setSearchingArtists(false);
  };

  const handleArtistSubmit = (e: React.FormEvent) => {
    e.preventDefault();
    if (searchingArtists || suggestions.length > 0) return;
    const clean = artistInput.trim();
    if (!clean) return;
    toggleSeedArtist(clean, undefined, true);
    setArtistInput('');
  };

  const handleTune = async () => {
    if (loading) return;
    setLoading(true);
    setSuggestions([]);
    try {
      const playlistTracks = (playlists || []).flatMap((p: any) =>
        Array.isArray(p?.tracks) ? p.tracks : []
      );
      const exclusions = buildDiscoveryExclusions({
        favorites: (favorites || []) as Track[],
        playlists: playlistTracks as Track[],
        history: effectiveHistory,
      });
      const results = await runUnheardDiscovery({
        query: { ...query, limit: 28 },
        fallbackSeeds: effectiveLibraryArtists.slice(0, 3),
        exclusions,
      });
      setCandidates(results);
      if (results.length > 0) {
        setFiltersExpanded(false);
      }
    } catch {
      toast.error('Could not tune unheard tracks right now.');
    } finally {
      setLoading(false);
    }
  };

  const handlePlayAll = () => {
    if (candidates.length === 0) return;
    setQueue(
      candidates.map((c) => c.track),
      0,
      { type: 'custom', name: 'Unheard Discovery' }
    );
    setTunerOpen(false);
  };

  const handleOpenDig = () => {
    setTunerOpen(false);
    navigate('/dig');
  };

  const orderedChips: string[] = [];
  const seenKeys = new Set<string>();
  for (const name of [...query.seedArtists, ...effectiveLibraryArtists]) {
    const key = unheardCanonicalArtistKey(name);
    if (key && !seenKeys.has(key)) {
      seenKeys.add(key);
      orderedChips.push(name);
    }
  }

  const summaryParts: string[] = [];
  if (query.seedArtists.length > 0) {
    summaryParts.push(query.seedArtists.join(', '));
    summaryParts.push(query.artistScope === 'selectedArtists' ? 'By Selected' : 'Similar Artists');
  }
  const langLabel = UNHEARD_LANGUAGE_OPTIONS.find((l) => l.id === query.language)?.label || 'Any';
  if (query.language !== 'any' || query.seedArtists.length === 0) {
    summaryParts.push(langLabel);
  }
  if (query.era !== 'any') {
    summaryParts.push(query.era === 'fresh' ? 'Fresh <90d' : 'Deep Cuts');
  }
  if (query.moods.length > 0) {
    summaryParts.push(query.moods.slice(0, 2).join(', '));
  }

  return createPortal(
    <div
      className="fixed inset-0 z-[120] flex items-center justify-center bg-black/80 backdrop-blur-md p-4"
      onClick={() => setTunerOpen(false)}
    >
      <div
        className="w-full max-w-3xl max-h-[88vh] flex flex-col rounded-3xl bg-[#0A0A0D] border border-white/10 shadow-[0_32px_80px_rgba(0,0,0,0.9)] overflow-hidden"
        onClick={(e) => e.stopPropagation()}
      >
        {/* Header */}
        <div className="flex items-center justify-between px-6 py-4 border-b border-white/[0.07]">
          <div className="flex items-center gap-2.5">
            <SlidersHorizontal className="w-4 h-4 text-white/80" />
            <h2 className="text-base font-bold text-white tracking-tight">Unheard Tuner</h2>
          </div>
          <button
            type="button"
            onClick={() => setTunerOpen(false)}
            className="p-1.5 rounded-full text-zinc-400 hover:text-white hover:bg-white/10 transition-colors cursor-pointer"
            aria-label="Close Unheard Tuner"
          >
            <X className="w-4 h-4" />
          </button>
        </div>

        {/* Controls (auto-collapses cleanly once tuned!) */}
        <div className="px-6 pt-4 pb-3 space-y-3 border-b border-white/[0.06]">
          {!filtersExpanded ? (
            <div className="flex items-center justify-between gap-3">
              <button
                type="button"
                onClick={() => setFiltersExpanded(true)}
                className="flex-1 min-w-0 flex items-center justify-between gap-3 px-4 py-2 rounded-full bg-zinc-900 border border-white/10 hover:border-white/20 text-left transition-colors cursor-pointer"
              >
                <span className="text-xs font-semibold text-white truncate">
                  {summaryParts.join(' · ') || 'Any · Any Era'}
                </span>
                <span className="flex items-center gap-1.5 text-[11px] font-semibold text-zinc-300 shrink-0">
                  <SlidersHorizontal className="w-3 h-3" />
                  <span>Filters</span>
                  <ChevronDown className="w-3.5 h-3.5 text-zinc-400" />
                </span>
              </button>
            </div>
          ) : (
            <div className="space-y-2.5">
              {/* Row 1: Language */}
              <div className="flex items-center gap-1.5 overflow-x-auto no-scrollbar pb-0.5">
                {UNHEARD_LANGUAGE_OPTIONS.map((opt) => {
                  const active = query.language === opt.id;
                  return (
                    <button
                      key={opt.id}
                      type="button"
                      onClick={() => setQuery({ language: opt.id })}
                      className={`px-3 py-1 rounded-full text-xs font-semibold border whitespace-nowrap transition-colors cursor-pointer ${
                        active
                          ? 'bg-white text-zinc-950 border-white'
                          : 'bg-zinc-900 text-zinc-400 border-white/10 hover:text-white'
                      }`}
                    >
                      {opt.label}
                    </button>
                  );
                })}
              </div>

              {/* Row 2: Era + Scope combined */}
              <div className="flex items-center gap-1.5 overflow-x-auto no-scrollbar pb-0.5">
                {UNHEARD_ERA_OPTIONS.map((opt) => {
                  const active = query.era === opt.id;
                  return (
                    <button
                      key={opt.id}
                      type="button"
                      onClick={() => setQuery({ era: opt.id })}
                      className={`px-3 py-1 rounded-full text-xs font-semibold border whitespace-nowrap transition-colors cursor-pointer ${
                        active
                          ? 'bg-white text-zinc-950 border-white'
                          : 'bg-zinc-900 text-zinc-400 border-white/10 hover:text-white'
                      }`}
                    >
                      {opt.label}
                    </button>
                  );
                })}
                {query.seedArtists.length > 0 && (
                  <>
                    <span className="w-px h-4 bg-white/15 mx-1.5 shrink-0" />
                    {UNHEARD_SCOPE_OPTIONS.map((opt) => {
                      const active = query.artistScope === opt.id;
                      return (
                        <button
                          key={opt.id}
                          type="button"
                          onClick={() => setQuery({ artistScope: opt.id })}
                          className={`px-3 py-1 rounded-full text-xs font-semibold border whitespace-nowrap transition-colors cursor-pointer ${
                            active
                              ? 'bg-white text-zinc-950 border-white'
                              : 'bg-zinc-900 text-zinc-400 border-white/10 hover:text-white'
                          }`}
                        >
                          {opt.label}
                        </button>
                      );
                    })}
                  </>
                )}
              </div>

              {/* Row 3: Moods (single horizontal row) */}
              <div className="flex items-center gap-1.5 overflow-x-auto no-scrollbar pb-0.5">
                {UNHEARD_MOODS.map((mood) => {
                  const active = query.moods.includes(mood);
                  return (
                    <button
                      key={mood}
                      type="button"
                      onClick={() => {
                        const next = active
                          ? query.moods.filter((m) => m !== mood)
                          : [...query.moods, mood];
                        setQuery({ moods: next });
                      }}
                      className={`px-3 py-1 rounded-full text-xs font-medium border whitespace-nowrap transition-colors cursor-pointer ${
                        active
                          ? 'bg-white text-zinc-950 border-white font-semibold'
                          : 'bg-zinc-900 text-zinc-400 border-white/10 hover:text-white'
                      }`}
                    >
                      {mood}
                    </button>
                  );
                })}
              </div>

              {/* Row 4: Onboarding-style live debounced artist search */}
              <form onSubmit={handleArtistSubmit} className="relative">
                <Search className="w-4 h-4 text-zinc-400 absolute left-3.5 top-1/2 -translate-y-1/2 pointer-events-none" />
                <input
                  type="text"
                  value={artistInput}
                  onChange={(e) => handleArtistQueryChange(e.target.value)}
                  placeholder="Search artists (up to 3)..."
                  className="w-full h-10 pl-10 pr-9 rounded-xl bg-zinc-900 border border-white/10 focus:border-white/60 text-xs font-medium text-white placeholder:text-zinc-500 outline-none transition-colors"
                />
                {searchingArtists ? (
                  <Loader2 className="w-4 h-4 text-white animate-spin absolute right-3 top-1/2 -translate-y-1/2" />
                ) : artistInput ? (
                  <button
                    type="button"
                    onClick={() => handleArtistQueryChange('')}
                    className="p-1 text-zinc-400 hover:text-white absolute right-2 top-1/2 -translate-y-1/2 cursor-pointer"
                    aria-label="Clear search"
                  >
                    <X className="w-3.5 h-3.5" />
                  </button>
                ) : null}

                {suggestions.length > 0 && (
                  <div className="mt-1.5 rounded-2xl bg-zinc-900 border border-white/10 overflow-hidden divide-y divide-white/[0.06]">
                    {suggestions.map((hit) => {
                      const selected = isSeedSelected(hit.name);
                      return (
                        <button
                          key={hit.id}
                          type="button"
                          onClick={() => handleSelectSuggestion(hit)}
                          className="w-full flex items-center gap-3 px-3 py-2 hover:bg-white/[0.07] transition-colors text-left cursor-pointer"
                        >
                          {hit.artworkUrl ? (
                            <img
                              src={hit.artworkUrl}
                              alt={hit.name}
                              referrerPolicy="no-referrer"
                              className="w-[34px] h-[34px] rounded-full object-cover border border-white/10 shrink-0"
                            />
                          ) : (
                            <div className="w-[34px] h-[34px] rounded-full bg-zinc-800 border border-white/10 flex items-center justify-center text-xs font-bold text-zinc-300 shrink-0">
                              {hit.name.slice(0, 1).toUpperCase()}
                            </div>
                          )}
                          <span className="flex-1 text-xs font-semibold text-white truncate">
                            {hit.name}
                          </span>
                          {selected ? (
                            <Check className="w-4 h-4 text-white shrink-0" />
                          ) : (
                            <Plus className="w-4 h-4 text-zinc-400 shrink-0" />
                          )}
                        </button>
                      );
                    })}
                  </div>
                )}
              </form>

              {/* Single horizontal row of circular portrait artist chips */}
              {orderedChips.length > 0 && (
                <div className="flex items-center gap-2 overflow-x-auto no-scrollbar py-0.5">
                  {orderedChips.map((name) => {
                    const selected = isSeedSelected(name);
                    const art = artistArtByKey[unheardCanonicalArtistKey(name)];
                    return (
                      <button
                        key={unheardCanonicalArtistKey(name)}
                        type="button"
                        onClick={() => toggleSeedArtist(name)}
                        className={`flex items-center gap-2 h-9 pl-1.5 ${
                          selected ? 'pr-2.5' : 'pr-3'
                        } rounded-full border text-xs font-semibold whitespace-nowrap shrink-0 transition-colors cursor-pointer ${
                          selected
                            ? 'bg-white text-zinc-950 border-white'
                            : 'bg-zinc-900 text-zinc-300 border-white/10 hover:text-white'
                        }`}
                      >
                        {art ? (
                          <img
                            src={art}
                            alt={name}
                            referrerPolicy="no-referrer"
                            className="w-[26px] h-[26px] rounded-full object-cover shrink-0 border border-white/15"
                          />
                        ) : (
                          <span
                            className={`w-[26px] h-[26px] rounded-full flex items-center justify-center text-[10px] font-bold shrink-0 ${
                              selected ? 'bg-zinc-950 text-white' : 'bg-zinc-800 text-zinc-300'
                            }`}
                          >
                            {name.slice(0, 1).toUpperCase()}
                          </span>
                        )}
                        <span>{name}</span>
                        {selected && <X className="w-3.5 h-3.5 shrink-0" />}
                      </button>
                    );
                  })}
                </div>
              )}
            </div>
          )}

          {/* Clean Action Strip */}
          <div className="flex items-center gap-2 pt-1">
            {filtersExpanded ? (
              <button
                type="button"
                onClick={handleTune}
                disabled={loading}
                className="flex-1 h-9 rounded-full bg-white hover:bg-zinc-200 text-zinc-950 text-xs font-bold flex items-center justify-center gap-2 disabled:opacity-50 transition-colors cursor-pointer"
              >
                {loading && <Loader2 className="w-3.5 h-3.5 animate-spin" />}
                <span>Tune Unheard</span>
              </button>
            ) : (
              <span className="flex-1 text-xs font-semibold text-zinc-400">
                {candidates.length} unheard
              </span>
            )}
            {candidates.length > 0 && (
              <>
                <button
                  type="button"
                  onClick={handleOpenDig}
                  className="h-9 px-3.5 rounded-full bg-zinc-900 hover:bg-zinc-800 border border-white/10 text-white text-xs font-semibold flex items-center gap-1.5 transition-colors cursor-pointer"
                >
                  <Compass className="w-3.5 h-3.5" />
                  <span>Open in Dig</span>
                </button>
                <button
                  type="button"
                  onClick={handlePlayAll}
                  className="h-9 px-4 rounded-full bg-white hover:bg-zinc-200 text-zinc-950 text-xs font-bold flex items-center gap-1.5 transition-colors cursor-pointer"
                >
                  <Play className="w-3.5 h-3.5 fill-current" />
                  <span>Play All</span>
                </button>
              </>
            )}
          </div>
        </div>

        {/* Results */}
        <div className="flex-1 overflow-y-auto px-6 py-4 space-y-2">
          {loading && candidates.length === 0 ? (
            <div className="py-16 flex flex-col items-center justify-center gap-2 text-zinc-400">
              <Loader2 className="w-5 h-5 animate-spin text-white" />
              <span className="text-xs">Tuning unheard catalog...</span>
            </div>
          ) : candidates.length === 0 ? (
            <div className="py-14 px-6 rounded-2xl bg-zinc-900/60 border border-white/10 text-center text-xs text-zinc-400">
              No unheard tracks matched those exact dials yet. Try loosening Era or Language.
            </div>
          ) : (
            candidates.map((cand: UnheardDiscoveryCandidate, idx: number) => {
              const t = cand.track;
              return (
                <div
                  key={`${t.providerTrackId || t.id}-${idx}`}
                  onClick={() => {
                    setQueue(
                      candidates.map((c) => c.track),
                      idx,
                      { type: 'custom', name: 'Unheard Discovery' }
                    );
                    setTunerOpen(false);
                  }}
                  className="group flex items-center gap-3 px-3 py-2 rounded-2xl bg-zinc-900/70 hover:bg-zinc-800/80 border border-white/[0.06] transition-colors cursor-pointer"
                >
                  {t.albumArt ? (
                    <img
                      src={t.albumArt}
                      alt={t.title}
                      referrerPolicy="no-referrer"
                      className="w-11 h-11 rounded-xl object-cover shrink-0 border border-white/10"
                    />
                  ) : (
                    <div className="w-11 h-11 rounded-xl bg-zinc-800 shrink-0 border border-white/10" />
                  )}
                  <div className="min-w-0 flex-1">
                    <p className="text-xs font-semibold text-white truncate">{t.title}</p>
                    <p className="text-[11px] text-zinc-400 truncate">{t.artist}</p>
                    <p className="text-[10px] text-zinc-500 truncate mt-0.5">{cand.reasonTag}</p>
                  </div>
                  <TrackMenu
                    track={t}
                    triggerClassName="bg-transparent border-transparent hover:bg-white/10"
                    onWrongLanguage={() => {
                      dismissCandidate(cand);
                      toast('Hidden from Discovery');
                    }}
                    onNotInterested={() => dismissCandidate(cand)}
                  />
                </div>
              );
            })
          )}
        </div>
      </div>
    </div>,
    document.body
  );
}

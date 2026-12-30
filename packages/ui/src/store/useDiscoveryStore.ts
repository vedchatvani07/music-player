/**
 * Shared reactive Zustand store powering Home `Unheard Discovery`,
 * `UnheardTunerModal`, and the Desktop `Dig` Reels feed.
 *
 * - Query-scoped warm cache (`dig_warm_${cacheProfileKey}`) pruned against
 *   heard/dismissed tracks & junk variants.
 * - Live local taste steering cleared whenever `UnheardTunerQuery` changes.
 */

import { create } from 'zustand';
import {
  buildUnheardQueryCacheKey,
  unheardCanonicalArtistKey,
  DEFAULT_UNHEARD_QUERY,
  isCandidateExcluded,
  isJunkDiscoveryVariant,
  persistDiscoveryDismissed,
  type DiscoveryExclusionSets,
  type UnheardDiscoveryCandidate,
  type UnheardTunerQuery,
} from '../lib/unheardDiscovery';
import { markTrackNotInterested } from '../lib/recEngine';

const AUTO_SCROLL_KEY = 'melo_dig_auto_scroll_v1';
const WARM_CACHE_PREFIX = 'dig_warm_';

function readAutoScroll(): boolean {
  if (typeof localStorage === 'undefined') return false;
  try {
    return localStorage.getItem(AUTO_SCROLL_KEY) === 'true';
  } catch {
    return false;
  }
}

export function readDigWarmCache(
  query: UnheardTunerQuery,
  exclusions: DiscoveryExclusionSets
): UnheardDiscoveryCandidate[] {
  if (typeof localStorage === 'undefined') return [];
  try {
    const raw = localStorage.getItem(`${WARM_CACHE_PREFIX}${buildUnheardQueryCacheKey(query)}`);
    if (!raw) return [];
    const parsed = JSON.parse(raw) as UnheardDiscoveryCandidate[];
    if (!Array.isArray(parsed)) return [];
    const allowInstrumental = query.language === 'instrumental';
    return parsed
      .filter(
        (c) =>
          c?.track?.title &&
          c?.track?.artist &&
          !isJunkDiscoveryVariant(c.track.title, { allowInstrumental }) &&
          !isCandidateExcluded(c.track, exclusions)
      )
      // Never trust persisted Deezer previewUrl tokens (hdnea HMAC expires!)
      .map((c) => ({ ...c, previewUrl: undefined }));
  } catch {
    return [];
  }
}

export function writeDigWarmCache(
  query: UnheardTunerQuery,
  candidates: UnheardDiscoveryCandidate[]
): void {
  if (typeof localStorage === 'undefined') return;
  try {
    // Strip ephemeral previewUrl tokens before persisting to localStorage
    const sanitized = candidates.slice(0, 48).map(({ previewUrl: _drop, ...rest }) => rest);
    localStorage.setItem(
      `${WARM_CACHE_PREFIX}${buildUnheardQueryCacheKey(query)}`,
      JSON.stringify(sanitized)
    );
  } catch {}
}

interface DiscoveryState {
  query: UnheardTunerQuery;
  candidates: UnheardDiscoveryCandidate[];
  loadedQueryKey: string | null;
  loading: boolean;
  tunerOpen: boolean;
  filtersExpanded: boolean;
  refreshNonce: number;
  autoScroll: boolean;
  boostedArtists: string[];
  penalizedArtists: string[];
  setQuery: (patch: Partial<UnheardTunerQuery>) => void;
  replaceQuery: (next: UnheardTunerQuery) => void;
  setCandidates: (items: UnheardDiscoveryCandidate[]) => void;
  appendCandidates: (items: UnheardDiscoveryCandidate[]) => void;
  setLoading: (loading: boolean) => void;
  setTunerOpen: (open: boolean) => void;
  setFiltersExpanded: (expanded: boolean) => void;
  triggerRefresh: () => void;
  setAutoScroll: (enabled: boolean) => void;
  boostArtist: (artistName: string) => void;
  penalizeArtist: (artistName: string) => void;
  dismissCandidate: (candidate: UnheardDiscoveryCandidate) => void;
}

export const useDiscoveryStore = create<DiscoveryState>((set, get) => ({
  query: DEFAULT_UNHEARD_QUERY,
  candidates: [],
  loadedQueryKey: null,
  loading: false,
  tunerOpen: false,
  filtersExpanded: true,
  refreshNonce: 0,
  autoScroll: readAutoScroll(),
  boostedArtists: [],
  penalizedArtists: [],

  setQuery: (patch) => {
    const prev = get().query;
    const next: UnheardTunerQuery = { ...prev, ...patch };
    const changedKey = buildUnheardQueryCacheKey(prev) !== buildUnheardQueryCacheKey(next);
    set({
      query: next,
      ...(changedKey ? { boostedArtists: [], penalizedArtists: [] } : {}),
    });
  },

  replaceQuery: (next) => {
    const prev = get().query;
    const changedKey = buildUnheardQueryCacheKey(prev) !== buildUnheardQueryCacheKey(next);
    set({
      query: next,
      ...(changedKey ? { boostedArtists: [], penalizedArtists: [] } : {}),
    });
  },

  setCandidates: (items) => {
    const loadedQueryKey = buildUnheardQueryCacheKey(get().query);
    set({ candidates: items, loadedQueryKey });
    if (items.length > 0) {
      writeDigWarmCache(get().query, items);
    }
  },

  appendCandidates: (items) => {
    const existing = get().candidates;
    const seen = new Set(existing.map((c) => c.track.providerTrackId || c.track.id));
    const merged = [...existing];
    for (const item of items) {
      const id = item.track.providerTrackId || item.track.id;
      if (!seen.has(id)) {
        seen.add(id);
        merged.push(item);
      }
    }
    set({ candidates: merged });
    writeDigWarmCache(get().query, merged);
  },

  setLoading: (loading) => set({ loading }),
  setTunerOpen: (open) => set({ tunerOpen: open }),
  setFiltersExpanded: (expanded) => set({ filtersExpanded: expanded }),
  triggerRefresh: () => set((s) => ({ refreshNonce: s.refreshNonce + 1 })),

  setAutoScroll: (enabled) => {
    if (typeof localStorage !== 'undefined') {
      try {
        localStorage.setItem(AUTO_SCROLL_KEY, String(enabled));
      } catch {}
    }
    set({ autoScroll: enabled });
  },

  boostArtist: (artistName) => {
    const key = unheardCanonicalArtistKey(artistName);
    if (!key) return;
    set((s) => {
      const next = [artistName, ...s.boostedArtists.filter((a) => unheardCanonicalArtistKey(a) !== key)].slice(0, 5);
      return {
        boostedArtists: next,
        penalizedArtists: s.penalizedArtists.filter((a) => unheardCanonicalArtistKey(a) !== key),
      };
    });
  },

  penalizeArtist: (artistName) => {
    const key = unheardCanonicalArtistKey(artistName);
    if (!key) return;
    set((s) => ({
      penalizedArtists: [artistName, ...s.penalizedArtists.filter((a) => unheardCanonicalArtistKey(a) !== key)].slice(0, 12),
      boostedArtists: s.boostedArtists.filter((a) => unheardCanonicalArtistKey(a) !== key),
    }));
  },

  dismissCandidate: (candidate) => {
    persistDiscoveryDismissed(candidate.track);
    try {
      markTrackNotInterested(candidate.track);
    } catch {}
    const targetId = candidate.track.providerTrackId || candidate.track.id;
    set((s) => ({
      candidates: s.candidates.filter(
        (c) => (c.track.providerTrackId || c.track.id) !== targetId
      ),
    }));
    get().penalizeArtist(candidate.track.artist);
  },
}));

/* Hallmark · genre: atmospheric · macrostructure: Workbench · design-system: design.md · designed-as-app */
import React, { useState, useEffect } from 'react';
import { 
  Play, Sparkles, Radio, Flame, Compass, Music2, TrendingUp, History, Sliders, ArrowRight, Disc3, Zap, Loader2
} from 'lucide-react';
import { 
  useAuthStore, 
  usePlayerStore, 
  useUIStore,
  useOfflineModeStore,
  useOfflineSync,
  useLocalMusicStore,
  isTrackLocallyPlayable,
  Track, 
  TrackCard, 
  TopPicksShelf,
  CarouselShelf, 
  useCategorizedSearch,
  useHomeShelves,
  useFavorites,
  usePlaylists,
  useForgottenFavorites,
  warmupStandbyTrack,
  sqliteGetHistory,
  sqliteGetSetting,
  sqliteFetchCleanRecCandidates,
  normalizeTrackTitle,
  buildLibraryFirstSeeds,
  filterRecommendedTracks,
  deduplicateTracks,
  loadTasteProfile,
  seedTasteFromOnboarding,
  getSeedArtistsForColdStart,
  rankRecommendations,
  filterAndRankRadioCandidates,
  syncTasteFromHistoryAndFavorites,
  buildDesktopDailyMixes,
  buildDesktopMoodMixes,
  classifyRadioCohort,
  isHardAllowedRadioCohort,
  isTrackNotInterested,
  TASTE_DISMISS_EVENT,
  type RadioCohort,
  getTrackId,
  buildTopPicksMix,
  fetchTopPicksDiscovery,
  readTopPicksCache,
  writeTopPicksCache,
  clearTopPicksCache,
  type TopPickItem,
  type MoodDial,
  fetchNewReleaseRadar,
  resolveNewReleaseTracks,
  type NewReleaseItem,
  fetchFriendBlends,
  type FriendBlend,
  BlendDetailModal,
  isWrappedSeasonalWindow,
  WrappedModal,
  useCloudSyncStore,
  UnheardDiscoverySection,
} from '@melo/ui';
import { useRouter } from '../../../../packages/ui/src/shims/navigation';
import { useQueryClient } from '@tanstack/react-query';
import { motion, AnimatePresence } from 'framer-motion';
import { OnboardingModal, UserPreferences } from '../components/OnboardingModal';

const CURATED_TRENDING: Track[] = [
  {
    id: 'trending-1',
    providerTrackId: 'Rif-RTvmmss',
    provider: 'youtube',
    title: 'Starboy',
    artist: 'The Weeknd ft. Daft Punk',
    albumArt: 'https://images.unsplash.com/photo-1514525253161-7a46d19cd819?w=500&auto=format&fit=crop&q=80',
    duration: 230,
  },
  {
    id: 'trending-2',
    providerTrackId: 'fJ9rUzIMcZQ',
    provider: 'youtube',
    title: 'Bohemian Rhapsody',
    artist: 'Queen',
    albumArt: 'https://images.unsplash.com/photo-1511671782779-c97d3d27a1d4?w=500&auto=format&fit=crop&q=80',
    duration: 354,
  },
  {
    id: 'trending-3',
    providerTrackId: 'JGwWNGJdvx8',
    provider: 'youtube',
    title: 'Shape of You',
    artist: 'Ed Sheeran',
    albumArt: 'https://images.unsplash.com/photo-1470225620780-dba8ba36b745?w=500&auto=format&fit=crop&q=80',
    duration: 233,
  },
  {
    id: 'trending-4',
    providerTrackId: '4fndeDfaWCg',
    provider: 'youtube',
    title: 'Blinding Lights',
    artist: 'The Weeknd',
    albumArt: 'https://images.unsplash.com/photo-1501386761578-eac5c94b800a?w=500&auto=format&fit=crop&q=80',
    duration: 200,
  },
  {
    id: 'trending-5',
    providerTrackId: '09R8_2nJtjg',
    provider: 'youtube',
    title: 'Sugar',
    artist: 'Maroon 5',
    albumArt: 'https://images.unsplash.com/photo-1493225457124-a3eb161ffa5f?w=500&auto=format&fit=crop&q=80',
    duration: 235,
  }
];

const CURATED_HINDI_TRENDING: Track[] = [
  {
    id: 'hindi-1',
    providerTrackId: 'kJQP7kiw5Fk',
    provider: 'youtube',
    title: 'Kesariya',
    artist: 'Arijit Singh & Pritam',
    albumArt: 'https://images.unsplash.com/photo-1511671782779-c97d3d27a1d4?w=500&auto=format&fit=crop&q=80',
    duration: 268,
  },
  {
    id: 'hindi-2',
    providerTrackId: 'sAzlWScHTc4',
    provider: 'youtube',
    title: 'Apna Bana Le',
    artist: 'Arijit Singh & Sachin-Jigar',
    albumArt: 'https://images.unsplash.com/photo-1514525253161-7a46d19cd819?w=500&auto=format&fit=crop&q=80',
    duration: 261,
  },
  {
    id: 'hindi-3',
    providerTrackId: 'V7LwfY5U5WI',
    provider: 'youtube',
    title: 'Chaleya',
    artist: 'Arijit Singh & Shilpa Rao',
    albumArt: 'https://images.unsplash.com/photo-1470225620780-dba8ba36b745?w=500&auto=format&fit=crop&q=80',
    duration: 200,
  },
  {
    id: 'hindi-4',
    providerTrackId: 'gvyUuxdRdR4',
    provider: 'youtube',
    title: 'Raataan Lambiyan',
    artist: 'Jubin Nautiyal & Asees Kaur',
    albumArt: 'https://images.unsplash.com/photo-1501386761578-eac5c94b800a?w=500&auto=format&fit=crop&q=80',
    duration: 230,
  },
  {
    id: 'hindi-5',
    providerTrackId: 'BddP6PYo2gs',
    provider: 'youtube',
    title: 'Pehle Bhi Main',
    artist: 'Vishal Mishra & Raj Shekhar',
    albumArt: 'https://images.unsplash.com/photo-1493225457124-a3eb161ffa5f?w=500&auto=format&fit=crop&q=80',
    duration: 250,
  },
];

const CURATED_PUNJABI_TRENDING: Track[] = [
  {
    id: 'punjabi-1',
    providerTrackId: 'VNs_cCtdbPc',
    provider: 'youtube',
    title: 'Brown Munde',
    artist: 'AP Dhillon, Gurinder Gill, Shinda Kahlon',
    albumArt: 'https://images.unsplash.com/photo-1514525253161-7a46d19cd819?w=500&auto=format&fit=crop&q=80',
    duration: 268,
  },
  {
    id: 'punjabi-2',
    providerTrackId: 'vX2cDW8LUWk',
    provider: 'youtube',
    title: 'Lover',
    artist: 'Diljit Dosanjh',
    albumArt: 'https://images.unsplash.com/photo-1493225457124-a3eb161ffa5f?w=500&auto=format&fit=crop&q=80',
    duration: 198,
  },
  {
    id: 'punjabi-3',
    providerTrackId: 'cl0a3i2wFcc',
    provider: 'youtube',
    title: '295',
    artist: 'Sidhu Moose Wala',
    albumArt: 'https://images.unsplash.com/photo-1511671782779-c97d3d27a1d4?w=500&auto=format&fit=crop&q=80',
    duration: 270,
  },
  {
    id: 'punjabi-4',
    providerTrackId: 'cWMxCE2HTag',
    provider: 'youtube',
    title: 'Softly',
    artist: 'Karan Aujla & Ikky',
    albumArt: 'https://images.unsplash.com/photo-1470225620780-dba8ba36b745?w=500&auto=format&fit=crop&q=80',
    duration: 155,
  },
  {
    id: 'punjabi-5',
    providerTrackId: 'dCmp56tSSmA',
    provider: 'youtube',
    title: 'Born to Shine',
    artist: 'Diljit Dosanjh',
    albumArt: 'https://images.unsplash.com/photo-1501386761578-eac5c94b800a?w=500&auto=format&fit=crop&q=80',
    duration: 213,
  },
];

export function HomePage() {
  const router = useRouter();
  const { user, setAuth } = useAuthStore();
  const { setQueue, currentTrack } = usePlayerStore();

  // Onboarding modal & user preferences state
  const [isOnboardingOpen, setIsOnboardingOpen] = useState(false);
  const [hasCompletedOnboarding, setHasCompletedOnboarding] = useState(false);
  const [isCheckingOnboarding, setIsCheckingOnboarding] = useState(true);
  const [userPreferences, setUserPreferences] = useState<UserPreferences>({
    languages: [],
    favoriteArtists: [],
  });
  const [dismissRevision, setDismissRevision] = useState(0);

  useEffect(() => {
    const onDismissChanged = () => setDismissRevision((n) => n + 1);
    window.addEventListener(TASTE_DISMISS_EVENT, onDismissChanged);
    return () => window.removeEventListener(TASTE_DISMISS_EVENT, onDismissChanged);
  }, []);

  // Local History + Library Data for Library-First Seeding
  const [localHistory, setLocalHistory] = useState<Track[]>([]);
  const [cleanDeezerTracks, setCleanDeezerTracks] = useState<Track[]>([]);
  const moodDial = useUIStore((s) => s.moodDial);
  const setMoodDial = useUIStore((s) => s.setMoodDial);
  const pinnedItems = useUIStore((s) => s.pinnedItems);
  const queryClient = useQueryClient();
  const { data: favoritesList } = useFavorites();
  const { data: userPlaylists } = usePlaylists();
  const { data: forgottenFavorites } = useForgottenFavorites();
  const effectiveOfflineMode = useOfflineModeStore((s) => s.effectiveOfflineMode);
  const { downloadedTracks } = useOfflineSync();
  const localMusicTracks = useLocalMusicStore((s) => s.tracks);

  const offlineLocalTrackIds = React.useMemo(
    () => new Set(localMusicTracks.map((t) => getTrackId(t) || t.id).filter(Boolean)),
    [localMusicTracks]
  );

  const filterForOffline = React.useCallback(
    (tracks: Track[]): Track[] => {
      if (!effectiveOfflineMode) return tracks;
      return tracks.filter((t) =>
        isTrackLocallyPlayable(t, {
          downloadedIds: downloadedTracks,
          localTrackIds: offlineLocalTrackIds,
        })
      );
    },
    [effectiveOfflineMode, downloadedTracks, offlineLocalTrackIds]
  );

  const [topPicksItems, setTopPicksItems] = useState<TopPickItem[]>(() => {
    return (
      readTopPicksCache(moodDial) ||
      buildTopPicksMix({
        history: [],
        discoveryCandidates: [],
        fallbackTracks: CURATED_TRENDING,
        mood: moodDial,
        limit: 16,
      })
    );
  });
  const [isRefreshingTopPicks, setIsRefreshingTopPicks] = useState(false);
  const [topPicksRefreshNonce, setTopPicksRefreshNonce] = useState(0);
  const [topPicksRemotePool, setTopPicksRemotePool] = useState<Track[]>([]);
  const [newReleases, setNewReleases] = useState<NewReleaseItem[]>([]);
  const [resolvingRadarId, setResolvingRadarId] = useState<string | null>(null);
  const [friendBlends, setFriendBlends] = useState<FriendBlend[]>([]);
  const [selectedBlend, setSelectedBlend] = useState<FriendBlend | null>(null);
  const [isWrappedOpen, setIsWrappedOpen] = useState(false);
  const followedArtists = useUIStore((s) => s.followedArtists);
  const isCloudSignedIn = useCloudSyncStore((s) => s.isSignedIn);
  const seasonalWrapped = React.useMemo(() => isWrappedSeasonalWindow(), []);

  // Load preferences from SQLite / localStorage
  const refreshPreferences = async () => {
    let isCompleted = false;
    let resolvedPrefs: UserPreferences | null = null;
    try {
      const completedFlag = await sqliteGetSetting('melo_has_completed_onboarding');
      if (completedFlag === 'true') {
        isCompleted = true;
      }
      const raw = await sqliteGetSetting('melo_user_preferences');
      if (raw) {
        const parsed = JSON.parse(raw);
        setUserPreferences(parsed);
        resolvedPrefs = parsed;
        isCompleted = true;
      }
    } catch {}

    if (typeof window !== 'undefined') {
      if (localStorage.getItem('melo_has_completed_onboarding') === 'true') {
        isCompleted = true;
      }
      const ls = localStorage.getItem('melo_user_preferences');
      if (ls) {
        try {
          const parsed = JSON.parse(ls);
          setUserPreferences(parsed);
          if (!resolvedPrefs) resolvedPrefs = parsed;
          isCompleted = true;
        } catch {}
      }
    }

    if (user?.preferences?.languages?.length) {
      setUserPreferences(user.preferences as any);
      if (!resolvedPrefs) resolvedPrefs = user.preferences as any;
      isCompleted = true;
    }

    // Migrate pre-existing onboarding preferences into TasteProfile once at boot if missing
    if (isCompleted && resolvedPrefs) {
      const profile = loadTasteProfile();
      if (!profile.onboardingCompletedAt) {
        seedTasteFromOnboarding({
          artists: resolvedPrefs.favoriteArtists?.map((a) => a.name) || [],
          genres: resolvedPrefs.genres || [],
          languages: resolvedPrefs.languages || [],
          mood: resolvedPrefs.mood,
        });
        if (resolvedPrefs.mood) {
          setMoodDial(resolvedPrefs.mood);
        }
        queryClient.invalidateQueries({ queryKey: ['homeShelves'] }).catch(() => {});
      }
    }

    setHasCompletedOnboarding(isCompleted);
    setIsCheckingOnboarding(false);
  };

  // Fetch local listening history from SQLite (up to 100 tracks to accurately identify overplayed tracks)
  const refreshHistory = async () => {
    try {
      const hist = await sqliteGetHistory(100);
      if (hist && hist.length > 0) {
        setLocalHistory(hist);
      }
    } catch (e) {
      console.warn('Failed to load SQLite history on HomePage:', e);
    }
  };

  useEffect(() => {
    refreshPreferences();
    refreshHistory();

    const handleResetOnboarding = () => {
      setHasCompletedOnboarding(false);
      setUserPreferences({ languages: [], favoriteArtists: [] });
      setIsOnboardingOpen(true);
    };

    window.addEventListener('melo_reset_onboarding', handleResetOnboarding);
    return () => window.removeEventListener('melo_reset_onboarding', handleResetOnboarding);
  }, []);

  // Whenever a track plays, update recent history and recommendations
  useEffect(() => {
    if (currentTrack) {
      const timer = setTimeout(() => {
        refreshHistory();
      }, 1000);
      return () => clearTimeout(timer);
    }
  }, [currentTrack]);

  const hasUserTaste = React.useMemo(() => {
    const favCount = favoritesList?.length || 0;
    const plTrackCount = (userPlaylists || []).reduce(
      (sum, pl) => sum + (Array.isArray(pl?.tracks) ? pl.tracks.length : 0),
      0
    );
    const prefArtists = userPreferences.favoriteArtists?.length || 0;
    const profile = loadTasteProfile();
    return (
      localHistory.length > 0 ||
      favCount > 0 ||
      plTrackCount > 0 ||
      prefArtists > 0 ||
      (profile.onboardingArtists?.length || 0) > 0 ||
      Object.keys(profile.artists || {}).length > 0
    );
  }, [localHistory.length, favoritesList, userPlaylists, userPreferences.favoriteArtists, dismissRevision]);

  const userTasteCohorts = React.useMemo(() => {
    const cohorts = new Set<RadioCohort>();
    const playlistTracks = (userPlaylists || []).flatMap((p) => (Array.isArray(p?.tracks) ? p.tracks : []));
    const tasteTracks = [...localHistory, ...(favoritesList || []), ...playlistTracks];
    for (const track of tasteTracks) {
      if (isTrackNotInterested(track)) continue;
      cohorts.add(classifyRadioCohort(track, tasteTracks));
    }
    const profile = loadTasteProfile();
    const prefLangs = [
      ...(userPreferences.languages || []),
      ...(profile.preferredLanguages || []),
    ];
    for (const lang of prefLangs) {
      const l = String(lang || '').toLowerCase();
      if (l.includes('hindi') || l.includes('bollywood') || l.includes('urdu')) cohorts.add('hindi_bollywood');
      else if (l.includes('punjabi')) cohorts.add('punjabi');
      else if (l.includes('english') || l.includes('pop') || l.includes('rock') || l.includes('hip hop')) cohorts.add('english_western');
      else if (l.includes('haryanvi') || l.includes('bhojpuri') || l.includes('tamil') || l.includes('telugu') || l.includes('marathi')) cohorts.add('regional_indian');
    }
    const prefArtistNames = [
      ...(userPreferences.favoriteArtists?.map((a) => a.name) || []),
      ...(profile.onboardingArtists || []),
    ];
    for (const name of prefArtistNames) {
      if (!name) continue;
      cohorts.add(classifyRadioCohort({ provider: 'youtube', title: '', artist: name, duration: 200 }));
    }
    return cohorts;
  }, [localHistory, favoritesList, userPlaylists, userPreferences.languages, userPreferences.favoriteArtists, dismissRevision]);

  const showHindiTrending = !hasUserTaste || userTasteCohorts.has('hindi_bollywood');
  const showPunjabiTrending = !hasUserTaste || userTasteCohorts.has('punjabi');

  const librarySeeds = React.useMemo(
    () =>
      buildLibraryFirstSeeds({
        history: localHistory.filter((t) => !isTrackNotInterested(t)),
        favorites: (favoritesList || []).filter((t) => !isTrackNotInterested(t)),
        playlists: userPlaylists || [],
        preferredArtists: userPreferences.favoriteArtists?.map((a) => a.name) || [],
        fallbackArtists: hasUserTaste ? [] : ['The Weeknd', 'Arijit Singh'],
      }),
    [localHistory, favoritesList, userPlaylists, userPreferences.favoriteArtists, hasUserTaste, dismissRevision]
  );

  // Library-First Seeded Artists & Track (Recently Played -> Favorites -> Playlists -> Onboarding)
  const primaryArtist = librarySeeds.primaryArtist;
  const secondaryArtist = librarySeeds.secondaryArtist;
  const topRecentTrack = librarySeeds.topTrack;

  // Primary Stage 2 Clean Candidate Fetcher (Deezer Public API using taste + cold-start seeds)
  const coldStartSeeds = getSeedArtistsForColdStart(
    loadTasteProfile(),
    librarySeeds.topArtists,
    3
  );
  const seedArtistsKey = coldStartSeeds.join('|');
  useEffect(() => {
    if (coldStartSeeds.length === 0) {
      return;
    }
    let cancelled = false;
    sqliteFetchCleanRecCandidates(coldStartSeeds, 36)
      .then((tracks) => {
        if (!cancelled && tracks.length > 0) {
          setCleanDeezerTracks(tracks);
        }
      })
      .catch(() => {});
    return () => {
      cancelled = true;
    };
  }, [seedArtistsKey]);

  // Keep Desktop SQLite history + favorites synced into Osmosis TasteProfile for Home & Cloud Sync
  useEffect(() => {
    if (localHistory.length > 0 || (favoritesList && favoritesList.length > 0)) {
      syncTasteFromHistoryAndFavorites(localHistory, favoritesList || []);
    }
  }, [localHistory, favoritesList]);

  // Fetch 45-day official New Release Radar for up to 15 top artists (non-cold-start only)
  const radarArtistsKey = [
    ...followedArtists.map((a) => a.name),
    ...coldStartSeeds,
  ]
    .slice(0, 15)
    .join('|');
  useEffect(() => {
    if (!hasUserTaste || effectiveOfflineMode) {
      setNewReleases([]);
      return;
    }
    const candidates = [
      ...followedArtists.map((a) => a.name),
      ...(userPreferences.favoriteArtists?.map((a) => a.name) || []),
      ...coldStartSeeds,
    ];
    if (candidates.length === 0) return;
    let cancelled = false;
    fetchNewReleaseRadar(candidates)
      .then((items) => {
        if (!cancelled) setNewReleases(items);
      })
      .catch(() => {});
    return () => {
      cancelled = true;
    };
  }, [hasUserTaste, radarArtistsKey, effectiveOfflineMode]);

  // Load Friend Blends for Home shelf when signed in
  useEffect(() => {
    if (!isCloudSignedIn || effectiveOfflineMode) {
      setFriendBlends([]);
      return;
    }
    let cancelled = false;
    fetchFriendBlends()
      .then((res) => {
        if (!cancelled && res.ok && res.data) {
          setFriendBlends(res.data);
        }
      })
      .catch(() => {});
    return () => {
      cancelled = true;
    };
  }, [isCloudSignedIn, effectiveOfflineMode]);

  // Set of overplayed track identifiers (heard 3 or more times locally)
  const overplayedSet = React.useMemo(() => {
    const counts: Record<string, number> = {};
    for (const track of localHistory) {
      const id = track.providerTrackId || track.id;
      const norm = normalizeTrackTitle(track.title);
      if (id) counts[id] = (counts[id] || 0) + 1;
      if (norm) counts[norm] = (counts[norm] || 0) + 1;
    }
    const set = new Set<string>();
    for (const [key, count] of Object.entries(counts)) {
      if (count >= 3) {
        set.add(key);
      }
    }
    return set;
  }, [localHistory]);

  // Filter non-music/podcast/clip/0:00/dismissed noise FIRST, enforce user taste cohort if known, then rank
  const filterOutOverplayed = React.useCallback((tracks: Track[]): Track[] => {
    const profile = loadTasteProfile();
    const cleanTracks = filterRecommendedTracks(tracks, {
      requireCleanRadio: true,
      profile,
    });
    if (cleanTracks.length === 0) return cleanTracks;

    const cohortFiltered =
      hasUserTaste && userTasteCohorts.size > 0
        ? cleanTracks.filter((t) => {
            const candCohort = classifyRadioCohort(t);
            return Array.from(userTasteCohorts).some((uc) => isHardAllowedRadioCohort(uc, candCohort));
          })
        : cleanTracks;
    const basePool = cohortFiltered.length > 0 ? cohortFiltered : cleanTracks;

    let pool = basePool;
    if (overplayedSet.size > 0) {
      const filtered = basePool.filter((t) => {
        const id = t.providerTrackId || t.id;
        const norm = normalizeTrackTitle(t.title);
        if (id && overplayedSet.has(id)) return false;
        if (norm && overplayedSet.has(norm)) return false;
        return true;
      });
      // Fallback safeguard preserves recommendation quality filter (only relaxes overplayed filter)
      pool = filtered.length >= 3 ? filtered : basePool;
    }

    const ranked = rankRecommendations(pool, {
      profile,
      anchorTrack: topRecentTrack || currentTrack || null,
      sessionHistory: profile.sessionHistory,
      mood: moodDial,
      limit: 20,
    });
    return ranked.length > 0 ? ranked : pool;
  }, [overplayedSet, moodDial, topRecentTrack, currentTrack, hasUserTaste, userTasteCohorts, dismissRevision]);

  // ── Categorized Searches for Rich Shelves ──────────────────────────────
  const featuredQuery =
    hasUserTaste && !showHindiTrending && !showPunjabiTrending
      ? `${primaryArtist || 'Global Pop'} top hits official audio`
      : 'Trending Songs 2024 Hits';
  const { data: featuredResults, isLoading: isFeaturedLoading } = useCategorizedSearch(
    effectiveOfflineMode ? '' : featuredQuery,
    'song'
  );
  const { data: hindiResults } = useCategorizedSearch(
    !effectiveOfflineMode && showHindiTrending ? 'Trending Hindi Songs 2024 Bollywood' : '',
    'song'
  );
  const { data: punjabiResults } = useCategorizedSearch(
    !effectiveOfflineMode && showPunjabiTrending ? 'Trending Punjabi Songs 2024 Top Hits' : '',
    'song'
  );
  const { data: dailyMix1Results } = useCategorizedSearch(
    !effectiveOfflineMode && primaryArtist ? `${primaryArtist} top songs official audio` : '',
    'song'
  );
  const { data: dailyMix2Results } = useCategorizedSearch(
    !effectiveOfflineMode && secondaryArtist ? `${secondaryArtist} top songs official audio` : '',
    'song'
  );
  
  // "Similar to this song" search
  const similarQuery = topRecentTrack 
    ? `${topRecentTrack.artist} ${topRecentTrack.title}`
    : `${primaryArtist} hits`;
  const { data: similarResults } = useCategorizedSearch(
    effectiveOfflineMode ? '' : similarQuery,
    'song'
  );

  const { data: apiShelves } = useHomeShelves(!effectiveOfflineMode);

  // Resolved track lists with guaranteed fallbacks and overplayed filtering
  const featuredSongs = React.useMemo(() => {
    const raw = effectiveOfflineMode
      ? [...filterForOffline(favoritesList || []), ...filterForOffline(localHistory), ...localMusicTracks]
      : featuredResults?.songs?.length
      ? featuredResults.songs
      : CURATED_TRENDING;
    return filterForOffline(filterOutOverplayed(raw));
  }, [
    effectiveOfflineMode,
    featuredResults,
    filterOutOverplayed,
    filterForOffline,
    favoritesList,
    localHistory,
    localMusicTracks,
  ]);

  const hindiSongs = React.useMemo(() => {
    if (!showHindiTrending) return [];
    const raw = hindiResults?.songs?.length ? hindiResults.songs : CURATED_HINDI_TRENDING;
    return filterOutOverplayed(raw);
  }, [showHindiTrending, hindiResults, filterOutOverplayed]);

  const punjabiSongs = React.useMemo(() => {
    if (!showPunjabiTrending) return [];
    const raw = punjabiResults?.songs?.length ? punjabiResults.songs : CURATED_PUNJABI_TRENDING;
    return filterOutOverplayed(raw);
  }, [showPunjabiTrending, punjabiResults, filterOutOverplayed]);

  const dailyMix1Songs = React.useMemo(() => {
    const base = effectiveOfflineMode
      ? filterForOffline([...(favoritesList || []), ...localHistory, ...localMusicTracks])
      : dailyMix1Results?.songs?.length
      ? dailyMix1Results.songs
      : showHindiTrending
      ? hindiSongs
      : featuredSongs;
    const merged = cleanDeezerTracks.length > 0 && !effectiveOfflineMode ? deduplicateTracks([...cleanDeezerTracks, ...base], 40) : base;
    return filterForOffline(filterOutOverplayed(merged));
  }, [effectiveOfflineMode, favoritesList, localHistory, localMusicTracks, dailyMix1Results, showHindiTrending, hindiSongs, featuredSongs, cleanDeezerTracks, filterOutOverplayed, filterForOffline]);

  const dailyMix2Songs = React.useMemo(() => {
    const raw = effectiveOfflineMode
      ? []
      : dailyMix2Results?.songs?.length
      ? dailyMix2Results.songs
      : showPunjabiTrending
      ? punjabiSongs
      : [];
    return filterForOffline(filterOutOverplayed(raw));
  }, [effectiveOfflineMode, dailyMix2Results, showPunjabiTrending, punjabiSongs, filterOutOverplayed, filterForOffline]);

  const similarSongs = React.useMemo(() => {
    const base = effectiveOfflineMode
      ? []
      : similarResults?.songs?.length
      ? similarResults.songs
      : featuredSongs;
    const merged = cleanDeezerTracks.length > 0 && !effectiveOfflineMode ? deduplicateTracks([...base, ...cleanDeezerTracks], 40) : base;
    if (topRecentTrack) {
      const { tracks: cohortLocked } = filterAndRankRadioCandidates(merged, {
        seedTrack: topRecentTrack,
        profile: loadTasteProfile(),
        overplayedKeys: overplayedSet,
        limit: 20,
      });
      if (cohortLocked.length >= 4) return filterForOffline(cohortLocked);
    }
    return filterForOffline(filterOutOverplayed(merged));
  }, [effectiveOfflineMode, similarResults, featuredSongs, cleanDeezerTracks, topRecentTrack, overplayedSet, filterOutOverplayed, filterForOffline, dismissRevision]);

  // Mobile-parity personalized shelves: Unheard from Your Taste + Heavy Rotation
  const unheardFromTasteSongs = React.useMemo(() => {
    const historyIds = new Set(localHistory.map((t) => getTrackId(t)).filter(Boolean));
    const historyNorms = new Set(localHistory.map((t) => normalizeTrackTitle(t.title)).filter(Boolean));
    const pool = deduplicateTracks(
      [...cleanDeezerTracks, ...dailyMix1Songs, ...dailyMix2Songs],
      40
    ).filter((t) => {
      const id = getTrackId(t);
      const norm = normalizeTrackTitle(t.title);
      return id && !historyIds.has(id) && (!norm || !historyNorms.has(norm));
    });
    return filterOutOverplayed(pool).slice(0, 15);
  }, [localHistory, cleanDeezerTracks, dailyMix1Songs, dailyMix2Songs, filterOutOverplayed]);

  const heavyRotationSongs = React.useMemo(() => {
    const profile = loadTasteProfile();
    const counts = new Map<string, { track: Track; hits: number }>();
    for (const t of filterForOffline([...localHistory, ...(favoritesList || []), ...localMusicTracks])) {
      if (isTrackNotInterested(t, profile)) continue;
      const id = getTrackId(t);
      if (!id) continue;
      const cur = counts.get(id);
      if (cur) {
        cur.hits += 1;
      } else {
        counts.set(id, { track: t, hits: 1 });
      }
    }
    return Array.from(counts.values())
      .sort((a, b) => b.hits - a.hits)
      .map((entry) => entry.track)
      .slice(0, 15);
  }, [localHistory, favoritesList, localMusicTracks, filterForOffline, dismissRevision]);

  // Mobile-parity Daily Mixes (Daily Mix 1–4) & Mood Mixes
  const desktopDailyMixes = React.useMemo(() => {
    const profile = loadTasteProfile();
    const comfortPool = filterForOffline([...localHistory, ...(favoritesList || []), ...localMusicTracks]);
    const rawDiscovery = effectiveOfflineMode
      ? filterForOffline([...cleanDeezerTracks, ...localMusicTracks])
      : [
          ...cleanDeezerTracks,
          ...topPicksRemotePool,
          ...(dailyMix1Results?.songs || []),
          ...(dailyMix2Results?.songs || []),
          ...(showHindiTrending ? hindiResults?.songs || [] : []),
          ...(showPunjabiTrending ? punjabiResults?.songs || [] : []),
          ...(featuredResults?.songs || []),
          ...(hasUserTaste && !showHindiTrending && !showPunjabiTrending
            ? CURATED_TRENDING
            : hasUserTaste
            ? []
            : [...CURATED_TRENDING, ...CURATED_HINDI_TRENDING, ...CURATED_PUNJABI_TRENDING]),
          ...(showHindiTrending ? CURATED_HINDI_TRENDING : []),
          ...(showPunjabiTrending ? CURATED_PUNJABI_TRENDING : []),
        ];
    const discoveryPool =
      hasUserTaste && userTasteCohorts.size > 0
        ? rawDiscovery.filter((t) =>
            Array.from(userTasteCohorts).some((uc) =>
              isHardAllowedRadioCohort(uc, classifyRadioCohort(t))
            )
          )
        : rawDiscovery;

    return buildDesktopDailyMixes({
      comfortPool,
      discoveryPool,
      seedArtists: [
        ...librarySeeds.topArtists,
        ...(userPreferences.favoriteArtists?.map((a) => a.name) || []),
        primaryArtist,
        secondaryArtist,
      ].filter(Boolean),
      profile,
      mood: moodDial,
      maxMixes: 4,
    });
  }, [
    localHistory,
    favoritesList,
    cleanDeezerTracks,
    topPicksRemotePool,
    dailyMix1Results,
    dailyMix2Results,
    hindiResults,
    punjabiResults,
    featuredResults,
    showHindiTrending,
    showPunjabiTrending,
    hasUserTaste,
    userTasteCohorts,
    librarySeeds.topArtists,
    userPreferences.favoriteArtists,
    primaryArtist,
    secondaryArtist,
    moodDial,
    dismissRevision,
  ]);

  const desktopMoodMixes = React.useMemo(() => {
    const profile = loadTasteProfile();
    const rawPool = [
      ...localHistory,
      ...(favoritesList || []),
      ...cleanDeezerTracks,
      ...topPicksRemotePool,
      ...hindiSongs,
      ...punjabiSongs,
      ...featuredSongs,
    ];
    const cohortPool =
      hasUserTaste && userTasteCohorts.size > 0
        ? rawPool.filter((t) =>
            Array.from(userTasteCohorts).some((uc) =>
              isHardAllowedRadioCohort(uc, classifyRadioCohort(t))
            )
          )
        : rawPool;
    return buildDesktopMoodMixes(cohortPool, profile);
  }, [
    localHistory,
    favoritesList,
    cleanDeezerTracks,
    topPicksRemotePool,
    hindiSongs,
    punjabiSongs,
    featuredSongs,
    hasUserTaste,
    userTasteCohorts,
    dismissRevision,
  ]);

  const rediscoverFavorites = React.useMemo(() => {
    const profile = loadTasteProfile();
    const raw = forgottenFavorites && forgottenFavorites.length > 0 ? forgottenFavorites : [];
    return filterRecommendedTracks(raw, { profile, requireCleanRadio: true }).slice(0, 15);
  }, [forgottenFavorites, dismissRevision]);

  const filteredApiShelves = React.useMemo(() => {
    if (!apiShelves) return [];
    return apiShelves
      .map((shelf) => ({
        ...shelf,
        items: filterOutOverplayed(shelf.items),
      }))
      .filter((shelf) => shelf.items.length > 0);
  }, [apiShelves, filterOutOverplayed]);

  // Speculative prefetching: preheat top featured songs without standby clash
  useEffect(() => {
    if (featuredSongs && featuredSongs.length > 0) {
      // Exclusively prime standby audio element for #1 featured track
      warmupStandbyTrack(featuredSongs[0], { isSoleStandby: true });

      // Silently prefetch backend RAM buffers for #2 and #3
      featuredSongs.slice(1, 3).forEach((track) => {
        warmupStandbyTrack(track, { isSoleStandby: false });
      });
    }
  }, [featuredSongs]);

  const handlePlayAll = (tracks: Track[], title?: string) => {
    if (!tracks || tracks.length === 0) return;
    setQueue(tracks, 0, title ? { type: 'custom', name: title } : undefined);
  };

  // Top Picks 4-hour cached smart mix (hydrates instantly, refreshes cleanly in background or on manual Refresh / moodDial change / Not Interested)
  useEffect(() => {
    const profile = loadTasteProfile();
    const cached =
      topPicksRefreshNonce === 0 && dismissRevision === 0 ? readTopPicksCache(moodDial) : null;
    if (cached && cached.length > 0 && !hasUserTaste) {
      setTopPicksItems(cached);
      return;
    }

    let cancelled = false;
    const preferredArtists = userPreferences.favoriteArtists?.map((a) => a.name) || [];
    const fallbackPool = effectiveOfflineMode
      ? filterForOffline([...(favoritesList || []), ...localHistory, ...localMusicTracks])
      : [
          ...CURATED_TRENDING,
          ...(showHindiTrending ? CURATED_HINDI_TRENDING : []),
          ...(showPunjabiTrending ? CURATED_PUNJABI_TRENDING : []),
        ];

    const buildAndCommit = (remotePool: Track[], persistCache: boolean) => {
      if (cancelled) return;
      const rawDiscovery = effectiveOfflineMode ? [] : [...remotePool, ...cleanDeezerTracks];
      const cohortDiscovery =
        hasUserTaste && userTasteCohorts.size > 0
          ? rawDiscovery.filter((t) =>
              Array.from(userTasteCohorts).some((uc) =>
                isHardAllowedRadioCohort(uc, classifyRadioCohort(t))
              )
            )
          : rawDiscovery;
      const combinedDiscovery = cohortDiscovery.length > 0 ? cohortDiscovery : rawDiscovery;
      const offset =
        topPicksRefreshNonce > 0 && combinedDiscovery.length > 3
          ? (topPicksRefreshNonce * 4) % combinedDiscovery.length
          : 0;
      const rotatedDiscovery =
        offset > 0
          ? [...combinedDiscovery.slice(offset), ...combinedDiscovery.slice(0, offset)]
          : combinedDiscovery;

      const built = buildTopPicksMix({
        history: localHistory,
        favorites: favoritesList || [],
        playlists: (userPlaylists as any[]) || [],
        pinnedItems,
        discoveryCandidates: rotatedDiscovery,
        fallbackTracks: fallbackPool,
        profile,
        mood: moodDial,
        limit: 16,
      });

      setTopPicksItems(built);
      if (persistCache && (localHistory.length > 0 || remotePool.length > 0)) {
        writeTopPicksCache(built, moodDial, `${seedArtistsKey}:${localHistory.length}`);
      }
    };

    // Instant local/offline render before async network discovery finishes
    buildAndCommit(topPicksRemotePool, false);

    if (cached && cached.length > 0 && topPicksRemotePool.length === 0) {
      // Even when cached exists with taste, let fresh discovery run if remote pool is empty
    }

    if (effectiveOfflineMode || (typeof navigator !== 'undefined' && navigator.onLine === false)) {
      setIsRefreshingTopPicks(false);
      return;
    }

    fetchTopPicksDiscovery({
      history: localHistory,
      favorites: favoritesList || [],
      preferredArtists,
      profile,
    })
      .then((freshDiscovery) => {
        if (cancelled) return;
        if (freshDiscovery.length > 0) {
          setTopPicksRemotePool(freshDiscovery);
          buildAndCommit(freshDiscovery, true);
        } else {
          buildAndCommit(topPicksRemotePool, localHistory.length > 0);
        }
      })
      .catch(() => {})
      .finally(() => {
        if (!cancelled) {
          setIsRefreshingTopPicks(false);
        }
      });

    return () => {
      cancelled = true;
    };
  }, [
    moodDial,
    topPicksRefreshNonce,
    localHistory,
    favoritesList,
    userPlaylists,
    pinnedItems,
    cleanDeezerTracks,
    seedArtistsKey,
    dismissRevision,
    hasUserTaste,
    showHindiTrending,
    showPunjabiTrending,
    userTasteCohorts,
    effectiveOfflineMode,
    filterForOffline,
  ]);

  const handleRefreshTopPicks = () => {
    clearTopPicksCache();
    setIsRefreshingTopPicks(true);
    setTopPicksRefreshNonce((n) => n + 1);
  };

  const handlePlayTopPickTrack = (track: Track, queue: Track[]) => {
    const clickedId = getTrackId(track);
    const idx = queue.findIndex((t) => getTrackId(t) === clickedId);
    setQueue(queue, idx >= 0 ? idx : 0, { type: 'custom', name: 'Top Picks' });
  };

  return (
    <motion.div 
      initial={{ opacity: 0, y: 10 }}
      animate={{ opacity: 1, y: 0 }}
      exit={{ opacity: 0 }}
      transition={{ duration: 0.22 }}
      className="p-6 sm:p-10 pb-36 max-w-[1600px] mx-auto space-y-12 select-none"
    >
      {/* ── Hero Banner (Solid Zinc-900 / Specular Tactile Surface) ─────── */}
      <div className="relative rounded-3xl p-8 sm:p-12 overflow-hidden bg-zinc-900/85 border border-white/10 border-t-white/20 backdrop-blur-2xl shadow-2xl">
        <div className="relative z-10 flex flex-col lg:flex-row lg:items-end justify-between gap-6">
          <div className="max-w-2xl space-y-5">
            <div className="inline-flex items-center gap-2 px-3.5 py-1 rounded-full bg-white/5 border border-white/15 text-xs font-semibold text-zinc-300">
              <Sparkles className="w-3.5 h-3.5 text-zinc-400" />
              <span>Melo Desktop Edition</span>
            </div>
            
            <h1 className="font-heading text-3xl sm:text-5xl font-black text-white tracking-tight leading-tight">
              Infinite High-Fidelity <br />
              <span className="text-white">
                Music Streaming
              </span>
            </h1>

            <p className="font-data text-sm sm:text-base text-zinc-300 leading-relaxed max-w-xl">
              Instant playback with background buffering, synchronized lyrics, Living Cover backdrop, Daily Mixes, and regional trending charts.
            </p>
          </div>

          {/* ── Mood Dial Pill Selector (Chill | Balanced | Hype) ─────────── */}
          <div className="flex flex-col items-start lg:items-end gap-2 shrink-0">
            <span className="text-[11px] uppercase tracking-wider font-semibold text-zinc-400">
              Mood Dial
            </span>
            <div
              role="group"
              aria-label="Recommendation Mood Dial"
              className="inline-flex items-center p-1 rounded-full bg-black/40 border border-white/10 backdrop-blur-md"
            >
              {(['chill', 'balanced', 'hype'] as MoodDial[]).map((mode) => {
                const isActive = moodDial === mode;
                const label = mode === 'chill' ? 'Chill' : mode === 'hype' ? 'Hype' : 'Balanced';
                return (
                  <button
                    key={mode}
                    type="button"
                    onClick={() => setMoodDial(mode)}
                    className={`px-4 py-1.5 rounded-full text-xs font-semibold transition-all cursor-pointer ${
                      isActive
                        ? 'bg-white text-zinc-950 shadow-sm'
                        : 'text-zinc-300 hover:text-white'
                    }`}
                  >
                    {label}
                  </button>
                );
              })}
            </div>
          </div>
        </div>
      </div>

      {/* ── Cold-Start Onboarding Banner (Solid Zinc-900 / Amber Accent) ─ */}
      {!isCheckingOnboarding && !hasCompletedOnboarding && (
        <div className="p-7 sm:p-8 rounded-3xl bg-zinc-900/90 border border-white/10 border-t-white/20 flex flex-col sm:flex-row items-start sm:items-center justify-between gap-6 shadow-2xl relative overflow-hidden backdrop-blur-xl">
          <div className="relative z-10">
            <div className="flex items-center gap-2 text-zinc-300 font-bold text-xs uppercase tracking-wider mb-2">
              <Compass className="w-4 h-4 text-white" />
              <span>Cold-Start Setup</span>
            </div>
            <h3 className="font-heading text-xl sm:text-2xl font-black text-white mb-1.5">
              Tune your recommendation algorithm
            </h3>
            <p className="font-data text-xs sm:text-sm text-zinc-300 max-w-xl leading-relaxed">
              Choose your favorite languages (Hindi, Punjabi, English, etc.) and favorite artists so we can tailor your Daily Mix and regional feeds.
            </p>
          </div>

          <button
            onClick={() => setIsOnboardingOpen(true)}
            className="flex items-center gap-2 px-7 py-3 rounded-full bg-white hover:bg-zinc-200 text-zinc-950 font-bold text-sm transition-all shadow-lg hover:scale-105 active:scale-95 shrink-0 cursor-pointer"
          >
            <span>Start Onboarding</span>
            <ArrowRight className="w-4 h-4" />
          </button>
        </div>
      )}

      {/* ── Section: Live Unheard Discovery (synced with Dig + Artist Tuner) ─ */}
      <UnheardDiscoverySection
        disabled={effectiveOfflineMode}
        favoriteArtists={(userPreferences.favoriteArtists || [])
          .map((a: any) => (typeof a === 'string' ? a : a?.name))
          .filter(Boolean)}
        historyTracks={localHistory}
      />

      {/* ── Section: Top Picks (YouTube Music Style 4-Row Mix) ────────── */}
      <TopPicksShelf
        items={topPicksItems}
        isRefreshing={isRefreshingTopPicks}
        onRefresh={handleRefreshTopPicks}
        onPlayAll={(tracks) => handlePlayAll(tracks, 'Top Picks')}
        onPlayTrack={handlePlayTopPickTrack}
        onNavigate={(path) => router.push(path)}
      />

      {/* ── Seasonal MELØ Wrapped Banner (June H1 & Dec Annual) ──────────── */}
      {seasonalWrapped && (
        <div className="p-6 rounded-3xl bg-zinc-900 border border-amber-400/25 flex flex-col sm:flex-row sm:items-center justify-between gap-4 shadow-xl">
          <div className="space-y-1">
            <p className="text-[11px] font-bold uppercase tracking-widest text-amber-400">
              Your Story Is Ready
            </p>
            <h3 className="text-xl font-black text-white">
              {seasonalWrapped.playlistTitle}
            </h3>
            <p className="text-xs text-zinc-300">
              See your top anthems, streak milestones, and save your custom Wrapped soundtrack.
            </p>
          </div>
          <button
            type="button"
            onClick={() => setIsWrappedOpen(true)}
            className="px-6 py-2.5 rounded-full bg-amber-400 text-zinc-950 font-bold text-xs shrink-0 hover:brightness-110 cursor-pointer"
          >
            Open Wrapped
          </button>
        </div>
      )}

      {/* ── Section: New Release Radar (Last 60 Days Official Releases) ─── */}
      {hasUserTaste && newReleases.length > 0 && (
        <section className="space-y-4 melo-scroll-section">
          <div className="flex items-center justify-between">
            <div className="flex items-center gap-2.5">
              <Sparkles className="w-5 h-5 text-emerald-400" />
              <div>
                <h2 className="text-xl sm:text-2xl font-bold text-white tracking-tight">
                  New Release Radar
                </h2>
                <p className="text-xs text-zinc-400">
                  Fresh singles, EPs, and albums from artists you follow
                </p>
              </div>
            </div>
          </div>
          <CarouselShelf title="">
            {newReleases.map((rel) => {
              const isBusy = resolvingRadarId === rel.id;
              return (
                <button
                  key={rel.id}
                  type="button"
                  disabled={isBusy}
                  onClick={async () => {
                    if (resolvingRadarId) return;
                    setResolvingRadarId(rel.id);
                    try {
                      const playable = await resolveNewReleaseTracks(rel);
                      if (playable.length > 0) {
                        setQueue(playable, 0, {
                          type: 'custom',
                          name: `New Release · ${rel.title}`,
                        });
                      } else {
                        handlePlayAll([rel.track], 'New Release Radar');
                      }
                    } finally {
                      setResolvingRadarId(null);
                    }
                  }}
                  className="w-[180px] sm:w-[210px] shrink-0 snap-start text-left group rounded-2xl bg-zinc-900/90 hover:bg-zinc-800/90 border border-white/10 hover:border-emerald-400/40 p-3 space-y-2.5 transition-all cursor-pointer disabled:opacity-75"
                >
                  <div className="relative aspect-square w-full rounded-xl overflow-hidden bg-zinc-950">
                    {rel.albumArt ? (
                      <img
                        src={rel.albumArt}
                        alt={rel.title}
                        className="w-full h-full object-cover group-hover:scale-105 transition-transform duration-300"
                      />
                    ) : (
                      <div className="w-full h-full flex items-center justify-center">
                        <Disc3 className="w-8 h-8 text-zinc-600" />
                      </div>
                    )}
                    <span className="absolute bottom-2.5 right-2.5 w-9 h-9 rounded-full bg-white text-zinc-950 flex items-center justify-center shadow-lg opacity-90 group-hover:opacity-100">
                      {isBusy ? (
                        <Loader2 className="w-4 h-4 animate-spin" />
                      ) : (
                        <Play className="w-4 h-4 fill-current ml-0.5" />
                      )}
                    </span>
                  </div>
                  <div className="min-w-0 space-y-1">
                    <p className="text-sm font-bold text-white truncate">{rel.title}</p>
                    <p className="text-xs text-zinc-400 truncate">{rel.artist}</p>
                    <div className="flex items-center justify-between pt-0.5 text-[10px] text-zinc-400">
                      <span className="px-1.5 py-0.5 rounded bg-emerald-500/15 text-emerald-300 font-semibold">
                        {rel.kind}
                      </span>
                      <span className="tabular-nums">{rel.releaseDate.slice(0, 10)}</span>
                    </div>
                  </div>
                </button>
              );
            })}
          </CarouselShelf>
        </section>
      )}

      {/* ── Section: Friend Blends ──────────────────────────────────────── */}
      {friendBlends.length > 0 && (
        <section className="space-y-4 melo-scroll-section">
          <div className="flex items-center justify-between">
            <div>
              <h2 className="text-xl sm:text-2xl font-bold text-white tracking-tight">
                Friend Blends
              </h2>
              <p className="text-xs text-zinc-400">Shared mixes synced with your friends</p>
            </div>
            <button
              type="button"
              onClick={() => router.push('/library')}
              className="text-xs font-semibold text-zinc-300 hover:text-white cursor-pointer"
            >
              Manage in Library
            </button>
          </div>
          <div className="grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-3 gap-4">
            {friendBlends.slice(0, 3).map((b) => (
              <button
                key={b.id}
                type="button"
                onClick={() => setSelectedBlend(b)}
                className="text-left p-4 rounded-2xl bg-zinc-900/90 border border-white/10 hover:border-amber-400/40 transition-all space-y-2 cursor-pointer"
              >
                <div className="flex items-center justify-between gap-2">
                  <span className="text-sm font-black text-white truncate">
                    {b.isPending ? `${b.userAName}'s Invite` : `${b.userAName} + ${b.userBName}`}
                  </span>
                  {!b.isPending && (
                    <span className="px-2.5 py-0.5 rounded-full bg-amber-400/15 text-amber-300 text-xs font-bold shrink-0 tabular-nums">
                      {b.matchPercent}% Match
                    </span>
                  )}
                </div>
                <p className="text-xs text-zinc-400 truncate">
                  {b.isPending
                    ? `Code: ${b.inviteCode}`
                    : `${b.sharedVibeLabel || 'Shared Mix'} • ${b.tracks.length} songs`}
                </p>
              </button>
            ))}
          </div>
        </section>
      )}

      {/* ── Section: Recently Played (SQLite Local SSD) ──────────────────── */}
      {localHistory.length > 0 && (
        <section className="space-y-4 melo-scroll-section">
          <div className="flex items-center justify-between">
            <div className="flex items-center gap-2.5">
              <History className="w-5 h-5 text-white" />
              <div>
                <h2 className="text-xl sm:text-2xl font-bold text-white tracking-tight">
                  Recently Played
                </h2>
                <p className="text-xs text-zinc-400">Picked up right where you left off</p>
              </div>
            </div>
            <div className="flex items-center gap-2">
              <button
                onClick={() => handlePlayAll(localHistory, 'Recently Played')}
                className="flex items-center gap-1.5 px-3.5 py-1.5 rounded-full bg-white/10 hover:bg-white/15 border border-white/15 text-white text-xs font-semibold backdrop-blur-md transition-all active:scale-95 cursor-pointer"
              >
                <Play className="w-3.5 h-3.5 fill-current" />
                <span>Play All</span>
              </button>
              <button
                onClick={() => router.push('/history')}
                className="text-xs font-semibold text-zinc-400 hover:text-white transition-colors cursor-pointer px-2"
              >
                See all
              </button>
            </div>
          </div>

          <CarouselShelf
            title=""
            endCardTitle="View Full History"
            endCardSubtitle="All played tracks"
            onEndCardClick={() => router.push('/history')}
          >
            {localHistory.slice(0, 15).map((track, idx) => (
              <div
                key={`recent-${track.providerTrackId || track.id}-${idx}`}
                className="w-[180px] sm:w-[210px] shrink-0 snap-start"
              >
                <TrackCard
                  track={track}
                  contextQueue={localHistory}
                  trackIndex={idx}
                  queueSource={{ type: 'custom', name: 'Recently Played' }}
                />
              </div>
            ))}
          </CarouselShelf>
        </section>
      )}

      {/* ── Section: Similar to This Song / Because you listened to ─────── */}
      <section className="space-y-4 melo-scroll-section">
        <div className="flex items-center justify-between">
          <div className="flex items-center gap-2.5">
            <Radio className="w-5 h-5 text-cyan-400" />
            <div>
              <h2 className="text-xl sm:text-2xl font-bold text-white tracking-tight">
                {topRecentTrack ? `Similar to "${topRecentTrack.title}"` : `Because you like ${primaryArtist}`}
              </h2>
              <p className="text-xs text-zinc-400">
                {topRecentTrack 
                  ? `Vibes and recommendations inspired by ${topRecentTrack.artist}`
                  : `Tailored hits inspired by ${primaryArtist}`}
              </p>
            </div>
          </div>
          {similarSongs.length > 0 && (
            <button
              onClick={() => handlePlayAll(similarSongs, topRecentTrack ? `Similar to ${topRecentTrack.title}` : `Inspired by ${primaryArtist}`)}
              className="flex items-center gap-1.5 px-3.5 py-1.5 rounded-full bg-cyan-500/20 hover:bg-cyan-500/30 border border-cyan-500/30 text-cyan-200 text-xs font-semibold backdrop-blur-md transition-all active:scale-95 cursor-pointer"
            >
              <Play className="w-3.5 h-3.5 fill-current" />
              <span>Play Radio</span>
            </button>
          )}
        </div>

        <CarouselShelf
          title=""
          endCardTitle="Explore More"
          endCardSubtitle="Discover similar"
          onEndCardClick={() => router.push('/search')}
        >
          {similarSongs.map((track, idx) => (
            <div
              key={`similar-${track.providerTrackId || track.id}-${idx}`}
              className="w-[180px] sm:w-[210px] shrink-0 snap-start"
            >
              <TrackCard
                track={track}
                contextQueue={similarSongs}
                trackIndex={idx}
                queueSource={{ type: 'custom', name: 'Similar Recommendations' }}
              />
            </div>
          ))}
        </CarouselShelf>
      </section>

      {/* ── Section: Your Daily Mix 1 ────────────────────────────────────── */}
      {dailyMix1Songs.length > 0 && (
      <section className="space-y-4 melo-scroll-section">
        <div className="flex items-center justify-between">
          <div className="flex items-center gap-2.5">
            <Disc3 className="w-5 h-5 text-amber-400" />
            <div>
              <h2 className="text-xl sm:text-2xl font-bold text-white tracking-tight">
                Your Daily Mix 1
              </h2>
              <p className="text-xs text-zinc-400">Featuring new songs and fresh hits from {primaryArtist}</p>
            </div>
          </div>
          {dailyMix1Songs.length > 0 && (
            <button
              onClick={() => handlePlayAll(dailyMix1Songs, 'Daily Mix 1')}
              className="flex items-center gap-1.5 px-3.5 py-1.5 rounded-full bg-amber-500/20 hover:bg-amber-500/30 border border-amber-500/30 text-amber-200 text-xs font-semibold backdrop-blur-md transition-all active:scale-95 cursor-pointer"
            >
              <Play className="w-3.5 h-3.5 fill-current" />
              <span>Play Mix 1</span>
            </button>
          )}
        </div>

        <CarouselShelf
          title=""
          endCardTitle="Daily Mixes"
          endCardSubtitle="Explore more mixes"
          onEndCardClick={() => router.push('/search')}
        >
          {dailyMix1Songs.map((track, idx) => (
            <div
              key={`mix1-${track.providerTrackId || track.id}-${idx}`}
              className="w-[180px] sm:w-[210px] shrink-0 snap-start"
            >
              <TrackCard
                track={track}
                contextQueue={dailyMix1Songs}
                trackIndex={idx}
                queueSource={{ type: 'custom', name: 'Daily Mix 1' }}
              />
            </div>
          ))}
        </CarouselShelf>
      </section>
      )}

      {/* ── Section: Your Daily Mix 2 ────────────────────────────────────── */}
      {dailyMix2Songs.length > 0 && (
      <section className="space-y-4 melo-scroll-section">
        <div className="flex items-center justify-between">
          <div className="flex items-center gap-2.5">
            <Zap className="w-5 h-5 text-amber-400" />
            <div>
              <h2 className="text-xl sm:text-2xl font-bold text-white tracking-tight">
                Your Daily Mix 2
              </h2>
              <p className="text-xs text-zinc-400">Featuring new songs and energetic tracks from {secondaryArtist}</p>
            </div>
          </div>
          {dailyMix2Songs.length > 0 && (
            <button
              onClick={() => handlePlayAll(dailyMix2Songs, 'Daily Mix 2')}
              className="flex items-center gap-1.5 px-3.5 py-1.5 rounded-full bg-amber-500/20 hover:bg-amber-500/30 border border-amber-500/30 text-amber-200 text-xs font-semibold backdrop-blur-md transition-all active:scale-95 cursor-pointer"
            >
              <Play className="w-3.5 h-3.5 fill-current" />
              <span>Play Mix 2</span>
            </button>
          )}
        </div>

        <CarouselShelf
          title=""
          endCardTitle="Explore Mix"
          endCardSubtitle="More upbeat songs"
          onEndCardClick={() => router.push('/search')}
        >
          {dailyMix2Songs.map((track, idx) => (
            <div
              key={`mix2-${track.providerTrackId || track.id}-${idx}`}
              className="w-[180px] sm:w-[210px] shrink-0 snap-start"
            >
              <TrackCard
                track={track}
                contextQueue={dailyMix2Songs}
                trackIndex={idx}
                queueSource={{ type: 'custom', name: 'Daily Mix 2' }}
              />
            </div>
          ))}
        </CarouselShelf>
      </section>
      )}

      {/* ── Section: Your Daily Mixes (Mobile-Parity Playlists) ──────────── */}
      {desktopDailyMixes.length > 0 && (
        <section className="space-y-4 melo-scroll-section">
          <div className="flex items-center justify-between">
            <div className="flex items-center gap-2.5">
              <Music2 className="w-5 h-5 text-cyan-400" />
              <div>
                <h2 className="text-xl sm:text-2xl font-bold text-white tracking-tight">
                  Your Daily Mixes
                </h2>
                <p className="text-xs text-zinc-400">
                  Personalized playlists tuned by your artists, language, and listening vibe
                </p>
              </div>
            </div>
          </div>
          <div className="grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-4 gap-4">
            {desktopDailyMixes.map((mix) => (
              <div
                key={mix.id}
                onClick={() => handlePlayAll(mix.tracks, mix.title)}
                className="group relative p-4 rounded-2xl bg-zinc-900/85 hover:bg-zinc-800/90 border border-white/10 hover:border-white/25 transition-all cursor-pointer shadow-xl flex flex-col gap-3"
              >
                <div className="relative aspect-square w-full rounded-xl overflow-hidden bg-zinc-950 grid grid-cols-2 grid-rows-2 gap-0.5">
                  {[0, 1, 2, 3].map((slot) => {
                    const art = mix.covers[slot % Math.max(1, mix.covers.length)] || '';
                    return art ? (
                      <img
                        key={slot}
                        src={art}
                        alt={mix.title}
                        className="w-full h-full object-cover"
                      />
                    ) : (
                      <div key={slot} className="w-full h-full bg-zinc-800 flex items-center justify-center">
                        <Disc3 className="w-6 h-6 text-zinc-600" />
                      </div>
                    );
                  })}
                  <span className="absolute bottom-2.5 right-2.5 w-10 h-10 rounded-full bg-white text-zinc-950 flex items-center justify-center shadow-xl opacity-90 group-hover:opacity-100 group-hover:scale-105 transition-all">
                    <Play className="w-4 h-4 fill-current ml-0.5" />
                  </span>
                </div>
                <div className="min-w-0">
                  <div className="flex items-center justify-between gap-2">
                    <h3 className="font-bold text-sm text-white truncate">{mix.title}</h3>
                    <span className="text-[10px] font-semibold text-zinc-400 shrink-0">
                      {mix.tracks.length} songs
                    </span>
                  </div>
                  <p className="text-xs text-zinc-400 truncate mt-0.5">{mix.subtitle}</p>
                </div>
              </div>
            ))}
          </div>
        </section>
      )}

      {/* ── Section: Mood Mixes ──────────────────────────────────────────── */}
      {desktopMoodMixes.length > 0 && (
        <section className="space-y-4 melo-scroll-section">
          <div className="flex items-center gap-2.5">
            <Sliders className="w-5 h-5 text-amber-400" />
            <div>
              <h2 className="text-xl sm:text-2xl font-bold text-white tracking-tight">
                Mood Mixes
              </h2>
              <p className="text-xs text-zinc-400">Coherent playlists matched by energy and tone</p>
            </div>
          </div>
          <div className="grid grid-cols-1 sm:grid-cols-3 gap-4">
            {desktopMoodMixes.map((mix) => (
              <div
                key={mix.id}
                onClick={() => handlePlayAll(mix.tracks, mix.title)}
                className="group p-4 rounded-2xl bg-zinc-900/75 hover:bg-zinc-800/90 border border-white/10 hover:border-white/25 transition-all cursor-pointer flex items-center gap-3.5"
              >
                <div className="w-16 h-16 rounded-xl overflow-hidden bg-zinc-950 shrink-0 grid grid-cols-2 grid-rows-2 gap-0.5">
                  {[0, 1, 2, 3].map((slot) => {
                    const art = mix.covers[slot % Math.max(1, mix.covers.length)] || '';
                    return art ? (
                      <img key={slot} src={art} alt={mix.title} className="w-full h-full object-cover" />
                    ) : (
                      <div key={slot} className="w-full h-full bg-zinc-800" />
                    );
                  })}
                </div>
                <div className="min-w-0 flex-1">
                  <h3 className="font-bold text-sm text-white truncate">{mix.title}</h3>
                  <p className="text-xs text-zinc-400 truncate mt-0.5">{mix.subtitle}</p>
                  <p className="text-[10px] text-zinc-500 mt-1">{mix.tracks.length} songs</p>
                </div>
                <span className="w-9 h-9 rounded-full bg-white/10 group-hover:bg-white text-white group-hover:text-zinc-950 flex items-center justify-center transition-all shrink-0">
                  <Play className="w-4 h-4 fill-current ml-0.5" />
                </span>
              </div>
            ))}
          </div>
        </section>
      )}

      {/* ── Section: Forgotten Favorites (Rediscover) ────────────────────── */}
      {rediscoverFavorites.length > 0 && (
        <section className="space-y-4 melo-scroll-section">
          <div className="flex items-center justify-between">
            <div className="flex items-center gap-2.5">
              <Sparkles className="w-5 h-5 text-amber-300" />
              <div>
                <h2 className="text-xl sm:text-2xl font-bold text-white tracking-tight">
                  Rediscover Favorites
                </h2>
                <p className="text-xs text-zinc-400">Saved tracks you haven&apos;t spun in a while</p>
              </div>
            </div>
            <button
              onClick={() => handlePlayAll(rediscoverFavorites, 'Rediscover Favorites')}
              className="flex items-center gap-1.5 px-3.5 py-1.5 rounded-full bg-amber-500/20 hover:bg-amber-500/30 border border-amber-500/30 text-amber-200 text-xs font-semibold backdrop-blur-md transition-all active:scale-95 cursor-pointer"
            >
              <Play className="w-3.5 h-3.5 fill-current" />
              <span>Play All</span>
            </button>
          </div>
          <CarouselShelf
            title=""
            endCardTitle="Favorites"
            endCardSubtitle="View all saved"
            onEndCardClick={() => router.push('/favorites')}
          >
            {rediscoverFavorites.map((track, idx) => (
              <div
                key={`rediscover-${getTrackId(track)}-${idx}`}
                className="w-[180px] sm:w-[210px] shrink-0 snap-start"
              >
                <TrackCard
                  track={track}
                  contextQueue={rediscoverFavorites}
                  trackIndex={idx}
                  queueSource={{ type: 'custom', name: 'Rediscover Favorites' }}
                />
              </div>
            ))}
          </CarouselShelf>
        </section>
      )}

      {/* ── Section: Heavy Rotation ─────────────────────────────────────── */}
      {heavyRotationSongs.length > 0 && (
        <section className="space-y-4 melo-scroll-section">
          <div className="flex items-center justify-between">
            <div className="flex items-center gap-2.5">
              <Flame className="w-5 h-5 text-rose-400" />
              <div>
                <h2 className="text-xl sm:text-2xl font-bold text-white tracking-tight">
                  Heavy Rotation
                </h2>
                <p className="text-xs text-zinc-400">Your most replayed songs and saved staples</p>
              </div>
            </div>
            <button
              onClick={() => handlePlayAll(heavyRotationSongs, 'Heavy Rotation')}
              className="flex items-center gap-1.5 px-3.5 py-1.5 rounded-full bg-rose-500/20 hover:bg-rose-500/30 border border-rose-500/30 text-rose-200 text-xs font-semibold backdrop-blur-md transition-all active:scale-95 cursor-pointer"
            >
              <Play className="w-3.5 h-3.5 fill-current" />
              <span>Play All</span>
            </button>
          </div>
          <CarouselShelf
            title=""
            endCardTitle="Full History"
            endCardSubtitle="View play history"
            onEndCardClick={() => router.push('/history')}
          >
            {heavyRotationSongs.map((track, idx) => (
              <div
                key={`heavy-${track.providerTrackId || track.id}-${idx}`}
                className="w-[180px] sm:w-[210px] shrink-0 snap-start"
              >
                <TrackCard
                  track={track}
                  contextQueue={heavyRotationSongs}
                  trackIndex={idx}
                  queueSource={{ type: 'custom', name: 'Heavy Rotation' }}
                />
              </div>
            ))}
          </CarouselShelf>
        </section>
      )}

      {/* ── Section: Trending in Hindi ───────────────────────────────────── */}
      {showHindiTrending && hindiSongs.length > 0 && (
      <section className="space-y-4 melo-scroll-section">
        <div className="flex items-center justify-between">
          <div className="flex items-center gap-2.5">
            <Flame className="w-5 h-5 text-orange-500" />
            <div>
              <h2 className="text-xl sm:text-2xl font-bold text-white tracking-tight">
                Trending in Hindi
              </h2>
              <p className="text-xs text-zinc-400">Top Bollywood, Indie Pop & Soul Hits</p>
            </div>
          </div>
          {hindiSongs.length > 0 && (
            <button
              onClick={() => handlePlayAll(hindiSongs, 'Trending in Hindi')}
              className="flex items-center gap-1.5 px-3.5 py-1.5 rounded-full bg-orange-500/20 hover:bg-orange-500/30 border border-orange-500/30 text-orange-200 text-xs font-semibold backdrop-blur-md transition-all active:scale-95 cursor-pointer"
            >
              <Play className="w-3.5 h-3.5 fill-current" />
              <span>Play All</span>
            </button>
          )}
        </div>

        <CarouselShelf
          title=""
          endCardTitle="More Bollywood"
          endCardSubtitle="Visit Hindi Chart"
          onEndCardClick={() => router.push('/search')}
        >
          {hindiSongs.map((track, idx) => (
            <div
              key={`hindi-${track.providerTrackId || track.id}-${idx}`}
              className="w-[180px] sm:w-[210px] shrink-0 snap-start"
            >
              <TrackCard
                track={track}
                contextQueue={hindiSongs}
                trackIndex={idx}
                queueSource={{ type: 'custom', name: 'Trending in Hindi' }}
              />
            </div>
          ))}
        </CarouselShelf>
      </section>
      )}

      {/* ── Section: Trending in Punjabi ─────────────────────────────────── */}
      {showPunjabiTrending && punjabiSongs.length > 0 && (
      <section className="space-y-4 melo-scroll-section">
        <div className="flex items-center justify-between">
          <div className="flex items-center gap-2.5">
            <Zap className="w-5 h-5 text-yellow-400" />
            <div>
              <h2 className="text-xl sm:text-2xl font-bold text-white tracking-tight">
                Trending in Punjabi
              </h2>
              <p className="text-xs text-zinc-400">Brown Munde, Punjabi Rap & Urban Desi Chartbusters</p>
            </div>
          </div>
          {punjabiSongs.length > 0 && (
            <button
              onClick={() => handlePlayAll(punjabiSongs, 'Trending in Punjabi')}
              className="flex items-center gap-1.5 px-3.5 py-1.5 rounded-full bg-yellow-500/20 hover:bg-yellow-500/30 border border-yellow-500/30 text-yellow-200 text-xs font-semibold backdrop-blur-md transition-all active:scale-95 cursor-pointer"
            >
              <Play className="w-3.5 h-3.5 fill-current" />
              <span>Play All</span>
            </button>
          )}
        </div>

        <CarouselShelf
          title=""
          endCardTitle="More Punjabi"
          endCardSubtitle="Explore chart"
          onEndCardClick={() => router.push('/search')}
        >
          {punjabiSongs.map((track, idx) => (
            <div
              key={`punjabi-${track.providerTrackId || track.id}-${idx}`}
              className="w-[180px] sm:w-[210px] shrink-0 snap-start"
            >
              <TrackCard
                track={track}
                contextQueue={punjabiSongs}
                trackIndex={idx}
                queueSource={{ type: 'custom', name: 'Trending in Punjabi' }}
              />
            </div>
          ))}
        </CarouselShelf>
      </section>
      )}

      {/* ── Section: Featured & Global Trending ─────────────────────────── */}
      <section className="space-y-4 melo-scroll-section">
        <div className="flex items-center justify-between">
          <div className="flex items-center gap-2.5">
            <TrendingUp className="w-5 h-5 text-primary" />
            <div>
              <h2 className="text-xl sm:text-2xl font-bold text-white tracking-tight">
                Featured & Global Top Hits
              </h2>
              <p className="text-xs text-zinc-400">Worldwide viral songs and timeless anthems</p>
            </div>
          </div>
          {featuredSongs.length > 0 && (
            <button
              onClick={() => handlePlayAll(featuredSongs, 'Featured & Global Top Hits')}
              className="flex items-center gap-1.5 px-3.5 py-1.5 rounded-full bg-primary/20 hover:bg-primary/30 border border-primary/30 text-white text-xs font-semibold backdrop-blur-md transition-all active:scale-95 cursor-pointer"
            >
              <Play className="w-3.5 h-3.5 fill-current" />
              <span>Play All</span>
            </button>
          )}
        </div>

        {isFeaturedLoading && !featuredResults ? (
          <div className="flex gap-4 overflow-hidden py-2">
            {[1, 2, 3, 4, 5, 6].map((i) => (
              <div key={i} className="w-[180px] sm:w-[210px] h-64 melo-skeleton rounded-2xl shrink-0" />
            ))}
          </div>
        ) : (
          <CarouselShelf
            title=""
            endCardTitle="Explore More"
            endCardSubtitle="Visit Discover"
            onEndCardClick={() => router.push('/search')}
          >
            {featuredSongs.map((track, idx) => (
              <div
                key={`${track.providerTrackId || track.id}-${idx}`}
                className="w-[180px] sm:w-[210px] shrink-0 snap-start"
              >
                <TrackCard
                  track={track}
                  contextQueue={featuredSongs}
                  trackIndex={idx}
                  queueSource={{ type: 'custom', name: 'Featured & Global Hits' }}
                />
              </div>
            ))}
          </CarouselShelf>
        )}
      </section>

      {/* ── Algorithmic Shelves (from API if online) ─────────────────────── */}
      {filteredApiShelves && filteredApiShelves.length > 0 && (
        <div className="space-y-12 pt-6 border-t border-white/5 melo-scroll-section">
          {filteredApiShelves.map((shelf, idx) => (
            <CarouselShelf
              key={shelf.id || idx}
              title={shelf.title}
              icon={<Sparkles className="w-5 h-5 text-primary" />}
              action={
                <button
                  onClick={() => handlePlayAll(shelf.items, shelf.title)}
                  className="flex items-center gap-1.5 px-3 py-1 rounded-full bg-white/10 hover:bg-white/20 text-white text-xs font-semibold backdrop-blur-md transition-all active:scale-95 cursor-pointer"
                >
                  <Play className="w-3 h-3 fill-current" />
                  <span>Play All</span>
                </button>
              }
            >
              {shelf.items.map((track, trackIdx) => (
                <div
                  key={`${track.providerTrackId}-${trackIdx}`}
                  className="w-[180px] sm:w-[210px] shrink-0 snap-start"
                >
                  <TrackCard
                    track={track}
                    contextQueue={shelf.items}
                    trackIndex={trackIdx}
                    queueSource={{ type: 'custom', name: shelf.title }}
                  />
                </div>
              ))}
            </CarouselShelf>
          ))}
        </div>
      )}

      {/* ── Onboarding & Taste Personalization Modal ────────────────────── */}
      <OnboardingModal
        isOpen={isOnboardingOpen}
        onClose={() => setIsOnboardingOpen(false)}
        onComplete={(newPrefs) => {
          setUserPreferences(newPrefs);
          setHasCompletedOnboarding(true);
        }}
      />

      <BlendDetailModal
        blend={selectedBlend}
        onClose={() => setSelectedBlend(null)}
        onUpdated={(next) => {
          setSelectedBlend(next);
          setFriendBlends((prev) => prev.map((b) => (b.id === next.id ? next : b)));
        }}
      />

      {seasonalWrapped && (
        <WrappedModal
          isOpen={isWrappedOpen}
          onClose={() => setIsWrappedOpen(false)}
          userName={user?.username || 'You'}
          initialEditionKey={seasonalWrapped.key}
        />
      )}
    </motion.div>
  );
}

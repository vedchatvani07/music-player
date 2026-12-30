import React, { useState, useMemo, useEffect, useCallback, useRef } from 'react';
import { 
  usePlaylists, 
  useFavorites, 
  useUIStore, 
  usePlayerStore,
  useOfflineSync,
  useOfflineModeStore,
  useOpenSubsonicStore,
  useMostPlayedMonth,
  useForgottenFavorites,
  useLocalMusicStore,
  ImportPlaylistModal,
  LocalFolderImportModal,
  PlaylistCover,
  PlaylistMenu,
  AlbumCard,
  Link,
  listDownloadedFlacs,
  deleteDownloadedFlac,
  openFlacFolder,
  updateFlacMetadata,
  lookupFlacFallbackMeta,
  sqliteGetHistory,
  isTauriEnvironment,
  DownloadedFlacEntry,
  useCloudSyncStore,
  startTrackRadio,
  fetchCollabPlaylists,
  fetchFriendBlends,
  loadTimeCapsules,
  JoinCollabModal,
  FriendBlendCreateJoinModal,
  BlendDetailModal,
  TimeCapsulesShelf,
  type CollabPlaylistDetails,
  type FriendBlend,
  type TimeCapsule,
  isActiveCollabPlaylist,
  getLocalActiveCollab,
  collabPillLabel,
} from '@melo/ui';
import { 
  Plus, 
  Heart, 
  DownloadCloud, 
  Link as LinkIcon, 
  Flame, 
  Sparkles, 
  HardDrive, 
  Search,
  Disc3,
  UserCheck,
  Play,
  MoreVertical,
  CornerDownRight,
  ListPlus,
  FolderOpen,
  Trash2,
  Disc,
  Cloud,
  Radio,
  Users,
  WifiOff,
  Server,
  RefreshCcw,
} from 'lucide-react';
import { motion } from 'framer-motion';
import { toast } from 'sonner';

export function LibraryPage() {
  const { data: playlists, isLoading } = usePlaylists();
  const { data: favorites } = useFavorites();
  const { data: mostPlayedMonth } = useMostPlayedMonth();
  const { data: forgottenFavorites } = useForgottenFavorites();
  const { tracks: localTracks } = useLocalMusicStore();
  const { 
    openPlaylistModal, 
    followedArtists, 
    savedAlbums, 
    toggleFollowArtist, 
    toggleSaveAlbum,
    flacDownloadPath,
  } = useUIStore();
  const { setCurrentTrack, setQueue, playNext, addToQueue } = usePlayerStore();
  const { downloadedTracks } = useOfflineSync();
  const {
    manualOfflineMode,
    effectiveOfflineMode,
    setManualOfflineMode,
  } = useOfflineModeStore();
  const {
    enabled: osEnabled,
    connectionStatus: osStatus,
    albums: osAlbums,
    tracks: osTracks,
    refreshLibraryIndex: refreshOpenSubsonic,
  } = useOpenSubsonicStore();
  const {
    isSignedIn: isCloudSignedIn,
    syncDirty: isCloudDirty,
    isSyncing: isCloudSyncing,
    openModal: openCloudSyncModal,
    syncNow: syncCloudNow,
  } = useCloudSyncStore();

  const [activeTab, setActiveTab] = useState<'all' | 'playlists' | 'albums' | 'artists' | 'flac'>('all');
  const [searchQuery, setSearchQuery] = useState('');
  const [isImportModalOpen, setIsImportModalOpen] = useState(false);
  const [isLocalModalOpen, setIsLocalModalOpen] = useState(false);
  const [isJoinCollabOpen, setIsJoinCollabOpen] = useState(false);
  const [isBlendCreateOpen, setIsBlendCreateOpen] = useState(false);
  const [selectedBlend, setSelectedBlend] = useState<FriendBlend | null>(null);
  const [collabPlaylists, setCollabPlaylists] = useState<CollabPlaylistDetails[]>([]);
  const [friendBlends, setFriendBlends] = useState<FriendBlend[]>([]);
  const [timeCapsules, setTimeCapsules] = useState<TimeCapsule[]>([]);
  const [downloadedFlacs, setDownloadedFlacs] = useState<DownloadedFlacEntry[]>([]);
  const [openFlacMenuPath, setOpenFlacMenuPath] = useState<string | null>(null);
  const [fallbackFlacMeta, setFallbackFlacMeta] = useState<
    Record<string, { album?: string | null; thumbnail?: string | null }>
  >(() => {
    if (typeof window === 'undefined') return {};
    try {
      const saved = localStorage.getItem('melo_flac_fallback_meta_v1');
      return saved ? JSON.parse(saved) : {};
    } catch {
      return {};
    }
  });
  const attemptedMetaRef = useRef<Set<string>>(new Set());

  const refreshFlacs = useCallback(async () => {
    const items = await listDownloadedFlacs(flacDownloadPath);
    setDownloadedFlacs(items);
  }, [flacDownloadPath]);

  const refreshSocialLibrary = useCallback(async () => {
    try {
      const caps = await loadTimeCapsules();
      setTimeCapsules(caps);
    } catch {}
    if (!isCloudSignedIn) {
      setCollabPlaylists([]);
      setFriendBlends([]);
      return;
    }
    try {
      const [collabRes, blendRes] = await Promise.all([
        fetchCollabPlaylists(),
        fetchFriendBlends(),
      ]);
      if (collabRes.ok && collabRes.data) setCollabPlaylists(collabRes.data);
      if (blendRes.ok && blendRes.data) setFriendBlends(blendRes.data);
    } catch {}
  }, [isCloudSignedIn]);

  useEffect(() => {
    void refreshSocialLibrary();
    const handler = () => { void refreshSocialLibrary(); };
    window.addEventListener('melo_cloud_sync_applied', handler);
    return () => window.removeEventListener('melo_cloud_sync_applied', handler);
  }, [refreshSocialLibrary]);

  useEffect(() => {
    refreshFlacs();
    const handler = () => {
      refreshFlacs();
    };
    window.addEventListener('melo_flac_downloaded', handler);
    return () => window.removeEventListener('melo_flac_downloaded', handler);
  }, [refreshFlacs]);

  // Lazily resolve missing album & thumbnail once for older FLAC downloads and cache them
  useEffect(() => {
    if (downloadedFlacs.length === 0) return;

    const missing = downloadedFlacs.filter((entry) => {
      const cached = fallbackFlacMeta[entry.file_name] || fallbackFlacMeta[entry.local_path];
      const hasAlbum = Boolean(entry.album || cached?.album);
      const hasThumb = Boolean(entry.thumbnail || cached?.thumbnail);
      return (!hasAlbum || !hasThumb) && !attemptedMetaRef.current.has(entry.local_path);
    });

    if (missing.length === 0) return;

    let cancelled = false;
    (async () => {
      let historyTracks: any[] = [];
      if (isTauriEnvironment()) {
        try {
          historyTracks = await sqliteGetHistory(60);
        } catch {}
      }
      const localLibrary = [...(favorites || []), ...historyTracks];
      const norm = (v?: string | null) =>
        (v || '').toLowerCase().replace(/[^a-z0-9]+/g, ' ').trim();

      const updates: Record<string, { album?: string | null; thumbnail?: string | null }> = {};

      for (const entry of missing.slice(0, 12)) {
        if (cancelled) return;
        attemptedMetaRef.current.add(entry.local_path);

        const targetTitle = norm(entry.title);
        const targetArtist = norm(entry.artist.split(/[,&/]/)[0]);

        const localMatch = localLibrary.find((tr) => {
          const trTitle = norm(tr?.title);
          if (!trTitle || trTitle !== targetTitle) return false;
          const trArtist = norm((tr?.artist || '').split(/[,&/]/)[0]);
          return (
            !targetArtist ||
            targetArtist === 'local flac' ||
            !trArtist ||
            trArtist.includes(targetArtist) ||
            targetArtist.includes(trArtist)
          );
        });

        let resolvedAlbum = entry.album || localMatch?.album || null;
        let resolvedThumb =
          entry.thumbnail || localMatch?.albumArt || (localMatch as any)?.thumbnail || null;

        if (!resolvedAlbum || !resolvedThumb) {
          const remote = await lookupFlacFallbackMeta(
            entry.artist === 'Local FLAC' ? '' : entry.artist,
            entry.title
          );
          if (!resolvedAlbum && remote.album) resolvedAlbum = remote.album;
          if (!resolvedThumb && remote.thumbnail) resolvedThumb = remote.thumbnail;
        }

        if (resolvedAlbum || resolvedThumb) {
          updates[entry.file_name] = { album: resolvedAlbum, thumbnail: resolvedThumb };
          await updateFlacMetadata(entry.local_path, resolvedAlbum, resolvedThumb);
        }
      }

      if (!cancelled && Object.keys(updates).length > 0) {
        setFallbackFlacMeta((prev) => {
          const next = { ...prev, ...updates };
          try {
            localStorage.setItem('melo_flac_fallback_meta_v1', JSON.stringify(next));
          } catch {}
          return next;
        });
      }
    })();

    return () => {
      cancelled = true;
    };
  }, [downloadedFlacs, favorites, fallbackFlacMeta]);

  useEffect(() => {
    if (!openFlacMenuPath) return;
    const closeMenu = () => setOpenFlacMenuPath(null);
    window.addEventListener('click', closeMenu);
    return () => window.removeEventListener('click', closeMenu);
  }, [openFlacMenuPath]);

  const getFlacDisplayMeta = useCallback(
    (entry: DownloadedFlacEntry) => {
      const cached = fallbackFlacMeta[entry.file_name] || fallbackFlacMeta[entry.local_path];
      return {
        album: entry.album || cached?.album || null,
        thumbnail: entry.thumbnail || cached?.thumbnail || null,
      };
    },
    [fallbackFlacMeta]
  );

  const toLocalFlacTrack = (entry: DownloadedFlacEntry) => {
    const meta = getFlacDisplayMeta(entry);
    return {
      id: `local_flac_${entry.file_name}`,
      providerTrackId: `local_flac_${entry.file_name}`,
      title: entry.title,
      artist: entry.artist,
      album: meta.album || undefined,
      albumArt: meta.thumbnail || undefined,
      thumbnail: meta.thumbnail || undefined,
      provider: 'local_flac',
      audioUrl: entry.local_path,
      streamUrl: entry.local_path,
      isStreamable: true,
      isLocalFlac: true,
      localPath: entry.local_path,
    };
  };

  const downloadedTracksList = Object.values(downloadedTracks);
  const qLower = searchQuery.toLowerCase().trim();

  const filteredFlacs = useMemo(() => {
    if (!qLower) return downloadedFlacs;
    return downloadedFlacs.filter((f) => {
      const meta = getFlacDisplayMeta(f);
      return (
        f.title.toLowerCase().includes(qLower) ||
        f.artist.toLowerCase().includes(qLower) ||
        (meta.album || '').toLowerCase().includes(qLower) ||
        f.file_name.toLowerCase().includes(qLower)
      );
    });
  }, [downloadedFlacs, qLower, getFlacDisplayMeta]);

  const collabById = useMemo(() => {
    const map = new Map<string, CollabPlaylistDetails>();
    for (const c of collabPlaylists) {
      if (c.playlist.status === 'ended') continue;
      map.set(c.playlist.id, c);
    }
    return map;
  }, [collabPlaylists]);

  const remoteOnlyCollabs = useMemo(() => {
    const localIds = new Set((playlists || []).map((p: any) => String(p._id || p.id || '')));
    return collabPlaylists.filter((c) => {
      if (c.playlist.status === 'ended') return false;
      if (localIds.has(c.playlist.id)) return false;
      if (!qLower) return true;
      return c.playlist.name.toLowerCase().includes(qLower);
    });
  }, [collabPlaylists, playlists, qLower]);

  const filteredAlbums = useMemo(() => {
    if (!qLower) return savedAlbums;
    return savedAlbums.filter(
      (a) =>
        (a.title || '').toLowerCase().includes(qLower) ||
        (a.artist || '').toLowerCase().includes(qLower)
    );
  }, [savedAlbums, qLower]);

  const filteredArtists = useMemo(() => {
    if (!qLower) return followedArtists;
    return followedArtists.filter((a) => (a.name || '').toLowerCase().includes(qLower));
  }, [followedArtists, qLower]);

  const filteredPlaylists = useMemo(() => {
    if (!playlists) return [];
    if (!qLower) return playlists;
    return playlists.filter((p: any) => (p.name || '').toLowerCase().includes(qLower));
  }, [playlists, qLower]);

  const showFavorites = !qLower || 'favorites'.includes(qLower) || 'liked songs'.includes(qLower);
  const showDownloaded = !qLower || 'downloaded'.includes(qLower) || 'offline'.includes(qLower);
  const showMostPlayed = !qLower || 'most played this month'.includes(qLower) || 'popular'.includes(qLower);
  const showForgotten = !qLower || 'forgotten favorites'.includes(qLower);
  const showLocal = !qLower || 'local music'.includes(qLower);

  const totalPlaylistsCount = (playlists?.length || 0) + 5;

  return (
    <motion.div 
      initial={{ opacity: 0, y: 15 }} 
      animate={{ opacity: 1, y: 0 }} 
      exit={{ opacity: 0 }} 
      transition={{ duration: 0.25 }}
      className="p-6 sm:p-10 pb-36 max-w-7xl mx-auto space-y-8 select-none"
    >
      {/* Top Header */}
      <div className="flex flex-col sm:flex-row sm:items-center justify-between gap-4">
        <div>
          <h1 className="text-3xl sm:text-4xl font-black text-white tracking-tight">Your Library</h1>
          <p className="text-xs text-zinc-400 mt-1">Playlists, dynamic collections, saved albums, and followed artists</p>
        </div>
        <div className="flex flex-wrap items-center gap-2.5">
          <button
            type="button"
            onClick={() => void setManualOfflineMode(!manualOfflineMode)}
            title={
              effectiveOfflineMode
                ? 'Offline Mode active · Click to go online'
                : 'Switch to Offline Mode (Downloads & Local Music only)'
            }
            className={`w-[104px] justify-center flex items-center gap-1.5 px-3 py-2 border font-semibold rounded-full transition-colors text-xs cursor-pointer shrink-0 ${
              effectiveOfflineMode
                ? 'bg-zinc-200 text-zinc-950 border-white/30 hover:bg-white'
                : 'bg-white/[0.07] hover:bg-white/[0.14] border-white/15 text-zinc-200'
            }`}
          >
            <WifiOff className="w-3.5 h-3.5 shrink-0" />
            <span>{manualOfflineMode ? 'Offline' : effectiveOfflineMode ? 'Offline*' : 'Online'}</span>
          </button>
          <button
            onClick={async () => {
              if (!isCloudSignedIn) {
                openCloudSyncModal();
                return;
              }
              const res = await syncCloudNow();
              if (res.ok) toast.success('Library synced across devices');
              else if (res.error) toast.info(res.error);
            }}
            onContextMenu={(e) => {
              e.preventDefault();
              openCloudSyncModal();
            }}
            className="relative flex items-center gap-2 px-3.5 py-2 bg-white/[0.07] hover:bg-white/[0.14] border border-white/15 text-zinc-200 font-semibold rounded-full transition-all text-xs active:scale-95 cursor-pointer shadow-md"
            title={
              !isCloudSignedIn
                ? 'Cloud Sync (Sign in to sync across devices)'
                : isCloudDirty
                  ? 'Unsynced changes · Click to Sync Now'
                  : 'Cloud Sync · Up to date'
            }
          >
            <Cloud className={`w-3.5 h-3.5 text-cyan-400 ${isCloudSyncing ? 'animate-pulse' : ''}`} />
            <span className="hidden sm:inline">{isCloudSyncing ? 'Syncing...' : 'Sync'}</span>
            {isCloudSignedIn && isCloudDirty && !isCloudSyncing && (
              <span className="w-2 h-2 rounded-full bg-cyan-400 shadow-[0_0_8px_rgba(34,211,238,0.9)]" />
            )}
          </button>
          <button 
            onClick={() => setIsLocalModalOpen(true)}
            className="flex items-center gap-2 px-4 py-2 bg-emerald-500/15 hover:bg-emerald-500/25 border border-emerald-500/30 text-emerald-300 font-semibold rounded-full transition-all text-xs active:scale-95 cursor-pointer shadow-md"
            title="Scan personal offline music files (.mp3, .flac, .wav)"
          >
            <HardDrive className="w-3.5 h-3.5" />
            <span>Local Folder</span>
          </button>
          <button 
            onClick={() => setIsImportModalOpen(true)}
            className="flex items-center gap-2 px-4 py-2 bg-white/10 text-white font-semibold rounded-full hover:bg-white/20 transition-all text-xs active:scale-95 cursor-pointer shadow-md"
            title="Import tracks from a public Spotify or YouTube playlist link"
          >
            <LinkIcon className="w-4 h-4" />
            <span>Import from Spotify</span>
          </button>
          <button
            onClick={() => setIsJoinCollabOpen(true)}
            className="flex items-center gap-2 px-4 py-2 bg-cyan-500/15 hover:bg-cyan-500/25 border border-cyan-500/30 text-cyan-200 font-semibold rounded-full transition-all text-xs active:scale-95 cursor-pointer shadow-md"
            title="Join a friend's collaborative playlist with a 6-character code"
          >
            <Users className="w-3.5 h-3.5" />
            <span>Join Playlist</span>
          </button>
          <button 
            onClick={() => openPlaylistModal()}
            className="flex items-center gap-2 px-5 py-2 bg-primary text-zinc-950 font-bold rounded-full hover:brightness-110 transition-all text-xs active:scale-95 cursor-pointer shadow-lg shadow-primary/25"
          >
            <Plus className="w-4 h-4" />
            <span>Create Playlist</span>
          </button>
        </div>
      </div>

      {/* Filter Tabs & Search Bar */}
      <div className="flex flex-col md:flex-row items-stretch md:items-center justify-between gap-4 pt-1 border-b border-white/5 pb-4">
        <div className="flex items-center gap-2 overflow-x-auto no-scrollbar">
          {[
            { key: 'all', label: 'All' },
            { key: 'playlists', label: `Playlists (${totalPlaylistsCount})` },
            { key: 'albums', label: `Albums (${savedAlbums.length})` },
            { key: 'artists', label: `Artists (${followedArtists.length})` },
            { key: 'flac', label: `FLAC Downloads (${downloadedFlacs.length})` },
          ].map((tab) => (
            <button
              key={tab.key}
              onClick={() => setActiveTab(tab.key as any)}
              className={`px-4 py-1.5 rounded-full text-xs font-semibold whitespace-nowrap transition-all cursor-pointer ${
                activeTab === tab.key
                  ? 'bg-primary text-zinc-950 font-bold shadow-md shadow-primary/20'
                  : 'bg-white/5 hover:bg-white/10 text-zinc-300 hover:text-white border border-white/5'
              }`}
            >
              {tab.label}
            </button>
          ))}
        </div>

        <div className="relative max-w-xs w-full">
          <Search className="w-4 h-4 absolute left-3 top-1/2 -translate-y-1/2 text-zinc-400 pointer-events-none" />
          <input
            type="text"
            placeholder="Search Your Library..."
            value={searchQuery}
            onChange={(e) => setSearchQuery(e.target.value)}
            className="w-full bg-white/5 hover:bg-white/10 focus:bg-white/10 border border-white/10 focus:border-primary/50 text-white placeholder-zinc-500 rounded-full pl-9 pr-8 py-1.5 text-xs outline-none transition-all"
          />
          {searchQuery && (
            <button
              onClick={() => setSearchQuery('')}
              className="absolute right-2.5 top-1/2 -translate-y-1/2 text-zinc-400 hover:text-white text-xs cursor-pointer"
            >
              ×
            </button>
          )}
        </div>
      </div>

      {isLoading ? (
        <div className="grid grid-cols-2 sm:grid-cols-3 md:grid-cols-4 lg:grid-cols-5 gap-6">
          {[1, 2, 3, 4, 5, 6].map((i) => (
            <div key={i} className="aspect-square melo-skeleton rounded-2xl" />
          ))}
        </div>
      ) : (
        <div className="space-y-10">
          {/* ── FLAC Downloads Vault ── */}
          {activeTab === 'flac' && (
            <div className="space-y-4">
              <div className="flex items-center justify-between gap-3">
                <div>
                  <h2 className="text-xl font-bold text-white tracking-tight flex items-center gap-2">
                    <Disc className="w-5 h-5 text-cyan-400" />
                    <span>FLAC Downloads ({filteredFlacs.length})</span>
                  </h2>
                  <p className="text-xs text-zinc-400 mt-0.5 truncate max-w-xl">
                    {flacDownloadPath || 'Downloads\\MELØ FLAC'}
                  </p>
                </div>
                <button
                  type="button"
                  onClick={() => openFlacFolder(flacDownloadPath)}
                  className="flex items-center gap-1.5 px-3 py-1.5 rounded-full bg-white/10 hover:bg-white/15 border border-white/10 text-xs font-semibold text-white transition-colors cursor-pointer shrink-0"
                >
                  <FolderOpen className="w-3.5 h-3.5 text-cyan-300" />
                  <span>Open Folder</span>
                </button>
              </div>

              {filteredFlacs.length === 0 ? (
                <div className="p-12 text-center rounded-3xl bg-white/[0.02] border border-white/5 space-y-3">
                  <Disc className="w-12 h-12 text-zinc-600 mx-auto" />
                  <h3 className="text-base font-bold text-white">No downloaded FLAC files</h3>
                  <p className="text-xs text-zinc-400 max-w-sm mx-auto">
                    {qLower
                      ? 'No downloaded FLAC tracks match your search.'
                      : 'Use Download FLAC inside Audio Sources to save uncompressed tracks here for instant offline playback.'}
                  </p>
                </div>
              ) : (
                <div className="space-y-1.5">
                  {filteredFlacs.map((entry, idx) => {
                    const displayMeta = getFlacDisplayMeta(entry);
                    const trackObj = toLocalFlacTrack(entry);
                    const sizeMb = (entry.file_size / (1024 * 1024)).toFixed(1);
                    const menuOpen = openFlacMenuPath === entry.local_path;

                    return (
                      <div
                        key={entry.local_path}
                        onClick={() => {
                          const allTracks = filteredFlacs.map(toLocalFlacTrack);
                          setQueue(allTracks as any, idx);
                          setCurrentTrack(trackObj as any);
                        }}
                        className="group relative flex items-center justify-between gap-4 p-3 rounded-2xl bg-white/[0.03] hover:bg-white/[0.08] border border-white/5 hover:border-cyan-400/30 transition-all cursor-pointer"
                      >
                        <div className="flex items-center gap-3.5 min-w-0 flex-1">
                          <div className="relative w-11 h-11 rounded-xl overflow-hidden bg-cyan-500/15 border border-cyan-400/20 flex items-center justify-center shrink-0 text-cyan-300">
                            {displayMeta.thumbnail ? (
                              <>
                                <img
                                  src={displayMeta.thumbnail}
                                  alt={entry.title}
                                  className="w-full h-full object-cover"
                                />
                                <div className="absolute inset-0 bg-black/50 opacity-0 group-hover:opacity-100 transition-opacity flex items-center justify-center">
                                  <Play className="w-4 h-4 fill-current text-white" />
                                </div>
                              </>
                            ) : (
                              <Play className="w-4 h-4 fill-current opacity-80 group-hover:scale-110 transition-transform" />
                            )}
                          </div>
                          <div className="min-w-0 flex-1">
                            <h4 className="text-sm font-semibold text-white truncate group-hover:text-cyan-200 transition-colors">
                              {entry.title}
                            </h4>
                            <p className="text-xs text-zinc-400 truncate mt-0.5">
                              {entry.artist}
                              {displayMeta.album ? ` • ${displayMeta.album}` : ''}
                            </p>
                          </div>
                        </div>

                        <div className="flex items-center gap-4 shrink-0">
                          <span className="text-[11px] font-medium px-2 py-0.5 rounded-full bg-cyan-500/15 text-cyan-200 border border-cyan-400/20">
                            FLAC · {sizeMb} MB
                          </span>
                          <span className="hidden sm:inline text-xs text-zinc-500 tabular-nums">
                            {new Date(entry.modified_ms).toLocaleDateString()}
                          </span>

                          <div className="hidden group-hover:flex items-center gap-1" onClick={(e) => e.stopPropagation()}>
                            <button
                              type="button"
                              data-testid="track-quick-play-next"
                              title="Play Next"
                              aria-label="Play Next"
                              onClick={(e) => {
                                e.stopPropagation();
                                playNext(trackObj as any);
                              }}
                              className="p-1.5 rounded-lg text-zinc-400 hover:text-white hover:bg-white/10 transition-colors cursor-pointer"
                            >
                              <CornerDownRight className="w-3.5 h-3.5" />
                            </button>
                            <button
                              type="button"
                              data-testid="track-quick-add-queue"
                              title="Add to Queue"
                              aria-label="Add to Queue"
                              onClick={(e) => {
                                e.stopPropagation();
                                addToQueue(trackObj as any);
                              }}
                              className="p-1.5 rounded-lg text-zinc-400 hover:text-white hover:bg-white/10 transition-colors cursor-pointer"
                            >
                              <ListPlus className="w-3.5 h-3.5" />
                            </button>
                          </div>

                          <div className="relative">
                            <button
                              type="button"
                              onClick={(e) => {
                                e.stopPropagation();
                                setOpenFlacMenuPath(menuOpen ? null : entry.local_path);
                              }}
                              className="p-1.5 rounded-lg text-zinc-400 hover:text-white hover:bg-white/10 transition-colors cursor-pointer"
                              title="More actions"
                            >
                              <MoreVertical className="w-4 h-4" />
                            </button>

                            {menuOpen && (
                              <div
                                onClick={(e) => e.stopPropagation()}
                                className="absolute right-0 top-9 z-40 w-44 rounded-xl bg-zinc-900 border border-white/15 shadow-2xl py-1 overflow-hidden"
                              >
                                <button
                                  type="button"
                                  onClick={() => {
                                    playNext(trackObj as any);
                                    toast.success('Playing next');
                                    setOpenFlacMenuPath(null);
                                  }}
                                  className="w-full flex items-center gap-2 px-3 py-2 text-xs font-medium text-zinc-200 hover:bg-white/10 cursor-pointer text-left"
                                >
                                  <CornerDownRight className="w-3.5 h-3.5 text-cyan-300" />
                                  <span>Play Next</span>
                                </button>
                                <button
                                  type="button"
                                  onClick={async () => {
                                    setOpenFlacMenuPath(null);
                                    await openFlacFolder(entry.local_path);
                                  }}
                                  className="w-full flex items-center gap-2 px-3 py-2 text-xs font-medium text-zinc-200 hover:bg-white/10 cursor-pointer text-left"
                                >
                                  <FolderOpen className="w-3.5 h-3.5 text-zinc-400" />
                                  <span>Show in Explorer</span>
                                </button>
                                <button
                                  type="button"
                                  onClick={async () => {
                                    setOpenFlacMenuPath(null);
                                    const ok = await deleteDownloadedFlac(entry.local_path);
                                    if (ok) {
                                      setDownloadedFlacs((prev) =>
                                        prev.filter((f) => f.local_path !== entry.local_path)
                                      );
                                      toast.success('Deleted FLAC file');
                                    } else {
                                      toast.error('Could not delete file');
                                    }
                                  }}
                                  className="w-full flex items-center gap-2 px-3 py-2 text-xs font-medium text-rose-400 hover:bg-rose-500/10 cursor-pointer text-left"
                                >
                                  <Trash2 className="w-3.5 h-3.5" />
                                  <span>Delete File</span>
                                </button>
                              </div>
                            )}
                          </div>
                        </div>
                      </div>
                    );
                  })}
                </div>
              )}
            </div>
          )}

          {/* ── Playlists & Mixes ── */}
          {(activeTab === 'all' || activeTab === 'playlists') && (
            <div className="space-y-4">
              {activeTab === 'all' && (
                <div className="flex items-center justify-between">
                  <h2 className="text-xl font-bold text-white tracking-tight">Playlists & Mixes</h2>
                  {favorites && favorites.length > 0 && (
                    <button
                      onClick={() => void startTrackRadio(favorites[0])}
                      className="flex items-center gap-1.5 px-3.5 py-1.5 rounded-full bg-cyan-500/15 hover:bg-cyan-500/25 border border-cyan-500/30 text-cyan-200 text-xs font-semibold transition-all active:scale-95 cursor-pointer"
                    >
                      <Radio className="w-3.5 h-3.5 text-cyan-400" />
                      <span>Start Library Radio</span>
                    </button>
                  )}
                </div>
              )}
              <div className="grid grid-cols-2 sm:grid-cols-3 md:grid-cols-4 lg:grid-cols-5 gap-6">
                {/* Favorites Card */}
                {showFavorites && (
                  <Link href="/favorites">
                    <div className="group relative bg-zinc-900/90 border border-white/10 rounded-2xl overflow-hidden p-4 hover:border-amber-500/40 transition-all duration-300 cursor-pointer flex flex-col h-full shadow-xl hover:shadow-2xl">
                      <div className="absolute top-4 right-4 z-20 opacity-0 group-hover:opacity-100 transition-opacity">
                        <PlaylistMenu 
                          tracks={favorites || []} 
                          playlistName="Favorites" 
                          playlistId="favorites" 
                          type="favorites" 
                        />
                      </div>
                      <div className="aspect-square w-full rounded-xl bg-gradient-to-br from-amber-500 to-rose-600 flex items-center justify-center mb-3 shadow-lg group-hover:scale-105 transition-transform duration-300">
                        <Heart className="w-12 h-12 text-white fill-current drop-shadow-md" />
                      </div>
                      <h3 className="font-bold text-white text-base truncate group-hover:text-primary transition-colors">Favorites</h3>
                      <p className="text-xs text-zinc-400 mt-0.5">{favorites?.length || 0} track{favorites?.length !== 1 ? 's' : ''}</p>
                    </div>
                  </Link>
                )}

                {/* Downloaded Tracks Card */}
                {showDownloaded && (
                  <Link href="/library/downloaded">
                    <div className="group relative bg-gradient-to-br from-cyan-900/40 via-blue-900/30 to-slate-950/40 border border-cyan-500/20 rounded-2xl overflow-hidden p-4 hover:border-cyan-500/40 transition-all duration-300 cursor-pointer flex flex-col h-full shadow-xl hover:shadow-2xl">
                      <div className="absolute top-4 right-4 z-20 opacity-0 group-hover:opacity-100 transition-opacity">
                        <PlaylistMenu 
                          tracks={downloadedTracksList as any[]} 
                          playlistName="Downloaded" 
                          playlistId="downloaded" 
                          type="playlist" 
                        />
                      </div>
                      <div className="aspect-square w-full rounded-xl bg-gradient-to-br from-cyan-600 via-blue-600 to-slate-700 flex items-center justify-center mb-3 shadow-lg group-hover:scale-105 transition-transform duration-300">
                        <DownloadCloud className="w-12 h-12 text-white drop-shadow-md" />
                      </div>
                      <h3 className="font-bold text-white text-base truncate group-hover:text-cyan-300 transition-colors">Downloaded</h3>
                      <p className="text-xs text-zinc-400 mt-0.5">{downloadedTracksList.length} track{downloadedTracksList.length !== 1 ? 's' : ''}</p>
                    </div>
                  </Link>
                )}

                {/* Smart Dynamic Playlist: Most Played This Month */}
                {showMostPlayed && (
                  <Link href="/library/most-played-month">
                    <div className="group relative bg-gradient-to-br from-violet-950/40 via-fuchsia-950/30 to-zinc-950/60 border border-violet-500/20 rounded-2xl overflow-hidden p-4 hover:border-violet-500/40 transition-all duration-300 cursor-pointer flex flex-col h-full shadow-xl hover:shadow-2xl">
                      <div className="absolute top-4 right-4 z-20 opacity-0 group-hover:opacity-100 transition-opacity">
                        <PlaylistMenu 
                          tracks={mostPlayedMonth || []} 
                          playlistName="Most Played This Month" 
                          playlistId="most-played-month" 
                          type="playlist" 
                        />
                      </div>
                      <div className="aspect-square w-full rounded-xl bg-gradient-to-br from-violet-600 via-fuchsia-600 to-pink-600 flex items-center justify-center mb-3 shadow-lg group-hover:scale-105 transition-transform duration-300">
                        <Flame className="w-12 h-12 text-white fill-current drop-shadow-md" />
                      </div>
                      <h3 className="font-bold text-white text-base truncate group-hover:text-fuchsia-300 transition-colors">Most Played This Month</h3>
                      <p className="text-xs text-zinc-400 mt-0.5">{mostPlayedMonth?.length || 0} top track{mostPlayedMonth?.length !== 1 ? 's' : ''} (30d)</p>
                    </div>
                  </Link>
                )}

                {/* Smart Dynamic Playlist: Forgotten Favorites */}
                {showForgotten && (
                  <Link href="/library/forgotten-favorites">
                    <div className="group relative bg-gradient-to-br from-amber-950/40 via-orange-950/30 to-zinc-950/60 border border-amber-500/20 rounded-2xl overflow-hidden p-4 hover:border-amber-500/40 transition-all duration-300 cursor-pointer flex flex-col h-full shadow-xl hover:shadow-2xl">
                      <div className="absolute top-4 right-4 z-20 opacity-0 group-hover:opacity-100 transition-opacity">
                        <PlaylistMenu 
                          tracks={forgottenFavorites || []} 
                          playlistName="Forgotten Favorites" 
                          playlistId="forgotten-favorites" 
                          type="playlist" 
                        />
                      </div>
                      <div className="aspect-square w-full rounded-xl bg-gradient-to-br from-amber-500 via-orange-600 to-rose-600 flex items-center justify-center mb-3 shadow-lg group-hover:scale-105 transition-transform duration-300">
                        <Sparkles className="w-12 h-12 text-white drop-shadow-md" />
                      </div>
                      <h3 className="font-bold text-white text-base truncate group-hover:text-amber-300 transition-colors">Forgotten Favorites</h3>
                      <p className="text-xs text-zinc-400 mt-0.5">{forgottenFavorites?.length || 0} rediscoveries (&gt;3w)</p>
                    </div>
                  </Link>
                )}

                {/* Local Music Folder Card */}
                {showLocal && (
                  <Link href="/library/local-music">
                    <div className="group relative bg-gradient-to-br from-emerald-950/40 via-teal-950/30 to-zinc-950/60 border border-emerald-500/20 rounded-2xl overflow-hidden p-4 hover:border-emerald-500/40 transition-all duration-300 cursor-pointer flex flex-col h-full shadow-xl hover:shadow-2xl">
                      <div className="absolute top-4 right-4 z-20 opacity-0 group-hover:opacity-100 transition-opacity">
                        <PlaylistMenu 
                          tracks={localTracks || []} 
                          playlistName="Local Music" 
                          playlistId="local-music" 
                          type="playlist" 
                        />
                      </div>
                      <div className="aspect-square w-full rounded-xl bg-gradient-to-br from-emerald-600 via-teal-600 to-cyan-700 flex items-center justify-center mb-3 shadow-lg group-hover:scale-105 transition-transform duration-300">
                        <HardDrive className="w-12 h-12 text-white drop-shadow-md" />
                      </div>
                      <h3 className="font-bold text-white text-base truncate group-hover:text-emerald-300 transition-colors">Local Music</h3>
                      <p className="text-xs text-zinc-400 mt-0.5">{localTracks.length} offline file{localTracks.length !== 1 ? 's' : ''}</p>
                    </div>
                  </Link>
                )}

                {/* User Playlists */}
                {filteredPlaylists.map((playlist: any) => {
                  const pid = String(playlist._id || playlist.id);
                  const collabInfo = collabById.get(pid);
                  const localCollab = getLocalActiveCollab(pid);
                  const showCollab = Boolean(collabInfo) || Boolean(localCollab) || isActiveCollabPlaylist(pid);
                  const collabCount = collabInfo?.members?.length || localCollab?.memberCount || 1;
                  return (
                  <Link key={pid} href={`/library/${pid}`}>
                    <div className="group relative bg-white/5 border border-white/10 rounded-2xl overflow-hidden p-4 hover:bg-white/10 hover:border-white/20 transition-all duration-300 cursor-pointer flex flex-col h-full shadow-lg">
                      <div className="absolute top-4 right-4 z-20 opacity-0 group-hover:opacity-100 transition-opacity">
                        <PlaylistMenu 
                          tracks={playlist.tracks || []} 
                          playlistName={playlist.name} 
                          playlistId={pid} 
                          type="playlist" 
                        />
                      </div>
                      <div className="w-full mb-3 rounded-xl overflow-hidden shadow-md group-hover:scale-105 transition-transform duration-300">
                        <PlaylistCover tracks={playlist.tracks || []} className="w-full" />
                      </div>
                      <div className="flex items-center gap-1.5">
                        <h3 className="font-bold text-white text-base truncate group-hover:text-primary transition-colors flex-1">{playlist.name}</h3>
                        {showCollab && (
                          <span className="px-2 py-0.5 rounded-full bg-white/[0.06] border border-white/10 text-white/65 text-[10px] font-semibold shrink-0">
                            {collabPillLabel(collabCount)}
                          </span>
                        )}
                      </div>
                      <p className="text-xs text-zinc-400 mt-0.5">{playlist.tracks?.length || 0} track{playlist.tracks?.length !== 1 ? 's' : ''}</p>
                    </div>
                  </Link>
                  );
                })}
                {remoteOnlyCollabs.map((c) => (
                  <Link key={c.playlist.id} href={`/library/${c.playlist.id}`}>
                    <div className="group relative bg-white/5 border border-white/10 rounded-2xl overflow-hidden p-4 hover:bg-white/10 hover:border-white/20 transition-all duration-300 cursor-pointer flex flex-col h-full shadow-lg">
                      <div className="w-full mb-3 rounded-xl overflow-hidden shadow-md group-hover:scale-105 transition-transform duration-300">
                        <PlaylistCover tracks={c.tracks || []} className="w-full" />
                      </div>
                      <div className="flex items-center gap-1.5">
                        <h3 className="font-bold text-white text-base truncate group-hover:text-white/80 transition-colors flex-1">{c.playlist.name}</h3>
                        <span className="px-2 py-0.5 rounded-full bg-white/[0.06] border border-white/10 text-white/65 text-[10px] font-semibold shrink-0">
                          {collabPillLabel(c.members.length)}
                        </span>
                      </div>
                      <p className="text-xs text-zinc-400 mt-0.5">{c.tracks.length} track{c.tracks.length !== 1 ? 's' : ''}</p>
                    </div>
                  </Link>
                ))}
              </div>
            </div>
          )}

          {/* ── Friend Blends ── */}
          {activeTab === 'all' && (
            <div className="space-y-4">
              <div className="flex items-center justify-between gap-3">
                <div>
                  <h2 className="text-xl font-bold text-white tracking-tight">Friend Blends</h2>
                  <p className="text-xs text-zinc-400">Shared taste mixes updated from both listeners</p>
                </div>
                <button
                  type="button"
                  onClick={() => setIsBlendCreateOpen(true)}
                  className="px-4 py-2 rounded-full bg-amber-400/15 hover:bg-amber-400/25 border border-amber-400/30 text-amber-200 text-xs font-semibold flex items-center gap-1.5 cursor-pointer"
                >
                  <Sparkles className="w-3.5 h-3.5" />
                  <span>Create / Join Blend</span>
                </button>
              </div>
              {friendBlends.length === 0 ? (
                <div className="p-6 rounded-2xl bg-white/[0.03] border border-white/10 flex flex-col sm:flex-row sm:items-center justify-between gap-4">
                  <div>
                    <p className="text-sm font-bold text-white">Blend your taste with a friend</p>
                    <p className="text-xs text-zinc-400 mt-0.5">
                      {isCloudSignedIn
                        ? 'Generate a 6-character code or enter theirs to build a shared playlist with Match %.'
                        : 'Generate a 6-character code or sign in with Cloud Sync to share a Friend Blend.'}
                    </p>
                  </div>
                  <button
                    type="button"
                    onClick={() => setIsBlendCreateOpen(true)}
                    className="px-4 py-2 rounded-full bg-white/10 hover:bg-white/20 text-white text-xs font-semibold shrink-0 cursor-pointer"
                  >
                    Open Friend Blend
                  </button>
                </div>
              ) : (
                <div className="grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-3 gap-4">
                  {friendBlends.map((b) => (
                    <button
                      key={b.id}
                      type="button"
                      onClick={() => setSelectedBlend(b)}
                      className="text-left p-4 rounded-2xl bg-gradient-to-br from-fuchsia-500/10 via-white/[0.04] to-cyan-500/10 border border-white/10 hover:border-fuchsia-400/40 transition-all space-y-2.5 cursor-pointer"
                    >
                      <div className="flex items-center justify-between gap-2">
                        <span className="text-sm font-black text-white truncate">
                          {b.isPending ? `${b.userAName}'s Blend Invite` : `${b.userAName} + ${b.userBName}`}
                        </span>
                        {!b.isPending ? (
                          <span className="px-2.5 py-0.5 rounded-full bg-fuchsia-500/20 text-fuchsia-200 text-xs font-bold shrink-0">
                            {b.matchPercent}% Match
                          </span>
                        ) : (
                          <span className="px-2.5 py-0.5 rounded-full bg-white/10 text-zinc-200 text-xs font-semibold shrink-0">
                            {b.inviteCode}
                          </span>
                        )}
                      </div>
                      <p className="text-xs text-zinc-400 truncate">
                        {b.isPending
                          ? 'Waiting for friend to join with invite code'
                          : `${b.sharedVibeLabel || 'Shared Mix'} • ${b.tracks.length} tracks`}
                      </p>
                    </button>
                  ))}
                </div>
              )}
            </div>
          )}

          {/* ── Sonic Time Capsules (Static UI, Local Storage) ── */}
          {activeTab === 'all' && (
            <TimeCapsulesShelf
              capsules={timeCapsules}
              availableTracks={[...(favorites || []), ...(mostPlayedMonth || [])]}
              onCapsulesChanged={setTimeCapsules}
            />
          )}

          {/* ── Saved Albums ── */}
          {(activeTab === 'all' || activeTab === 'albums') && (
            <div className="space-y-4">
              <div className="flex items-center justify-between">
                <h2 className="text-xl font-bold text-white tracking-tight">Saved Albums ({filteredAlbums.length})</h2>
              </div>
              {filteredAlbums.length === 0 ? (
                <div className="p-12 text-center rounded-3xl bg-white/[0.02] border border-white/5 space-y-3">
                  <Disc3 className="w-12 h-12 text-zinc-600 mx-auto" />
                  <h3 className="text-base font-bold text-white">No saved albums</h3>
                  <p className="text-xs text-zinc-400 max-w-sm mx-auto">
                    {qLower 
                      ? 'No albums match your search query.' 
                      : 'Tap the Heart button on any album to save it directly to Your Library.'}
                  </p>
                </div>
              ) : (
                <div className="grid grid-cols-2 sm:grid-cols-3 md:grid-cols-4 lg:grid-cols-5 xl:grid-cols-6 gap-6">
                  {filteredAlbums.map((album) => (
                    <AlbumCard
                      key={album.id}
                      album={{
                        id: album.id,
                        title: album.title,
                        artist: album.artist,
                        thumbnail: album.thumbnail,
                        year: album.year,
                        type: 'album',
                      }}
                    />
                  ))}
                </div>
              )}
            </div>
          )}

          {/* ── Personal Server (OpenSubsonic) ── */}
          {!effectiveOfflineMode && osEnabled && (osAlbums.length > 0 || osTracks.length > 0) && (
            <div className="space-y-4">
              <div className="flex items-center justify-between gap-3">
                <div className="flex items-center gap-2">
                  <Server className="w-5 h-5 text-zinc-300" />
                  <div>
                    <h2 className="text-xl font-bold text-white tracking-tight">
                      Personal Server ({osAlbums.length} albums · {osTracks.length} tracks)
                    </h2>
                    <p className="text-xs text-zinc-400">OpenSubsonic streaming &amp; raw downloads</p>
                  </div>
                </div>
                <button
                  type="button"
                  onClick={() => void refreshOpenSubsonic()}
                  disabled={osStatus === 'checking'}
                  className="px-3 py-1.5 rounded-full bg-white/10 hover:bg-white/15 border border-white/15 text-xs font-semibold text-zinc-100 inline-flex items-center gap-1.5 cursor-pointer disabled:opacity-50"
                >
                  <RefreshCcw className={`w-3.5 h-3.5 ${osStatus === 'checking' ? 'animate-spin' : ''}`} />
                  <span>Refresh</span>
                </button>
              </div>
              <div className="grid grid-cols-2 sm:grid-cols-3 md:grid-cols-4 lg:grid-cols-5 xl:grid-cols-6 gap-5">
                {osAlbums.slice(0, 12).map((alb) => (
                  <AlbumCard
                    key={alb.id}
                    album={{
                      id: alb.id,
                      title: alb.title,
                      artist: alb.artist,
                      thumbnail: alb.thumbnail,
                      year: alb.year,
                      type: 'album',
                    }}
                  />
                ))}
              </div>
            </div>
          )}

          {/* ── Followed Artists ── */}
          {(activeTab === 'all' || activeTab === 'artists') && (
            <div className="space-y-4">
              <div className="flex items-center justify-between">
                <h2 className="text-xl font-bold text-white tracking-tight">Followed Artists ({filteredArtists.length})</h2>
              </div>
              {filteredArtists.length === 0 ? (
                <div className="p-12 text-center rounded-3xl bg-white/[0.02] border border-white/5 space-y-3">
                  <UserCheck className="w-12 h-12 text-zinc-600 mx-auto" />
                  <h3 className="text-base font-bold text-white">No followed artists</h3>
                  <p className="text-xs text-zinc-400 max-w-sm mx-auto">
                    {qLower 
                      ? 'No artists match your search query.' 
                      : 'Visit any artist page and tap Follow to keep track of their releases here.'}
                  </p>
                </div>
              ) : (
                <div className="grid grid-cols-2 sm:grid-cols-3 md:grid-cols-4 lg:grid-cols-5 xl:grid-cols-6 gap-6">
                  {filteredArtists.map((artist) => (
                    <div 
                      key={artist.name} 
                      className="group relative flex flex-col items-center p-4 rounded-2xl bg-white/[0.03] hover:bg-white/[0.08] border border-white/5 hover:border-primary/40 transition-all duration-300 text-center shadow-lg"
                    >
                      <button
                        onClick={(e) => {
                          e.stopPropagation();
                          e.preventDefault();
                          toggleFollowArtist(artist);
                          toast.success(`Unfollowed ${artist.name}`);
                        }}
                        className="absolute top-3 right-3 z-20 w-7 h-7 rounded-full bg-black/60 hover:bg-black/80 flex items-center justify-center opacity-0 group-hover:opacity-100 transition-opacity text-primary cursor-pointer"
                        title="Unfollow artist"
                      >
                        <Heart className="w-3.5 h-3.5 fill-current" />
                      </button>
                      <Link href={`/artist/${encodeURIComponent(artist.name)}`} className="w-full flex flex-col items-center">
                        <div className="relative w-28 h-28 sm:w-32 sm:h-32 mb-3 rounded-full overflow-hidden border-2 border-white/10 group-hover:border-primary/80 transition-all duration-300 shadow-xl group-hover:scale-105 bg-zinc-900">
                          {artist.thumbnail ? (
                            <img src={artist.thumbnail} alt={artist.name} className="w-full h-full object-cover" />
                          ) : (
                            <div className="w-full h-full flex items-center justify-center">
                              <UserCheck className="w-10 h-10 text-zinc-500" />
                            </div>
                          )}
                        </div>
                        <h3 className="font-bold text-white text-sm truncate group-hover:text-primary transition-colors w-full px-1">
                          {artist.name}
                        </h3>
                        <p className="text-xs text-zinc-400 mt-0.5 truncate w-full px-1">
                          {artist.subscribers || 'Followed Artist'}
                        </p>
                      </Link>
                    </div>
                  ))}
                </div>
              )}
            </div>
          )}
        </div>
      )}

      <ImportPlaylistModal 
        isOpen={isImportModalOpen}
        onClose={() => setIsImportModalOpen(false)}
      />

      <LocalFolderImportModal
        isOpen={isLocalModalOpen}
        onClose={() => setIsLocalModalOpen(false)}
      />

      <JoinCollabModal
        isOpen={isJoinCollabOpen}
        onClose={() => setIsJoinCollabOpen(false)}
        onJoined={(details) => {
          setCollabPlaylists((prev) => {
            const rest = prev.filter((p) => p.playlist.id !== details.playlist.id);
            return [details, ...rest];
          });
        }}
      />

      <FriendBlendCreateJoinModal
        isOpen={isBlendCreateOpen}
        onClose={() => setIsBlendCreateOpen(false)}
        onBlendReady={(blend) => {
          setFriendBlends((prev) => {
            const rest = prev.filter((b) => b.id !== blend.id);
            return [blend, ...rest];
          });
          setSelectedBlend(blend);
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
    </motion.div>
  );
}

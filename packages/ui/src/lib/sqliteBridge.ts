import { Track, getTrackId, getTrackArt } from '../store/usePlayerStore';
import { isPrivateSessionActive } from './privateSession';

export interface SqlitePlaylist {
  id: string;
  _id?: string;
  name: string;
  description?: string;
  coverImage?: string;
  cover_image?: string;
  tracks?: Track[];
  created_at?: number;
  updated_at?: number;
}

// Dynamically import sync to avoid circular dependencies
async function triggerSync() {
  try {
    const { scheduleDriveSync } = await import('./gdriveSync');
    scheduleDriveSync();
  } catch (e) {
    console.error('Failed to trigger auto-sync', e);
  }
}

async function notifyCloudDirty(
  bucket: 'favorites' | 'playlists' | 'settings',
  itemId: string,
  deleted = false
) {
  try {
    const { markCloudSyncItemDirty, isApplyingCloudSync } = await import('./cloudSync');
    if (isApplyingCloudSync()) return;
    markCloudSyncItemDirty(bucket, itemId, deleted);
  } catch {}
}

const SYNCED_SETTING_KEY_MAP: Record<string, string> = {
  melo_theme_palette: 'themePalette',
  melo_bg_style: 'backgroundStyle',
  melo_external_lossless_url: 'externalLosslessUrl',
};

export function isTauriEnvironment(): boolean {
  if (typeof window === 'undefined') return false;
  const w = window as any;
  return Boolean(w.__TAURI_INTERNALS__ || w.__TAURI__);
}

async function getInvoke(): Promise<((cmd: string, args?: any) => Promise<any>) | null> {
  if (typeof window === 'undefined') return null;
  const w = window as any;
  if (w.__TAURI_INTERNALS__?.invoke) {
    return w.__TAURI_INTERNALS__.invoke;
  }
  if (w.__TAURI__?.core?.invoke) {
    return w.__TAURI__.core.invoke;
  }
  try {
    const { invoke } = await import('@tauri-apps/api/core');
    return invoke;
  } catch {
    return null;
  }
}

// ── Settings ─────────────────────────────────────────────────────────────────

export async function sqliteGetSetting(key: string): Promise<string | null> {
  const invoke = await getInvoke();
  if (!invoke) return null;
  return invoke('db_get_setting', { key });
}

export async function sqliteSetSetting(key: string, value: string): Promise<void> {
  const invoke = await getInvoke();
  if (!invoke) return;
  await invoke('db_set_setting', { key, value });
  const mappedKey = SYNCED_SETTING_KEY_MAP[key];
  if (mappedKey) {
    notifyCloudDirty('settings', mappedKey);
  }
}

// ── Playlists ────────────────────────────────────────────────────────────────

export async function sqliteGetPlaylists(): Promise<SqlitePlaylist[]> {
  const invoke = await getInvoke();
  if (!invoke) return [];
  const rows: any[] = await invoke('db_get_playlists');
  
  const playlistsWithTracks = await Promise.all(
    rows.map(async (r) => {
      let tracks: Track[] = [];
      try {
        const rawTracks: string[] = await invoke('db_get_playlist_tracks', { playlistId: r.id });
        if (Array.isArray(rawTracks)) {
          tracks = rawTracks.map((str) => {
            try {
              const t = JSON.parse(str);
              const art = getTrackArt(t);
              if (art && !t.albumArt) {
                t.albumArt = art;
              }
              return t;
            } catch {
              return null;
            }
          }).filter(Boolean);
        }
      } catch (err) {
        console.warn('Failed to get playlist tracks for', r.id, err);
      }

      const resolvedCover = r.cover_image || getTrackArt(tracks[0]) || undefined;

      return {
        id: r.id,
        _id: r.id,
        name: r.name,
        description: r.description,
        coverImage: resolvedCover,
        cover_image: resolvedCover,
        created_at: r.created_at,
        updated_at: r.updated_at,
        tracks,
      };
    })
  );

  return playlistsWithTracks;
}

function sanitizeTrackForStorage(track: Track): Track {
  const clean = { ...track };
  if (clean.audioUrl && clean.audioUrl.includes('googlevideo.com')) {
    delete clean.audioUrl;
  }
  if (clean.streamUrl && clean.streamUrl.includes('googlevideo.com')) {
    delete clean.streamUrl;
  }
  return clean;
}

function sanitizeTrackFromStorage(track: Track | null): Track | null {
  if (!track) return null;
  if (track.audioUrl && track.audioUrl.includes('googlevideo.com')) {
    track.audioUrl = undefined;
  }
  if (track.streamUrl && track.streamUrl.includes('googlevideo.com')) {
    track.streamUrl = undefined;
  }
  return track;
}

export async function sqliteGetPlaylist(playlistId: string): Promise<SqlitePlaylist | null> {
  const invoke = await getInvoke();
  if (!invoke) return null;
  const playlists = await sqliteGetPlaylists();
  const found = playlists.find((p) => p.id === playlistId || p._id === playlistId);
  if (!found) return null;

  const rawTracks: string[] = await invoke('db_get_playlist_tracks', { playlistId });
  const tracks: Track[] = rawTracks.map((str) => {
    try {
      const t = sanitizeTrackFromStorage(JSON.parse(str));
      if (!t) return null;
      const art = getTrackArt(t);
      if (art && !t.albumArt) {
        t.albumArt = art;
      }
      return t;
    } catch {
      return null;
    }
  }).filter(Boolean) as Track[];

  return {
    ...found,
    tracks,
  };
}

export async function sqliteSavePlaylist(params: {
  id?: string;
  name: string;
  description?: string;
  coverImage?: string;
}): Promise<SqlitePlaylist> {
  const invoke = await getInvoke();
  const id = params.id || `pl_${Date.now()}_${Math.random().toString(36).slice(2, 7)}`;
  if (!invoke) {
    return {
      id,
      _id: id,
      name: params.name,
      description: params.description,
      coverImage: params.coverImage,
    };
  }

  const saved: any = await invoke('db_save_playlist', {
    id,
    name: params.name,
    description: params.description || null,
    coverImage: params.coverImage || null,
  });
  notifyCloudDirty('playlists', saved.id || id);

  return {
    id: saved.id,
    _id: saved.id,
    name: saved.name,
    description: saved.description,
    coverImage: saved.cover_image,
    cover_image: saved.cover_image,
    created_at: saved.created_at,
    updated_at: saved.updated_at,
    tracks: [],
  };
}

export async function sqliteDeletePlaylist(id: string): Promise<boolean> {
  const invoke = await getInvoke();
  if (!invoke) return false;
  const res = await invoke('db_delete_playlist', { id });
  notifyCloudDirty('playlists', id, true);
  triggerSync();
  return res;
}

export async function sqliteRenamePlaylist(playlistId: string, newName: string): Promise<boolean> {
  const trimmed = newName.trim();
  if (!playlistId || !trimmed) return false;
  const invoke = await getInvoke();
  if (!invoke) return false;
  try {
    await invoke('update_playlist_name', { playlistId, newName: trimmed });
    notifyCloudDirty('playlists', playlistId);
    triggerSync();
    return true;
  } catch (e) {
    console.warn('Failed to rename playlist via Tauri invoke:', e);
    return false;
  }
}

export async function sqliteAddTrackToPlaylist(playlistId: string, track: Track): Promise<void> {
  const invoke = await getInvoke();
  if (!invoke) return;
  const trackId = getTrackId(track);
  const cleanTrack = sanitizeTrackForStorage(track);
  const art = getTrackArt(cleanTrack);
  if (art && !cleanTrack.albumArt) cleanTrack.albumArt = art;
  await invoke('db_add_track_to_playlist', {
    playlistId,
    trackId,
    trackJson: JSON.stringify(cleanTrack),
  });
  if (typeof window !== 'undefined' && typeof window.dispatchEvent === 'function') {
    window.dispatchEvent(
      new CustomEvent('melo_playlist_track_mutation', {
        detail: {
          playlistId,
          track: cleanTrack,
          deleted: false,
          timestampMs: Date.now(),
        },
      })
    );
  }
  notifyCloudDirty('playlists', playlistId);
  triggerSync();
}

export async function sqliteRemoveTrackFromPlaylist(playlistId: string, trackId: string): Promise<boolean> {
  const invoke = await getInvoke();
  if (!invoke) return false;
  const res = await invoke('db_remove_track_from_playlist', { playlistId, trackId });
  if (typeof window !== 'undefined' && typeof window.dispatchEvent === 'function') {
    window.dispatchEvent(
      new CustomEvent('melo_playlist_track_mutation', {
        detail: {
          playlistId,
          trackId,
          deleted: true,
          timestampMs: Date.now(),
        },
      })
    );
  }
  notifyCloudDirty('playlists', playlistId);
  triggerSync();
  return res;
}

export async function sqliteSetPlaylistTracks(playlistId: string, tracks: Track[]): Promise<void> {
  const invoke = await getInvoke();
  if (!invoke) return;
  const cleanTracks = tracks.map((t) => {
    const sanitized = sanitizeTrackForStorage(t);
    const art = getTrackArt(sanitized);
    return {
      ...sanitized,
      ...(art && !sanitized.albumArt ? { albumArt: art } : {}),
    };
  });
  const tracksJson = cleanTracks.map((t) => JSON.stringify(t));
  await invoke('db_set_playlist_tracks', { playlistId, tracks: tracksJson });
  notifyCloudDirty('playlists', playlistId);
  triggerSync();
}

// ── Favorites ────────────────────────────────────────────────────────────────

export async function sqliteGetFavorites(): Promise<Track[]> {
  const invoke = await getInvoke();
  if (!invoke) return [];
  const rows: string[] = await invoke('db_get_favorites');
  return rows.map((str) => {
    try {
      return sanitizeTrackFromStorage(JSON.parse(str));
    } catch {
      return null;
    }
  }).filter(Boolean) as Track[];
}

export async function sqliteToggleFavorite(track: Track): Promise<boolean> {
  const invoke = await getInvoke();
  if (!invoke) return false;
  const trackId = getTrackId(track);
  const cleanTrack = sanitizeTrackForStorage(track);
  const res = await invoke('db_toggle_favorite', {
    trackId,
    trackJson: JSON.stringify(cleanTrack),
  });
  notifyCloudDirty('favorites', trackId, !res);
  triggerSync();
  return res;
}

// ── History ──────────────────────────────────────────────────────────────────

export async function sqliteAddHistory(track: Track): Promise<void> {
  if (isPrivateSessionActive()) return;
  const invoke = await getInvoke();
  if (!invoke) return;
  const trackId = getTrackId(track);
  const cleanTrack = sanitizeTrackForStorage(track);
  await invoke('db_add_history', {
    trackId,
    trackJson: JSON.stringify(cleanTrack),
  });
  triggerSync();
}

export async function sqliteGetHistory(limit: number = 50): Promise<Track[]> {
  const invoke = await getInvoke();
  if (!invoke) return [];
  const rows: string[] = await invoke('db_get_history', { limit });
  return rows.map((str) => {
    try {
      return sanitizeTrackFromStorage(JSON.parse(str));
    } catch {
      return null;
    }
  }).filter(Boolean) as Track[];
}

// ── Smart Dynamic Playlists ──────────────────────────────────────────────────

export async function sqliteGetMostPlayedMonth(limit: number = 25): Promise<Track[]> {
  const invoke = await getInvoke();
  if (!invoke) {
    // Web fallback using recent history
    const history = await sqliteGetHistory(100);
    return history.slice(0, limit);
  }
  try {
    const rows: string[] = await invoke('db_get_most_played_month', { limit });
    return rows.map((str) => {
      try {
        return sanitizeTrackFromStorage(JSON.parse(str));
      } catch {
        return null;
      }
    }).filter(Boolean) as Track[];
  } catch (e) {
    console.warn('Failed to load most played month', e);
    return [];
  }
}

export async function sqliteGetForgottenFavorites(limit: number = 50): Promise<Track[]> {
  const invoke = await getInvoke();
  if (!invoke) {
    // Web fallback using favorites
    const favs = await sqliteGetFavorites();
    return favs.slice(0, limit);
  }
  try {
    const rows: string[] = await invoke('db_get_forgotten_favorites', { limit });
    return rows.map((str) => {
      try {
        return sanitizeTrackFromStorage(JSON.parse(str));
      } catch {
        return null;
      }
    }).filter(Boolean) as Track[];
  } catch (e) {
    console.warn('Failed to load forgotten favorites', e);
    return [];
  }
}

// ── Local Folder Music Scanner & Reader ─────────────────────────────────────

export interface LocalScannedTrack {
  id: string;
  title: string;
  artist: string;
  album: string;
  duration: number;
  audio_url: string;
  file_path: string;
  file_size: number;
  format: string;
}

export async function sqlitePickMusicFolder(): Promise<string | null> {
  const invoke = await getInvoke();
  if (!invoke) return null;
  return invoke('pick_music_folder');
}

export async function sqliteScanLocalFolder(folderPath: string): Promise<LocalScannedTrack[]> {
  const invoke = await getInvoke();
  if (!invoke) return [];
  return invoke('scan_local_music_folder', { folderPath });
}

export async function sqliteReadLocalFileBytes(filePath: string): Promise<number[]> {
  const invoke = await getInvoke();
  if (!invoke) return [];
  return invoke('read_local_file_bytes', { filePath });
}

// ── Google Drive Sync / SQLite Export & Import ───────────────────────────────

export async function sqliteExportDatabase(): Promise<number[]> {
  const invoke = await getInvoke();
  if (!invoke) throw new Error('Not running inside desktop environment');
  return invoke('db_export_sqlite');
}

export async function sqliteImportDatabase(data: number[]): Promise<boolean> {
  const invoke = await getInvoke();
  if (!invoke) throw new Error('Not running inside desktop environment');
  return invoke('db_import_sqlite', { data });
}

// ── Multi-Device Conflict-Free Delta Sync Models & Bridge ─────────────────────

export interface SyncPlaylist {
  id: string;
  name: string;
  description?: string | null;
  cover_image?: string | null;
  created_at: number;
  updated_at: number;
  is_deleted: number;
}

export interface SyncPlaylistTrack {
  playlist_id: string;
  track_id: string;
  track_json: string;
  position: number;
  updated_at: number;
  is_deleted: number;
}

export interface SyncFavorite {
  track_id: string;
  track_json: string;
  added_at: number;
  updated_at: number;
  is_deleted: number;
}

export interface SyncHistoryItem {
  track_id: string;
  track_json: string;
  played_at: number;
}

export interface SyncSetting {
  key: string;
  value: string;
}

export interface SyncPayload {
  client_id?: string | null;
  client_timestamp: number;
  playlists: SyncPlaylist[];
  playlist_tracks: SyncPlaylistTrack[];
  favorites: SyncFavorite[];
  history: SyncHistoryItem[];
  settings: SyncSetting[];
}

export interface MergeStats {
  playlists_merged: number;
  tracks_merged: number;
  favorites_merged: number;
  history_merged: number;
}

export async function sqliteExportSyncData(sinceTimestamp: number = 0): Promise<SyncPayload> {
  const invoke = await getInvoke();
  if (!invoke) {
    const playlists = await sqliteGetPlaylists();
    const favorites = await sqliteGetFavorites();
    const history = await sqliteGetHistory(100);
    const username = (typeof window !== 'undefined' ? localStorage.getItem('melo_username') : null) || 'listener';

    return {
      client_timestamp: Date.now(),
      playlists: playlists.map((p) => ({
        id: p.id,
        name: p.name,
        description: p.description || null,
        cover_image: p.coverImage || null,
        created_at: p.created_at || Date.now(),
        updated_at: p.updated_at || Date.now(),
        is_deleted: 0,
      })),
      playlist_tracks: playlists.flatMap((p) =>
        (p.tracks || []).map((t, idx) => ({
          playlist_id: p.id,
          track_id: getTrackId(t),
          track_json: JSON.stringify(t),
          position: idx,
          updated_at: p.updated_at || Date.now(),
          is_deleted: 0,
        }))
      ),
      favorites: favorites.map((f) => ({
        track_id: getTrackId(f),
        track_json: JSON.stringify(f),
        added_at: Date.now(),
        updated_at: Date.now(),
        is_deleted: 0,
      })),
      history: history.map((h) => ({
        track_id: getTrackId(h),
        track_json: JSON.stringify(h),
        played_at: Date.now(),
      })),
      settings: [{ key: 'melo_username', value: username }],
    };
  }

  return invoke('db_export_sync_data', { sinceTimestamp });
}

export async function sqliteMergeSyncData(payload: SyncPayload): Promise<MergeStats> {
  const invoke = await getInvoke();
  if (!invoke) {
    return {
      playlists_merged: 0,
      tracks_merged: 0,
      favorites_merged: 0,
      history_merged: 0,
    };
  }

  return invoke('db_merge_sync_data', { payload });
}

// ── OAuth Loopback Listener ──────────────────────────────────────────────────

export async function sqliteStartOAuthListener(): Promise<string | null> {
  const invoke = await getInvoke();
  if (!invoke) return null;
  return invoke('start_oauth_listener');
}

export async function sqliteGetSearchSuggestions(query: string): Promise<string[]> {
  const invoke = await getInvoke();
  if (!invoke || !query.trim()) return [];
  try {
    const res = await invoke('get_search_suggestions', { query: query.trim() });
    return Array.isArray(res) ? res.filter((item): item is string => typeof item === 'string' && item.trim().length > 0).slice(0, 6) : [];
  } catch {
    return [];
  }
}

export interface CleanRecCandidate {
  title: string;
  artist: string;
  album: string;
  duration: number;
  thumbnail: string;
  bpm?: number | null;
  rank?: number | null;
  genres?: string[];
  source?: string;
}

function mapCleanCandidateToTrack(row: CleanRecCandidate): Track {
  const slugTitle = row.title.toLowerCase().replace(/[^a-z0-9]+/g, '-').slice(0, 48);
  const slugArtist = row.artist.toLowerCase().replace(/[^a-z0-9]+/g, '-').slice(0, 32);
  const cleanId = `deezer-${slugArtist}-${slugTitle}`;
  return {
    id: cleanId,
    providerTrackId: cleanId,
    provider: 'youtube' as const,
    title: row.title,
    artist: row.artist,
    album: row.album || undefined,
    duration: Number(row.duration) || 0,
    albumArt: row.thumbnail || undefined,
    bpm: typeof row.bpm === 'number' && row.bpm > 0 ? row.bpm : undefined,
    genres: Array.isArray(row.genres) && row.genres.length > 0 ? row.genres : undefined,
  } satisfies Track;
}

export async function sqliteFetchCleanRecCandidates(
  seedArtists: string[],
  limit: number = 36
): Promise<Track[]> {
  const cleanSeeds = seedArtists
    .map((s) => (typeof s === 'string' ? s.trim() : ''))
    .filter(Boolean)
    .slice(0, 3);
  if (cleanSeeds.length === 0) {
    return [];
  }

  const invoke = await getInvoke();
  if (!invoke) {
    return [];
  }

  try {
    const rows = (await invoke('fetch_clean_rec_candidates', {
      seedArtists: cleanSeeds,
      limit,
    })) as CleanRecCandidate[];
    if (!Array.isArray(rows)) {
      return [];
    }

    return rows
      .filter((row) => row && row.title && row.artist)
      .map(mapCleanCandidateToTrack);
  } catch {
    return [];
  }
}

export async function sqliteFetchSimilarTracks(
  title: string,
  artist: string,
  limit: number = 15
): Promise<Track[]> {
  const cleanTitle = (title || '').trim();
  const cleanArtist = (artist || '').trim();
  if (!cleanTitle && !cleanArtist) {
    return [];
  }

  const invoke = await getInvoke();
  if (!invoke) {
    return [];
  }

  try {
    const rows = (await invoke('fetch_similar_tracks', {
      title: cleanTitle,
      artist: cleanArtist,
      limit,
    })) as CleanRecCandidate[];
    if (!Array.isArray(rows)) {
      return [];
    }

    return rows
      .filter((row) => row && row.title && row.artist)
      .map(mapCleanCandidateToTrack);
  } catch {
    return [];
  }
}


import { Track, getTrackArt, getTrackId, usePlayerStore } from '../store/usePlayerStore';
import { useListenTogetherStore } from '../store/useListenTogetherStore';
import { SavedArtistItem, useUIStore } from '../store/useUIStore';
import {
  isTauriEnvironment,
  sqliteDeletePlaylist,
  sqliteGetFavorites,
  sqliteGetPlaylists,
  sqliteGetSetting,
  sqliteSavePlaylist,
  sqliteSetPlaylistTracks,
  sqliteSetSetting,
  sqliteToggleFavorite,
} from './sqliteBridge';
import { loadTasteProfile, TasteProfile } from './recEngine';
import { isPrivateSessionActive } from './privateSession';

export const DEFAULT_CLOUD_SYNC_BASE_URL = 'https://melo-jam.melo-ved.workers.dev';
export const AUTO_PULL_COOLDOWN_MS = 60_000;
export const AUTO_PUSH_COOLDOWN_MS = 30_000;
export const MANUAL_SYNC_COOLDOWN_MS = 15_000;
const CLOUD_FETCH_TIMEOUT_MS = 12_000;
const ACTIVE_COLLAB_IDS_KEY = 'melo_active_collab_ids_v1';

const SECURE_TOKENS_SETTING_KEY = 'melo_cloud_auth_sealed_v1';
const SECURE_DEVICE_KEY_STORAGE = 'melo_cloud_device_seal_key_v1';
const SYNC_META_STORAGE_KEY = 'melo_cloud_sync_meta_v1';

export const SYNC_BUCKET_KEYS = [
  'favorites',
  'playlists',
  'artists',
  'pinned_styles',
  'settings',
  'taste_profile',
] as const;

export type SyncBucketKey = (typeof SYNC_BUCKET_KEYS)[number];

export interface SyncQuotaStatus {
  utcDate: string;
  manualUsed: number;
  manualLimit: number;
  manualRemaining: number;
  autoUsed: number;
  autoLimit: number;
  autoRemaining: number;
  resetAtMs: number;
}

export interface CloudBucketItem {
  data: unknown;
  updatedAtMs: number;
  deleted?: boolean;
}

export type CloudBucketMap = Record<string, CloudBucketItem>;

export type CloudBucketsPayload = Partial<Record<SyncBucketKey, CloudBucketMap>>;

export interface StoredAuthSession {
  accessToken: string;
  refreshToken: string;
  email: string;
  userId: string;
}

export interface LocalSyncMeta {
  syncVersion: number;
  syncDirty: boolean;
  autoSyncEnabled: boolean;
  lastSyncedAtMs: number | null;
  lastAutoPullAtMs: number;
  lastAutoPushAtMs: number;
  lastManualSyncAtMs: number;
  quota?: SyncQuotaStatus | null;
  itemTimestamps: Record<SyncBucketKey, Record<string, number>>;
  tombstones: Record<SyncBucketKey, Record<string, number>>;
  playlistTrackTimestamps: Record<string, Record<string, number>>;
  playlistRemovedTracks: Record<string, Record<string, number>>;
}

function createEmptyBucketRecords(): Record<SyncBucketKey, Record<string, number>> {
  return {
    favorites: {},
    playlists: {},
    artists: {},
    pinned_styles: {},
    settings: {},
    taste_profile: {},
  };
}

export function createDefaultSyncMeta(): LocalSyncMeta {
  return {
    syncVersion: 0,
    syncDirty: false,
    autoSyncEnabled: true,
    lastSyncedAtMs: null,
    lastAutoPullAtMs: 0,
    lastAutoPushAtMs: 0,
    lastManualSyncAtMs: 0,
    quota: null,
    itemTimestamps: createEmptyBucketRecords(),
    tombstones: createEmptyBucketRecords(),
    playlistTrackTimestamps: {},
    playlistRemovedTracks: {},
  };
}

export function normalizeCloudSyncHttpUrl(rawUrl?: string | null): string {
  const clean = (rawUrl || DEFAULT_CLOUD_SYNC_BASE_URL).trim().replace(/\/+$/, '');
  if (!clean) return DEFAULT_CLOUD_SYNC_BASE_URL;
  if (clean.startsWith('wss://')) return `https://${clean.slice(6)}`;
  if (clean.startsWith('ws://')) return `http://${clean.slice(5)}`;
  if (clean.startsWith('https://') || clean.startsWith('http://')) return clean;
  return `https://${clean}`;
}

export function getCloudSyncBaseUrl(): string {
  const raw = useUIStore.getState()?.jamServerUrl;
  return normalizeCloudSyncHttpUrl(raw);
}

export function canonicalSourcePrefix(rawSource?: string | null): string {
  const clean = String(rawSource || 'youtube').trim().toLowerCase();
  if (!clean || clean === 'local' || clean === 'youtube') return 'yt';
  if (clean === 'jiosaavn') return 'js';
  if (clean === 'soundcloud') return 'sc';
  if (clean === 'bandcamp') return 'bc';
  if (clean === 'lossless') return 'lossless';
  return clean;
}

export function canonicalTrackKey(
  rawIdOrTrack: string | { id?: string; providerTrackId?: string; sourceId?: string; videoId?: string; provider?: string; source?: string },
  sourceHint?: string | null
): string {
  const rawId =
    typeof rawIdOrTrack === 'string'
      ? rawIdOrTrack.trim()
      : String(
          rawIdOrTrack.providerTrackId ||
            rawIdOrTrack.sourceId ||
            rawIdOrTrack.videoId ||
            rawIdOrTrack.id ||
            ''
        ).trim();
  if (!rawId) return '';
  const detectedSource =
    typeof rawIdOrTrack === 'string'
      ? sourceHint
      : rawIdOrTrack.source || rawIdOrTrack.provider || sourceHint;
  const colonIdx = rawId.indexOf(':');
  const bareId = colonIdx >= 0 ? rawId.slice(colonIdx + 1).trim() : rawId;
  const existingPrefix = colonIdx > 0 ? rawId.slice(0, colonIdx).trim().toLowerCase() : '';
  const prefix = existingPrefix || canonicalSourcePrefix(detectedSource);
  return bareId ? `${prefix}:${bareId}` : '';
}

export function stripTrackPrefix(rawId: string): string {
  const clean = rawId.trim();
  const idx = clean.indexOf(':');
  return idx >= 0 ? clean.slice(idx + 1).trim() : clean;
}

export function canonicalArtistKey(rawName: string): string {
  return String(rawName || '')
    .trim()
    .toLowerCase()
    .replace(/\s+/g, ' ')
    .replace(/^the\s+/, '')
    .trim();
}

export function readSyncMeta(): LocalSyncMeta {
  if (typeof window === 'undefined' || !window.localStorage) {
    return createDefaultSyncMeta();
  }
  try {
    const raw = window.localStorage.getItem(SYNC_META_STORAGE_KEY);
    if (!raw) return createDefaultSyncMeta();
    const parsed = JSON.parse(raw) as Partial<LocalSyncMeta>;
    const base = createDefaultSyncMeta();
    return {
      syncVersion: Number(parsed.syncVersion) || 0,
      syncDirty: Boolean(parsed.syncDirty),
      autoSyncEnabled: parsed.autoSyncEnabled !== false,
      lastSyncedAtMs: typeof parsed.lastSyncedAtMs === 'number' ? parsed.lastSyncedAtMs : null,
      lastAutoPullAtMs: Number(parsed.lastAutoPullAtMs) || 0,
      lastAutoPushAtMs: Number(parsed.lastAutoPushAtMs) || 0,
      lastManualSyncAtMs: Number(parsed.lastManualSyncAtMs) || 0,
      quota: parsed.quota && typeof parsed.quota === 'object' ? parsed.quota : null,
      itemTimestamps: { ...base.itemTimestamps, ...(parsed.itemTimestamps || {}) },
      tombstones: { ...base.tombstones, ...(parsed.tombstones || {}) },
      playlistTrackTimestamps: { ...(parsed.playlistTrackTimestamps || {}) },
      playlistRemovedTracks: { ...(parsed.playlistRemovedTracks || {}) },
    };
  } catch {
    return createDefaultSyncMeta();
  }
}

export function writeSyncMeta(meta: LocalSyncMeta): void {
  if (typeof window === 'undefined' || !window.localStorage) return;
  try {
    window.localStorage.setItem(SYNC_META_STORAGE_KEY, JSON.stringify(meta));
  } catch {}
}

let _applyingRemoteDepth = 0;
let _inFlightSyncPromise: Promise<
  CloudApiResult<{ syncVersion: number; merged: boolean; quota?: SyncQuotaStatus }>
> | null = null;

function readActiveCollabMap(): Record<string, 'active' | 'ended'> {
  if (typeof window === 'undefined' || !window.localStorage) return {};
  try {
    const raw = window.localStorage.getItem(ACTIVE_COLLAB_IDS_KEY);
    const parsed = raw ? JSON.parse(raw) : {};
    return parsed && typeof parsed === 'object' ? parsed : {};
  } catch {
    return {};
  }
}

export function isActiveCollabPlaylist(playlistId: string): boolean {
  return readActiveCollabMap()[playlistId] === 'active';
}

export function recordActiveCollabPlaylist(playlistId: string): void {
  if (!playlistId || typeof window === 'undefined' || !window.localStorage) return;
  try {
    const map = readActiveCollabMap();
    map[playlistId] = 'active';
    window.localStorage.setItem(ACTIVE_COLLAB_IDS_KEY, JSON.stringify(map));
  } catch {}
}

export function markLocalCollabEnded(playlistId: string): void {
  if (!playlistId || typeof window === 'undefined' || !window.localStorage) return;
  try {
    const map = readActiveCollabMap();
    map[playlistId] = 'ended';
    window.localStorage.setItem(ACTIVE_COLLAB_IDS_KEY, JSON.stringify(map));
  } catch {}
}

export function isApplyingCloudSync(): boolean {
  return _applyingRemoteDepth > 0;
}

export function markCloudSyncItemDirty(
  bucket: SyncBucketKey,
  itemId: string,
  deleted = false,
  timestampMs = Date.now()
): LocalSyncMeta {
  const rawCleanId = String(itemId || '').trim();
  const cleanId =
    bucket === 'favorites'
      ? canonicalTrackKey(rawCleanId) || rawCleanId
      : bucket === 'artists'
      ? canonicalArtistKey(rawCleanId) || rawCleanId
      : rawCleanId;
  const meta = readSyncMeta();
  if (!cleanId || _applyingRemoteDepth > 0) return meta;

  meta.syncDirty = true;
  if (!meta.itemTimestamps[bucket]) meta.itemTimestamps[bucket] = {};
  if (!meta.tombstones[bucket]) meta.tombstones[bucket] = {};
  meta.itemTimestamps[bucket][cleanId] = timestampMs;
  if (rawCleanId !== cleanId) {
    meta.itemTimestamps[bucket][rawCleanId] = timestampMs;
  }
  if (deleted) {
    meta.tombstones[bucket][cleanId] = timestampMs;
    if (bucket === 'favorites') {
      const bare = stripTrackPrefix(cleanId);
      if (bare && bare !== cleanId) {
        meta.tombstones.favorites[bare] = timestampMs;
      }
    }
  } else {
    delete meta.tombstones[bucket][cleanId];
    if (bucket === 'favorites') {
      delete meta.tombstones.favorites[stripTrackPrefix(cleanId)];
    }
  }
  writeSyncMeta(meta);
  if (typeof window !== 'undefined' && typeof window.dispatchEvent === 'function') {
    window.dispatchEvent(new CustomEvent('melo_cloud_sync_meta_changed', { detail: meta }));
  }
  return meta;
}

let _listenersAttached = false;
function attachSyncMutationListeners(): void {
  if (_listenersAttached || typeof window === 'undefined' || typeof window.addEventListener !== 'function') {
    return;
  }
  _listenersAttached = true;

  window.addEventListener('melo_followed_artist_mutated', (ev: any) => {
    if (_applyingRemoteDepth > 0) return;
    const detail = ev?.detail;
    const key = canonicalArtistKey(detail?.artistName || detail?.artistId || '');
    if (!key) return;
    markCloudSyncItemDirty('artists', key, !detail?.followed, detail?.timestampMs || Date.now());
  });

  window.addEventListener('melo_playlist_track_mutation', (ev: any) => {
    if (_applyingRemoteDepth > 0) return;
    const detail = ev?.detail;
    const pid = String(detail?.playlistId || '').trim();
    if (!pid) return;
    const ts = Number(detail?.timestampMs) || Date.now();
    const key = detail?.track
      ? canonicalTrackKey(detail.track)
      : canonicalTrackKey(String(detail?.trackId || ''));
    if (!key) return;
    const meta = readSyncMeta();
    meta.playlistTrackTimestamps[pid] = meta.playlistTrackTimestamps[pid] || {};
    meta.playlistRemovedTracks[pid] = meta.playlistRemovedTracks[pid] || {};
    if (detail?.deleted) {
      meta.playlistRemovedTracks[pid][key] = ts;
      meta.playlistRemovedTracks[pid][stripTrackPrefix(key)] = ts;
    } else {
      meta.playlistTrackTimestamps[pid][key] = ts;
      delete meta.playlistRemovedTracks[pid][key];
      delete meta.playlistRemovedTracks[pid][stripTrackPrefix(key)];
    }
    writeSyncMeta(meta);
  });
}
attachSyncMutationListeners();

// ── Encrypted OS-backed / WebCrypto Secret Session Storage ───────────────────

async function getOrCreateSealKey(): Promise<CryptoKey | null> {
  if (typeof crypto === 'undefined' || !crypto.subtle) return null;
  if (typeof window === 'undefined' || !window.localStorage) return null;
  try {
    let rawB64 = window.localStorage.getItem(SECURE_DEVICE_KEY_STORAGE);
    if (!rawB64) {
      const bytes = new Uint8Array(32);
      crypto.getRandomValues(bytes);
      rawB64 = btoa(String.fromCharCode(...bytes));
      window.localStorage.setItem(SECURE_DEVICE_KEY_STORAGE, rawB64);
    }
    const raw = Uint8Array.from(atob(rawB64), (c) => c.charCodeAt(0));
    return await crypto.subtle.importKey('raw', raw, { name: 'AES-GCM' }, false, [
      'encrypt',
      'decrypt',
    ]);
  } catch {
    return null;
  }
}

async function sealJson(payload: StoredAuthSession): Promise<string> {
  const json = JSON.stringify(payload);
  const key = await getOrCreateSealKey();
  if (key) {
    try {
      const iv = crypto.getRandomValues(new Uint8Array(12));
      const encoded = new TextEncoder().encode(json);
      const cipher = await crypto.subtle.encrypt({ name: 'AES-GCM', iv }, key, encoded);
      return JSON.stringify({
        v: 1,
        iv: btoa(String.fromCharCode(...iv)),
        ct: btoa(String.fromCharCode(...new Uint8Array(cipher))),
      });
    } catch {}
  }
  return `plain:${json}`;
}

async function unsealJson(raw: string | null): Promise<StoredAuthSession | null> {
  if (!raw || typeof raw !== 'string') return null;
  if (raw.startsWith('plain:')) {
    try {
      return JSON.parse(raw.slice(6)) as StoredAuthSession;
    } catch {
      return null;
    }
  }
  try {
    const parsed = JSON.parse(raw);
    if (parsed?.v === 1 && parsed.iv && parsed.ct) {
      const key = await getOrCreateSealKey();
      if (!key) return null;
      const iv = Uint8Array.from(atob(parsed.iv), (c) => c.charCodeAt(0));
      const ct = Uint8Array.from(atob(parsed.ct), (c) => c.charCodeAt(0));
      const plainBuf = await crypto.subtle.decrypt({ name: 'AES-GCM', iv }, key, ct);
      return JSON.parse(new TextDecoder().decode(plainBuf)) as StoredAuthSession;
    }
    if (parsed?.accessToken && parsed?.email) {
      return parsed as StoredAuthSession;
    }
  } catch {}
  return null;
}

export async function saveSecureAuthSession(session: StoredAuthSession): Promise<void> {
  const sealed = await sealJson(session);
  if (isTauriEnvironment()) {
    await sqliteSetSetting(SECURE_TOKENS_SETTING_KEY, sealed).catch(() => {});
  }
  if (typeof window !== 'undefined' && window.localStorage) {
    try {
      window.localStorage.setItem(SECURE_TOKENS_SETTING_KEY, sealed);
    } catch {}
  }
}

export async function loadSecureAuthSession(): Promise<StoredAuthSession | null> {
  let raw: string | null = null;
  if (isTauriEnvironment()) {
    raw = await sqliteGetSetting(SECURE_TOKENS_SETTING_KEY).catch(() => null);
  }
  if (!raw && typeof window !== 'undefined' && window.localStorage) {
    try {
      raw = window.localStorage.getItem(SECURE_TOKENS_SETTING_KEY);
    } catch {}
  }
  return unsealJson(raw);
}

export async function clearSecureAuthSession(): Promise<void> {
  if (isTauriEnvironment()) {
    await sqliteSetSetting(SECURE_TOKENS_SETTING_KEY, '').catch(() => {});
  }
  if (typeof window !== 'undefined' && window.localStorage) {
    try {
      window.localStorage.removeItem(SECURE_TOKENS_SETTING_KEY);
    } catch {}
  }
}

// ── Packed-Bucket LWW Merge & Local Export/Import ────────────────────────────

function normalizeBucketKeysForMerge(
  map: CloudBucketMap,
  bucketKey?: SyncBucketKey
): CloudBucketMap {
  if (bucketKey !== 'favorites' && bucketKey !== 'artists') {
    return map;
  }
  const out: CloudBucketMap = {};
  for (const [rawKey, item] of Object.entries(map)) {
    if (!rawKey || !item || typeof item !== 'object') continue;
    const dataObj = item.data && typeof item.data === 'object' ? (item.data as any) : null;
    const normKey =
      bucketKey === 'favorites'
        ? canonicalTrackKey(rawKey, dataObj?.source || dataObj?.provider || 'youtube') || rawKey
        : canonicalArtistKey(dataObj?.name || rawKey) || rawKey;
    const prev = out[normKey];
    const tNew = Number(item.updatedAtMs) || 0;
    const dNew = Boolean(item.deleted);
    if (!prev || tNew > (Number(prev.updatedAtMs) || 0) || (tNew === prev.updatedAtMs && dNew && !prev.deleted)) {
      out[normKey] = item;
    }
  }
  return out;
}

function mergePlaylistDataClient(
  prevDataRaw: unknown,
  prevUpdatedAt: number,
  incDataRaw: unknown,
  incUpdatedAt: number
): Record<string, any> {
  const prev = prevDataRaw && typeof prevDataRaw === 'object' ? (prevDataRaw as any) : {};
  const inc = incDataRaw && typeof incDataRaw === 'object' ? (incDataRaw as any) : {};
  const pickLatest = incUpdatedAt >= prevUpdatedAt ? inc : prev;
  const pickFallback = incUpdatedAt >= prevUpdatedAt ? prev : inc;

  const tombstones: Record<string, number> = {};
  for (const sourceMap of [prev.removedTrackTombstones, inc.removedTrackTombstones]) {
    if (sourceMap && typeof sourceMap === 'object' && !Array.isArray(sourceMap)) {
      for (const [k, ts] of Object.entries(sourceMap)) {
        const key = canonicalTrackKey(k) || k.trim();
        const num = Number(ts) || 0;
        if (key && num > (tombstones[key] || 0)) {
          tombstones[key] = num;
        }
      }
    }
  }

  const byKey = new Map<string, { obj: Record<string, any>; addedAtMs: number }>();
  const orderedKeys: string[] = [];

  for (const list of [prev.tracks, inc.tracks]) {
    if (!Array.isArray(list)) continue;
    for (const item of list) {
      if (!item || typeof item !== 'object') continue;
      const key = canonicalTrackKey(item);
      if (!key) continue;
      const addedAtMs = Number(item.addedAtMs) || 1;
      const existing = byKey.get(key);
      if (!existing) {
        orderedKeys.push(key);
        byKey.set(key, { obj: { ...item, id: key }, addedAtMs });
      } else if (addedAtMs >= existing.addedAtMs) {
        byKey.set(key, { obj: { ...existing.obj, ...item, id: key }, addedAtMs });
      }
    }
  }

  const tracks: Record<string, any>[] = [];
  for (const key of orderedKeys) {
    const entry = byKey.get(key);
    if (!entry) continue;
    if ((tombstones[key] || 0) > entry.addedAtMs) continue;
    tracks.push(entry.obj);
  }

  const mergedUpdatedAt = Math.max(prevUpdatedAt, incUpdatedAt);
  return {
    id: String(pickLatest.id || pickFallback.id || ''),
    name: String(pickLatest.name || pickFallback.name || 'Playlist'),
    description: pickLatest.description ?? pickFallback.description ?? null,
    artworkUrl: pickLatest.artworkUrl ?? pickFallback.artworkUrl ?? null,
    createdAtMs:
      Math.min(Number(prev.createdAtMs) || mergedUpdatedAt, Number(inc.createdAtMs) || mergedUpdatedAt) ||
      mergedUpdatedAt,
    updatedAtMs: mergedUpdatedAt,
    removedTrackTombstones: tombstones,
    tracks,
  };
}

export function mergeCloudBucketMaps(
  localMapRaw: CloudBucketMap,
  remoteMapRaw: CloudBucketMap,
  bucketKey?: SyncBucketKey
): CloudBucketMap {
  const localMap = normalizeBucketKeysForMerge(localMapRaw, bucketKey);
  const remoteMap = normalizeBucketKeysForMerge(remoteMapRaw, bucketKey);
  const merged: CloudBucketMap = { ...localMap };

  for (const [key, remoteItem] of Object.entries(remoteMap)) {
    if (!key || !remoteItem || typeof remoteItem !== 'object') continue;
    const rTime = Number(remoteItem.updatedAtMs) || 0;
    const rDeleted = Boolean(remoteItem.deleted);
    const localItem = merged[key];
    if (!localItem) {
      merged[key] = {
        data: rDeleted ? null : remoteItem.data ?? null,
        updatedAtMs: rTime,
        deleted: rDeleted,
      };
      continue;
    }
    const lTime = Number(localItem.updatedAtMs) || 0;
    const lDeleted = Boolean(localItem.deleted);
    if (bucketKey === 'playlists' && !lDeleted && !rDeleted) {
      merged[key] = {
        data: mergePlaylistDataClient(localItem.data, lTime, remoteItem.data, rTime),
        updatedAtMs: Math.max(lTime, rTime),
        deleted: false,
      };
      continue;
    }
    if (rTime > lTime || (rTime === lTime && rDeleted && !lDeleted)) {
      merged[key] = {
        data: rDeleted ? null : remoteItem.data ?? null,
        updatedAtMs: rTime,
        deleted: rDeleted,
      };
    }
  }

  if (bucketKey === 'playlists') {
    const byNormName = new Map<string, string>();
    for (const pid of Object.keys(merged)) {
      const env = merged[pid];
      if (!env || env.deleted || !env.data || typeof env.data !== 'object') continue;
      const pObj = env.data as any;
      const normName = String(pObj.name || '').trim().toLowerCase();
      if (!normName) continue;
      const primaryPid = byNormName.get(normName);
      if (!primaryPid || primaryPid === pid) {
        byNormName.set(normName, pid);
        continue;
      }
      const primaryEnv = merged[primaryPid];
      if (!primaryEnv || primaryEnv.deleted) {
        byNormName.set(normName, pid);
        continue;
      }
      const primaryCreated = Number((primaryEnv.data as any)?.createdAtMs) || primaryEnv.updatedAtMs || 0;
      const curCreated = Number(pObj.createdAtMs) || env.updatedAtMs || 0;
      const keepId =
        curCreated > 0 && (primaryCreated === 0 || curCreated < primaryCreated) ? pid : primaryPid;
      const dropId = keepId === pid ? primaryPid : pid;
      const keepEnv = merged[keepId]!;
      const dropEnv = merged[dropId]!;
      const mergedData = mergePlaylistDataClient(
        keepEnv.data,
        Number(keepEnv.updatedAtMs) || 0,
        dropEnv.data,
        Number(dropEnv.updatedAtMs) || 0
      );
      mergedData.id = keepId;
      merged[keepId] = {
        data: mergedData,
        updatedAtMs: Math.max(Number(keepEnv.updatedAtMs) || 0, Number(dropEnv.updatedAtMs) || 0, Date.now()),
        deleted: false,
      };
      merged[dropId] = {
        data: null,
        updatedAtMs: Math.max(Number(dropEnv.updatedAtMs) || 0, Date.now()),
        deleted: true,
      };
      byNormName.set(normName, keepId);
    }
  }

  return merged;
}

export async function exportLocalSyncBuckets(
  meta: LocalSyncMeta = readSyncMeta()
): Promise<CloudBucketsPayload> {
  const favorites = await sqliteGetFavorites().catch(() => []);
  const playlists = await sqliteGetPlaylists().catch(() => []);
  const taste = loadTasteProfile();
  const ui = useUIStore.getState();
  const jam = useListenTogetherStore.getState();

  const favMap: CloudBucketMap = {};
  for (const track of favorites) {
    const rawId = getTrackId(track);
    if (!rawId) continue;
    const key = canonicalTrackKey(track) || rawId;
    const bareId = stripTrackPrefix(rawId);
    const ts =
      meta.itemTimestamps.favorites[key] ||
      meta.itemTimestamps.favorites[rawId] ||
      meta.itemTimestamps.favorites[bareId] ||
      Date.now();
    favMap[key] = {
      data: {
        id: key,
        title: track.title,
        artist: track.artist,
        album: track.album || null,
        albumId: track.albumId || null,
        artworkUrl: getTrackArt(track) || null,
        durationMs: Math.round((Number(track.duration) || 0) * 1000),
        source: track.provider || 'youtube',
        sourceId: bareId,
      },
      updatedAtMs: ts,
      deleted: false,
    };
  }
  for (const [id, deletedAt] of Object.entries(meta.tombstones.favorites || {})) {
    const key = canonicalTrackKey(id) || id;
    if (!favMap[key] || deletedAt > favMap[key].updatedAtMs) {
      favMap[key] = { data: null, updatedAtMs: deletedAt, deleted: true };
    }
  }

  const activeCollabs = readActiveCollabMap();
  const plMap: CloudBucketMap = {};
  for (const pl of playlists) {
    const pid = pl.id || pl._id;
    if (!pid) continue;
    const isCollabActive = activeCollabs[pid] === 'active';
    const isCollabEnded = activeCollabs[pid] === 'ended';
    const plUpdated = Number(pl.updated_at) || meta.itemTimestamps.playlists[pid] || Date.now();
    const trackTsMap = meta.playlistTrackTimestamps?.[pid] || {};
    const removedMap = meta.playlistRemovedTracks?.[pid] || {};
    plMap[pid] = {
      data: {
        id: pid,
        name: pl.name,
        description: pl.description || null,
        artworkUrl: pl.coverImage || pl.cover_image || null,
        createdAtMs: Number(pl.created_at) || plUpdated,
        updatedAtMs: plUpdated,
        collabMetadataOnly: isCollabActive ? true : undefined,
        collabStatus: isCollabActive ? 'active' : isCollabEnded ? 'ended' : undefined,
        removedTrackTombstones: isCollabActive ? {} : removedMap,
        tracks: isCollabActive
          ? []
          : (pl.tracks || []).map((t) => {
              const tKey = canonicalTrackKey(t) || getTrackId(t);
              const bareId = stripTrackPrefix(getTrackId(t));
              return {
                id: tKey,
                title: t.title,
                artist: t.artist,
                album: t.album || null,
                artworkUrl: getTrackArt(t) || null,
                durationMs: Math.round((Number(t.duration) || 0) * 1000),
                source: t.provider || 'youtube',
                sourceId: bareId,
                addedAtMs: trackTsMap[tKey] || plUpdated,
              };
            }),
      },
      updatedAtMs: plUpdated,
      deleted: false,
    };
  }
  for (const [pid, deletedAt] of Object.entries(meta.tombstones.playlists || {})) {
    if (!plMap[pid] || deletedAt > plMap[pid].updatedAtMs) {
      plMap[pid] = { data: null, updatedAtMs: deletedAt, deleted: true };
    }
  }

  const artistMap: CloudBucketMap = {};
  for (const artist of ui.followedArtists || []) {
    const aKey = canonicalArtistKey(artist.name || artist.id);
    if (!aKey) continue;
    const addedAtMs =
      Number(artist.addedAt) || meta.itemTimestamps.artists?.[aKey] || Date.now();
    artistMap[aKey] = {
      data: {
        id: artist.id || aKey,
        name: artist.name,
        thumbnail: artist.thumbnail || null,
        artworkUrl: artist.thumbnail || null,
        addedAtMs,
      },
      updatedAtMs: Math.max(addedAtMs, meta.itemTimestamps.artists?.[aKey] || 0),
      deleted: false,
    };
  }
  for (const [aKey, deletedAt] of Object.entries(meta.tombstones.artists || {})) {
    if (!artistMap[aKey] || deletedAt > artistMap[aKey].updatedAtMs) {
      artistMap[aKey] = { data: null, updatedAtMs: deletedAt, deleted: true };
    }
  }

  const pinnedRaw =
    typeof window !== 'undefined' && window.localStorage
      ? window.localStorage.getItem('melo-lyrics-style-settings') ||
        window.localStorage.getItem('melo-lyrics-style-storage')
      : null;
  const pinnedMap: CloudBucketMap = {};
  if (pinnedRaw) {
    try {
      const parsedState = JSON.parse(pinnedRaw)?.state;
      const source = parsedState?.pinnedTrackStyles || parsedState?.songOverrides || {};
      for (const [trackId, styleId] of Object.entries(source)) {
        if (typeof styleId === 'string') {
          pinnedMap[trackId] = {
            data: styleId,
            updatedAtMs: meta.itemTimestamps.pinned_styles[trackId] || Date.now(),
            deleted: false,
          };
        }
      }
    } catch {}
  }
  for (const [trackId, deletedAt] of Object.entries(meta.tombstones.pinned_styles || {})) {
    if (!pinnedMap[trackId] || deletedAt > pinnedMap[trackId].updatedAtMs) {
      pinnedMap[trackId] = { data: null, updatedAtMs: deletedAt, deleted: true };
    }
  }

  const settingsMap: CloudBucketMap = {
    themePalette: {
      data: ui.themePalette,
      updatedAtMs: meta.itemTimestamps.settings.themePalette || 1,
      deleted: false,
    },
    backgroundStyle: {
      data: ui.backgroundStyle,
      updatedAtMs: meta.itemTimestamps.settings.backgroundStyle || 1,
      deleted: false,
    },
    wavelengthName: {
      data: jam.userName || 'Listener',
      updatedAtMs: meta.itemTimestamps.settings.wavelengthName || 1,
      deleted: false,
    },
    externalLosslessUrl: {
      data: ui.externalLosslessUrl || '',
      updatedAtMs: meta.itemTimestamps.settings.externalLosslessUrl || 1,
      deleted: false,
    },
  };

  const tasteMap: CloudBucketMap = {
    profile: {
      data: {
        seedArtists: taste.onboardingArtists || [],
        genres: taste.preferredGenres || [],
        languages: taste.preferredLanguages || [],
        artists: taste.artists || {},
        onboardingCompletedAt: taste.onboardingCompletedAt || null,
      },
      updatedAtMs:
        meta.itemTimestamps.taste_profile.profile || taste.onboardingCompletedAt || 1,
      deleted: false,
    },
  };

  return {
    favorites: favMap,
    playlists: plMap,
    artists: artistMap,
    pinned_styles: pinnedMap,
    settings: settingsMap,
    taste_profile: tasteMap,
  };
}

function envelopeToTrack(raw: any, fallbackId: string): Track | null {
  if (!raw || typeof raw !== 'object') return null;
  const source = String(raw.source || raw.provider || 'youtube').trim() || 'youtube';
  const rawSourceId = String(raw.sourceId || raw.videoId || raw.id || fallbackId).trim();
  const bareId = stripTrackPrefix(rawSourceId);
  const title = String(raw.title || '').trim();
  if (!bareId || !title) return null;
  const durMs = Number(raw.durationMs);
  const durSec = Number(raw.duration);
  return {
    id: bareId,
    providerTrackId: bareId,
    provider: source as any,
    title,
    artist: String(raw.artist || '').trim() || 'Unknown Artist',
    album: typeof raw.album === 'string' ? raw.album : '',
    albumId: typeof raw.albumId === 'string' ? raw.albumId : '',
    albumArt: String(raw.artworkUrl || raw.albumArt || ''),
    duration: Number.isFinite(durSec) && durSec > 0 ? durSec : Math.round((durMs || 0) / 1000),
    isStreamable: true,
  };
}

export async function applyMergedBucketsLocally(
  buckets: CloudBucketsPayload,
  syncVersion: number,
  meta: LocalSyncMeta = readSyncMeta()
): Promise<LocalSyncMeta> {
  _applyingRemoteDepth += 1;
  try {
    // 1. Apply Favorites (canonicalized keys + union + tombstones)
    if (buckets.favorites) {
      const normalizedFavBucket = normalizeBucketKeysForMerge(buckets.favorites, 'favorites');
      const currentFavs = await sqliteGetFavorites().catch(() => []);
      const currentByCanonKey = new Map<string, Track>();
      for (const f of currentFavs) {
        const canon = canonicalTrackKey(f);
        if (canon) currentByCanonKey.set(canon, f);
      }

      for (const [canonKey, env] of Object.entries(normalizedFavBucket)) {
        if (!env) continue;
        meta.itemTimestamps.favorites[canonKey] = Math.max(
          meta.itemTimestamps.favorites[canonKey] || 0,
          env.updatedAtMs || 0
        );
        if (env.deleted) {
          meta.tombstones.favorites[canonKey] = env.updatedAtMs;
          const existing = currentByCanonKey.get(canonKey);
          if (existing) {
            await sqliteToggleFavorite(existing).catch(() => {});
          }
        } else {
          delete meta.tombstones.favorites[canonKey];
          delete meta.tombstones.favorites[stripTrackPrefix(canonKey)];
          if (!currentByCanonKey.has(canonKey)) {
            const track = envelopeToTrack(env.data, canonKey);
            if (track) {
              await sqliteToggleFavorite(track).catch(() => {});
            }
          }
        }
      }
    }

    // 2. Apply Playlists (tracks + tombstones + empty playlist sync + name dedup)
    if (buckets.playlists) {
      const localPlaylists = await sqliteGetPlaylists().catch(() => []);
      const byId = new Map<string, (typeof localPlaylists)[number]>();
      for (const p of localPlaylists) {
        byId.set(p.id || p._id || '', p);
      }
      for (const [pid, env] of Object.entries(buckets.playlists)) {
        if (!env) continue;
        meta.itemTimestamps.playlists[pid] = Math.max(
          meta.itemTimestamps.playlists[pid] || 0,
          env.updatedAtMs || 0
        );
        if (env.deleted) {
          meta.tombstones.playlists[pid] = env.updatedAtMs;
          if (byId.has(pid)) {
            await sqliteDeletePlaylist(pid).catch(() => false);
          }
          continue;
        }
        delete meta.tombstones.playlists[pid];
        const pData = env.data as any;
        if (!pData || typeof pData !== 'object') continue;
        const existing = byId.get(pid);
        const localUpdated = Number(existing?.updated_at) || 0;
        const isMetadataOnly = Boolean(pData.collabMetadataOnly);
        const remoteEnded = pData.collabStatus === 'ended';
        if (remoteEnded && isActiveCollabPlaylist(pid)) {
          markLocalCollabEnded(pid);
          if (typeof window !== 'undefined' && typeof window.dispatchEvent === 'function') {
            window.dispatchEvent(
              new CustomEvent('melo_collab_ended_copy', { detail: { playlistId: pid, name: pData.name } })
            );
          }
        }
        if (!existing || (env.updatedAtMs || 0) >= localUpdated || Array.isArray(pData.tracks)) {
          await sqliteSavePlaylist({
            id: pid,
            name: String(pData.name || 'Playlist'),
            description: typeof pData.description === 'string' ? pData.description : undefined,
            coverImage: typeof pData.artworkUrl === 'string' ? pData.artworkUrl : undefined,
          }).catch(() => {});
          if (Array.isArray(pData.tracks) && !(isMetadataOnly && pData.tracks.length === 0 && existing)) {
            const tracks = pData.tracks
              .map((t: any, idx: number) => envelopeToTrack(t, `${pid}_${idx}`))
              .filter(Boolean) as Track[];
            await sqliteSetPlaylistTracks(pid, tracks).catch(() => {});

            meta.playlistTrackTimestamps[pid] = meta.playlistTrackTimestamps[pid] || {};
            for (const t of pData.tracks) {
              if (t && typeof t === 'object') {
                const key = canonicalTrackKey(t);
                if (key) {
                  meta.playlistTrackTimestamps[pid][key] = Number(t.addedAtMs) || env.updatedAtMs || Date.now();
                }
              }
            }
          }
          if (pData.removedTrackTombstones && typeof pData.removedTrackTombstones === 'object') {
            meta.playlistRemovedTracks[pid] = {
              ...(meta.playlistRemovedTracks[pid] || {}),
              ...pData.removedTrackTombstones,
            };
          }
        }
      }
    }

    // 3. Apply Followed Artists
    if (buckets.artists) {
      const normalizedArtists = normalizeBucketKeysForMerge(buckets.artists, 'artists');
      const currentArtists = [...(useUIStore.getState().followedArtists || [])];
      const byKey = new Map<string, SavedArtistItem>();
      for (const a of currentArtists) {
        const k = canonicalArtistKey(a.name || a.id);
        if (k) byKey.set(k, a);
      }
      for (const [aKey, env] of Object.entries(normalizedArtists)) {
        if (!env) continue;
        meta.itemTimestamps.artists[aKey] = Math.max(
          meta.itemTimestamps.artists[aKey] || 0,
          env.updatedAtMs || 0
        );
        if (env.deleted) {
          meta.tombstones.artists[aKey] = env.updatedAtMs;
          byKey.delete(aKey);
        } else {
          delete meta.tombstones.artists[aKey];
          const aData = env.data as any;
          if (aData && typeof aData === 'object' && typeof aData.name === 'string' && aData.name.trim()) {
            const existing = byKey.get(aKey);
            byKey.set(aKey, {
              id: String(aData.id || existing?.id || aKey),
              name: aData.name.trim(),
              thumbnail: String(aData.artworkUrl || aData.thumbnail || existing?.thumbnail || ''),
              addedAt: Number(aData.addedAtMs) || existing?.addedAt || env.updatedAtMs || Date.now(),
            });
          }
        }
      }
      const nextFollowed = Array.from(byKey.values()).sort((a, b) => (b.addedAt || 0) - (a.addedAt || 0));
      if (typeof window !== 'undefined' && window.localStorage) {
        try {
          window.localStorage.setItem('melo_followed_artists', JSON.stringify(nextFollowed));
        } catch {}
      }
      useUIStore.setState({ followedArtists: nextFollowed });
    }

    // 4. Apply Taste Profile
    if (buckets.taste_profile?.profile && !buckets.taste_profile.profile.deleted) {
      const remoteTaste = buckets.taste_profile.profile.data as any;
      const remoteUpdated = buckets.taste_profile.profile.updatedAtMs || 0;
      const localTaste: TasteProfile = loadTasteProfile();
      const localUpdated =
        meta.itemTimestamps.taste_profile.profile || localTaste.onboardingCompletedAt || 0;
      if (remoteTaste && remoteUpdated >= localUpdated) {
        const merged: TasteProfile = {
          ...localTaste,
          onboardingArtists: Array.isArray(remoteTaste.seedArtists)
            ? remoteTaste.seedArtists
            : localTaste.onboardingArtists,
          preferredGenres: Array.isArray(remoteTaste.genres)
            ? remoteTaste.genres
            : localTaste.preferredGenres,
          preferredLanguages: Array.isArray(remoteTaste.languages)
            ? remoteTaste.languages
            : localTaste.preferredLanguages,
          onboardingCompletedAt:
            typeof remoteTaste.onboardingCompletedAt === 'number'
              ? remoteTaste.onboardingCompletedAt
              : localTaste.onboardingCompletedAt,
          artists:
            remoteTaste.artists && typeof remoteTaste.artists === 'object'
              ? { ...localTaste.artists, ...remoteTaste.artists }
              : localTaste.artists,
        };
        if (typeof window !== 'undefined' && window.localStorage) {
          try {
            window.localStorage.setItem('melo_taste_profile_v1', JSON.stringify(merged));
          } catch {}
        }
        meta.itemTimestamps.taste_profile.profile = remoteUpdated;
      }
    }

    // 5. Apply Pinned Lyric Styles & Settings
    if (buckets.pinned_styles && typeof window !== 'undefined' && window.localStorage) {
      try {
        const raw = window.localStorage.getItem('melo-lyrics-style-settings');
        const parsed = raw ? JSON.parse(raw) : { state: { pinnedTrackStyles: {} }, version: 0 };
        const overrides = { ...(parsed?.state?.pinnedTrackStyles || {}) };
        for (const [trackId, env] of Object.entries(buckets.pinned_styles)) {
          if (!env) continue;
          meta.itemTimestamps.pinned_styles[trackId] = Math.max(
            meta.itemTimestamps.pinned_styles[trackId] || 0,
            env.updatedAtMs || 0
          );
          if (env.deleted) {
            meta.tombstones.pinned_styles[trackId] = env.updatedAtMs;
            delete overrides[trackId];
          } else if (typeof env.data === 'string') {
            delete meta.tombstones.pinned_styles[trackId];
            overrides[trackId] = env.data;
          }
        }
        parsed.state = { ...(parsed.state || {}), pinnedTrackStyles: overrides };
        window.localStorage.setItem('melo-lyrics-style-settings', JSON.stringify(parsed));
        window.dispatchEvent(
          new CustomEvent('melo_cloud_pinned_styles_applied', { detail: overrides })
        );
      } catch {}
    }

    if (buckets.settings) {
      const uiStore = useUIStore.getState();
      const jamStore = useListenTogetherStore.getState();
      const themeEnv = buckets.settings.themePalette;
      if (themeEnv && !themeEnv.deleted && typeof themeEnv.data === 'string') {
        meta.itemTimestamps.settings.themePalette = Math.max(
          meta.itemTimestamps.settings.themePalette || 0,
          themeEnv.updatedAtMs || 0
        );
        uiStore.setThemePalette(themeEnv.data as any);
        if (isTauriEnvironment()) {
          await sqliteSetSetting('melo_theme_palette', themeEnv.data).catch(() => {});
        }
      }
      const bgEnv = buckets.settings.backgroundStyle;
      if (bgEnv && !bgEnv.deleted && typeof bgEnv.data === 'string') {
        meta.itemTimestamps.settings.backgroundStyle = Math.max(
          meta.itemTimestamps.settings.backgroundStyle || 0,
          bgEnv.updatedAtMs || 0
        );
        uiStore.setBackgroundStyle(bgEnv.data as any);
        if (isTauriEnvironment()) {
          await sqliteSetSetting('melo_bg_style', bgEnv.data).catch(() => {});
        }
      }
      const wNameEnv = buckets.settings.wavelengthName;
      if (wNameEnv && !wNameEnv.deleted && typeof wNameEnv.data === 'string' && wNameEnv.data.trim()) {
        meta.itemTimestamps.settings.wavelengthName = Math.max(
          meta.itemTimestamps.settings.wavelengthName || 0,
          wNameEnv.updatedAtMs || 0
        );
        jamStore.setUserName(wNameEnv.data.trim());
      }
      const losslessEnv = buckets.settings.externalLosslessUrl;
      if (losslessEnv && !losslessEnv.deleted && typeof losslessEnv.data === 'string') {
        meta.itemTimestamps.settings.externalLosslessUrl = Math.max(
          meta.itemTimestamps.settings.externalLosslessUrl || 0,
          losslessEnv.updatedAtMs || 0
        );
        uiStore.setExternalLosslessUrl(losslessEnv.data);
        if (isTauriEnvironment()) {
          await sqliteSetSetting('melo_external_lossless_url', losslessEnv.data).catch(() => {});
        }
      }
    }

    meta.syncVersion = Math.max(meta.syncVersion, syncVersion);
    meta.syncDirty = false;
    meta.lastSyncedAtMs = Date.now();
    writeSyncMeta(meta);
    if (typeof window !== 'undefined' && typeof window.dispatchEvent === 'function') {
      window.dispatchEvent(new CustomEvent('melo_cloud_sync_applied', { detail: { syncVersion } }));
      window.dispatchEvent(new CustomEvent('melo_playlists_updated'));
    }
    return meta;
  } finally {
    _applyingRemoteDepth = Math.max(0, _applyingRemoteDepth - 1);
  }
}

// ── Worker API Calls with Refresh + Quota + Rate Limiting ────────────────────

export interface CloudApiResult<T> {
  ok: boolean;
  status: number;
  data?: T;
  error?: string;
  retryAfterSec?: number;
  quota?: SyncQuotaStatus;
  reason?: string;
}

function parseQuotaFromHeader(res: Response): SyncQuotaStatus | undefined {
  try {
    const raw = res.headers?.get?.('X-Sync-Quota');
    if (!raw) return undefined;
    const parsed = JSON.parse(raw);
    return parsed && typeof parsed === 'object' ? (parsed as SyncQuotaStatus) : undefined;
  } catch {
    return undefined;
  }
}

async function rawJsonFetch<T>(
  path: string,
  options: {
    method?: 'GET' | 'POST';
    body?: unknown;
    accessToken?: string;
    keepalive?: boolean;
  } = {}
): Promise<CloudApiResult<T>> {
  const baseUrl = getCloudSyncBaseUrl();
  const headers: Record<string, string> = {
    'X-Device-Name': isTauriEnvironment() ? 'MELO Desktop' : 'MELO Web',
  };
  if (options.body !== undefined) {
    headers['Content-Type'] = 'application/json';
  }
  if (options.accessToken) {
    headers['Authorization'] = `Bearer ${options.accessToken}`;
  }

  const controller = typeof AbortController !== 'undefined' ? new AbortController() : null;
  const timeoutId = controller
    ? setTimeout(() => {
        try {
          controller.abort();
        } catch {}
      }, CLOUD_FETCH_TIMEOUT_MS)
    : null;

  try {
    const res = await fetch(`${baseUrl}${path}`, {
      method: options.method || 'GET',
      headers,
      body: options.body !== undefined ? JSON.stringify(options.body) : undefined,
      keepalive: Boolean(options.keepalive),
      signal: controller?.signal,
    });

    const headerQuota = parseQuotaFromHeader(res);
    if (res.status === 304) {
      return { ok: true, status: 304, quota: headerQuota };
    }

    const parsed = await res.json().catch(() => ({} as any));
    const quota =
      parsed?.quota && typeof parsed.quota === 'object'
        ? (parsed.quota as SyncQuotaStatus)
        : headerQuota;

    if (!res.ok) {
      return {
        ok: false,
        status: res.status,
        error: parsed?.error || 'Could not reach Cloud Sync right now.',
        retryAfterSec: typeof parsed?.retryAfterSec === 'number' ? parsed.retryAfterSec : undefined,
        reason: typeof parsed?.reason === 'string' ? parsed.reason : undefined,
        quota,
      };
    }
    return { ok: true, status: res.status, data: parsed as T, quota };
  } catch (err: any) {
    const isAbort = err?.name === 'AbortError';
    return {
      ok: false,
      status: 0,
      error: isAbort
        ? 'Cloud Sync timed out. Check your connection and try again.'
        : 'Unable to connect right now. Check your connection and try again.',
    };
  } finally {
    if (timeoutId) clearTimeout(timeoutId);
  }
}

export async function refreshCloudSession(): Promise<StoredAuthSession | null> {
  const existing = await loadSecureAuthSession();
  if (!existing?.refreshToken) return null;
  const res = await rawJsonFetch<{
    accessToken: string;
    refreshToken: string;
    user: { id: string; email: string };
  }>('/api/auth/refresh', {
    method: 'POST',
    body: { refreshToken: existing.refreshToken },
  });
  if (!res.ok || !res.data?.accessToken) {
    if (res.status === 401) {
      await clearSecureAuthSession();
    }
    return null;
  }
  const updated: StoredAuthSession = {
    accessToken: res.data.accessToken,
    refreshToken: res.data.refreshToken,
    email: res.data.user?.email || existing.email,
    userId: res.data.user?.id || existing.userId,
  };
  await saveSecureAuthSession(updated);
  return updated;
}

export async function authenticatedFetch<T>(
  path: string,
  options: { method?: 'GET' | 'POST'; body?: unknown; keepalive?: boolean } = {}
): Promise<CloudApiResult<T>> {
  const session = await loadSecureAuthSession();
  if (!session?.accessToken) {
    return { ok: false, status: 401, error: 'Please sign in first.' };
  }
  let res = await rawJsonFetch<T>(path, { ...options, accessToken: session.accessToken });
  if (res.status === 401) {
    const refreshed = await refreshCloudSession();
    if (refreshed) {
      res = await rawJsonFetch<T>(path, { ...options, accessToken: refreshed.accessToken });
    }
  }
  return res;
}

export async function fetchCloudSyncQuota(): Promise<SyncQuotaStatus | null> {
  const res = await authenticatedFetch<{ ok: boolean; quota: SyncQuotaStatus }>('/api/sync/quota');
  if (res.ok && res.data?.quota) {
    const meta = readSyncMeta();
    meta.quota = res.data.quota;
    writeSyncMeta(meta);
    return res.data.quota;
  }
  return null;
}

export async function performCloudSignup(email: string, password: string) {
  const res = await rawJsonFetch<{
    accessToken: string;
    refreshToken: string;
    recoveryKey: string;
    user: { id: string; email: string };
  }>('/api/auth/signup', { method: 'POST', body: { email, password } });
  if (res.ok && res.data) {
    await saveSecureAuthSession({
      accessToken: res.data.accessToken,
      refreshToken: res.data.refreshToken,
      email: res.data.user.email,
      userId: res.data.user.id,
    });
  }
  return res;
}

export async function performCloudLogin(email: string, password: string) {
  const res = await rawJsonFetch<{
    accessToken: string;
    refreshToken: string;
    user: { id: string; email: string };
  }>('/api/auth/login', { method: 'POST', body: { email, password } });
  if (res.ok && res.data) {
    await saveSecureAuthSession({
      accessToken: res.data.accessToken,
      refreshToken: res.data.refreshToken,
      email: res.data.user.email,
      userId: res.data.user.id,
    });
  }
  return res;
}

export async function performCloudLogout(): Promise<void> {
  const existing = await loadSecureAuthSession();
  if (existing?.refreshToken) {
    await rawJsonFetch('/api/auth/logout', {
      method: 'POST',
      body: { refreshToken: existing.refreshToken },
    });
  }
  await clearSecureAuthSession();
}

export async function performCloudChangePassword(params: {
  currentPassword?: string;
  confirmTrustedSession?: boolean;
  newPassword: string;
  rotateRecoveryKey?: boolean;
}) {
  const res = await authenticatedFetch<{
    ok: boolean;
    accessToken: string;
    refreshToken: string;
    recoveryKey?: string;
    user: { id: string; email: string };
  }>('/api/auth/change-password', { method: 'POST', body: params });
  if (res.ok && res.data?.accessToken) {
    await saveSecureAuthSession({
      accessToken: res.data.accessToken,
      refreshToken: res.data.refreshToken,
      email: res.data.user.email,
      userId: res.data.user.id,
    });
  }
  return res;
}

export function requestPasswordResetOtp(email: string) {
  return rawJsonFetch<{ ok: boolean; message: string }>('/api/auth/forgot/request-otp', {
    method: 'POST',
    body: { email },
  });
}

export async function verifyPasswordResetOtp(
  email: string,
  otp: string,
  newPassword: string
) {
  const res = await rawJsonFetch<{
    accessToken: string;
    refreshToken: string;
    user: { id: string; email: string };
  }>('/api/auth/forgot/verify-otp', {
    method: 'POST',
    body: { email, otp, newPassword },
  });
  if (res.ok && res.data) {
    await saveSecureAuthSession({
      accessToken: res.data.accessToken,
      refreshToken: res.data.refreshToken,
      email: res.data.user.email,
      userId: res.data.user.id,
    });
  }
  return res;
}

export async function resetPasswordWithRecoveryKey(
  email: string,
  recoveryKey: string,
  newPassword: string
) {
  const res = await rawJsonFetch<{
    accessToken: string;
    refreshToken: string;
    recoveryKey: string;
    user: { id: string; email: string };
  }>('/api/auth/forgot/recovery-key', {
    method: 'POST',
    body: { email, recoveryKey, newPassword },
  });
  if (res.ok && res.data) {
    await saveSecureAuthSession({
      accessToken: res.data.accessToken,
      refreshToken: res.data.refreshToken,
      email: res.data.user.email,
      userId: res.data.user.id,
    });
  }
  return res;
}

/**
 * Full Non-Destructive Bidirectional Union Sync with 15s client cooldown & UTC daily quota tracking.
 */
export async function syncLibraryNow(
  mode: 'manual' | 'first_signin' = 'manual',
  nowMs = Date.now()
): Promise<CloudApiResult<{ syncVersion: number; merged: boolean; quota?: SyncQuotaStatus }>> {
  if (_inFlightSyncPromise) {
    return _inFlightSyncPromise;
  }

  _inFlightSyncPromise = (async () => {
    const meta = readSyncMeta();
    if (
      mode === 'manual' &&
      meta.lastManualSyncAtMs > 0 &&
      nowMs - meta.lastManualSyncAtMs < MANUAL_SYNC_COOLDOWN_MS
    ) {
      const waitSec = Math.ceil(
        (MANUAL_SYNC_COOLDOWN_MS - (nowMs - meta.lastManualSyncAtMs)) / 1000
      );
      return {
        ok: false,
        status: 429,
        retryAfterSec: waitSec,
        quota: meta.quota || undefined,
        error: `Up to date · try again in ${waitSec}s`,
      };
    }

    // Always export local state + tombstones so both devices' pre-existing favorites, playlists & artists merge cleanly
    const localBuckets = await exportLocalSyncBuckets(meta);
    const trigger = mode === 'first_signin' ? 'auto_open' : 'manual';
    const pushRes = await authenticatedFetch<{
      syncVersion: number;
      mergedBuckets: CloudBucketsPayload;
      quota?: SyncQuotaStatus;
    }>('/api/sync', {
      method: 'POST',
      body: {
        baseVersion: meta.syncVersion,
        mode: mode === 'first_signin' ? 'auto' : 'manual',
        trigger,
        buckets: localBuckets,
      },
    });

    if (pushRes.quota) {
      meta.quota = pushRes.quota;
      writeSyncMeta(meta);
    }

    if (!pushRes.ok) {
      return pushRes as any;
    }

    await applyMergedBucketsLocally(
      pushRes.data?.mergedBuckets || localBuckets,
      pushRes.data?.syncVersion || meta.syncVersion,
      meta
    );
    if (mode === 'manual') {
      meta.lastManualSyncAtMs = nowMs;
    }
    if (pushRes.data?.quota) {
      meta.quota = pushRes.data.quota;
    }
    writeSyncMeta(meta);
    return {
      ok: true,
      status: 200,
      quota: meta.quota || undefined,
      data: {
        syncVersion: meta.syncVersion,
        merged: true,
        quota: meta.quota || undefined,
      },
    };
  })().finally(() => {
    _inFlightSyncPromise = null;
  });

  return _inFlightSyncPromise;
}

export async function autoSyncOnAppOpen(nowMs = Date.now()): Promise<boolean> {
  if (isPrivateSessionActive()) return false;
  const session = await loadSecureAuthSession();
  if (!session?.accessToken) return false;
  const meta = readSyncMeta();
  if (!meta.autoSyncEnabled) return false;
  if (nowMs - meta.lastAutoPullAtMs < AUTO_PULL_COOLDOWN_MS) return false;

  meta.lastAutoPullAtMs = nowMs;
  writeSyncMeta(meta);

  const res = await authenticatedFetch<{
    syncVersion: number;
    buckets: CloudBucketsPayload;
    quota?: SyncQuotaStatus;
  }>(`/api/sync?sinceVersion=${meta.syncVersion}&trigger=auto_open`);

  if (res.quota) {
    meta.quota = res.quota;
    writeSyncMeta(meta);
  }
  if (!res.ok) {
    // Handle 429 daily/cooldown silently during automatic background pulls
    return false;
  }
  if (res.status === 304) {
    meta.lastSyncedAtMs = nowMs;
    writeSyncMeta(meta);
    return true;
  }
  await applyMergedBucketsLocally(
    res.data?.buckets || {},
    res.data?.syncVersion || meta.syncVersion,
    meta
  );
  return true;
}

export async function flushDirtySyncOnClose(nowMs = Date.now()): Promise<boolean> {
  if (isPrivateSessionActive()) return false;
  const session = await loadSecureAuthSession();
  if (!session?.accessToken) return false;
  const meta = readSyncMeta();
  if (!meta.autoSyncEnabled || !meta.syncDirty) return false;
  if (nowMs - meta.lastAutoPushAtMs < AUTO_PUSH_COOLDOWN_MS) return false;

  meta.lastAutoPushAtMs = nowMs;
  writeSyncMeta(meta);

  const buckets = await exportLocalSyncBuckets(meta);
  const res = await authenticatedFetch<{
    syncVersion: number;
    mergedBuckets: CloudBucketsPayload;
    quota?: SyncQuotaStatus;
  }>('/api/sync', {
    method: 'POST',
    body: {
      baseVersion: meta.syncVersion,
      mode: 'auto',
      trigger: 'auto_close',
      buckets,
    },
    keepalive: true,
  });

  if (res.quota) {
    meta.quota = res.quota;
    writeSyncMeta(meta);
  }
  if (!res.ok) {
    return false;
  }
  await applyMergedBucketsLocally(
    res.data?.mergedBuckets || buckets,
    res.data?.syncVersion || meta.syncVersion,
    meta
  );
  return true;
}

import type { Track } from '../store/usePlayerStore';
import { useUIStore, type LosslessAddonEntry } from '../store/useUIStore';
import { useOfflineModeStore } from '../store/useOfflineModeStore';
import {
  fetchActiveAudioOutputDevice,
  shouldRequestLosslessForOutput,
} from './audioOutputPolicy';

export type ExternalLosslessQuality = 'HIGH' | 'LOSSLESS';

export type AddonHealthStatus = 'unknown' | 'healthy' | 'auth_required' | 'unreachable';

export interface ExternalAddonTestResult {
  ok: boolean;
  status: AddonHealthStatus;
  statusLabel: 'Healthy' | 'Auth Required' | 'Unreachable';
  name?: string;
  version?: string;
  isBitchordAuth?: boolean;
  error?: string;
}

export interface ExternalLosslessHit {
  streamUrl: string;
  label: string;
  quality: ExternalLosslessQuality;
  addonId?: string;
  addonUrl?: string;
}

interface CachedStreamEntry {
  hit: ExternalLosslessHit;
  expiresAt: number;
}

interface AddonQuietState {
  quietUntilMs: number;
  consecutive429s: number;
}

const STREAM_CACHE_TTL_MS = 15 * 60 * 1000;
const QUIET_BASE_MS = 500;
const QUIET_MAX_MS = 8000;
const ADDON_TIMEOUT_MS = 8000;

const streamCache = new Map<string, CachedStreamEntry>();
const inFlightResolves = new Map<string, Promise<ExternalLosslessHit | null>>();
const addonQuietWindows = new Map<string, AddonQuietState>();

// Legacy export maintained cleanly as empty string — ZERO hardcoded free proxy URLs.
export const DEFAULT_EXTERNAL_LOSSLESS_URL = '';

export function clearExternalLosslessCache(): void {
  streamCache.clear();
  inFlightResolves.clear();
}

export function clearExternalLosslessCooldown(baseUrl?: string): void {
  if (baseUrl) {
    addonQuietWindows.delete(baseUrl);
  } else {
    addonQuietWindows.clear();
  }
}

export function resetExternalLosslessTransport(): void {
  clearExternalLosslessCache();
  clearExternalLosslessCooldown();
}

export function isExternalLosslessCoolingDown(baseUrl?: string): boolean {
  if (baseUrl) {
    const state = addonQuietWindows.get(baseUrl);
    return Boolean(state && Date.now() < state.quietUntilMs);
  }
  const now = Date.now();
  for (const state of addonQuietWindows.values()) {
    if (now < state.quietUntilMs) return true;
  }
  return false;
}

export function getAddonQuietRemainingMs(baseUrl: string): number {
  const state = addonQuietWindows.get(baseUrl);
  if (!state) return 0;
  return Math.max(0, state.quietUntilMs - Date.now());
}

function recordAddon429(baseUrl: string): number {
  const prev = addonQuietWindows.get(baseUrl);
  const nextCount = Math.min(5, (prev?.consecutive429s || 0) + 1);
  const delayMs = Math.min(QUIET_MAX_MS, QUIET_BASE_MS * Math.pow(2, nextCount - 1));
  addonQuietWindows.set(baseUrl, {
    quietUntilMs: Date.now() + delayMs,
    consecutive429s: nextCount,
  });
  return delayMs;
}

function recordAddonServerSuccess(baseUrl: string): void {
  addonQuietWindows.delete(baseUrl);
}

/**
 * Normalizes a user-pasted addon URL while preserving path prefixes AND any pasted
 * query/auth tokens (e.g. `https://host/prefix?token=xyz`).
 */
export function normalizeExternalAddonBaseUrl(rawUrl: string | undefined | null): string | null {
  const trimmed = (rawUrl || '').trim();
  if (!trimmed) return null;
  if (!trimmed.startsWith('http://') && !trimmed.startsWith('https://')) {
    return null;
  }
  try {
    const parsed = new URL(trimmed);
    const cleanPath = parsed.pathname.replace(/\/+$/, '');
    const pathPart = cleanPath === '/' ? '' : cleanPath;
    const queryPart = parsed.search || '';
    return `${parsed.origin}${pathPart}${queryPart}`;
  } catch {
    return null;
  }
}

/**
 * Builds `<baseUrl>/<endpointPath>` preserving any custom path prefix AND any pasted
 * query parameters / auth tokens on the base URL cleanly.
 */
export function buildAddonEndpointUrl(
  rawBaseUrl: string,
  endpointPath: string,
  extraQuery?: Record<string, string | number | undefined>
): string | null {
  const normalized = normalizeExternalAddonBaseUrl(rawBaseUrl);
  if (!normalized) return null;
  try {
    const parsed = new URL(normalized);
    const basePath = parsed.pathname.replace(/\/+$/, '');
    const suffixPath = endpointPath.startsWith('/') ? endpointPath : `/${endpointPath}`;
    const mergedParams = new URLSearchParams(parsed.search);
    if (extraQuery) {
      for (const [k, v] of Object.entries(extraQuery)) {
        if (v !== undefined && v !== null && String(v) !== '') {
          mergedParams.set(k, String(v));
        }
      }
    }
    const qs = mergedParams.toString();
    return `${parsed.origin}${basePath}${suffixPath}${qs ? `?${qs}` : ''}`;
  } catch {
    return null;
  }
}

async function getSmartFetch(): Promise<typeof fetch> {
  if (
    typeof window !== 'undefined' &&
    Boolean((window as any).__TAURI_INTERNALS__ || (window as any).__TAURI__)
  ) {
    try {
      const { fetch: tauriFetch } = await import('@tauri-apps/plugin-http');
      if (typeof tauriFetch === 'function') return tauriFetch as typeof fetch;
    } catch {}
  }
  return fetch;
}

async function fetchWithTimeout(url: string, timeoutMs = ADDON_TIMEOUT_MS): Promise<Response> {
  const fetcher = await getSmartFetch();
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeoutMs);
  return fetcher(url, { signal: controller.signal }).finally(() => clearTimeout(timer));
}

function detectBitchordAuthPayload(payload: any): boolean {
  if (!payload || typeof payload !== 'object') return false;
  const serialized = JSON.stringify(payload).toLowerCase();
  return (
    Boolean(payload.bitchordAuth) ||
    Boolean(payload.hardwareAttestation) ||
    Boolean(payload.attestationRequired) ||
    serialized.includes('bitchordauth') ||
    serialized.includes('device attestation') ||
    serialized.includes('hardware-attested')
  );
}

/**
 * 1-tap health check against `<baseUrl>/manifest.json` (honors shared 429 quiet window
 * and explicitly identifies incompatible `bitchordAuth` hardware-attested addons).
 */
export async function testExternalLosslessAddon(rawUrl: string): Promise<ExternalAddonTestResult> {
  const base = normalizeExternalAddonBaseUrl(rawUrl);
  if (!base) {
    return {
      ok: false,
      status: 'unreachable',
      statusLabel: 'Unreachable',
      error: 'Please enter a valid server address.',
    };
  }

  const manifestUrl = buildAddonEndpointUrl(base, '/manifest.json');
  if (!manifestUrl) {
    return {
      ok: false,
      status: 'unreachable',
      statusLabel: 'Unreachable',
      error: 'Please enter a valid server address.',
    };
  }

  try {
    const res = await fetchWithTimeout(manifestUrl, ADDON_TIMEOUT_MS);
    if (res.status === 429) {
      recordAddon429(base);
      return {
        ok: false,
        status: 'unreachable',
        statusLabel: 'Unreachable',
        error: 'Server is busy right now. Try again in a moment.',
      };
    }

    if (res.status === 401 || res.status === 403) {
      let bodyText = '';
      try {
        bodyText = await res.text();
      } catch {}
      const isBitchord = bodyText.toLowerCase().includes('bitchordauth');
      return {
        ok: false,
        status: 'auth_required',
        statusLabel: 'Auth Required',
        isBitchordAuth: isBitchord,
        error: isBitchord
          ? 'This server requires device-specific verification and cannot be connected here.'
          : 'This server requires authentication.',
      };
    }

    if (!res.ok) {
      return {
        ok: false,
        status: 'unreachable',
        statusLabel: 'Unreachable',
        error: 'Server did not respond as expected.',
      };
    }

    const manifest = await res.json();
    if (detectBitchordAuthPayload(manifest)) {
      return {
        ok: false,
        status: 'auth_required',
        statusLabel: 'Auth Required',
        name: manifest?.name ? String(manifest.name) : undefined,
        isBitchordAuth: true,
        error: 'This server requires device-specific verification and cannot be connected here.',
      };
    }

    recordAddonServerSuccess(base);
    return {
      ok: true,
      status: 'healthy',
      statusLabel: 'Healthy',
      name: String(manifest?.name || 'Lossless Server'),
      version: manifest?.version ? String(manifest.version) : undefined,
    };
  } catch {
    return {
      ok: false,
      status: 'unreachable',
      statusLabel: 'Unreachable',
      error: 'Could not reach server within 8 seconds.',
    };
  }
}

function getOrderedEnabledAddons(): Array<{ id: string; url: string; name?: string }> {
  const state = useUIStore.getState();
  const list: LosslessAddonEntry[] = Array.isArray(state.losslessAddons) ? state.losslessAddons : [];
  const enabled: Array<{ id: string; url: string; name?: string }> = [];
  const seenUrls = new Set<string>();

  for (const item of list) {
    if (!item?.enabled) continue;
    const norm = normalizeExternalAddonBaseUrl(item.url);
    if (!norm || seenUrls.has(norm)) continue;
    seenUrls.add(norm);
    enabled.push({ id: item.id, url: norm, name: item.name });
  }

  // Fallback compatibility if legacy externalLosslessUrl is populated outside losslessAddons
  const legacy = normalizeExternalAddonBaseUrl(state.externalLosslessUrl);
  if (legacy && !seenUrls.has(legacy)) {
    enabled.push({ id: 'legacy-addon', url: legacy, name: 'Lossless Server' });
  }

  return enabled;
}

async function resolveFromSingleAddon(
  addon: { id: string; url: string; name?: string },
  query: string,
  quality: ExternalLosslessQuality
): Promise<ExternalLosslessHit | null> {
  if (isExternalLosslessCoolingDown(addon.url)) return null;

  const cacheKey = `${addon.url}::${quality}::${query.toLowerCase()}`;
  const cached = streamCache.get(cacheKey);
  if (cached && Date.now() < cached.expiresAt) {
    return cached.hit;
  }

  const pending = inFlightResolves.get(cacheKey);
  if (pending) return pending;

  const task = (async (): Promise<ExternalLosslessHit | null> => {
    try {
      const searchUrl = buildAddonEndpointUrl(addon.url, '/search', {
        q: query,
        quality,
      });
      if (!searchUrl) return null;

      const searchRes = await fetchWithTimeout(searchUrl, ADDON_TIMEOUT_MS);
      if (searchRes.status === 429) {
        recordAddon429(addon.url);
        return null;
      }
      if (!searchRes.ok) {
        return null;
      }

      const searchJson: any = await searchRes.json();
      if (detectBitchordAuthPayload(searchJson)) {
        return null;
      }

      const firstMatch =
        searchJson?.results?.[0] ||
        searchJson?.tracks?.[0] ||
        searchJson?.data?.[0] ||
        (Array.isArray(searchJson) ? searchJson[0] : searchJson);

      const matchedId = firstMatch?.id || firstMatch?.trackId;
      if (!matchedId) return null;

      // Check quiet window again before /stream call
      if (isExternalLosslessCoolingDown(addon.url)) return null;

      const streamEndpoint = buildAddonEndpointUrl(
        addon.url,
        `/stream/${encodeURIComponent(String(matchedId))}`,
        { quality }
      );
      if (!streamEndpoint) return null;

      const streamRes = await fetchWithTimeout(streamEndpoint, ADDON_TIMEOUT_MS);
      if (streamRes.status === 429) {
        recordAddon429(addon.url);
        return null;
      }
      if (!streamRes.ok) {
        return null;
      }

      let resolvedStreamUrl: string | null = null;
      const contentType = streamRes.headers?.get?.('content-type') || '';
      if (contentType.includes('application/json')) {
        const streamJson: any = await streamRes.json();
        if (detectBitchordAuthPayload(streamJson)) return null;
        const candidate = streamJson?.url || streamJson?.streamUrl || streamJson?.stream;
        if (
          typeof candidate === 'string' &&
          (candidate.startsWith('http://') || candidate.startsWith('https://'))
        ) {
          resolvedStreamUrl = candidate;
        }
      } else {
        resolvedStreamUrl = streamRes.url || streamEndpoint;
      }

      if (!resolvedStreamUrl) return null;

      recordAddonServerSuccess(addon.url);
      const hit: ExternalLosslessHit = {
        streamUrl: resolvedStreamUrl,
        label: addon.name || 'Lossless Server',
        quality,
        addonId: addon.id,
        addonUrl: addon.url,
      };
      streamCache.set(cacheKey, {
        hit,
        expiresAt: Date.now() + STREAM_CACHE_TTL_MS,
      });
      return hit;
    } catch {
      return null;
    } finally {
      inFlightResolves.delete(cacheKey);
    }
  })();

  inFlightResolves.set(cacheKey, task);
  return task;
}

export async function isLosslessAllowedByOutputPolicy(): Promise<boolean> {
  const policy = useUIStore.getState().losslessOutputPolicy || 'auto';
  if (policy === 'always') return true;
  if (policy === 'off') return false;
  const device = await fetchActiveAudioOutputDevice();
  return shouldRequestLosslessForOutput(policy, device);
}

/**
 * Resolves a track across enabled Lossless Addons in user priority order.
 * Respects Offline Mode, Output-Aware Gating, and per-addon 429 quiet windows.
 */
export async function resolveExternalLosslessStream(
  track: Track,
  qualityOverride?: ExternalLosslessQuality,
  options?: { ignoreOutputGate?: boolean }
): Promise<ExternalLosslessHit | null> {
  if (useOfflineModeStore.getState().effectiveOfflineMode) return null;

  const addons = getOrderedEnabledAddons();
  if (addons.length === 0) return null;

  const state = useUIStore.getState();
  const requestedQuality: ExternalLosslessQuality =
    qualityOverride || state.externalLosslessQuality || 'LOSSLESS';

  if (requestedQuality === 'LOSSLESS' && !options?.ignoreOutputGate) {
    const allowed = await isLosslessAllowedByOutputPolicy();
    if (!allowed) {
      return null;
    }
  }

  const cleanTitle = (track.title || '').replace(/\s*\[[^\]]*\]/g, '').trim();
  const primaryArtist = (track.artist || '').split(/[,&/]/)[0].trim();
  const query = `${cleanTitle} ${primaryArtist}`.trim();
  if (!query) return null;

  for (const addon of addons) {
    const hit = await resolveFromSingleAddon(addon, query, requestedQuality);
    if (hit) return hit;
  }

  return null;
}

export function prefetchExternalLosslessStream(track: Track | undefined | null): void {
  if (!track) return;
  if (useOfflineModeStore.getState().effectiveOfflineMode) return;
  if (getOrderedEnabledAddons().length === 0) return;
  resolveExternalLosslessStream(track).catch(() => {});
}

export interface FlacDownloadResult {
  ok: boolean;
  path?: string;
  error?: string;
}

export interface DownloadedFlacEntry {
  title: string;
  artist: string;
  album?: string | null;
  thumbnail?: string | null;
  file_name: string;
  file_size: number;
  modified_ms: number;
  local_path: string;
  track_id?: string | null;
}

/**
 * Resolves a track in LOSSLESS quality from configured External Lossless Addons
 * (or OpenSubsonic `format=raw` when track originates from OpenSubsonic)
 * and streams it straight to disk via the native downloader command.
 */
export async function downloadTrackAsFlac(track: Track): Promise<FlacDownloadResult> {
  if (useOfflineModeStore.getState().effectiveOfflineMode) {
    return { ok: false, error: 'You are currently in Offline Mode.' };
  }

  const { flacDownloadPath } = useUIStore.getState();
  let streamUrl: string | null = null;
  let ext = 'flac';

  if (track.provider === 'opensubsonic' || (track.id || '').startsWith('os:')) {
    try {
      const [{ useOpenSubsonicStore }, { resolveOpenSubsonicStreamUrl }] = await Promise.all([
        import('../store/useOpenSubsonicStore'),
        import('./opensubsonic'),
      ]);
      const creds = useOpenSubsonicStore.getState().getCredentials();
      if (creds) {
        streamUrl = await resolveOpenSubsonicStreamUrl(
          creds,
          track.providerTrackId || track.id || '',
          { rawDownload: true, preferRaw: true }
        );
      }
    } catch {}
  }

  if (!streamUrl) {
    const addons = getOrderedEnabledAddons();
    if (addons.length === 0) {
      return { ok: false, error: 'Please add a lossless server in Settings first.' };
    }
    const hit = await resolveExternalLosslessStream(track, 'LOSSLESS', {
      ignoreOutputGate: true,
    });
    streamUrl = hit?.streamUrl || null;
  }

  if (!streamUrl) {
    return { ok: false, error: 'Could not find a lossless download for this track.' };
  }

  const artist = (track.artist || 'Unknown Artist').trim();
  const title = (track.title || 'Unknown Track').trim();
  const fileName = `${artist} - ${title}.${ext}`;
  const trackId = (track.providerTrackId || track.id || '').trim() || null;
  const album = (track.album || '').trim() || null;
  const thumbnail = (track.albumArt || (track as any).thumbnail || '').trim() || null;

  try {
    const { invoke } = await import('@tauri-apps/api/core');
    const savedPath = await invoke<string>('download_flac_track', {
      url: streamUrl,
      fileName,
      customDir: flacDownloadPath || null,
      trackId,
      album,
      thumbnail,
    });
    if (typeof window !== 'undefined') {
      window.dispatchEvent(
        new CustomEvent('melo_flac_downloaded', { detail: { path: savedPath, trackId } })
      );
    }
    return { ok: true, path: savedPath };
  } catch (err: any) {
    return {
      ok: false,
      error: typeof err === 'string' ? err : err?.message || 'Could not save audio file.',
    };
  }
}

export async function listDownloadedFlacs(customDir?: string | null): Promise<DownloadedFlacEntry[]> {
  if (
    typeof window === 'undefined' ||
    !Boolean((window as any).__TAURI_INTERNALS__ || (window as any).__TAURI__)
  ) {
    return [];
  }
  try {
    const { invoke } = await import('@tauri-apps/api/core');
    const targetDir = customDir !== undefined ? customDir : useUIStore.getState().flacDownloadPath;
    return await invoke<DownloadedFlacEntry[]>('list_downloaded_flacs', {
      customDir: targetDir || null,
    });
  } catch {
    return [];
  }
}

export async function deleteDownloadedFlac(localPath: string): Promise<boolean> {
  try {
    const { invoke } = await import('@tauri-apps/api/core');
    await invoke('delete_downloaded_flac', { localPath });
    return true;
  } catch {
    return false;
  }
}

export async function openFlacFolder(path?: string | null): Promise<void> {
  try {
    const { invoke } = await import('@tauri-apps/api/core');
    await invoke('open_flac_folder', {
      path: path || useUIStore.getState().flacDownloadPath || null,
    });
  } catch {}
}

export async function updateFlacMetadata(
  localPath: string,
  album?: string | null,
  thumbnail?: string | null
): Promise<void> {
  if (
    typeof window === 'undefined' ||
    !Boolean((window as any).__TAURI_INTERNALS__ || (window as any).__TAURI__)
  ) {
    return;
  }
  try {
    const { invoke } = await import('@tauri-apps/api/core');
    await invoke('update_flac_metadata', {
      localPath,
      album: album || null,
      thumbnail: thumbnail || null,
    });
  } catch {}
}

export async function lookupFlacFallbackMeta(
  artist: string,
  title: string
): Promise<{ album: string | null; thumbnail: string | null }> {
  if (useOfflineModeStore.getState().effectiveOfflineMode) {
    return { album: null, thumbnail: null };
  }

  const cleanArtist = (artist || '').trim();
  const cleanTitle = (title || '').trim();
  if (!cleanTitle && !cleanArtist) {
    return { album: null, thumbnail: null };
  }

  const isTauri =
    typeof window !== 'undefined' &&
    Boolean((window as any).__TAURI_INTERNALS__ || (window as any).__TAURI__);

  if (isTauri) {
    try {
      const { invoke } = await import('@tauri-apps/api/core');
      const res = await invoke<{ album?: string | null; thumbnail?: string | null }>(
        'lookup_flac_fallback_meta',
        { artist: cleanArtist, title: cleanTitle }
      );
      if (res && (res.album || res.thumbnail)) {
        return {
          album: res.album || null,
          thumbnail: res.thumbnail || null,
        };
      }
    } catch {}
  }

  try {
    const q = `${cleanArtist} ${cleanTitle}`.trim();
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), 4000);
    const resp = await fetch(
      `https://api.deezer.com/search?q=${encodeURIComponent(q)}&limit=1`,
      { signal: controller.signal }
    );
    clearTimeout(timer);
    if (resp.ok) {
      const json = await resp.json();
      const first = json?.data?.[0];
      if (first) {
        return {
          album: first?.album?.title || null,
          thumbnail:
            first?.album?.cover_xl ||
            first?.album?.cover_big ||
            first?.album?.cover_medium ||
            first?.album?.cover ||
            null,
        };
      }
    }
  } catch {}

  return { album: null, thumbnail: null };
}

export async function pickFlacDownloadFolder(): Promise<string | null> {
  try {
    const { invoke } = await import('@tauri-apps/api/core');
    const picked = await invoke<string | null>('pick_music_folder');
    return picked && picked.trim() ? picked.trim() : null;
  } catch {
    return null;
  }
}

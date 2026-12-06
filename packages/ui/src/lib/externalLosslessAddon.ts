import { Track } from '../store/usePlayerStore';
import { useUIStore } from '../store/useUIStore';

export type ExternalLosslessQuality = 'HIGH' | 'LOSSLESS';

export interface ExternalAddonTestResult {
  ok: boolean;
  name?: string;
  version?: string;
  error?: string;
}

export interface ExternalLosslessHit {
  streamUrl: string;
  label: string;
  quality: ExternalLosslessQuality;
}

interface CachedStreamEntry {
  hit: ExternalLosslessHit;
  expiresAt: number;
}

const STREAM_CACHE_TTL_MS = 15 * 60 * 1000;
const streamCache = new Map<string, CachedStreamEntry>();
const inFlightResolves = new Map<string, Promise<ExternalLosslessHit | null>>();

export function clearExternalLosslessCache(): void {
  streamCache.clear();
  inFlightResolves.clear();
}

export function normalizeExternalAddonBaseUrl(rawUrl: string | undefined | null): string | null {
  const trimmed = (rawUrl || '').trim().replace(/\/+$/, '');
  if (!trimmed) return null;
  if (!trimmed.startsWith('http://') && !trimmed.startsWith('https://')) {
    return null;
  }
  try {
    const parsed = new URL(trimmed);
    return parsed.origin + parsed.pathname.replace(/\/+$/, '');
  } catch {
    return null;
  }
}

export const DEFAULT_EXTERNAL_LOSSLESS_URL =
  normalizeExternalAddonBaseUrl(
    (typeof import.meta !== 'undefined' && (import.meta as any).env?.VITE_LOSSLESS_ADDON_URL) ||
      'https://lossless-extension-azure-mu.vercel.app'
  ) || 'https://lossless-extension-azure-mu.vercel.app';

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

const ADDON_TIMEOUT_MS = 8000;

async function fetchWithTimeout(url: string, timeoutMs = ADDON_TIMEOUT_MS): Promise<Response> {
  const fetcher = await getSmartFetch();
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeoutMs);
  return fetcher(url, { signal: controller.signal }).finally(() => clearTimeout(timer));
}

export async function testExternalLosslessAddon(rawUrl: string): Promise<ExternalAddonTestResult> {
  const base = normalizeExternalAddonBaseUrl(rawUrl);
  if (!base) {
    return { ok: false, error: 'Please enter a valid server address.' };
  }

  try {
    const res = await fetchWithTimeout(`${base}/manifest.json`, ADDON_TIMEOUT_MS);
    if (!res.ok) {
      return { ok: false, error: 'Server did not respond as expected.' };
    }
    const manifest = await res.json();
    return {
      ok: true,
      name: String(manifest?.name || 'Lossless Server'),
      version: manifest?.version ? String(manifest.version) : undefined,
    };
  } catch {
    return { ok: false, error: 'Could not reach server within 8 seconds.' };
  }
}

export async function resolveExternalLosslessStream(
  track: Track,
  qualityOverride?: ExternalLosslessQuality
): Promise<ExternalLosslessHit | null> {
  const state = useUIStore.getState();
  const base = normalizeExternalAddonBaseUrl(state.externalLosslessUrl);
  if (!base) return null;

  const quality: ExternalLosslessQuality = qualityOverride || state.externalLosslessQuality || 'HIGH';
  const cleanTitle = (track.title || '').replace(/\s*\[[^\]]*\]/g, '').trim();
  const primaryArtist = (track.artist || '').split(/[,&/]/)[0].trim();
  const query = `${cleanTitle} ${primaryArtist}`.trim();
  if (!query) return null;

  const cacheKey = `${base}::${quality}::${query.toLowerCase()}`;
  const cached = streamCache.get(cacheKey);
  if (cached && Date.now() < cached.expiresAt) {
    return cached.hit;
  }

  const pending = inFlightResolves.get(cacheKey);
  if (pending) return pending;

  const task = (async (): Promise<ExternalLosslessHit | null> => {
    try {
      const searchUrl = `${base}/search?q=${encodeURIComponent(query)}&quality=${quality}`;
      const searchRes = await fetchWithTimeout(searchUrl, ADDON_TIMEOUT_MS);
      if (!searchRes.ok) return null;

      const searchJson: any = await searchRes.json();
      const firstMatch =
        searchJson?.results?.[0] ||
        searchJson?.tracks?.[0] ||
        searchJson?.data?.[0] ||
        (Array.isArray(searchJson) ? searchJson[0] : searchJson);

      const matchedId = firstMatch?.id || firstMatch?.trackId;
      if (!matchedId) return null;

      const streamEndpoint = `${base}/stream/${encodeURIComponent(String(matchedId))}`;
      const streamRes = await fetchWithTimeout(streamEndpoint, ADDON_TIMEOUT_MS);
      if (!streamRes.ok) return null;

      let resolvedStreamUrl: string | null = null;
      const contentType = streamRes.headers?.get?.('content-type') || '';
      if (contentType.includes('application/json')) {
        const streamJson: any = await streamRes.json();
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

      const hit: ExternalLosslessHit = {
        streamUrl: resolvedStreamUrl,
        label: 'Lossless Server',
        quality,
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

export function prefetchExternalLosslessStream(track: Track | undefined | null): void {
  if (!track) return;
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
 * Resolves a track in LOSSLESS quality from the configured External Lossless Server
 * and streams it straight to disk via the native downloader command with Range auto-resume.
 */
export async function downloadTrackAsFlac(track: Track): Promise<FlacDownloadResult> {
  const { externalLosslessUrl, flacDownloadPath } = useUIStore.getState();
  const base = normalizeExternalAddonBaseUrl(externalLosslessUrl);
  if (!base) {
    return { ok: false, error: 'Please add your server in Settings first.' };
  }

  const hit = await resolveExternalLosslessStream(track, 'LOSSLESS');
  if (!hit?.streamUrl) {
    return { ok: false, error: 'Could not find a FLAC version for this track.' };
  }

  const artist = (track.artist || 'Unknown Artist').trim();
  const title = (track.title || 'Unknown Track').trim();
  const fileName = `${artist} - ${title}.flac`;
  const trackId = (track.providerTrackId || track.id || '').trim() || null;
  const album = (track.album || '').trim() || null;
  const thumbnail = (track.albumArt || (track as any).thumbnail || '').trim() || null;

  try {
    const { invoke } = await import('@tauri-apps/api/core');
    const savedPath = await invoke<string>('download_flac_track', {
      url: hit.streamUrl,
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
      error: typeof err === 'string' ? err : err?.message || 'Could not save FLAC file.',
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

import { Track } from '../../store/usePlayerStore';
import { getCachedAudioBlobUrl } from '../audioCache';
import { hasUnwantedVersionWord } from './DirectMusicProvider';
import { useOfflineModeStore } from '../../store/useOfflineModeStore';

export interface StreamResolutionResult {
  streamUrl: string;
  source: 'offline-cache' | 'local-daemon' | 'youtubei-fallback' | 'backend-proxy' | 'jiosaavn-direct' | 'invidious-direct';
  format?: string;
  bitrate?: number;
}

const directStreamCache = new Map<string, { url: string; timestamp: number }>();
const GOOGLEVIDEO_URL_TTL_MS = 15 * 60 * 1000;

export type ProviderTier = 'jiosaavn' | 'ytdlp' | 'soundcloud';

interface CircuitState {
  failures: number;
  cooldownUntil: number;
  isHalfOpenProbe: boolean;
}

export class ProviderCircuitBreaker {
  private static states: Record<ProviderTier, CircuitState> = {
    jiosaavn: { failures: 0, cooldownUntil: 0, isHalfOpenProbe: false },
    ytdlp: { failures: 0, cooldownUntil: 0, isHalfOpenProbe: false },
    soundcloud: { failures: 0, cooldownUntil: 0, isHalfOpenProbe: false },
  };

  public static canExecute(tier: ProviderTier): boolean {
    // In desktop, yt-dlp is the primary playback engine; never lock it out across a playlist!
    if (tier === 'ytdlp') {
      return true;
    }
    const now = Date.now();
    const state = this.states[tier];

    // If all tiers are currently OPEN, bypass breaker so playback is never permanently locked out
    const allOpen = (Object.keys(this.states) as ProviderTier[]).every((t) => {
      const s = this.states[t];
      return s.cooldownUntil > now && !s.isHalfOpenProbe;
    });
    if (allOpen) {
      return true;
    }

    if (state.cooldownUntil > now) {
      return false; // OPEN: skip in 0ms
    }

    // Cooldown elapsed: allow 1 half-open probe
    if (state.failures >= 3 && state.cooldownUntil <= now && !state.isHalfOpenProbe) {
      state.isHalfOpenProbe = true;
      return true;
    }

    return true;
  }

  public static recordSuccess(tier: ProviderTier): void {
    this.states[tier] = { failures: 0, cooldownUntil: 0, isHalfOpenProbe: false };
  }

  public static clearCooldowns(): void {
    (Object.keys(this.states) as ProviderTier[]).forEach((tier) => {
      this.states[tier] = { failures: 0, cooldownUntil: 0, isHalfOpenProbe: false };
    });
  }

  public static recordFailure(tier: ProviderTier): void {
    const state = this.states[tier];
    state.failures += 1;
    state.isHalfOpenProbe = false;
    if (tier === 'ytdlp') {
      return; // Never lock out yt-dlp in desktop
    }
    if (state.failures >= 3) {
      state.cooldownUntil = Date.now() + 30_000; // 30s cooldown instead of 5 minutes
      console.warn(`[CircuitBreaker] Tier '${tier}' tripped OPEN for 30s.`);
    }
  }
}

async function promiseAny<T>(promises: Promise<T>[]): Promise<T> {
  if (typeof (Promise as any).any === 'function') {
    return (Promise as any).any(promises);
  }
  return new Promise<T>((resolve, reject) => {
    let rejectedCount = 0;
    const errors: any[] = [];
    if (promises.length === 0) {
      reject(new Error('All promises were rejected'));
      return;
    }
    promises.forEach((p, idx) => {
      Promise.resolve(p).then(
        (val) => resolve(val),
        (err) => {
          errors[idx] = err;
          rejectedCount++;
          if (rejectedCount === promises.length) {
            reject(new Error('All promises were rejected'));
          }
        }
      );
    });
  });
}


export async function toPlayableStreamUrl(rawUrl: string | undefined | null): Promise<string | null> {
  if (!rawUrl || typeof rawUrl !== 'string') return null;
  const trimmed = rawUrl.trim();
  const isTauri = typeof window !== 'undefined' && Boolean((window as any).__TAURI_INTERNALS__ || (window as any).__TAURI__);
  if (isTauri && (trimmed.includes('googlevideo.com') || trimmed.includes('saavncdn.com'))) {
    try {
      const { invoke } = await import('@tauri-apps/api/core');
      const proxied = await invoke<string>('proxy_audio_url', { url: trimmed });
      if (proxied) return proxied;
    } catch {}
    if (trimmed.includes('googlevideo.com')) {
      console.warn('[MELO Stream] Refusing direct googlevideo.com stream in Tauri');
      return null;
    }
  }
  if (
    trimmed.startsWith('http://') ||
    trimmed.startsWith('https://') ||
    trimmed.startsWith('asset:') ||
    trimmed.startsWith('blob:')
  ) {
    return trimmed;
  }
  try {
    const { convertFileSrc } = await import('@tauri-apps/api/core');
    return convertFileSrc(trimmed);
  } catch {
    return trimmed;
  }
}

/**
 * Strict timeout wrapper helper: rejects or returns fallback if promise takes longer than ms
 */
export async function withTimeout<T>(promise: Promise<T>, ms: number, fallback: T): Promise<T> {
  let timer: any;
  const timeoutPromise = new Promise<T>((resolve) => {
    timer = setTimeout(() => resolve(fallback), ms);
  });
  return Promise.race([
    promise.then((val) => {
      clearTimeout(timer);
      return val;
    }),
    timeoutPromise,
  ]).catch(() => {
    clearTimeout(timer);
    return fallback;
  });
}

async function getSmartFetch(): Promise<typeof fetch> {
  if (typeof window !== 'undefined') {
    try {
      const { fetch: tauriFetch } = await import('@tauri-apps/plugin-http');
      if (typeof tauriFetch === 'function') return tauriFetch as any;
    } catch {}
  }
  return fetch;
}

async function resolveBestYoutubeVideoIdForCatalogTrack(track: Track): Promise<string> {
  const fullId = String(track.providerTrackId || track.id || '');
  const rawId = String(track.id || '');
  const strippedYtId = fullId.startsWith('yt-') ? fullId.slice(3) : fullId;
  const hasValidYoutubeId =
    track.provider !== 'itunes' &&
    track.provider !== 'deezer' &&
    track.provider !== 'jiosaavn' &&
    !rawId.startsWith('itunes-') &&
    !fullId.startsWith('itunes-') &&
    !fullId.startsWith('dz-') &&
    !fullId.startsWith('jio-') &&
    !fullId.startsWith('gaana:') &&
    !fullId.startsWith('gaana-') &&
    !fullId.startsWith('deezer:') &&
    !fullId.startsWith('deezer-') &&
    !fullId.startsWith('tidal:') &&
    !fullId.startsWith('tidal-') &&
    !/^\d+$/.test(strippedYtId) &&
    /^[a-zA-Z0-9_-]{11}$/.test(strippedYtId);

  if (hasValidYoutubeId) return strippedYtId;
  const isTauri = typeof window !== 'undefined' && Boolean((window as any).__TAURI_INTERNALS__ || (window as any).__TAURI__);
  if (!isTauri) return '';
  try {
    const { invoke } = await import('@tauri-apps/api/core');
    const cleanTitle = (track.title || '').replace(/\s*\(From\s+[^)]+\)/i, '').replace(/\s*\[[^\]]*\]/g, '').trim();
    const primaryArtist = (track.artist || '').split(/[,&/]/)[0].trim();
    const candidates = await withTimeout(
      invoke<any[]>('search_ytmusic_native', {
        query: `${cleanTitle} ${primaryArtist}`,
      }),
      4000,
      []
    );
    if (Array.isArray(candidates) && candidates.length > 0) {
      const targetDur = Number(track.duration) || 0;
      const targetArtistTokens = (track.artist || '')
        .toLowerCase()
        .split(/[,&/|\s]+/)
        .map((s) => s.replace(/[^a-z0-9]/g, ''))
        .filter((s) => s.length >= 3 && !['the', 'and', 'feat', 'ft', 'official', 'music', 'unknown', 'artist'].includes(s));

      let bestCandidate: any = null;
      let bestScore = -999999;

      for (const candidate of candidates) {
        if (!candidate.videoId || typeof candidate.videoId !== 'string' || candidate.videoId.length !== 11) continue;

        // Reject any candidate failing unwanted version word check
        if (hasUnwantedVersionWord(track.title || '', candidate.title || '', candidate.album || '')) {
          continue;
        }

        let score = 0;

        // +100 if candidate.isStudioMaster === true (MUSIC_VIDEO_TYPE_ATV — pure record-label master audio)
        if (candidate.isStudioMaster === true) {
          score += 100;
        }

        const candDur = Number(candidate.duration) || 0;
        if (targetDur > 30 && candDur > 30) {
          const diff = Math.abs(candDur - targetDur);
          if (diff <= 5) {
            score += 80;
          } else if (diff <= 12) {
            score += 40;
          } else if (diff > 25) {
            score -= 100;
          }
        } else if (targetDur > 0 && candDur > 0 && Math.abs(candDur - targetDur) <= 12) {
          score += 40;
        }

        const candArtistLower = (candidate.artist || '').toLowerCase();
        const hasArtistMatch =
          targetArtistTokens.length === 0 ||
          targetArtistTokens.some((tok) => candArtistLower.includes(tok));
        if (hasArtistMatch) {
          score += 50;
        }

        if (score > bestScore) {
          bestScore = score;
          bestCandidate = candidate;
        }
      }

      if (bestCandidate?.videoId) {
        return bestCandidate.videoId;
      }
      if (candidates[0]?.videoId) return candidates[0].videoId;
    }
  } catch {}
  return '';
}

async function resolveSaavnDirectByTitleAndArtist(title: string, artist: string, durationSec: number = 0): Promise<string | null> {
  try {
    const cleanTitle = title.replace(/\s*\(From\s+[^)]+\)/i, '').replace(/\s*\[[^\]]*\]/g, '').trim();
    const primaryArtist = artist.split(/[,&/]/)[0].trim();
    const query = `${cleanTitle} ${primaryArtist}`.trim();
    const smartFetch = await getSmartFetch();
    const res = await smartFetch(`https://saavn.dev/api/search/songs?query=${encodeURIComponent(query)}&limit=5`, {
      signal: AbortSignal.timeout(3500),
    });
    if (!res.ok) return null;
    const json = await res.json();
    const results = json?.data?.results;
    if (!Array.isArray(results) || results.length === 0) return null;

    let bestMatch: any = null;
    for (const r of results) {
      const candTitle = r.name || r.title || '';
      const candAlbum = r.album?.name || '';
      const candDur = Number(r.duration) || 0;

      if (hasUnwantedVersionWord(title, candTitle, candAlbum)) continue;
      if (durationSec > 30 && candDur > 30 && Math.abs(candDur - durationSec) > 7) continue;

      bestMatch = r;
      break;
    }

    if (!bestMatch) return null;

    const downloadUrls = bestMatch.downloadUrl;
    if (Array.isArray(downloadUrls) && downloadUrls.length > 0) {
      const last = downloadUrls[downloadUrls.length - 1];
      const url = typeof last === 'string' ? last : last?.url;
      if (url && typeof url === 'string' && url.startsWith('http')) {
        return url;
      }
    }
  } catch {}
  return null;
}

/**
 * YoutubeStreamProvider
 * Multi-Stage High-Velocity Audio Stream Resolver
 * 1. Checks local offline cache / encrypted storage (< 1ms)
 * 2. In-memory URL cache (< 1ms, strictly < 25 minutes old)
 * 3. Native Rust InnerTube direct stream (~250ms) / yt-dlp hard 8s kill
 * 4. JioSaavn / Piped / Invidious fallback with strict multi-instance race
 */
export class YoutubeStreamProvider {
  public static lastError: string = '';
  private static memoryCache = new Map<string, { url: string; timestamp: number }>();
  private static inFlightResolutions = new Map<string, Promise<StreamResolutionResult | null>>();

  public static getBaseApiUrl(): string {
    if (typeof window !== 'undefined') {
      const win = window as any;
      if (win.__API_URL__) return win.__API_URL__;
      try {
        if ((import.meta as any)?.env?.VITE_API_URL) return (import.meta as any).env.VITE_API_URL;
      } catch {}
    }
    return (typeof process !== 'undefined' && process.env?.NEXT_PUBLIC_API_URL) || 'http://localhost:3001';
  }

  /**
   * Invalidates any cached stream URL for a track (e.g. on 403 / CDN token expiry / sleep resume)
   */
  public static invalidateCachedStream(track: Track | null): void {
    if (!track) return;
    this.evictStream(track);
  }

  /** Self-healing transport reset: evicts cached URLs/cooldowns and drops stale requests. */
  public static resetNetworkTransport(): void {
    this.memoryCache.clear();
    directStreamCache.clear();
    this.inFlightResolutions.clear();
    ProviderCircuitBreaker.clearCooldowns();
    if (typeof window !== 'undefined' && Boolean((window as any).__TAURI_INTERNALS__ || (window as any).__TAURI__)) {
      import('@tauri-apps/api/core').then(({ invoke }) => {
        invoke('evict_resolve_cache', { target: '*' }).catch(() => {});
      }).catch(() => {});
    }
  }

  /**
   * Evicts a track from all memory caches and Rust resolution cache
   */
  public static evictStream(trackOrId: Track | string | null): void {
    if (!trackOrId) return;
    const id = typeof trackOrId === 'string' ? trackOrId : (trackOrId.providerTrackId || trackOrId.id);
    if (id) {
      this.memoryCache.delete(id);
      directStreamCache.delete(id);
      this.inFlightResolutions.delete(id);
      if (typeof window !== 'undefined' && Boolean((window as any).__TAURI_INTERNALS__ || (window as any).__TAURI__)) {
        import('@tauri-apps/api/core').then(({ invoke }) => {
          invoke('evict_resolve_cache', { target: id }).catch(() => {});
        }).catch(() => {});
      }
    }
    if (typeof trackOrId !== 'string') {
      trackOrId.streamUrl = undefined;
    }
  }

  public static isWarmupPaused = false;

  /**
   * Caches a stream URL across all ID aliases (id, providerTrackId, stripped ID)
   * so that fast backwards/forwards scrubbing or clicking Previous resolves in 0ms!
   */
  public static setMemoryCache(trackOrId: Track | string, url: string): void {
    if (!url) return;
    const now = Date.now();
    const id = typeof trackOrId === 'string' ? trackOrId : (trackOrId.providerTrackId || trackOrId.id);
    if (!id) return;
    const fullId = String(id);
    const cleanId = fullId.startsWith('yt-') ? fullId.slice(3) : fullId;
    this.memoryCache.set(fullId, { url, timestamp: now });
    this.memoryCache.set(cleanId, { url, timestamp: now });
    this.memoryCache.set(`yt-${cleanId}`, { url, timestamp: now });
    if (typeof trackOrId !== 'string') {
      if (trackOrId.id) this.memoryCache.set(trackOrId.id, { url, timestamp: now });
      if (trackOrId.providerTrackId) this.memoryCache.set(trackOrId.providerTrackId, { url, timestamp: now });
    }
  }

  /**
   * Osmosis Crossfade & Next-Track Prefetching
   * Prefetches only the immediate next track (queue[currentIndex + 1]) in the background
   * so the next track's stream URL is already sitting in memory cache for 0ms crossfade start.
   */
  public static warmupQueueStreams(queue: Track[], currentIndex: number): void {
    if (this.isWarmupPaused) return;
    if (!Array.isArray(queue) || currentIndex < 0) return;
    const next1 = queue[currentIndex + 1];
    if (next1) {
      const id1 = next1.providerTrackId || next1.id || '';
      if (!this.memoryCache.has(id1) && !this.inFlightResolutions.has(id1)) {
        this.getStreamForTrack(next1).catch(() => {});
      }
    }
  }

  /**
   * Decentralized Direct Stream Resolution
   * Bypasses localhost:3001 and resolves authentic 320kbps CDNs directly on the client.
   */
  public static async resolveDirectStream(track: Track, options?: { forceRefresh?: boolean }): Promise<StreamResolutionResult | null> {
    const trackId = track.providerTrackId || track.id || '';
    const title = track.title?.trim() || '';
    const artist = track.artist?.trim() || '';

    const isPreview = (url?: string) => {
      if (!url) return false;
      return (
        url.includes('itunes.apple.com') ||
        url.includes('audio-ssl.itunes') ||
        url.includes('mzstatic.com') ||
        url.includes('/preview') ||
        (url.endsWith('.m4a') && url.includes('apple'))
      );
    };

    const fullId = String(trackId);
    const rawId = String(track.id || '');
    const strippedYtId = fullId.startsWith('yt-') ? fullId.slice(3) : fullId;
    const hasValidYoutubeId =
      track.provider !== 'itunes' &&
      track.provider !== 'deezer' &&
      track.provider !== 'jiosaavn' &&
      !rawId.startsWith('itunes-') &&
      !fullId.startsWith('itunes-') &&
      !fullId.startsWith('dz-') &&
      !fullId.startsWith('jio-') &&
      !fullId.startsWith('gaana:') &&
      !fullId.startsWith('gaana-') &&
      !fullId.startsWith('deezer:') &&
      !fullId.startsWith('deezer-') &&
      !fullId.startsWith('tidal:') &&
      !fullId.startsWith('tidal-') &&
      !/^\d+$/.test(strippedYtId) &&
      /^[a-zA-Z0-9_-]{11}$/.test(strippedYtId);

    const isTauri = typeof window !== 'undefined' && Boolean((window as any).__TAURI_INTERNALS__ || (window as any).__TAURI__);

    // Stage 0: Check in-memory session cache (< 30 min old) with multi-key alias lookup (0ms instant return!)
    if (!options?.forceRefresh) {
      const idCandidates = [trackId, strippedYtId, `yt-${strippedYtId}`, track.id, track.providerTrackId].filter(Boolean) as string[];
      for (const cid of idCandidates) {
        if (this.memoryCache.has(cid)) {
          const cached = this.memoryCache.get(cid)!;
          if (Date.now() - cached.timestamp < GOOGLEVIDEO_URL_TTL_MS) {
            if (!isTauri || !cached.url.includes('googlevideo.com')) {
              return {
                streamUrl: cached.url,
                source: 'local-daemon',
                format: 'm4a/audio',
              };
            } else {
              this.memoryCache.delete(cid);
            }
          } else {
            this.memoryCache.delete(cid);
          }
        }
      }
    }

    // Stage 0.1: Clean any transient googlevideo URLs so stale tokens never leak into resolvers
    const sanitizedTrack = { ...track };
    if (sanitizedTrack.audioUrl && sanitizedTrack.audioUrl.includes('googlevideo.com')) {
      sanitizedTrack.audioUrl = undefined;
    }
    if (sanitizedTrack.streamUrl && sanitizedTrack.streamUrl.includes('googlevideo.com')) {
      sanitizedTrack.streamUrl = undefined;
    }

    // Stage 0.2: Direct JioSaavn CDN Check (capped to 3000ms for snappy YT fallback)
    const directCdnPromise = !ProviderCircuitBreaker.canExecute('jiosaavn')
      ? Promise.resolve(null)
      : withTimeout(
          (async () => {
            try {
              const { DirectMusicProvider } = await import('./DirectMusicProvider');
              const url = await DirectMusicProvider.resolveDirectAudioUrl(sanitizedTrack);
              if (url && !isPreview(url) && !url.includes('googlevideo.com')) {
                ProviderCircuitBreaker.recordSuccess('jiosaavn');
                return url;
              }
            } catch (e: any) {
              console.warn('[MELO Stream] JioSaavn direct resolution warning:', e?.message || e);
            }
            ProviderCircuitBreaker.recordFailure('jiosaavn');
            return null;
          })(),
          3000,
          null
        );

    let ytdlpUrl: string | null = null;
    let resolvedVideoId = hasValidYoutubeId ? strippedYtId : '';

    if (hasValidYoutubeId) {
      // Give fast JioSaavn 320k CDN an 1800ms head start before launching yt-dlp in parallel,
      // eliminating 5s sequential dead-wait on YT-only tracks while still skipping yt-dlp on hits!
      if (ProviderCircuitBreaker.canExecute('jiosaavn')) {
        const fastCdn = await withTimeout(directCdnPromise, 1800, null);
        if (fastCdn) {
          const playableUrl = (await toPlayableStreamUrl(fastCdn)) || fastCdn;
          if (trackId) this.memoryCache.set(trackId, { url: playableUrl, timestamp: Date.now() });
          return {
            streamUrl: playableUrl,
            source: 'jiosaavn-direct',
            format: 'mp4/320k',
          };
        }
      }

      // Launch yt-dlp alongside any remaining directCdnPromise (whichever succeeds first wins!)
      if (isTauri && ProviderCircuitBreaker.canExecute('ytdlp')) {
        const ytdlpPromise = withTimeout(
          (async () => {
            try {
              const { invoke } = await import('@tauri-apps/api/core');
              const res = await invoke<any>('resolve_ytdlp_stream', {
                videoId: strippedYtId,
                idOrUrl: strippedYtId,
                forceRefresh: Boolean(options?.forceRefresh),
              });
              const rawUrl = typeof res === 'string' ? res : res?.url;
              if (rawUrl && typeof rawUrl === 'string' && !isPreview(rawUrl)) {
                const playableUrl = await toPlayableStreamUrl(rawUrl);
                if (playableUrl) {
                  ProviderCircuitBreaker.recordSuccess('ytdlp');
                  if (trackId) this.memoryCache.set(trackId, { url: playableUrl, timestamp: Date.now() });
                  return playableUrl;
                }
              }
            } catch (err: any) {
              YoutubeStreamProvider.lastError = typeof err === 'string' ? err : err?.message || JSON.stringify(err);
              console.warn('[MELO Stream] Direct resolve_ytdlp_stream failed:', err?.message || err);
            }
            ProviderCircuitBreaker.recordFailure('ytdlp');
            return null;
          })(),
          12000,
          null
        );

        const raceWinner = await Promise.race<StreamResolutionResult | null>([
          directCdnPromise.then(async (fastCdn) => {
            if (!fastCdn) return null;
            const playableUrl = (await toPlayableStreamUrl(fastCdn)) || fastCdn;
            if (trackId) this.memoryCache.set(trackId, { url: playableUrl, timestamp: Date.now() });
            return {
              streamUrl: playableUrl,
              source: 'jiosaavn-direct' as const,
              format: 'mp4/320k',
            };
          }),
          ytdlpPromise.then((url) => {
            if (!url) return null;
            return {
              streamUrl: url,
              source: 'local-daemon' as const,
              format: 'm4a/audio',
            };
          }),
        ]);
        if (raceWinner) return raceWinner;

        ytdlpUrl = await ytdlpPromise;
        if (ytdlpUrl) {
          if (trackId) this.memoryCache.set(trackId, { url: ytdlpUrl, timestamp: Date.now() });
          return {
            streamUrl: ytdlpUrl,
            source: 'local-daemon',
            format: 'm4a/audio',
          };
        }
      }
    }

    // Stage 2: Fallback to Title + Artist search (for catalog tracks OR when direct YouTube ID failed/unavailable)
    const saavnSearchPromise = !ProviderCircuitBreaker.canExecute('jiosaavn')
      ? Promise.resolve(null)
      : withTimeout(
          (async () => {
            const url = await resolveSaavnDirectByTitleAndArtist(title, artist, Number(track.duration) || 0);
            if (url) {
              ProviderCircuitBreaker.recordSuccess('jiosaavn');
              return url;
            }
            ProviderCircuitBreaker.recordFailure('jiosaavn');
            return null;
          })(),
          3500,
          null
        );
    const lookupPromise = withTimeout(
      resolveBestYoutubeVideoIdForCatalogTrack(track),
      4000,
      ''
    );

    const [cdnUrl, saavnDirectUrl, bestVid] = await Promise.all([
      directCdnPromise,
      saavnSearchPromise,
      lookupPromise,
    ]);

    const winningCdn = cdnUrl || saavnDirectUrl;
    if (winningCdn) {
      const playableUrl = (await toPlayableStreamUrl(winningCdn)) || winningCdn;
      if (trackId) this.memoryCache.set(trackId, { url: playableUrl, timestamp: Date.now() });
      return {
        streamUrl: playableUrl,
        source: 'jiosaavn-direct',
        format: 'mp4/320k',
      };
    }

    resolvedVideoId = bestVid;
    if (isTauri && ProviderCircuitBreaker.canExecute('ytdlp')) {
      try {
        const { invoke } = await import('@tauri-apps/api/core');
        const cleanTitle = title.replace(/\s*\(From\s+[^)]+\)/i, '').replace(/\s*\[[^\]]*\]/g, '').trim();
        const primaryArtist = artist.split(/[,&/]/)[0].trim();
        // If direct video ID already failed, do not repeat it; use clean search query!
        const ytdlpTarget = (!hasValidYoutubeId && resolvedVideoId)
          ? resolvedVideoId
          : `ytsearch1:${cleanTitle} ${primaryArtist} official audio`.trim();
        const res = await withTimeout(
          invoke<any>('resolve_ytdlp_stream', {
            videoId: ytdlpTarget,
            idOrUrl: ytdlpTarget,
            forceRefresh: Boolean(options?.forceRefresh),
          }).catch((err: any) => {
            YoutubeStreamProvider.lastError = typeof err === 'string' ? err : err?.message || JSON.stringify(err);
            console.warn('[MELO Stream] Fallback resolve_ytdlp_stream failed:', err?.message || err);
            return null;
          }),
          20000,
          null
        );
        const rawUrl = typeof res === 'string' ? res : res?.url;
        if (rawUrl && typeof rawUrl === 'string' && !isPreview(rawUrl)) {
          const playableUrl = await toPlayableStreamUrl(rawUrl);
          if (playableUrl) {
            ytdlpUrl = playableUrl;
            ProviderCircuitBreaker.recordSuccess('ytdlp');
          } else {
            ProviderCircuitBreaker.recordFailure('ytdlp');
          }
        } else {
          ProviderCircuitBreaker.recordFailure('ytdlp');
        }
      } catch (err: any) {
        YoutubeStreamProvider.lastError = typeof err === 'string' ? err : err?.message || JSON.stringify(err);
        console.warn('[MELO Stream] Fallback resolve_ytdlp_stream unexpected error:', err?.message || err);
        ProviderCircuitBreaker.recordFailure('ytdlp');
      }
    }

    if (ytdlpUrl) {
      if (trackId) this.memoryCache.set(trackId, { url: ytdlpUrl, timestamp: Date.now() });
      return {
        streamUrl: ytdlpUrl,
        source: 'local-daemon',
        format: 'm4a/audio',
      };
    }

    // Stage 3: Piped / Invidious fallback using resolvedVideoId (race multiple instances with Promise.any)
    const targetVid = resolvedVideoId || (hasValidYoutubeId ? strippedYtId : '');
    if (targetVid && /^[a-zA-Z0-9_-]{11}$/.test(targetVid)) {
      const pipedInstances = [
        `https://pipedapi.kavin.rocks/streams/${targetVid}`,
        `https://api.piped.privacy.com.de/streams/${targetVid}`,
        `https://pipedapi.leptons.xyz/streams/${targetVid}`,
      ];

      try {
        const smartFetch = await getSmartFetch();
        const pipedFetchPromises = pipedInstances.map((instUrl) =>
          withTimeout(
            (async () => {
              const res = await smartFetch(instUrl, { signal: AbortSignal.timeout(4000) });
              if (!res.ok) throw new Error('Piped failed');
              const data = await res.json();
              const audioStream = data.audioStreams?.find(
                (s: any) => s.format === 'M4A' || s.mimeType?.includes('audio')
              );
              if (audioStream?.url) return audioStream.url as string;
              throw new Error('No audio stream in piped');
            })(),
            4000,
            null
          ).then((url) => {
            if (!url) throw new Error('Timeout or null');
            return url;
          })
        );

        const fastestPipedUrl = await promiseAny(pipedFetchPromises);
        if (fastestPipedUrl) {
          if (trackId) {
            this.memoryCache.set(trackId, {
              url: fastestPipedUrl,
              timestamp: Date.now(),
            });
          }
          return {
            streamUrl: fastestPipedUrl,
            source: 'invidious-direct',
            format: 'm4a/audio',
          };
        }
      } catch (err: any) {
        console.warn('[MELO Stream] Piped cloud stream race failed:', err?.message || err);
      }
    }

    // Fallback to valid direct audio URL (NEVER 30-second previews, NEVER raw googlevideo.com in Tauri)
    if (
      track.audioUrl &&
      track.audioUrl.startsWith('http') &&
      !isPreview(track.audioUrl) &&
      (!isTauri || !track.audioUrl.includes('googlevideo.com'))
    ) {
      return {
        streamUrl: track.audioUrl,
        source: 'backend-proxy',
      };
    }

    return null;
  }

  public static async getStreamForTrack(track: Track, options?: { forceRefresh?: boolean }): Promise<StreamResolutionResult | null> {
    const trackId = track.providerTrackId || track.id || '';
    YoutubeStreamProvider.lastError = '';

    if (options?.forceRefresh && trackId) {
      this.memoryCache.delete(trackId);
      this.inFlightResolutions.delete(trackId);
    }

    // Deduplicate concurrent in-flight resolutions for the same track
    if (!options?.forceRefresh && trackId) {
      const inFlight = this.inFlightResolutions.get(trackId);
      if (inFlight) {
        console.log('[MELO Stream] Joining in-flight resolution for track:', trackId);
        return inFlight;
      }
    }

    const resolutionPromise = (async (): Promise<StreamResolutionResult | null> => {
      const isTauri = typeof window !== 'undefined' && Boolean((window as any).__TAURI_INTERNALS__ || (window as any).__TAURI__);

      // 0. Check Local LRU Audio Disk Cache first (< 50ms instant load!)
      if (!options?.forceRefresh && isTauri && trackId) {
        try {
          const { invoke, convertFileSrc } = await import('@tauri-apps/api/core');
          const diskPath = await invoke<string | null>('get_cached_audio_path', { trackId });
          if (diskPath) {
            const streamUrl = convertFileSrc(diskPath);
            return {
              streamUrl,
              source: 'offline-cache',
              format: 'audio/disk-cache',
            };
          }
        } catch {}
      }

      console.log('[MELO Stream] === getStreamForTrack START ===', {
        trackId,
        title: track.title,
        artist: track.artist,
        duration: track.duration,
        audioUrl: track.audioUrl ? track.audioUrl.slice(0, 50) + '...' : undefined,
      });

      if (!options?.forceRefresh) {
        const fullId = String(trackId);
        const strippedYtId = fullId.startsWith('yt-') ? fullId.slice(3) : fullId;
        const idCandidates = [trackId, strippedYtId, `yt-${strippedYtId}`, track.id, track.providerTrackId].filter(Boolean) as string[];
        for (const cid of idCandidates) {
          if (this.memoryCache.has(cid)) {
            const cached = this.memoryCache.get(cid)!;
            if (Date.now() - cached.timestamp < GOOGLEVIDEO_URL_TTL_MS) {
              if (!isTauri || !cached.url.includes('googlevideo.com')) {
                console.log('[MELO Stream] Returning memory cached stream in 0ms:', cached.url.slice(0, 60));
                return {
                  streamUrl: cached.url,
                  source: 'local-daemon',
                };
              } else {
                this.memoryCache.delete(cid);
              }
            } else {
              this.memoryCache.delete(cid);
            }
          }
        }
      }
      const result = await this.resolveStream(track, options);
      if (result?.streamUrl) {
        console.log('[MELO Stream] resolveStream SUCCEEDED with source:', result.source, 'url:', result.streamUrl.slice(0, 70));
        return result;
      }

      console.warn('[MELO Stream] resolveStream returned null/empty, attempting last-resort SoundCloud fallback...');

      // Last-resort SoundCloud fallback if everything else returned null
      if (isTauri && ProviderCircuitBreaker.canExecute('soundcloud')) {
        try {
          const { invoke } = await import('@tauri-apps/api/core');
          const cleanTitle = (track.title || '').replace(/\s*\(From\s+[^)]+\)/i, '').replace(/\s*\[[^\]]*\]/g, '').trim();
          const primaryArtist = (track.artist || '').split(/[,&/]/)[0].trim();
          if (cleanTitle) {
            const scQuery = `scsearch1:${cleanTitle} ${primaryArtist}`.trim();
            console.log('[MELO Stream] Trying SoundCloud fallback query:', scQuery);
            const scRes = await withTimeout(
              invoke<any>('resolve_ytdlp_stream', { videoId: scQuery, idOrUrl: scQuery }),
              15000,
              ''
            );
            const rawScUrl = typeof scRes === 'string' ? scRes : scRes?.url;
            if (rawScUrl && typeof rawScUrl === 'string') {
              const scUrl = await toPlayableStreamUrl(rawScUrl);
              if (scUrl) {
                console.log('[MELO Stream] SoundCloud fallback SUCCEEDED:', scUrl.slice(0, 70));
                ProviderCircuitBreaker.recordSuccess('soundcloud');
                if (trackId) this.memoryCache.set(trackId, { url: scUrl, timestamp: Date.now() });
                return {
                  streamUrl: scUrl,
                  source: 'local-daemon',
                  format: 'mp3/sc',
                };
              }
            }
            ProviderCircuitBreaker.recordFailure('soundcloud');
          }
        } catch (err: any) {
          ProviderCircuitBreaker.recordFailure('soundcloud');
          YoutubeStreamProvider.lastError = typeof err === 'string' ? err : err?.message || JSON.stringify(err);
          console.warn('[YoutubeStreamProvider] Last-resort SoundCloud fallback in getStreamForTrack failed:', err);
        }
      }

      if (!YoutubeStreamProvider.lastError) {
        YoutubeStreamProvider.lastError = 'No stream found in any provider';
      }
      console.error('[MELO Stream] === ALL RESOLUTION TIERS FAILED === for track:', track.title, 'Reason:', YoutubeStreamProvider.lastError);
      return null;
    })();

    if (trackId && !options?.forceRefresh) {
      this.inFlightResolutions.set(trackId, resolutionPromise);
    }

    try {
      return await resolutionPromise;
    } finally {
      if (trackId) {
        this.inFlightResolutions.delete(trackId);
      }
    }
  }

  /**
   * Resolves the highest quality audio stream for a given track with zero dead-hop overhead
   */
  public static async resolveStream(track: Track, options?: { forceRefresh?: boolean }): Promise<StreamResolutionResult | null> {
    const trackId = track.providerTrackId || track.id;
    if (!trackId) return null;

    // 0. High-speed In-Memory Cache (< 1ms instant stream return if fresh < 25 min)
    if (!options?.forceRefresh) {
      const memCached = this.memoryCache.get(trackId);
      if (memCached && Date.now() - memCached.timestamp < GOOGLEVIDEO_URL_TTL_MS) {
        return {
          streamUrl: memCached.url,
          source: 'local-daemon',
        };
      }
    }

    // 1. Offline Cache Check (0ms latency, zero network required)
    try {
      const cachedBlobUrl = await getCachedAudioBlobUrl(trackId);
      if (cachedBlobUrl) {
        return {
          streamUrl: cachedBlobUrl,
          source: 'offline-cache',
        };
      }
    } catch {}

    // 2. Direct 320kbps CDN Resolution (Decentralized Serverless First - 100% Standalone)
    if (useOfflineModeStore.getState().effectiveOfflineMode) {
      return null;
    }

    let direct: StreamResolutionResult | null = null;
    try {
      direct = await this.resolveDirectStream(track, options);
      if (direct?.streamUrl) {
        this.memoryCache.set(trackId, { url: direct.streamUrl, timestamp: Date.now() });
        return direct;
      }
    } catch (e) {
      console.warn('[YoutubeStreamProvider] Direct resolution check failed:', e);
    }

    // 3. Fallback to Local/Cloud Backend Proxy if available (WEB ONLY)
    const isTauri = typeof window !== 'undefined' && Boolean((window as any).__TAURI_INTERNALS__ || (window as any).__TAURI__);
    if (isTauri) {
      // Run SoundCloud (scsearch1:) last-resort fallback before giving up
      const cleanTitle = (track.title || '').replace(/\s*\(From\s+[^)]+\)/i, '').replace(/\s*\[[^\]]*\]/g, '').trim();
      const primaryArtist = (track.artist || '').split(/[,&/]/)[0].trim();
      if (cleanTitle) {
        try {
          const { invoke } = await import('@tauri-apps/api/core');
          const scQuery = `scsearch1:${cleanTitle} ${primaryArtist}`.trim();
          const scRes = await withTimeout(
            invoke<any>('resolve_ytdlp_stream', { videoId: scQuery, idOrUrl: scQuery }),
            15000,
            ''
          );
          const rawScUrl = typeof scRes === 'string' ? scRes : scRes?.url;
          if (rawScUrl && typeof rawScUrl === 'string') {
            const scUrl = await toPlayableStreamUrl(rawScUrl);
            if (scUrl) {
              if (trackId) this.memoryCache.set(trackId, { url: scUrl, timestamp: Date.now() });
              return {
                streamUrl: scUrl,
                source: 'local-daemon',
                format: 'mp3/sc',
              };
            }
          }
        } catch (e) {
          console.warn('[YoutubeStreamProvider] SoundCloud fallback in resolveStream failed:', e);
        }
      }
      return direct || null;
    }

    const apiUrl = this.getBaseApiUrl();
    const queryParams = new URLSearchParams();
    if (track.title) queryParams.set('title', track.title);
    if (track.artist) queryParams.set('artist', track.artist);
    const queryString = queryParams.toString() ? `?${queryParams.toString()}` : '';
    const proxyUrl = `${apiUrl}/music/proxy/youtube/${encodeURIComponent(trackId)}${queryString}`;

    // Background warmup
    try {
      fetch(`${apiUrl}/music/proxy/youtube/${encodeURIComponent(trackId)}/prefetch`, {
        method: 'GET',
        signal: AbortSignal.timeout(1500),
      }).catch(() => {});
    } catch {}

    return {
      streamUrl: proxyUrl,
      source: 'backend-proxy',
      format: 'opus/webm',
    };
  }
}

export const warmupQueueStreams = (queue: Track[], currentIndex: number) =>
  YoutubeStreamProvider.warmupQueueStreams(queue, currentIndex);

export const invalidateCachedStream = (track: Track | null) =>
  YoutubeStreamProvider.invalidateCachedStream(track);

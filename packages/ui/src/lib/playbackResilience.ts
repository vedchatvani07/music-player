/**
 * Pure playback resilience primitives shared by the desktop audio engine.
 * These classes are DOM-free so they can be unit-tested under Node.
 */

export const PROVIDER_TIMEOUT_MS = 5000;
export const INNERTUBE_CLIENT_COOLDOWN_MS = 90_000;
export const LOSSLESS_ADDON_COOLDOWN_MS = 45_000;
export const GOOGLEVIDEO_URL_TTL_MS = 15 * 60 * 1000;
export const STALL_INITIAL_MS = 6000;
export const STALL_MID_TRACK_MS = 8000;
export const STALL_MIN_PROGRESS_MS = 250;
export const MAX_STALL_RECOVERIES = 2;
export const MAX_CONSECUTIVE_PLAYBACK_FAILURES = 2;
export const PLAYBACK_SUCCESS_RESET_MS = 2000;

export const PLAYBACK_INTERRUPTED_MESSAGE = 'Playback interrupted — Retry';

/** Tracks consecutive failures and trips after 2 failures. */
export class ConsecutiveFailureBreaker {
  public consecutiveFailures = 0;
  private lastSuccessAt = 0;

  public recordAudioProgress(playingMs: number): void {
    if (playingMs >= PLAYBACK_SUCCESS_RESET_MS) {
      this.consecutiveFailures = 0;
    }
  }

  public recordSuccess(): void {
    this.consecutiveFailures = 0;
  }

  public recordFailure(): { count: number; tripped: boolean; message: string | null } {
    this.consecutiveFailures += 1;
    const tripped = this.consecutiveFailures >= MAX_CONSECUTIVE_PLAYBACK_FAILURES;
    return {
      count: this.consecutiveFailures,
      tripped,
      message: tripped ? PLAYBACK_INTERRUPTED_MESSAGE : null,
    };
  }

  public reset(): void {
    this.consecutiveFailures = 0;
  }

  public markSuccessTime(now = Date.now()): void {
    this.lastSuccessAt = now;
  }

  public canResetFromTime(now = Date.now()): boolean {
    return this.lastSuccessAt > 0 && now - this.lastSuccessAt >= PLAYBACK_SUCCESS_RESET_MS;
  }
}

export interface ProviderCooldownEntry {
  until: number;
  failures: number;
}

/** Temporary cooldown store (30-60s, 45s for lossless addon), never permanent. */
export class ProviderCooldownStore {
  private entries = new Map<string, ProviderCooldownEntry>();
  constructor(private readonly now: () => number = () => Date.now()) {}

  public put(provider: string, durationMs = 30_000): void {
    const clamped = Math.max(30_000, Math.min(60_000, durationMs));
    const prev = this.entries.get(provider);
    this.entries.set(provider, { until: this.now() + clamped, failures: (prev?.failures || 0) + 1 });
  }

  public putLosslessAddon(): void {
    this.entries.set('lossless_addon', {
      until: this.now() + LOSSLESS_ADDON_COOLDOWN_MS,
      failures: (this.entries.get('lossless_addon')?.failures || 0) + 1,
    });
  }

  public isCoolingDown(provider: string): boolean {
    const e = this.entries.get(provider);
    if (!e) return false;
    if (this.now() >= e.until) {
      this.entries.delete(provider);
      return false;
    }
    return true;
  }

  public clear(provider: string): void {
    this.entries.delete(provider);
  }

  public clearAll(): void {
    this.entries.clear();
  }

  public snapshot(): Record<string, number> {
    const out: Record<string, number> = {};
    for (const [k, v] of this.entries.entries()) out[k] = v.until;
    return out;
  }
}

/** Rotates InnerTube client profiles on 403/429/UNPLAYABLE/LOGIN_REQUIRED. */
export class InnerTubeClientRotator {
  private cooldowns: ProviderCooldownStore;
  private index = 0;
  private clients: string[];

  constructor(
    clients: string[] = ['WEB_REMIX', 'ANDROID_MUSIC', 'IOS_MUSIC', 'TVHTML5'],
    cooldowns: ProviderCooldownStore = new ProviderCooldownStore(),
    private readonly now: () => number = () => Date.now()
  ) {
    this.clients = clients.slice();
    this.cooldowns = cooldowns;
  }

  public getActiveClient(): string | null {
    const healthy = this.clients.filter((c) => !this.cooldowns.isCoolingDown(c));
    if (healthy.length === 0) return null;
    if (!healthy.includes(this.clients[this.index])) {
      this.index = this.clients.indexOf(healthy[0]);
    }
    return healthy[0];
  }

  public isRetryableStatus(status: number, reason?: string): boolean {
    if (status === 403 || status === 429) return true;
    const r = String(reason || '').toUpperCase();
    return r.includes('UNPLAYABLE') || r.includes('LOGIN_REQUIRED');
  }

  /** Marks the failing client on 90s cooldown and rotates to next healthy client. */
  public markFailure(client: string = this.getActiveClient() || this.clients[0]): string | null {
    this.cooldowns.put(client, INNERTUBE_CLIENT_COOLDOWN_MS);
    const next = this.clients.find((c) => !this.cooldowns.isCoolingDown(c)) || null;
    if (next) this.index = this.clients.indexOf(next);
    return next;
  }

  public resetCooldowns(): void {
    this.cooldowns.clearAll();
    this.index = 0;
  }

  public getCooldownStore(): ProviderCooldownStore {
    return this.cooldowns;
  }
}

/** Deduplicates concurrent resolveStream(trackId) calls. */
export class InFlightResolver {
  private inFlight = new Map<string, Promise<any>>();

  public resolve<T>(key: string, fn: () => Promise<T>): Promise<T> {
    const existing = this.inFlight.get(key);
    if (existing) return existing as Promise<T>;
    const promise = (async () => {
      try {
        return await fn();
      } finally {
        this.inFlight.delete(key);
      }
    })();
    this.inFlight.set(key, promise);
    return promise;
  }

  public get size(): number {
    return this.inFlight.size;
  }

  public clear(): void {
    this.inFlight.clear();
  }
}

export interface SequentialProvider<T> {
  name: string;
  resolve: (forceRefresh: boolean, timeoutMs: number) => Promise<T | null>;
}

/** Runs providers strictly sequentially with a 5s timeout each. */
export async function resolveSequentially<T>(
  providers: SequentialProvider<T>[],
  options: { forceRefresh?: boolean; timeoutMs?: number; cooldowns?: ProviderCooldownStore } = {}
): Promise<{ value: T | null; errors: string[] }> {
  const timeoutMs = options.timeoutMs ?? PROVIDER_TIMEOUT_MS;
  const errors: string[] = [];
  for (const provider of providers) {
    if (options.cooldowns?.isCoolingDown(provider.name)) {
      errors.push(`${provider.name}: cooling down`);
      continue;
    }
    try {
      const value = await Promise.race<T | null>([
        provider.resolve(Boolean(options.forceRefresh), timeoutMs),
        new Promise<null>((_, reject) => {
          setTimeout(() => reject(new Error(`${provider.name} timeout after ${timeoutMs}ms`)), timeoutMs);
        }),
      ]);
      if (value) return { value, errors };
      errors.push(`${provider.name}: empty`);
    } catch (err: any) {
      errors.push(`${provider.name}: ${err?.message || 'failed'}`);
    }
  }
  return { value: null, errors };
}

/** Registry with resetNetworkTransport callback for every provider. */
export class NetworkTransportRegistry {
  private resetters: Array<() => void> = [];
  private generators: Array<() => void> = [];
  public resetCount = 0;

  public register(resetter: () => void): void {
    this.resetters.push(resetter);
  }

  public registerGenerator(generator: () => void): void {
    this.generators.push(generator);
  }

  public resetNetworkTransport(): void {
    this.resetCount += 1;
    for (const g of this.generators) {
      try {
        g();
      } catch {}
    }
    for (const r of this.resetters) {
      try {
        r();
      } catch {}
    }
  }
}

export const networkTransportRegistry = new NetworkTransportRegistry();

export interface StallSample {
  now: number;
  currentTimeSec: number;
  isPlaying: boolean;
  isBuffering?: boolean;
  hasTrack: boolean;
  isMidTrack?: boolean;
}

/** Hard buffering stall watchdog: 6s initial / 8s mid-track with <250ms progress. */
export class StallWatchdog {
  private lastProgressAt = 0;
  private lastTimeSec = -1;
  private attempts = 0;
  private active = false;

  constructor(
    private readonly onRecover: (attempt: number) => void | Promise<void>,
    private readonly onExhausted?: () => void,
    private readonly now: () => number = () => Date.now()
  ) {}

  public reset(): void {
    this.lastProgressAt = 0;
    this.lastTimeSec = -1;
    this.attempts = 0;
    this.active = false;
  }

  public resetAttempts(): void {
    this.attempts = 0;
    this.active = false;
    this.lastProgressAt = 0;
    this.lastTimeSec = -1;
  }

  public getAttempts(): number {
    return this.attempts;
  }

  public sample(s: StallSample): boolean {
    if (!s.hasTrack || (!s.isPlaying && !s.isBuffering)) {
      this.active = false;
      return false;
    }
    if (!this.active) {
      this.active = true;
      this.lastProgressAt = s.now;
      this.lastTimeSec = s.currentTimeSec;
      return false;
    }
    const deltaMs = Math.abs(s.currentTimeSec - this.lastTimeSec) * 1000;
    if (deltaMs >= STALL_MIN_PROGRESS_MS) {
      this.lastTimeSec = s.currentTimeSec;
      this.lastProgressAt = s.now;
      this.attempts = 0;
      this.active = false;
      return false;
    }
    const threshold = s.isMidTrack ? STALL_MID_TRACK_MS : STALL_INITIAL_MS;
    if (s.now - this.lastProgressAt >= threshold) {
      if (this.attempts >= MAX_STALL_RECOVERIES) {
        this.lastProgressAt = s.now;
        this.onExhausted?.();
        return false;
      }
      this.attempts += 1;
      this.lastProgressAt = s.now;
      this.onRecover(this.attempts);
      return true;
    }
    return false;
  }
}

/** Smooth volume ramp helper: 50ms tick, only update when delta >= 0.01. */
export function computeRampVolume(delta: number, from: number, to: number, easing: 'linear' | 'equalPower' = 'linear'): number {
  const t = Math.max(0, Math.min(1, delta));
  if (easing === 'equalPower') {
    const angle = t * Math.PI * 0.5;
    return from + (to - from) * Math.sin(angle);
  }
  return from + (to - from) * t;
}

export function shouldApplyVolume(current: number, next: number): boolean {
  return Math.abs(next - current) >= 0.01;
}

export function isRecoverableMediaStatus(status: number): boolean {
  return status === 403 || status === 410;
}

export function isGoogleVideoUrl(url: string): boolean {
  return /googlevideo\.com/i.test(String(url || ''));
}

export function isStreamUrlFresh(createdAt: number, now: number, ttlMs = GOOGLEVIDEO_URL_TTL_MS): boolean {
  return now - createdAt < ttlMs;
}

export function getStandbyLookaheadSeconds(params: {
  isLocal: boolean;
  crossfadeSeconds: number;
  remainingSeconds: number;
}): boolean {
  const window = params.isLocal ? params.crossfadeSeconds + 2 : Math.max(20, params.crossfadeSeconds + 12);
  return params.remainingSeconds <= window;
}

export const LONG_PAUSE_INVALIDATION_MS = 25_000;

export const AUTH_BOUNDARY_OFFSET_BYTES = 1_048_576; // 1 MiB
export const AUTH_BOUNDARY_PROBE_BYTES = 16 * 1024; // 16 KiB
export const AUTH_BOUNDARY_PROBE_TIMEOUT_MS = 6000;
export const HEDGED_SLOW_START_MS = 1500;

/**
 * Raw query-string surgery that strips any existing `range=` param and appends
 * `&range=start-end` without re-encoding signed `sig`, `sparams`, `lsig`, or `n` params.
 */
export function withRawRangeQuery(url: string, start: number, end: number): string {
  const s = Math.max(0, Math.floor(start));
  const e = Math.max(s, Math.floor(end));
  let cleaned = url.replace(/([?&])range=[^&]*&?/g, (_match, prefix: string) =>
    prefix === '?' ? '?' : '&'
  );
  cleaned = cleaned.replace(/[?&]+$/, '').replace(/\?&+/, '?');
  const sep = cleaned.includes('?') ? '&' : '?';
  return `${cleaned}${sep}range=${s}-${e}`;
}

export function extractRawClenFromUrl(url: string): number | null {
  const match = /[?&]clen=(\d+)/.exec(url);
  if (!match) return null;
  const parsed = Number(match[1]);
  return Number.isFinite(parsed) && parsed > 0 ? parsed : null;
}

export function computeAuthBoundaryProbeRange(
  url: string,
  contentLength?: number | null
): { start: number; end: number } {
  const clen =
    contentLength && isFinite(contentLength) && contentLength > 0
      ? contentLength
      : extractRawClenFromUrl(url);
  if (clen && clen < AUTH_BOUNDARY_OFFSET_BYTES) {
    if (clen <= AUTH_BOUNDARY_PROBE_BYTES) {
      return { start: 0, end: Math.max(0, clen - 1) };
    }
    return { start: clen - AUTH_BOUNDARY_PROBE_BYTES, end: clen - 1 };
  }
  return {
    start: AUTH_BOUNDARY_OFFSET_BYTES,
    end: AUTH_BOUNDARY_OFFSET_BYTES + AUTH_BOUNDARY_PROBE_BYTES - 1,
  };
}

/**
 * Races a primary stream attempt and launches a backup attempt in parallel after 1.5s
 * if primary has not resolved, cancelling the slower loser via AbortController.
 */
export async function raceWithHedgedSlowStart<T>(
  runPrimary: (signal: AbortSignal) => Promise<T | null>,
  runBackup: (signal: AbortSignal) => Promise<T | null>,
  hedgeDelayMs = HEDGED_SLOW_START_MS
): Promise<T | null> {
  const primaryCtrl = new AbortController();
  const backupCtrl = new AbortController();
  let backupStarted = false;
  let hedgeTimer: ReturnType<typeof setTimeout> | null = null;

  return new Promise<T | null>((resolve) => {
    let settled = false;
    let remaining = 2;

    const finish = (val: T | null, winner: 'primary' | 'backup' | 'none') => {
      if (settled) return;
      settled = true;
      if (hedgeTimer) clearTimeout(hedgeTimer);
      if (winner === 'primary') {
        backupCtrl.abort();
      } else if (winner === 'backup') {
        primaryCtrl.abort();
      } else {
        primaryCtrl.abort();
        backupCtrl.abort();
      }
      resolve(val);
    };

    const startBackup = () => {
      if (backupStarted || settled) return;
      backupStarted = true;
      Promise.resolve(runBackup(backupCtrl.signal))
        .then((val) => {
          if (val !== null && val !== undefined) {
            finish(val, 'backup');
            return;
          }
          remaining -= 1;
          if (remaining <= 0) finish(null, 'none');
        })
        .catch(() => {
          remaining -= 1;
          if (remaining <= 0) finish(null, 'none');
        });
    };

    hedgeTimer = setTimeout(startBackup, hedgeDelayMs);

    Promise.resolve(runPrimary(primaryCtrl.signal))
      .then((val) => {
        if (val !== null && val !== undefined) {
          finish(val, 'primary');
          return;
        }
        remaining -= 1;
        if (!backupStarted) {
          startBackup();
        } else if (remaining <= 0) {
          finish(null, 'none');
        }
      })
      .catch(() => {
        remaining -= 1;
        if (!backupStarted) {
          startBackup();
        } else if (remaining <= 0) {
          finish(null, 'none');
        }
      });
  });
}

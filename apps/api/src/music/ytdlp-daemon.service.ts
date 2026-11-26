import {
  Injectable,
  Logger,
  OnModuleInit,
  OnModuleDestroy,
} from '@nestjs/common';
import { spawn, ChildProcess } from 'child_process';
import * as path from 'path';
import * as fs from 'fs';
import { Agent } from 'undici';

export const keepAliveAgent = new Agent({
  keepAliveTimeout: 60000,
  keepAliveMaxTimeout: 120000,
  pipelining: 1,
});

export interface CachedStream {
  url: string;
  headers: Record<string, string>;
  expiresAt: number;
  firstChunk?: Buffer;
  firstChunkHeaders?: Record<string, string>;
  totalLength?: number;
}

export const ANDROID_HEADERS: Record<string, string> = {
  'User-Agent':
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/146.0.0.0 Safari/537.36',
  Accept: 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
  'Accept-Language': 'en-us,en;q=0.5',
  'Sec-Fetch-Mode': 'navigate',
};

type PendingRequest = {
  resolvers: Array<(res: CachedStream | null) => void>;
  rejecters: Array<(err: Error) => void>;
  timer: NodeJS.Timeout;
};

@Injectable()
export class YtDlpDaemonService implements OnModuleInit, OnModuleDestroy {
  private readonly logger = new Logger(YtDlpDaemonService.name);
  readonly cache = new Map<string, CachedStream>();

  private proc: ChildProcess | null = null;
  private isReady = false;
  private pending = new Map<string, PendingRequest>();
  private readonly queue: Array<{ id: string; priority: 'HIGH' | 'LOW'; url?: string }> = []; // Items waiting for daemon to be ready
  private lineBuf = '';
  private destroyed = false;
  private restartTimer: NodeJS.Timeout | null = null;
  private activePrefetches = 0;
  private readonly cacheFilePath = path.join(
    process.cwd(),
    '.cache',
    'stream_cache.json',
  );
  private saveDebounceTimer: NodeJS.Timeout | null = null;

  onModuleInit() {
    this.loadPersistentCache();
    this.startDaemon();
  }

  onModuleDestroy() {
    this.destroyed = true;
    if (this.restartTimer) clearTimeout(this.restartTimer);
    if (this.saveDebounceTimer) clearTimeout(this.saveDebounceTimer);
    if (this.proc) this.proc.kill();
  }

  private loadPersistentCache() {
    try {
      if (fs.existsSync(this.cacheFilePath)) {
        const raw = fs.readFileSync(this.cacheFilePath, 'utf-8');
        const data = JSON.parse(raw);
        const now = Date.now();
        let loaded = 0;
        for (const [id, entry] of Object.entries<any>(data)) {
          if (entry && entry.expiresAt && entry.expiresAt > now) {
            this.cache.set(id, {
              url: entry.url,
              headers: entry.headers || { ...ANDROID_HEADERS },
              expiresAt: entry.expiresAt,
              totalLength: entry.totalLength,
            });
            loaded++;
          }
        }
        this.logger.log(
          `[YtDlpDaemon] Loaded ${loaded} active cached streams from disk`,
        );
      }
    } catch (e: any) {
      this.logger.warn(
        `[YtDlpDaemon] Failed to load persistent stream cache: ${e.message}`,
      );
    }
  }

  public setStreamCache(id: string, entry: CachedStream): void {
    this.cache.set(id, entry);
    this.scheduleSaveCache();
    this.bufferFirstChunk(entry).catch(() => {});
  }

  public scheduleSaveCache() {
    if (this.saveDebounceTimer) return;
    this.saveDebounceTimer = setTimeout(() => {
      this.saveDebounceTimer = null;
      try {
        const dir = path.dirname(this.cacheFilePath);
        if (!fs.existsSync(dir)) {
          fs.mkdirSync(dir, { recursive: true });
        }
        const now = Date.now();
        const serializable: Record<string, any> = {};
        for (const [id, entry] of this.cache.entries()) {
          if (entry.expiresAt > now) {
            serializable[id] = {
              url: entry.url,
              headers: entry.headers,
              expiresAt: entry.expiresAt,
              totalLength: entry.totalLength,
            };
          }
        }
        fs.writeFileSync(
          this.cacheFilePath,
          JSON.stringify(serializable),
          'utf-8',
        );
      } catch (e: any) {
        this.logger.warn(
          `[YtDlpDaemon] Failed to save persistent stream cache: ${e.message}`,
        );
      }
    }, 1500);
  }

  private startDaemon() {
    if (this.destroyed || (this.proc && !this.proc.killed)) return;

    this.logger.log('Starting Python yt-dlp daemon process...');
    const candidates = [
      path.resolve(__dirname, 'ytdlp-daemon.py'),
      path.resolve(__dirname, '..', '..', 'src', 'music', 'ytdlp-daemon.py'),
      path.resolve(process.cwd(), 'apps', 'api', 'src', 'music', 'ytdlp-daemon.py'),
      path.resolve(process.cwd(), 'src', 'music', 'ytdlp-daemon.py'),
      path.resolve(__dirname, '..', '..', '..', 'apps', 'api', 'src', 'music', 'ytdlp-daemon.py'),
    ];

    const scriptPath = candidates.find((cand) => fs.existsSync(cand));

    // Ensure the script exists
    if (!scriptPath) {
      this.logger.error(`Daemon script not found. Searched candidates: ${candidates.join(', ')}`);
      return;
    }

    this.logger.log(`Found yt-dlp daemon script at: ${scriptPath}`);
    this.isReady = false;
    this.proc = spawn('python', [scriptPath], {
      // stdio: ['pipe', 'pipe', 'pipe']
    });

    this.lineBuf = '';

    this.proc.stdout!.on('data', (data: Buffer) => {
      this.lineBuf += data.toString();
      let nl: number;
      while ((nl = this.lineBuf.indexOf('\n')) >= 0) {
        const line = this.lineBuf.slice(0, nl).trim();
        this.lineBuf = this.lineBuf.slice(nl + 1);
        if (!line) continue;

        if (line === 'READY') {
          this.isReady = true;
          this.logger.log('Python yt-dlp daemon is READY. Flushing queue...');
          this.flushQueue();
          continue;
        }

        const parts = line.split('|');
        if (parts.length < 2) continue;
        const id = parts[0].trim();
        const urlOrStatus = parts[1].trim();
        const extra = parts.slice(2).join('|').trim();

        const p = this.pending.get(id);
        if (p) {
          this.pending.delete(id);
          clearTimeout(p.timer);

          if (id === 'ERROR' || urlOrStatus === 'ERROR') {
            const errMsg = extra || urlOrStatus;
            this.logger.error(`[YtDlpDaemon] Python Error for ${id}: ${errMsg}`);
            p.resolvers.forEach((resolve) => resolve(null));
            continue;
          }

          if (urlOrStatus.startsWith('http')) {
            let expiresAt = Date.now() + 2 * 60 * 60 * 1000;
            try {
              const expireParam = new URL(urlOrStatus).searchParams.get(
                'expire',
              );
              if (expireParam)
                expiresAt = parseInt(expireParam, 10) * 1000 - 5 * 60 * 1000;
            } catch {}

            let parsedHeaders = { ...ANDROID_HEADERS };
            if (extra) {
              try {
                parsedHeaders = { ...parsedHeaders, ...JSON.parse(extra) };
              } catch {}
            }

            const entry: CachedStream = {
              url: urlOrStatus,
              headers: parsedHeaders,
              expiresAt,
            };
            this.cache.set(id, entry);
            this.scheduleSaveCache();
            this.logger.log(`[YtDlpDaemon] Successfully extracted ${id}`);
            p.resolvers.forEach((resolve) => resolve(entry));
            this.bufferFirstChunk(entry).catch(() => {});
          } else {
            this.logger.warn(
              `[YtDlpDaemon] Extraction failed for ${id}: ${urlOrStatus}`,
            );
            p.resolvers.forEach((resolve) => resolve(null));
          }
        }
      }
    });

    this.proc.stderr!.on('data', (data: Buffer) => {
      const msg = data.toString().trim();
      if (msg) this.logger.warn(`[YtDlpDaemon stderr] ${msg}`);
    });

    this.proc.on('exit', (code) => {
      this.logger.warn(
        `[YtDlpDaemon] Process exited with code ${code}, restarting in 1s...`,
      );
      this.isReady = false;

      // Reject all pending
      for (const [id, p] of this.pending) {
        clearTimeout(p.timer);
        p.rejecters.forEach((reject) =>
          reject(new Error(`yt-dlp daemon restarted (was processing ${id})`)),
        );
      }
      this.pending.clear();
      this.proc = null;

      if (!this.destroyed) {
        this.restartTimer = setTimeout(() => this.startDaemon(), 1000);
      }
    });
  }

  private flushQueue() {
    while (this.queue.length > 0 && this.isReady && this.proc) {
      const item = this.queue.shift()!;
      try {
        const target = item.url || (item.id.startsWith('http') || item.id.startsWith('scsearch') ? item.id : `https://www.youtube.com/watch?v=${item.id}`);
        this.proc.stdin!.write(
          `${item.priority}|${item.id}|${target}\n`,
        );
      } catch (e: any) {
        this.logger.error(`[YtDlpDaemon] stdin write failed: ${e.message}`);
      }
    }
  }

  /** Buffers the first 256KB of the stream into Node.js memory for sub-15ms TTFB */
  async bufferFirstChunk(entry: CachedStream): Promise<void> {
    if (entry.firstChunk || !entry.url) return;
    try {
      const upstreamRes = await fetch(entry.url, {
        headers: {
          ...entry.headers,
          Range: 'bytes=0-262143',
        },
        // @ts-ignore
        dispatcher: keepAliveAgent,
      });

      if (upstreamRes.ok || upstreamRes.status === 206) {
        const arrayBuf = await upstreamRes.arrayBuffer();
        entry.firstChunk = Buffer.from(arrayBuf);
        entry.firstChunkHeaders = {};
        upstreamRes.headers.forEach((val, key) => {
          if (
            ['content-type', 'content-range', 'accept-ranges'].includes(
              key.toLowerCase(),
            )
          ) {
            entry.firstChunkHeaders![key.toLowerCase()] = val;
          }
        });
        const contentRange = upstreamRes.headers.get('content-range');
        if (contentRange) {
          const match = contentRange.match(/\/(\d+)$/);
          if (match) entry.totalLength = parseInt(match[1], 10);
        }
        this.logger.debug(
          `Buffered first ${entry.firstChunk.length} bytes for ${entry.url.slice(0, 30)}`,
        );
      }
    } catch (e: any) {
      this.logger.debug(`Failed to buffer first chunk: ${e.message}`);
    }
  }

  /** Background prefetch — silently resolves with LOW priority and buffers first chunk without blocking callers */
  prefetch(videoId: string): Promise<CachedStream | null> {
    if (!videoId) return Promise.resolve(null);
    const existing = this.cache.get(videoId);
    if (existing) {
      if (!existing.firstChunk) {
        this.bufferFirstChunk(existing).catch(() => {});
      }
      return Promise.resolve(existing);
    }

    this.logger.log(
      `[YtDlpDaemon] Prefetching (LOW priority) stream for: ${videoId}`,
    );
    return this.resolve(videoId, 'LOW')
      .then(async (entry) => {
        if (entry) await this.bufferFirstChunk(entry);
        return entry;
      })
      .catch(() => null);
  }

  /** Background batch prefetch — warms up an array of tracks (e.g. all 15 artist top songs) */
  prefetchBatch(videoIds: string[]): void {
    if (!Array.isArray(videoIds) || videoIds.length === 0) return;
    this.logger.log(
      `[YtDlpDaemon] Starting batch prefetch for ${videoIds.length} tracks`,
    );
    videoIds.forEach((id, idx) => {
      if (!id || this.cache.has(id)) return;
      setTimeout(() => {
        this.prefetch(id).catch(() => {});
      }, idx * 150);
    });
  }

  /** Resolve a video ID or target URL to a cached stream entry with priority. Coalesces concurrent calls into a single request. */
  async resolve(
    videoId: string,
    priority: 'HIGH' | 'LOW' = 'HIGH',
    customUrl?: string,
  ): Promise<CachedStream | null> {
    const targetUrl =
      customUrl ||
      (videoId.startsWith('http') || videoId.startsWith('scsearch')
        ? videoId
        : `https://www.youtube.com/watch?v=${videoId}`);

    // 1. Cache hit (< 1ms)
    const cached = this.cache.get(videoId);
    if (cached) {
      if (Date.now() < cached.expiresAt) {
        if (!cached.firstChunk) {
          this.bufferFirstChunk(cached).catch(() => {});
        }
        return cached;
      }
      this.cache.delete(videoId);
      this.scheduleSaveCache();
    }

    // 2. Coalesce with already in-flight resolution for identical videoId
    if (this.pending.has(videoId)) {
      const p = this.pending.get(videoId)!;
      // If user directly clicked play, bump priority in Python daemon
      if (priority === 'HIGH' && this.isReady && this.proc) {
        try {
          this.proc.stdin!.write(`HIGH|${videoId}|${targetUrl}\n`);
        } catch {}
      }
      return new Promise<CachedStream | null>((res, rej) => {
        p.resolvers.push(res);
        p.rejecters.push(rej);
      });
    }

    // 3. Resident Python yt-dlp multi-threaded daemon (resolves in ~1s, full range-request support)
    if (!this.proc || this.proc.killed) {
      this.startDaemon();
    }

    if (!this.proc) {
      this.logger.warn(
        `[YtDlpDaemon] Python daemon not available, skipping to auto-fallback for ${videoId}`,
      );
      return null;
    }

    return new Promise((resolve) => {
      const timer = setTimeout(() => {
        const p = this.pending.get(videoId);
        this.pending.delete(videoId);
        if (p) {
          this.logger.warn(
            `[YtDlpDaemon] Resolution timed out (7s) for ${videoId}. Gracefully triggering fallback...`,
          );
          p.resolvers.forEach((res) => res(null));
        }
      }, 7000);

      this.pending.set(videoId, {
        resolvers: [resolve],
        rejecters: [],
        timer,
      });

      if (this.isReady && this.proc) {
        try {
          this.proc.stdin!.write(`${priority}|${videoId}|${targetUrl}\n`);
        } catch (e: any) {
          clearTimeout(timer);
          this.pending.delete(videoId);
          this.logger.error(`[YtDlpDaemon] stdin write failed: ${e.message}`);
          resolve(null);
        }
      } else {
        this.queue.push({ id: videoId, priority, url: targetUrl });
      }
    });
  }

  /** Resolves a SoundCloud remix / phonk query using scsearch1: */
  async resolveSoundCloud(
    query: string,
    priority: 'HIGH' | 'LOW' = 'HIGH',
  ): Promise<CachedStream | null> {
    const clean = query.trim().toLowerCase();
    const reqId = `sc_${Buffer.from(clean).toString('hex').slice(0, 16)}`;
    const scQuery = `scsearch1:${query}`;
    this.logger.log(`[SoundCloud Fallback] Resolving query: "${query}" via ${scQuery}`);
    return this.resolve(reqId, priority, scQuery);
  }

  /** Resolves a Bilibili video (BV id or direct URL) with required CDN headers */
  async resolveBilibili(
    bvidOrUrl: string,
    priority: 'HIGH' | 'LOW' = 'HIGH',
  ): Promise<CachedStream | null> {
    const target = bvidOrUrl.startsWith('http')
      ? bvidOrUrl
      : `https://www.bilibili.com/video/${bvidOrUrl}`;
    const bvid = bvidOrUrl.replace(/.*\/video\//, '').replace(/[/?#].*$/, '');
    const reqId = `bili_${bvid || Buffer.from(bvidOrUrl).toString('hex').slice(0, 12)}`;
    this.logger.log(`[Bilibili Resolver] Resolving: "${target}" (${reqId})`);
    return this.resolve(reqId, priority, target);
  }

  /** Resolves a Niconico video (sm id or direct URL) */
  async resolveNiconico(
    smidOrUrl: string,
    priority: 'HIGH' | 'LOW' = 'HIGH',
  ): Promise<CachedStream | null> {
    const target = smidOrUrl.startsWith('http')
      ? smidOrUrl
      : `https://www.nicovideo.jp/watch/${smidOrUrl}`;
    const smid = smidOrUrl.replace(/.*\/watch\//, '').replace(/[/?#].*$/, '');
    const reqId = `nico_${smid || Buffer.from(smidOrUrl).toString('hex').slice(0, 12)}`;
    this.logger.log(`[Niconico Resolver] Resolving: "${target}" (${reqId})`);
    return this.resolve(reqId, priority, target);
  }
}


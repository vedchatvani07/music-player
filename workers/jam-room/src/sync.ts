import { authenticateBearerRequest } from './auth';
import {
  BucketItemEnvelope,
  BucketKey,
  BucketPayloadMap,
  CORS_HEADERS,
  D1DatabaseLike,
  D1PreparedStatementLike,
  Env,
  jsonResponse,
  SyncQuotaStatus,
  SyncTrigger,
  VALID_BUCKET_KEYS,
} from './types';

const AUTO_SYNC_COOLDOWN_MS = 30 * 1000;
const MANUAL_SYNC_COOLDOWN_MS = 15 * 1000;
const MANUAL_SYNC_DAILY_LIMIT = 3;
const AUTO_SYNC_DAILY_LIMIT = 20;

let quotaTableEnsured = false;

function utcDateForMs(nowMs: number): { utcDate: string; resetAtMs: number } {
  const d = new Date(nowMs);
  const utcDate = d.toISOString().slice(0, 10);
  const resetAtMs = Date.UTC(
    d.getUTCFullYear(),
    d.getUTCMonth(),
    d.getUTCDate() + 1,
    0,
    0,
    0,
    0
  );
  return { utcDate, resetAtMs };
}

function buildQuotaStatus(
  utcDate: string,
  resetAtMs: number,
  manualUsed: number,
  autoUsed: number
): SyncQuotaStatus {
  const cleanManual = Math.max(0, manualUsed);
  const cleanAuto = Math.max(0, autoUsed);
  return {
    utcDate,
    manualUsed: cleanManual,
    manualLimit: MANUAL_SYNC_DAILY_LIMIT,
    manualRemaining: Math.max(0, MANUAL_SYNC_DAILY_LIMIT - cleanManual),
    autoUsed: cleanAuto,
    autoLimit: AUTO_SYNC_DAILY_LIMIT,
    autoRemaining: Math.max(0, AUTO_SYNC_DAILY_LIMIT - cleanAuto),
    resetAtMs,
  };
}

async function ensureQuotaTable(db: D1DatabaseLike): Promise<void> {
  if (quotaTableEnsured) return;
  try {
    await db
      .prepare(
        `CREATE TABLE IF NOT EXISTS sync_daily_usage (
          user_id TEXT NOT NULL,
          utc_date TEXT NOT NULL,
          manual_count INTEGER NOT NULL DEFAULT 0,
          auto_count INTEGER NOT NULL DEFAULT 0,
          updated_at_ms INTEGER NOT NULL,
          PRIMARY KEY (user_id, utc_date)
        )`
      )
      .run();
    quotaTableEnsured = true;
  } catch {
    // Migration 0002_sync_quotas.sql creates this table in production D1.
  }
}

export function canonicalTrackKeyForSync(raw: Record<string, unknown>): string {
  const rawSource = String(raw.source || raw.provider || 'youtube').trim().toLowerCase();
  const cleanSource = !rawSource || rawSource === 'local' ? 'youtube' : rawSource;
  const rawId = String(raw.sourceId || raw.videoId || raw.id || '').trim();
  const colonIdx = rawId.indexOf(':');
  const bareId = colonIdx >= 0 ? rawId.slice(colonIdx + 1).trim() : rawId;
  const prefix =
    cleanSource === 'jiosaavn'
      ? 'js'
      : cleanSource === 'soundcloud'
      ? 'sc'
      : cleanSource === 'bandcamp'
      ? 'bc'
      : cleanSource === 'lossless'
      ? 'lossless'
      : 'yt';
  return bareId ? `${prefix}:${bareId}` : '';
}

function mergePlaylistData(
  prevDataRaw: unknown,
  prevUpdatedAt: number,
  incDataRaw: unknown,
  incUpdatedAt: number
): Record<string, unknown> {
  const prev =
    prevDataRaw && typeof prevDataRaw === 'object'
      ? (prevDataRaw as Record<string, unknown>)
      : {};
  const inc =
    incDataRaw && typeof incDataRaw === 'object'
      ? (incDataRaw as Record<string, unknown>)
      : {};

  const pickLatest = incUpdatedAt >= prevUpdatedAt ? inc : prev;
  const pickFallback = incUpdatedAt >= prevUpdatedAt ? prev : inc;

  const tombstones: Record<string, number> = {};
  for (const mapSource of [
    prev.removedTrackTombstones,
    inc.removedTrackTombstones,
  ]) {
    if (mapSource && typeof mapSource === 'object' && !Array.isArray(mapSource)) {
      for (const [k, ts] of Object.entries(mapSource as Record<string, unknown>)) {
        const cleanKey = k.trim();
        const numTs = Number(ts) || 0;
        if (cleanKey && numTs > (tombstones[cleanKey] || 0)) {
          tombstones[cleanKey] = numTs;
        }
      }
    }
  }

  const byKey = new Map<string, { obj: Record<string, unknown>; addedAtMs: number }>();
  const orderedKeys: string[] = [];

  for (const rawList of [prev.tracks, inc.tracks]) {
    if (!Array.isArray(rawList)) continue;
    for (const item of rawList) {
      if (!item || typeof item !== 'object') continue;
      const trackObj = item as Record<string, unknown>;
      const key = canonicalTrackKeyForSync(trackObj);
      if (!key) continue;
      const addedAtMs = Number(trackObj.addedAtMs) || 1;
      const existing = byKey.get(key);
      if (!existing) {
        orderedKeys.push(key);
        byKey.set(key, {
          obj: { ...trackObj, id: key },
          addedAtMs,
        });
      } else if (addedAtMs >= existing.addedAtMs) {
        byKey.set(key, {
          obj: { ...existing.obj, ...trackObj, id: key },
          addedAtMs,
        });
      }
    }
  }

  const mergedTracks: Record<string, unknown>[] = [];
  for (const key of orderedKeys) {
    const entry = byKey.get(key);
    if (!entry) continue;
    const removedAt = tombstones[key] || 0;
    if (removedAt > entry.addedAtMs) continue;
    mergedTracks.push(entry.obj);
  }

  const mergedUpdatedAt = Math.max(prevUpdatedAt, incUpdatedAt);
  return {
    id: String(pickLatest.id || pickFallback.id || ''),
    name: String(pickLatest.name || pickFallback.name || 'Playlist'),
    description: pickLatest.description ?? pickFallback.description ?? null,
    artworkUrl: pickLatest.artworkUrl ?? pickFallback.artworkUrl ?? null,
    createdAtMs:
      Math.min(
        Number(prev.createdAtMs) || mergedUpdatedAt,
        Number(inc.createdAtMs) || mergedUpdatedAt
      ) || mergedUpdatedAt,
    updatedAtMs: mergedUpdatedAt,
    removedTrackTombstones: tombstones,
    tracks: mergedTracks,
  };
}

export function mergeBucketMaps(
  existing: BucketPayloadMap,
  incoming: BucketPayloadMap,
  bucketKey?: BucketKey
): BucketPayloadMap {
  const merged: BucketPayloadMap = { ...existing };
  for (const [itemId, inc] of Object.entries(incoming)) {
    if (!itemId || !inc || typeof inc !== 'object') continue;
    const incUpdatedAt = Number(inc.updatedAtMs) || 0;
    const incDeleted = Boolean(inc.deleted);
    const prev = merged[itemId];
    if (!prev) {
      merged[itemId] = {
        data: incDeleted ? null : inc.data ?? null,
        updatedAtMs: incUpdatedAt,
        deleted: incDeleted,
      };
      continue;
    }

    const prevUpdatedAt = Number(prev.updatedAtMs) || 0;
    const prevDeleted = Boolean(prev.deleted);

    if (bucketKey === 'playlists' && !prevDeleted && !incDeleted) {
      merged[itemId] = {
        data: mergePlaylistData(prev.data, prevUpdatedAt, inc.data, incUpdatedAt),
        updatedAtMs: Math.max(prevUpdatedAt, incUpdatedAt),
        deleted: false,
      };
      continue;
    }

    const shouldTakeIncoming =
      incUpdatedAt > prevUpdatedAt ||
      (incUpdatedAt === prevUpdatedAt && incDeleted && !prevDeleted);
    if (shouldTakeIncoming) {
      merged[itemId] = {
        data: incDeleted ? null : inc.data ?? null,
        updatedAtMs: incUpdatedAt,
        deleted: incDeleted,
      };
    }
  }

  if (bucketKey === 'playlists') {
    const byNormName = new Map<string, string>();
    for (const pid of Object.keys(merged)) {
      const env = merged[pid];
      if (!env || env.deleted || !env.data || typeof env.data !== 'object') {
        continue;
      }
      const pObj = env.data as Record<string, unknown>;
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
      const primaryCreated =
        Number((primaryEnv.data as Record<string, unknown>)?.createdAtMs) ||
        primaryEnv.updatedAtMs ||
        0;
      const curCreated = Number(pObj.createdAtMs) || env.updatedAtMs || 0;
      const keepId =
        curCreated > 0 && (primaryCreated === 0 || curCreated < primaryCreated)
          ? pid
          : primaryPid;
      const dropId = keepId === pid ? primaryPid : pid;
      const keepEnv = merged[keepId]!;
      const dropEnv = merged[dropId]!;
      const mergedData = mergePlaylistData(
        keepEnv.data,
        Number(keepEnv.updatedAtMs) || 0,
        dropEnv.data,
        Number(dropEnv.updatedAtMs) || 0
      );
      mergedData.id = keepId;
      merged[keepId] = {
        data: mergedData,
        updatedAtMs: Math.max(
          Number(keepEnv.updatedAtMs) || 0,
          Number(dropEnv.updatedAtMs) || 0,
          Date.now()
        ),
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

function parseBucketJson(raw: string | null | undefined): BucketPayloadMap {
  if (!raw) return {};
  try {
    const parsed = JSON.parse(raw);
    return parsed && typeof parsed === 'object' && !Array.isArray(parsed)
      ? (parsed as BucketPayloadMap)
      : {};
  } catch {
    return {};
  }
}

function resolveTrigger(rawTrigger: unknown, rawMode: unknown): SyncTrigger {
  if (rawTrigger === 'manual') return 'manual';
  if (rawTrigger === 'auto_open') return 'auto_open';
  if (rawTrigger === 'auto_close') return 'auto_close';
  return rawMode === 'manual' ? 'manual' : 'auto_open';
}

async function readDailyUsage(
  db: D1DatabaseLike,
  userId: string,
  nowMs: number
): Promise<SyncQuotaStatus> {
  await ensureQuotaTable(db);
  const { utcDate, resetAtMs } = utcDateForMs(nowMs);
  const row = await db
    .prepare(
      'SELECT manual_count, auto_count FROM sync_daily_usage WHERE user_id = ? AND utc_date = ?'
    )
    .bind(userId, utcDate)
    .first<{ manual_count: number; auto_count: number }>();
  return buildQuotaStatus(
    utcDate,
    resetAtMs,
    row?.manual_count ?? 0,
    row?.auto_count ?? 0
  );
}

async function checkAndConsumeSyncQuotaAndCooldown(
  db: D1DatabaseLike,
  userId: string,
  trigger: SyncTrigger,
  nowMs: number
): Promise<{
  allowed: boolean;
  reason?: 'cooldown' | 'daily_quota';
  retryAfterSec: number;
  quota: SyncQuotaStatus;
}> {
  const modeGroup = trigger === 'manual' ? 'manual' : 'auto';
  const cooldownKey = `sync_cd:${modeGroup}:${userId}`;
  const cooldownMs =
    trigger === 'manual' ? MANUAL_SYNC_COOLDOWN_MS : AUTO_SYNC_COOLDOWN_MS;

  const cdRow = await db
    .prepare('SELECT window_start_ms FROM rate_limits WHERE rate_key = ?')
    .bind(cooldownKey)
    .first<{ window_start_ms: number }>();

  const currentQuota = await readDailyUsage(db, userId, nowMs);

  // Cooldown checks happen BEFORE incrementing daily quota so rapid clicks never waste daily quota.
  if (cdRow && nowMs - cdRow.window_start_ms < cooldownMs) {
    const waitMs = Math.max(1000, cooldownMs - (nowMs - cdRow.window_start_ms));
    return {
      allowed: false,
      reason: 'cooldown',
      retryAfterSec: Math.ceil(waitMs / 1000),
      quota: currentQuota,
    };
  }

  const secondsUntilReset = Math.max(
    1,
    Math.ceil((currentQuota.resetAtMs - nowMs) / 1000)
  );
  if (
    trigger === 'manual' &&
    currentQuota.manualUsed >= MANUAL_SYNC_DAILY_LIMIT
  ) {
    return {
      allowed: false,
      reason: 'daily_quota',
      retryAfterSec: secondsUntilReset,
      quota: currentQuota,
    };
  }
  if (trigger !== 'manual' && currentQuota.autoUsed >= AUTO_SYNC_DAILY_LIMIT) {
    return {
      allowed: false,
      reason: 'daily_quota',
      retryAfterSec: secondsUntilReset,
      quota: currentQuota,
    };
  }

  const nextManual =
    trigger === 'manual' ? currentQuota.manualUsed + 1 : currentQuota.manualUsed;
  const nextAuto =
    trigger === 'manual' ? currentQuota.autoUsed : currentQuota.autoUsed + 1;

  await db.batch([
    db
      .prepare(
        `INSERT INTO rate_limits (rate_key, count, window_start_ms, blocked_until_ms)
         VALUES (?, 1, ?, 0)
         ON CONFLICT(rate_key) DO UPDATE SET
           count = 1,
           window_start_ms = excluded.window_start_ms`
      )
      .bind(cooldownKey, nowMs),
    db
      .prepare(
        `INSERT INTO sync_daily_usage (user_id, utc_date, manual_count, auto_count, updated_at_ms)
         VALUES (?, ?, ?, ?, ?)
         ON CONFLICT(user_id, utc_date) DO UPDATE SET
           manual_count = excluded.manual_count,
           auto_count = excluded.auto_count,
           updated_at_ms = excluded.updated_at_ms`
      )
      .bind(userId, currentQuota.utcDate, nextManual, nextAuto, nowMs),
  ]);

  return {
    allowed: true,
    retryAfterSec: 0,
    quota: buildQuotaStatus(
      currentQuota.utcDate,
      currentQuota.resetAtMs,
      nextManual,
      nextAuto
    ),
  };
}

export async function handleSyncRequest(
  request: Request,
  env: Env,
  pathname: string
): Promise<Response | null> {
  const isQuotaRoute = pathname === '/api/sync/quota';
  if (!isQuotaRoute && pathname !== '/api/sync' && pathname !== '/sync') {
    return null;
  }

  const db = env.SYNC_DB;
  if (!db) {
    return jsonResponse({ error: 'Cloud sync is not available right now.' }, 503);
  }

  const authUser = await authenticateBearerRequest(request, env);
  if (!authUser) {
    return jsonResponse({ error: 'Please sign in to sync your library.' }, 401);
  }

  const nowMs = Date.now();
  if (isQuotaRoute && request.method === 'GET') {
    const quota = await readDailyUsage(db, authUser.userId, nowMs);
    return jsonResponse({ ok: true, quota }, 200);
  }

  const url = new URL(request.url);

  if (request.method === 'GET') {
    const trigger = resolveTrigger(
      url.searchParams.get('trigger'),
      url.searchParams.get('mode')
    );
    const gate = await checkAndConsumeSyncQuotaAndCooldown(
      db,
      authUser.userId,
      trigger,
      nowMs
    );
    if (!gate.allowed) {
      const msg =
        gate.reason === 'daily_quota'
          ? trigger === 'manual'
            ? 'Daily manual sync limit reached (3/3). Auto-sync still runs on open/close.'
            : 'Daily automatic sync limit reached (20/20). Try again tomorrow.'
          : `Up to date. Try again in ${gate.retryAfterSec}s.`;
      return jsonResponse(
        {
          error: msg,
          reason: gate.reason,
          retryAfterSec: gate.retryAfterSec,
          quota: gate.quota,
        },
        429,
        {
          'Retry-After': String(gate.retryAfterSec),
          'X-Sync-Quota': JSON.stringify(gate.quota),
        }
      );
    }

    const sinceVersionRaw = Number(url.searchParams.get('sinceVersion') ?? '-1');
    const sinceVersion = Number.isFinite(sinceVersionRaw)
      ? Math.trunc(sinceVersionRaw)
      : -1;

    const userRow = await db
      .prepare('SELECT sync_version FROM users WHERE id = ?')
      .bind(authUser.userId)
      .first<{ sync_version: number }>();
    if (!userRow) {
      return jsonResponse({ error: 'Account not found.' }, 404);
    }

    if (sinceVersion >= 0 && sinceVersion >= userRow.sync_version) {
      return new Response(null, {
        status: 304,
        headers: {
          ...CORS_HEADERS,
          'X-Sync-Quota': JSON.stringify(gate.quota),
        },
      });
    }

    const bucketRows = await db
      .prepare('SELECT bucket_key, payload_json FROM sync_buckets WHERE user_id = ?')
      .bind(authUser.userId)
      .all<{ bucket_key: string; payload_json: string }>();

    const buckets: Partial<Record<BucketKey, BucketPayloadMap>> = {};
    for (const row of bucketRows.results) {
      if ((VALID_BUCKET_KEYS as readonly string[]).includes(row.bucket_key)) {
        buckets[row.bucket_key as BucketKey] = parseBucketJson(row.payload_json);
      }
    }

    return jsonResponse(
      {
        syncVersion: userRow.sync_version,
        serverTimeMs: nowMs,
        buckets,
        quota: gate.quota,
      },
      200,
      { 'X-Sync-Quota': JSON.stringify(gate.quota) }
    );
  }

  if (request.method === 'POST') {
    let body: Record<string, unknown>;
    try {
      body = (await request.json()) as Record<string, unknown>;
    } catch {
      return jsonResponse({ error: 'Invalid sync payload.' }, 400);
    }

    const trigger = resolveTrigger(body.trigger, body.mode);
    const gate = await checkAndConsumeSyncQuotaAndCooldown(
      db,
      authUser.userId,
      trigger,
      nowMs
    );
    if (!gate.allowed) {
      const msg =
        gate.reason === 'daily_quota'
          ? trigger === 'manual'
            ? 'Daily manual sync limit reached (3/3). Auto-sync still runs on open/close.'
            : 'Daily automatic sync limit reached (20/20). Try again tomorrow.'
          : `Up to date. Try again in ${gate.retryAfterSec}s.`;
      return jsonResponse(
        {
          error: msg,
          reason: gate.reason,
          retryAfterSec: gate.retryAfterSec,
          quota: gate.quota,
        },
        429,
        {
          'Retry-After': String(gate.retryAfterSec),
          'X-Sync-Quota': JSON.stringify(gate.quota),
        }
      );
    }

    const userRow = await db
      .prepare('SELECT sync_version FROM users WHERE id = ?')
      .bind(authUser.userId)
      .first<{ sync_version: number }>();
    if (!userRow) {
      return jsonResponse({ error: 'Account not found.' }, 404);
    }

    const existingRows = await db
      .prepare('SELECT bucket_key, payload_json FROM sync_buckets WHERE user_id = ?')
      .bind(authUser.userId)
      .all<{ bucket_key: string; payload_json: string }>();

    const existingByBucket = new Map<BucketKey, BucketPayloadMap>();
    for (const row of existingRows.results) {
      if ((VALID_BUCKET_KEYS as readonly string[]).includes(row.bucket_key)) {
        existingByBucket.set(
          row.bucket_key as BucketKey,
          parseBucketJson(row.payload_json)
        );
      }
    }

    const rawBuckets =
      body.buckets && typeof body.buckets === 'object'
        ? (body.buckets as Record<string, unknown>)
        : {};

    const statements: D1PreparedStatementLike[] = [];
    const mergedBuckets: Partial<Record<BucketKey, BucketPayloadMap>> = {};
    let changedBuckets = 0;

    for (const key of VALID_BUCKET_KEYS) {
      const currentMap = existingByBucket.get(key) || {};
      const incomingRaw = rawBuckets[key];
      if (incomingRaw && typeof incomingRaw === 'object' && !Array.isArray(incomingRaw)) {
        const merged = mergeBucketMaps(
          currentMap,
          incomingRaw as BucketPayloadMap,
          key
        );
        mergedBuckets[key] = merged;
        statements.push(
          db
            .prepare(
              `INSERT INTO sync_buckets (user_id, bucket_key, payload_json, updated_at_ms)
               VALUES (?, ?, ?, ?)
               ON CONFLICT(user_id, bucket_key) DO UPDATE SET
                 payload_json = excluded.payload_json,
                 updated_at_ms = excluded.updated_at_ms`
            )
            .bind(authUser.userId, key, JSON.stringify(merged), nowMs)
        );
        changedBuckets += 1;
      } else if (existingByBucket.has(key)) {
        mergedBuckets[key] = currentMap;
      }
    }

    const nextVersion =
      changedBuckets > 0 ? userRow.sync_version + 1 : userRow.sync_version;
    if (changedBuckets > 0) {
      statements.push(
        db
          .prepare('UPDATE users SET sync_version = ?, updated_at_ms = ? WHERE id = ?')
          .bind(nextVersion, nowMs, authUser.userId)
      );
      await db.batch(statements);
    }

    return jsonResponse(
      {
        syncVersion: nextVersion,
        serverTimeMs: nowMs,
        mergedBuckets,
        quota: gate.quota,
      },
      200,
      { 'X-Sync-Quota': JSON.stringify(gate.quota) }
    );
  }

  return jsonResponse({ error: 'Method not allowed.' }, 405);
}

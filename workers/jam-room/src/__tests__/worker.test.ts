import { describe, it, expect, beforeEach, vi } from 'vitest';
import worker from '../index';
import { JamRoom } from '../jamRoom';
import { D1DatabaseLike, D1PreparedStatementLike, Env } from '../types';

/**
 * Clean in-memory SQLite-style D1 test double supporting the exact parameterized
 * queries used by auth.ts & sync.ts.
 */
class InMemoryD1 implements D1DatabaseLike {
  users = new Map<string, any>();
  syncBuckets = new Map<string, any>();
  refreshTokens = new Map<string, any>();
  resetOtps = new Map<string, any>();
  rateLimits = new Map<string, any>();
  syncDailyUsage = new Map<string, any>();

  prepare(query: string): D1PreparedStatementLike {
    const db = this;
    let bound: unknown[] = [];
    const stmt: D1PreparedStatementLike = {
      bind(...values: unknown[]) {
        bound = values;
        return stmt;
      },
      async first<T = Record<string, unknown>>() {
        const res = await stmt.all<T>();
        return res.results[0] ?? null;
      },
      async all<T = Record<string, unknown>>() {
        const sql = query.replace(/\s+/g, ' ').trim();
        if (sql.startsWith('SELECT blocked_until_ms FROM rate_limits')) {
          const row = db.rateLimits.get(String(bound[0]));
          return { success: true, results: (row ? [{ blocked_until_ms: row.blocked_until_ms }] : []) as T[] };
        }
        if (sql.startsWith('SELECT count, window_start_ms, blocked_until_ms FROM rate_limits')) {
          const row = db.rateLimits.get(String(bound[0]));
          return { success: true, results: (row ? [row] : []) as T[] };
        }
        if (sql.startsWith('SELECT window_start_ms FROM rate_limits')) {
          const row = db.rateLimits.get(String(bound[0]));
          return { success: true, results: (row ? [row] : []) as T[] };
        }
        if (sql.startsWith('SELECT count, window_start_ms FROM rate_limits')) {
          const row = db.rateLimits.get(String(bound[0]));
          return { success: true, results: (row ? [row] : []) as T[] };
        }
        if (sql.startsWith('SELECT id FROM users WHERE email')) {
          const row = Array.from(db.users.values()).find((u) => u.email === bound[0]);
          return { success: true, results: (row ? [{ id: row.id }] : []) as T[] };
        }
        if (sql.startsWith('SELECT id, email FROM users WHERE email')) {
          const row = Array.from(db.users.values()).find((u) => u.email === bound[0]);
          return { success: true, results: (row ? [{ id: row.id, email: row.email }] : []) as T[] };
        }
        if (sql.startsWith('SELECT id, email, password_hash, salt, sync_version FROM users WHERE email')) {
          const row = Array.from(db.users.values()).find((u) => u.email === bound[0]);
          return { success: true, results: (row ? [row] : []) as T[] };
        }
        if (sql.startsWith('SELECT id, email, password_hash, salt, sync_version FROM users WHERE id')) {
          const row = db.users.get(String(bound[0]));
          return { success: true, results: (row ? [row] : []) as T[] };
        }
        if (sql.startsWith('SELECT id, email, recovery_hash, sync_version FROM users WHERE email')) {
          const row = Array.from(db.users.values()).find((u) => u.email === bound[0]);
          return { success: true, results: (row ? [row] : []) as T[] };
        }
        if (sql.startsWith('SELECT id, email, sync_version FROM users WHERE email')) {
          const row = Array.from(db.users.values()).find((u) => u.email === bound[0]);
          return { success: true, results: (row ? [row] : []) as T[] };
        }
        if (sql.startsWith('SELECT sync_version FROM users WHERE id')) {
          const row = db.users.get(String(bound[0]));
          return { success: true, results: (row ? [{ sync_version: row.sync_version }] : []) as T[] };
        }
        if (sql.includes('FROM refresh_tokens rt JOIN users u')) {
          const rt = db.refreshTokens.get(String(bound[0]));
          const u = rt ? db.users.get(rt.user_id) : null;
          if (!rt || !u) return { success: true, results: [] };
          return {
            success: true,
            results: [{
              token_hash: rt.token_hash,
              user_id: rt.user_id,
              expires_at_ms: rt.expires_at_ms,
              email: u.email,
              sync_version: u.sync_version,
            }] as T[],
          };
        }
        if (sql.includes('FROM password_reset_otps')) {
          const rows = Array.from(db.resetOtps.values())
            .filter((o) => o.user_id === bound[0] && o.used === 0)
            .sort((a, b) => b.created_at_ms - a.created_at_ms);
          return { success: true, results: rows.slice(0, 1) as T[] };
        }
        if (sql.startsWith('SELECT bucket_key, payload_json FROM sync_buckets WHERE user_id')) {
          const rows = Array.from(db.syncBuckets.values()).filter((b) => b.user_id === bound[0]);
          return { success: true, results: rows as T[] };
        }
        if (sql.startsWith('SELECT manual_count, auto_count FROM sync_daily_usage')) {
          const row = db.syncDailyUsage.get(`${bound[0]}::${bound[1]}`);
          return { success: true, results: (row ? [row] : []) as T[] };
        }
        throw new Error(`Unhandled SELECT in mock D1: ${sql}`);
      },
      async run() {
        const sql = query.replace(/\s+/g, ' ').trim();
        if (sql.startsWith('INSERT INTO users')) {
          const [id, email, password_hash, salt, recovery_hash, created_at_ms, updated_at_ms] = bound;
          db.users.set(String(id), {
            id,
            email,
            password_hash,
            salt,
            recovery_hash,
            sync_version: 0,
            created_at_ms,
            updated_at_ms,
          });
          return { success: true, meta: { changes: 1 } };
        }
        if (sql.startsWith('UPDATE users SET password_hash = ?, salt = ?, recovery_hash = ?')) {
          const [password_hash, salt, recovery_hash, updated_at_ms, id] = bound;
          const u = db.users.get(String(id));
          if (u) Object.assign(u, { password_hash, salt, recovery_hash, updated_at_ms });
          return { success: true, meta: { changes: u ? 1 : 0 } };
        }
        if (sql.startsWith('UPDATE users SET password_hash = ?, salt = ?, updated_at_ms = ?')) {
          const [password_hash, salt, updated_at_ms, id] = bound;
          const u = db.users.get(String(id));
          if (u) Object.assign(u, { password_hash, salt, updated_at_ms });
          return { success: true, meta: { changes: u ? 1 : 0 } };
        }
        if (sql.startsWith('UPDATE users SET sync_version = ?, updated_at_ms = ?')) {
          const [sync_version, updated_at_ms, id] = bound;
          const u = db.users.get(String(id));
          if (u) Object.assign(u, { sync_version, updated_at_ms });
          return { success: true, meta: { changes: u ? 1 : 0 } };
        }
        if (sql.startsWith('INSERT INTO sync_buckets')) {
          const [user_id, bucket_key, payload_json, updated_at_ms] = bound;
          db.syncBuckets.set(`${user_id}::${bucket_key}`, {
            user_id,
            bucket_key,
            payload_json,
            updated_at_ms,
          });
          return { success: true, meta: { changes: 1 } };
        }
        if (sql.startsWith('INSERT INTO refresh_tokens')) {
          const [token_hash, user_id, device_name, expires_at_ms, created_at_ms] = bound;
          db.refreshTokens.set(String(token_hash), {
            token_hash,
            user_id,
            device_name,
            expires_at_ms,
            created_at_ms,
          });
          return { success: true, meta: { changes: 1 } };
        }
        if (sql.startsWith('DELETE FROM refresh_tokens WHERE token_hash')) {
          db.refreshTokens.delete(String(bound[0]));
          return { success: true, meta: { changes: 1 } };
        }
        if (sql.startsWith('DELETE FROM refresh_tokens WHERE user_id')) {
          for (const [k, v] of db.refreshTokens.entries()) {
            if (v.user_id === bound[0]) db.refreshTokens.delete(k);
          }
          return { success: true, meta: { changes: 1 } };
        }
        if (sql.startsWith('UPDATE password_reset_otps SET used = 1 WHERE user_id')) {
          for (const o of db.resetOtps.values()) {
            if (o.user_id === bound[0]) o.used = 1;
          }
          return { success: true, meta: { changes: 1 } };
        }
        if (sql.startsWith('UPDATE password_reset_otps SET used = 1 WHERE id')) {
          const o = db.resetOtps.get(String(bound[0]));
          if (o) o.used = 1;
          return { success: true, meta: { changes: 1 } };
        }
        if (sql.startsWith('UPDATE password_reset_otps SET attempts = attempts + 1')) {
          const o = db.resetOtps.get(String(bound[0]));
          if (o) o.attempts += 1;
          return { success: true, meta: { changes: 1 } };
        }
        if (sql.startsWith('INSERT INTO password_reset_otps')) {
          const [id, user_id, otp_hash, expires_at_ms, created_at_ms] = bound;
          db.resetOtps.set(String(id), {
            id,
            user_id,
            otp_hash,
            expires_at_ms,
            attempts: 0,
            used: 0,
            created_at_ms,
          });
          return { success: true, meta: { changes: 1 } };
        }
        if (sql.startsWith('CREATE TABLE IF NOT EXISTS sync_daily_usage')) {
          return { success: true, meta: { changes: 0 } };
        }
        if (sql.startsWith('INSERT INTO sync_daily_usage')) {
          const [user_id, utc_date, manual_count, auto_count, updated_at_ms] = bound;
          db.syncDailyUsage.set(`${user_id}::${utc_date}`, {
            user_id,
            utc_date,
            manual_count,
            auto_count,
            updated_at_ms,
          });
          return { success: true, meta: { changes: 1 } };
        }
        if (sql.startsWith('DELETE FROM rate_limits WHERE rate_key')) {
          db.rateLimits.delete(String(bound[0]));
          return { success: true, meta: { changes: 1 } };
        }
        if (sql.startsWith('INSERT INTO rate_limits')) {
          if (bound.length === 4) {
            const [rate_key, count, window_start_ms, blocked_until_ms] = bound;
            db.rateLimits.set(String(rate_key), {
              rate_key,
              count,
              window_start_ms,
              blocked_until_ms,
            });
          } else {
            const [rate_key, window_start_ms] = bound;
            db.rateLimits.set(String(rate_key), {
              rate_key,
              count: 1,
              window_start_ms,
              blocked_until_ms: 0,
            });
          }
          return { success: true, meta: { changes: 1 } };
        }
        if (sql.startsWith('UPDATE rate_limits SET count = count + 1')) {
          const r = db.rateLimits.get(String(bound[0]));
          if (r) r.count += 1;
          return { success: true, meta: { changes: 1 } };
        }
        throw new Error(`Unhandled RUN in mock D1: ${sql}`);
      },
    };
    return stmt;
  }

  async batch<T = unknown>(statements: D1PreparedStatementLike[]): Promise<T[]> {
    const out: T[] = [];
    for (const s of statements) {
      out.push((await s.run()) as T);
    }
    return out;
  }
}

class MockSocket {
  sent: string[] = [];
  private listeners = new Map<string, Array<(ev: any) => void>>();

  accept() {}

  addEventListener(type: string, fn: (ev: any) => void) {
    const arr = this.listeners.get(type) || [];
    arr.push(fn);
    this.listeners.set(type, arr);
  }

  send(data: string) {
    this.sent.push(data);
  }

  dispatchMessage(payload: Record<string, unknown>) {
    const arr = this.listeners.get('message') || [];
    for (const fn of arr) {
      fn({ data: JSON.stringify(payload) });
    }
  }

  decodedMessages() {
    return this.sent.map((s) => JSON.parse(s));
  }
}

describe('MELO Worker — D1 Auth, 3-Way Forgot Password, LWW Sync & Rate Limiting', () => {
  let db: InMemoryD1;
  let env: Env;

  beforeEach(() => {
    db = new InMemoryD1();
    env = {
      JAM_ROOM: {} as any,
      SYNC_DB: db,
      AUTH_PEPPER: 'test-pepper-secret',
      JWT_SECRET: 'test-jwt-secret-key-2026',
      GAS_MAIL_RELAY_URL: 'https://script.google.com/macros/s/test/exec',
      GAS_MAIL_RELAY_SECRET: 'relay-secret',
    };
  });

  async function api(path: string, method = 'GET', body?: unknown, token?: string) {
    const headers: Record<string, string> = {};
    if (body !== undefined) headers['Content-Type'] = 'application/json';
    if (token) headers['Authorization'] = `Bearer ${token}`;
    return worker.fetch(
      new Request(`https://worker.test${path}`, {
        method,
        headers,
        body: body !== undefined ? JSON.stringify(body) : undefined,
      }),
      env
    );
  }

  it('supports PBKDF2-100k signup with Recovery Key, login, brute-force cooldown, token rotation & trusted reset', async () => {
    const signupRes = await api('/api/auth/signup', 'POST', {
      email: 'ved@example.com',
      password: 'Password123!',
    });
    expect(signupRes.status).toBe(201);
    const signupJson: any = await signupRes.json();
    expect(signupJson.recoveryKey).toMatch(/^MELO-[A-Z0-9]{4}-[A-Z0-9]{4}-[A-Z0-9]{4}-[A-Z0-9]{4}$/);
    expect(signupJson.accessToken).toBeTruthy();
    expect(signupJson.refreshToken).toBeTruthy();

    // 5 wrong login attempts trigger 429 cooldown
    for (let i = 0; i < 4; i++) {
      const fail = await api('/api/auth/login', 'POST', {
        email: 'ved@example.com',
        password: 'WrongPassword!',
      });
      expect(fail.status).toBe(401);
    }
    const fifth = await api('/api/auth/login', 'POST', {
      email: 'ved@example.com',
      password: 'WrongPassword!',
    });
    expect(fifth.status).toBe(429);
    const fifthBody: any = await fifth.json();
    expect(fifthBody.retryAfterSec).toBeGreaterThanOrEqual(30);

    // Simulate cooldown expiry & valid login + refresh rotation
    db.rateLimits.clear();
    const loginRes = await api('/api/auth/login', 'POST', {
      email: 'ved@example.com',
      password: 'Password123!',
    });
    expect(loginRes.status).toBe(200);
    const loginJson: any = await loginRes.json();

    const refreshRes = await api('/api/auth/refresh', 'POST', {
      refreshToken: loginJson.refreshToken,
    });
    expect(refreshRes.status).toBe(200);
    const refreshJson: any = await refreshRes.json();
    expect(refreshJson.refreshToken).not.toBe(loginJson.refreshToken);

    // Reusing rotated old refresh token fails immediately
    const reuseRes = await api('/api/auth/refresh', 'POST', {
      refreshToken: loginJson.refreshToken,
    });
    expect(reuseRes.status).toBe(401);

    // Trusted-device password change revokes old refresh tokens & issues fresh session
    const changeRes = await api(
      '/api/auth/change-password',
      'POST',
      {
        confirmTrustedSession: true,
        newPassword: 'NewStrongPassword456!',
      },
      refreshJson.accessToken
    );
    expect(changeRes.status).toBe(200);
    const reuseAfterReset = await api('/api/auth/refresh', 'POST', {
      refreshToken: refreshJson.refreshToken,
    });
    expect(reuseAfterReset.status).toBe(401);
  });

  it('supports Free 3-Way Forgot Password: Apps Script 6-digit OTP + Recovery Key rotation', async () => {
    const signupRes = await api('/api/auth/signup', 'POST', {
      email: 'reset@example.com',
      password: 'InitialPassword1!',
    });
    const signup: any = await signupRes.json();
    const originalRecoveryKey = signup.recoveryKey;

    let capturedOtp = '';
    const fetchSpy = vi.spyOn(globalThis, 'fetch').mockImplementation(async (_url, init) => {
      const parsed = JSON.parse(String(init?.body || '{}'));
      capturedOtp = parsed.otp;
      return new Response(JSON.stringify({ ok: true }), { status: 200 });
    });

    try {
      const otpReq = await api('/api/auth/forgot/request-otp', 'POST', {
        email: 'reset@example.com',
      });
      expect(otpReq.status).toBe(200);
      expect(capturedOtp).toMatch(/^\d{6}$/);

      const verifyRes = await api('/api/auth/forgot/verify-otp', 'POST', {
        email: 'reset@example.com',
        otp: capturedOtp,
        newPassword: 'OtpResetPassword2!',
      });
      expect(verifyRes.status).toBe(200);

      // Recovery Key reset rotates password & issues replacement Recovery Key
      const recRes = await api('/api/auth/forgot/recovery-key', 'POST', {
        email: 'reset@example.com',
        recoveryKey: originalRecoveryKey,
        newPassword: 'FinalPassword3!',
      });
      expect(recRes.status).toBe(200);
      const recJson: any = await recRes.json();
      expect(recJson.recoveryKey).toMatch(/^MELO-/);
      expect(recJson.recoveryKey).not.toBe(originalRecoveryKey);

      // Old recovery key no longer works
      const oldRecFail = await api('/api/auth/forgot/recovery-key', 'POST', {
        email: 'reset@example.com',
        recoveryKey: originalRecoveryKey,
        newPassword: 'HackPassword4!',
      });
      expect(oldRecFail.status).toBe(401);
    } finally {
      fetchSpy.mockRestore();
    }
  });

  it('performs packed-bucket LWW merge with tombstones, 304 Not Modified, and enforces auto/manual sync rate limits', async () => {
    const signup: any = await (
      await api('/api/auth/signup', 'POST', {
        email: 'sync@example.com',
        password: 'SyncPassword99!',
      })
    ).json();
    const token = signup.accessToken;

    // Push initial favorites + playlists from Device A
    const pushA = await api(
      '/api/sync',
      'POST',
      {
        mode: 'manual',
        buckets: {
          favorites: {
            'yt:1': { data: { title: 'Starboy' }, updatedAtMs: 1000, deleted: false },
            'yt:2': { data: { title: 'After Hours' }, updatedAtMs: 1000, deleted: false },
          },
          taste_profile: {
            profile: {
              data: { languages: ['English'], seedArtists: ['The Weeknd'] },
              updatedAtMs: 1000,
              deleted: false,
            },
          },
        },
      },
      token
    );
    expect(pushA.status).toBe(200);
    const pushAJson: any = await pushA.json();
    expect(pushAJson.syncVersion).toBe(1);

    // Rate limit blocks immediate second manual push (< 15s)
    const spamManual = await api('/api/sync?sinceVersion=0&mode=manual', 'GET', undefined, token);
    expect(spamManual.status).toBe(429);
    const spamBody: any = await spamManual.json();
    expect(spamBody.retryAfterSec).toBeGreaterThan(0);

    // Auto GET with current syncVersion returns 304 Not Modified
    const autoGet304 = await api('/api/sync?sinceVersion=1&mode=auto', 'GET', undefined, token);
    expect(autoGet304.status).toBe(304);

    // Clear auto cooldown and test LWW + tombstone merge from Device B
    db.rateLimits.clear();
    const pushB = await api(
      '/api/sync',
      'POST',
      {
        mode: 'auto',
        buckets: {
          favorites: {
            // Older timestamp loses to Device A
            'yt:1': { data: null, updatedAtMs: 900, deleted: true },
            // Newer tombstone deletes yt:2 cleanly
            'yt:2': { data: null, updatedAtMs: 2000, deleted: true },
            // New favorite from Device B merges side-by-side
            'yt:3': { data: { title: 'Less Than Zero' }, updatedAtMs: 1500, deleted: false },
          },
        },
      },
      token
    );
    expect(pushB.status).toBe(200);
    const pushBJson: any = await pushB.json();
    expect(pushBJson.syncVersion).toBe(2);
    expect(pushBJson.mergedBuckets.favorites['yt:1'].deleted).toBe(false);
    expect(pushBJson.mergedBuckets.favorites['yt:2'].deleted).toBe(true);
    expect(pushBJson.mergedBuckets.favorites['yt:3'].data.title).toBe('Less Than Zero');
  });

  it('merges artists bucket and unions playlist tracks with removedTrackTombstones', async () => {
    const signup: any = await (
      await api('/api/auth/signup', 'POST', {
        email: 'merge@example.com',
        password: 'MergePassword99!',
      })
    ).json();
    const token = signup.accessToken;

    const pushDesktop = await api(
      '/api/sync',
      'POST',
      {
        trigger: 'manual',
        buckets: {
          artists: {
            'the weeknd': {
              data: { id: 'UC_weeknd', name: 'The Weeknd', artworkUrl: 'https://img/w.jpg' },
              updatedAtMs: 1000,
              deleted: false,
            },
          },
          playlists: {
            pl_1: {
              data: {
                id: 'pl_1',
                name: 'Hindix',
                tracks: [
                  { id: 'yt:aaa', source: 'youtube', sourceId: 'aaa', title: 'Track A', artist: 'A', addedAtMs: 1000 },
                  { id: 'yt:bbb', source: 'youtube', sourceId: 'bbb', title: 'Track B', artist: 'B', addedAtMs: 1000 },
                ],
                removedTrackTombstones: {},
              },
              updatedAtMs: 1000,
              deleted: false,
            },
          },
        },
      },
      token
    );
    expect(pushDesktop.status).toBe(200);
    db.rateLimits.clear();

    const pushMobile = await api(
      '/api/sync',
      'POST',
      {
        trigger: 'manual',
        buckets: {
          artists: {
            'arijit singh': {
              data: { id: 'UC_arijit', name: 'Arijit Singh', artworkUrl: 'https://img/a.jpg' },
              updatedAtMs: 1200,
              deleted: false,
            },
          },
          playlists: {
            pl_1: {
              data: {
                id: 'pl_1',
                name: 'Hindix',
                tracks: [
                  { id: 'yt:ccc', source: 'youtube', sourceId: 'ccc', title: 'Track C', artist: 'C', addedAtMs: 1200 },
                ],
                removedTrackTombstones: { 'yt:bbb': 1200 },
              },
              updatedAtMs: 1200,
              deleted: false,
            },
          },
        },
      },
      token
    );
    expect(pushMobile.status).toBe(200);
    const mergedJson: any = await pushMobile.json();
    expect(Object.keys(mergedJson.mergedBuckets.artists)).toEqual(
      expect.arrayContaining(['the weeknd', 'arijit singh'])
    );
    const plTracks = mergedJson.mergedBuckets.playlists.pl_1.data.tracks;
    const ids = plTracks.map((t: any) => t.id);
    expect(ids).toEqual(['yt:aaa', 'yt:ccc']);
  });

  it('enforces daily 0/3 manual & 0/20 auto sync quotas cleanly and resets auth rate limits', async () => {
    const signup: any = await (
      await api('/api/auth/signup', 'POST', {
        email: 'quota@example.com',
        password: 'QuotaPassword99!',
      })
    ).json();
    const token = signup.accessToken;

    const initialQuota: any = await (await api('/api/sync/quota', 'GET', undefined, token)).json();
    expect(initialQuota.quota.manualUsed).toBe(0);
    expect(initialQuota.quota.manualLimit).toBe(3);
    expect(initialQuota.quota.autoUsed).toBe(0);
    expect(initialQuota.quota.autoLimit).toBe(20);

    for (let i = 0; i < 3; i++) {
      db.rateLimits.clear();
      const res = await api(
        '/api/sync',
        'POST',
        {
          trigger: 'manual',
          buckets: { artists: { [`artist_${i}`]: { data: { name: `Artist ${i}` }, updatedAtMs: 100 + i, deleted: false } } },
        },
        token
      );
      expect(res.status).toBe(200);
    }

    // Immediate cooldown click should not consume extra quota
    const blockedQuota = await api('/api/sync', 'POST', { trigger: 'manual', buckets: {} }, token);
    expect(blockedQuota.status).toBe(429);

    db.rateLimits.clear();
    const overManual = await api('/api/sync', 'POST', { trigger: 'manual', buckets: {} }, token);
    expect(overManual.status).toBe(429);
    const overManualJson: any = await overManual.json();
    expect(overManualJson.reason).toBe('daily_quota');
    expect(overManualJson.quota.manualUsed).toBe(3);
    expect(overManualJson.quota.manualRemaining).toBe(0);

    // Auto open/close still allowed up to 20/day
    const autoRes = await api('/api/sync?sinceVersion=0&trigger=auto_open', 'GET', undefined, token);
    expect(autoRes.status).toBe(200);
    const autoJson: any = await autoRes.json();
    expect(autoJson.quota.autoUsed).toBe(1);
    expect(autoJson.quota.autoRemaining).toBe(19);

    // Auth rate limit: forgot OTP max 3 per email
    for (let i = 0; i < 3; i++) {
      const otpOk = await api('/api/auth/forgot/request-otp', 'POST', {
        email: 'quota@example.com',
      });
      expect(otpOk.status).toBe(200);
    }
    const otpBlocked = await api('/api/auth/forgot/request-otp', 'POST', {
      email: 'quota@example.com',
    });
    expect(otpBlocked.status).toBe(429);
  });
});

describe('JamRoom Durable Object — Authoritative stateVersion & executeAtServerMs', () => {
  it('increments monotonic stateVersion, clamps executeAtServerMs, drops stale heartbeats & responds to PING', () => {
    const room = new JamRoom();
    const hostWs = new MockSocket();
    const guestWs = new MockSocket();
    room.attachWebSocket(hostWs as any);
    room.attachWebSocket(guestWs as any);

    hostWs.dispatchMessage({ type: 'JOIN', userId: 'host_1', displayName: 'Desktop', platform: 'desktop' });
    guestWs.dispatchMessage({ type: 'JOIN', userId: 'guest_1', displayName: 'Android', platform: 'mobile' });

    hostWs.dispatchMessage({
      type: 'TRACK_CHANGE',
      track: { id: 'yt:abc', title: 'Starboy', artist: 'The Weeknd', duration: 230 },
      isPlaying: true,
      positionMs: 0,
      actionSeq: 1,
      executeAtServerMs: Date.now() + 120,
    });

    const trackMsgs = guestWs.decodedMessages().filter((m) => m.type === 'TRACK_CHANGE');
    expect(trackMsgs.length).toBe(1);
    expect(trackMsgs[0].stateSeq).toBe(2);
    expect(trackMsgs[0].stateVersion).toBe(2);
    expect(trackMsgs[0].seqId).toBe(2);
    expect(trackMsgs[0].actorId).toBe('host_1');
    expect(typeof trackMsgs[0].executeAtServerMs).toBe('number');
    expect(trackMsgs[0].executeAtServerMs - trackMsgs[0].serverNowMs).toBeGreaterThanOrEqual(35);
    expect(trackMsgs[0].executeAtServerMs - trackMsgs[0].serverNowMs).toBeLessThanOrEqual(255);

    // Pause increments stateVersion to 3
    guestWs.dispatchMessage({
      type: 'PLAYBACK_STATE',
      isPlaying: false,
      positionMs: 4200,
      actionSeq: 2,
      executeAtServerMs: Date.now() + 120,
    });

    // SEEK and QUEUE_ADD / QUEUE_POP stamp monotonic stateSeq & actorId
    hostWs.dispatchMessage({
      type: 'SEEK',
      positionMs: 18500,
      isPlaying: false,
    });
    const seekMsg = guestWs.decodedMessages().filter((m) => m.type === 'PLAYBACK_STATE').at(-1);
    expect(seekMsg?.isSeek).toBe(true);
    expect(seekMsg?.stateSeq).toBe(4);
    expect(seekMsg?.actorId).toBe('host_1');

    hostWs.dispatchMessage({
      type: 'QUEUE_ADD',
      track: { id: 'yt:next1', title: 'Next Track', artist: 'Artist' },
    });
    hostWs.dispatchMessage({ type: 'QUEUE_POP' });
    const qUpdates = guestWs.decodedMessages().filter((m) => m.type === 'QUEUE_UPDATE');
    expect(qUpdates.at(-2)?.stateSeq).toBe(5);
    expect(qUpdates.at(-2)?.queue.length).toBe(1);
    expect(qUpdates.at(-1)?.stateSeq).toBe(6);
    expect(qUpdates.at(-1)?.queue.length).toBe(0);

    // Stale heartbeat carrying stateVersion 2 must be dropped and never flip pause back to play
    const beforeCount = guestWs.decodedMessages().length;
    hostWs.dispatchMessage({
      type: 'PLAYBACK_STATE',
      isPlaying: true,
      positionMs: 4500,
      heartbeat: true,
      stateVersion: 2,
    });
    expect(guestWs.decodedMessages().length).toBe(beforeCount);

    hostWs.dispatchMessage({ type: 'PING', clientTimeMs: 12345 });
    const pong = hostWs.decodedMessages().find((m) => m.type === 'PONG');
    expect(pong?.clientTimeMs).toBe(12345);
    expect(typeof pong?.serverTimeMs).toBe('number');
  });
});

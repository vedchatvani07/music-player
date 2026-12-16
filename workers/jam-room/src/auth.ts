import { D1DatabaseLike, Env, getClientIp, jsonResponse } from './types';

const PBKDF2_ITERATIONS = 100_000;
const ACCESS_TOKEN_TTL_SEC = 3600; // 1 hour
const REFRESH_TOKEN_TTL_MS = 30 * 24 * 60 * 60 * 1000; // 30 days
const OTP_TTL_MS = 10 * 60 * 1000; // 10 minutes
const OTP_EMAIL_WINDOW_MS = 15 * 60 * 1000; // 15 minutes
const OTP_MAX_REQUESTS_PER_EMAIL_WINDOW = 3;
const OTP_IP_WINDOW_MS = 60 * 60 * 1000; // 1 hour
const OTP_MAX_REQUESTS_PER_IP_WINDOW = 10;
const AUTH_IP_WINDOW_MS = 15 * 60 * 1000; // 15 minutes
const AUTH_MAX_ATTEMPTS_PER_IP_WINDOW = 15;
const OTP_MAX_VERIFY_ATTEMPTS = 5;
const LOGIN_BRUTEFORCE_THRESHOLD = 5;

export interface AuthenticatedUser {
  userId: string;
  email: string;
}

function toBase64Url(bytes: Uint8Array): string {
  let binary = '';
  for (let i = 0; i < bytes.length; i += 1) {
    binary += String.fromCharCode(bytes[i]);
  }
  return btoa(binary).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/g, '');
}

function fromBase64Url(str: string): Uint8Array {
  const padded = str.replace(/-/g, '+').replace(/_/g, '/') +
    '==='.slice((str.length + 3) % 4);
  const bin = atob(padded);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i += 1) {
    out[i] = bin.charCodeAt(i);
  }
  return out;
}

function toHex(bytes: Uint8Array): string {
  return Array.from(bytes)
    .map((b) => b.toString(16).padStart(2, '0'))
    .join('');
}

function fromHex(hex: string): Uint8Array {
  const clean = hex.trim();
  const out = new Uint8Array(clean.length / 2);
  for (let i = 0; i < out.length; i += 1) {
    out[i] = parseInt(clean.slice(i * 2, i * 2 + 2), 16);
  }
  return out;
}

function constantTimeEqual(a: Uint8Array, b: Uint8Array): boolean {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i += 1) {
    diff |= a[i] ^ b[i];
  }
  return diff === 0;
}

async function sha256Hex(input: string): Promise<string> {
  const data = new TextEncoder().encode(input);
  const digest = await crypto.subtle.digest('SHA-256', data);
  return toHex(new Uint8Array(digest));
}

async function derivePasswordHash(
  password: string,
  saltHex: string,
  pepper: string
): Promise<string> {
  const enc = new TextEncoder();
  const keyMaterial = await crypto.subtle.importKey(
    'raw',
    enc.encode(`${pepper}:${password}`),
    { name: 'PBKDF2' },
    false,
    ['deriveBits']
  );
  const bits = await crypto.subtle.deriveBits(
    {
      name: 'PBKDF2',
      salt: fromHex(saltHex) as BufferSource,
      iterations: PBKDF2_ITERATIONS,
      hash: 'SHA-256',
    },
    keyMaterial,
    256
  );
  return toHex(new Uint8Array(bits));
}

function randomHex(byteCount: number): string {
  const buf = new Uint8Array(byteCount);
  crypto.getRandomValues(buf);
  return toHex(buf);
}

function generateRecoveryKey(): string {
  const alphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
  const rand = new Uint8Array(16);
  crypto.getRandomValues(rand);
  const groups: string[] = [];
  for (let g = 0; g < 4; g += 1) {
    let chunk = '';
    for (let i = 0; i < 4; i += 1) {
      chunk += alphabet[rand[g * 4 + i] % alphabet.length];
    }
    groups.push(chunk);
  }
  return `MELO-${groups.join('-')}`;
}

function normalizeEmail(raw: unknown): string {
  return String(raw || '').trim().toLowerCase();
}

function isValidEmail(email: string): boolean {
  return /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email) && email.length <= 254;
}

function isStrongPassword(password: string): boolean {
  return password.length >= 8 && password.length <= 256;
}

async function signJwt(
  payload: { sub: string; email: string; iat: number; exp: number },
  secret: string
): Promise<string> {
  const enc = new TextEncoder();
  const headerB64 = toBase64Url(enc.encode(JSON.stringify({ alg: 'HS256', typ: 'JWT' })));
  const payloadB64 = toBase64Url(enc.encode(JSON.stringify(payload)));
  const unsigned = `${headerB64}.${payloadB64}`;
  const key = await crypto.subtle.importKey(
    'raw',
    enc.encode(secret),
    { name: 'HMAC', hash: 'SHA-256' },
    false,
    ['sign']
  );
  const sig = await crypto.subtle.sign('HMAC', key, enc.encode(unsigned));
  return `${unsigned}.${toBase64Url(new Uint8Array(sig))}`;
}

export async function verifyAccessJwt(
  token: string,
  secret: string,
  nowMs = Date.now()
): Promise<AuthenticatedUser | null> {
  const parts = token.split('.');
  if (parts.length !== 3) return null;
  try {
    const enc = new TextEncoder();
    const key = await crypto.subtle.importKey(
      'raw',
      enc.encode(secret),
      { name: 'HMAC', hash: 'SHA-256' },
      false,
      ['verify']
    );
    const sigBytes = fromBase64Url(parts[2]);
    const ok = await crypto.subtle.verify(
      'HMAC',
      key,
      sigBytes as BufferSource,
      enc.encode(`${parts[0]}.${parts[1]}`)
    );
    if (!ok) return null;

    const jsonStr = new TextDecoder().decode(fromBase64Url(parts[1]));
    const parsed = JSON.parse(jsonStr) as { sub?: string; email?: string; exp?: number };
    if (!parsed.sub || !parsed.email || !parsed.exp) return null;
    if (nowMs >= parsed.exp * 1000) return null;
    return { userId: parsed.sub, email: parsed.email };
  } catch {
    return null;
  }
}

export async function authenticateBearerRequest(
  request: Request,
  env: Env
): Promise<AuthenticatedUser | null> {
  const authHeader = request.headers.get('Authorization') || '';
  const match = authHeader.match(/^Bearer\s+(.+)$/i);
  if (!match) return null;
  const secret = env.JWT_SECRET || 'dev-insecure-jwt-secret-change-me';
  return verifyAccessJwt(match[1].trim(), secret);
}

async function checkRateBlock(
  db: D1DatabaseLike,
  rateKey: string,
  nowMs: number
): Promise<number> {
  const row = await db
    .prepare('SELECT blocked_until_ms FROM rate_limits WHERE rate_key = ?')
    .bind(rateKey)
    .first<{ blocked_until_ms: number }>();
  if (!row || !row.blocked_until_ms) return 0;
  if (row.blocked_until_ms > nowMs) {
    return Math.ceil((row.blocked_until_ms - nowMs) / 1000);
  }
  return 0;
}

async function recordFailedAttemptWithBackoff(
  db: D1DatabaseLike,
  rateKey: string,
  nowMs: number,
  windowMs = 60 * 60 * 1000
): Promise<number> {
  const row = await db
    .prepare(
      'SELECT count, window_start_ms, blocked_until_ms FROM rate_limits WHERE rate_key = ?'
    )
    .bind(rateKey)
    .first<{ count: number; window_start_ms: number; blocked_until_ms: number }>();

  let nextCount = 1;
  let windowStart = nowMs;
  if (row && nowMs - row.window_start_ms < windowMs) {
    nextCount = row.count + 1;
    windowStart = row.window_start_ms;
  }

  let blockedUntil = 0;
  if (nextCount >= LOGIN_BRUTEFORCE_THRESHOLD) {
    const exponent = Math.min(6, nextCount - LOGIN_BRUTEFORCE_THRESHOLD);
    const cooldownSec = 30 * Math.pow(2, exponent); // 30s, 60s, 120s, ..., 1920s
    blockedUntil = nowMs + cooldownSec * 1000;
  }

  await db
    .prepare(
      `INSERT INTO rate_limits (rate_key, count, window_start_ms, blocked_until_ms)
       VALUES (?, ?, ?, ?)
       ON CONFLICT(rate_key) DO UPDATE SET
         count = excluded.count,
         window_start_ms = excluded.window_start_ms,
         blocked_until_ms = excluded.blocked_until_ms`
    )
    .bind(rateKey, nextCount, windowStart, blockedUntil)
    .run();

  return blockedUntil > nowMs ? Math.ceil((blockedUntil - nowMs) / 1000) : 0;
}

async function clearRateKey(db: D1DatabaseLike, rateKey: string): Promise<void> {
  await db.prepare('DELETE FROM rate_limits WHERE rate_key = ?').bind(rateKey).run();
}

async function consumeFixedWindowLimit(
  db: D1DatabaseLike,
  rateKey: string,
  maxRequests: number,
  windowMs: number,
  nowMs: number
): Promise<{ allowed: boolean; retryAfterSec: number }> {
  const row = await db
    .prepare('SELECT count, window_start_ms FROM rate_limits WHERE rate_key = ?')
    .bind(rateKey)
    .first<{ count: number; window_start_ms: number }>();

  if (!row || nowMs - row.window_start_ms >= windowMs) {
    await db
      .prepare(
        `INSERT INTO rate_limits (rate_key, count, window_start_ms, blocked_until_ms)
         VALUES (?, 1, ?, 0)
         ON CONFLICT(rate_key) DO UPDATE SET
           count = 1,
           window_start_ms = excluded.window_start_ms,
           blocked_until_ms = 0`
      )
      .bind(rateKey, nowMs)
      .run();
    return { allowed: true, retryAfterSec: 0 };
  }

  if (row.count >= maxRequests) {
    const remainingMs = Math.max(1000, windowMs - (nowMs - row.window_start_ms));
    return { allowed: false, retryAfterSec: Math.ceil(remainingMs / 1000) };
  }

  await db
    .prepare('UPDATE rate_limits SET count = count + 1 WHERE rate_key = ?')
    .bind(rateKey)
    .run();
  return { allowed: true, retryAfterSec: 0 };
}

async function issueSessionTokens(
  db: D1DatabaseLike,
  env: Env,
  user: { id: string; email: string; syncVersion: number },
  deviceName: string,
  nowMs: number
): Promise<{ accessToken: string; refreshToken: string; user: Record<string, unknown> }> {
  const jwtSecret = env.JWT_SECRET || 'dev-insecure-jwt-secret-change-me';
  const iat = Math.floor(nowMs / 1000);
  const accessToken = await signJwt(
    {
      sub: user.id,
      email: user.email,
      iat,
      exp: iat + ACCESS_TOKEN_TTL_SEC,
    },
    jwtSecret
  );

  const rawRefresh = `melo_rt_${randomHex(32)}`;
  const pepper = env.AUTH_PEPPER || 'dev-insecure-pepper-change-me';
  const refreshHash = await sha256Hex(`${pepper}:${rawRefresh}`);

  await db
    .prepare(
      `INSERT INTO refresh_tokens (token_hash, user_id, device_name, expires_at_ms, created_at_ms)
       VALUES (?, ?, ?, ?, ?)`
    )
    .bind(refreshHash, user.id, deviceName.slice(0, 80) || 'Device', nowMs + REFRESH_TOKEN_TTL_MS, nowMs)
    .run();

  return {
    accessToken,
    refreshToken: rawRefresh,
    user: {
      id: user.id,
      email: user.email,
      syncVersion: user.syncVersion,
    },
  };
}

function generateSixDigitOtp(): string {
  const buf = new Uint32Array(1);
  crypto.getRandomValues(buf);
  const num = buf[0] % 1_000_000;
  return num.toString().padStart(6, '0');
}

export async function handleAuthRequest(
  request: Request,
  env: Env,
  pathname: string,
  ctx?: Pick<ExecutionContext, 'waitUntil'>
): Promise<Response | null> {
  if (!pathname.startsWith('/api/auth/')) return null;

  const db = env.SYNC_DB;
  if (!db) {
    return jsonResponse({ error: 'Account sync service is not configured.' }, 503);
  }

  const pepper = env.AUTH_PEPPER || 'dev-insecure-pepper-change-me';
  const nowMs = Date.now();
  const ip = getClientIp(request);
  const deviceName = request.headers.get('X-Device-Name') || 'Device';

  let body: Record<string, unknown> = {};
  if (request.method === 'POST') {
    try {
      body = (await request.json()) as Record<string, unknown>;
    } catch {
      return jsonResponse({ error: 'Invalid request body.' }, 400);
    }
  }

  if (pathname === '/api/auth/signup' && request.method === 'POST') {
    const signupIpLimit = await consumeFixedWindowLimit(
      db,
      `auth_ip:signup:${ip}`,
      AUTH_MAX_ATTEMPTS_PER_IP_WINDOW,
      AUTH_IP_WINDOW_MS,
      nowMs
    );
    if (!signupIpLimit.allowed) {
      return jsonResponse(
        {
          error: `Too many sign-up attempts. Please wait ${signupIpLimit.retryAfterSec}s and try again.`,
          retryAfterSec: signupIpLimit.retryAfterSec,
        },
        429,
        { 'Retry-After': String(signupIpLimit.retryAfterSec) }
      );
    }

    const email = normalizeEmail(body.email);
    const password = String(body.password || '');
    if (!isValidEmail(email)) {
      return jsonResponse({ error: 'Please enter a valid email address.' }, 400);
    }
    if (!isStrongPassword(password)) {
      return jsonResponse(
        { error: 'Password must be at least 8 characters long.' },
        400
      );
    }

    const existing = await db
      .prepare('SELECT id FROM users WHERE email = ?')
      .bind(email)
      .first<{ id: string }>();
    if (existing) {
      return jsonResponse({ error: 'An account with this email already exists.' }, 409);
    }

    const userId = `usr_${crypto.randomUUID()}`;
    const salt = randomHex(16);
    const passwordHash = await derivePasswordHash(password, salt, pepper);
    const recoveryKey = generateRecoveryKey();
    const recoveryHash = await sha256Hex(`${pepper}:${recoveryKey.toUpperCase()}`);

    await db
      .prepare(
        `INSERT INTO users (id, email, password_hash, salt, recovery_hash, sync_version, created_at_ms, updated_at_ms)
         VALUES (?, ?, ?, ?, ?, 0, ?, ?)`
      )
      .bind(userId, email, passwordHash, salt, recoveryHash, nowMs, nowMs)
      .run();

    const session = await issueSessionTokens(
      db,
      env,
      { id: userId, email, syncVersion: 0 },
      deviceName,
      nowMs
    );
    return jsonResponse({ ...session, recoveryKey }, 201);
  }

  if (pathname === '/api/auth/login' && request.method === 'POST') {
    const loginIpWindow = await consumeFixedWindowLimit(
      db,
      `auth_ip:login:${ip}`,
      AUTH_MAX_ATTEMPTS_PER_IP_WINDOW,
      AUTH_IP_WINDOW_MS,
      nowMs
    );
    if (!loginIpWindow.allowed) {
      return jsonResponse(
        {
          error: `Too many sign-in attempts. Please wait ${loginIpWindow.retryAfterSec}s and try again.`,
          retryAfterSec: loginIpWindow.retryAfterSec,
        },
        429,
        { 'Retry-After': String(loginIpWindow.retryAfterSec) }
      );
    }

    const email = normalizeEmail(body.email);
    const password = String(body.password || '');
    if (!isValidEmail(email) || !password) {
      return jsonResponse({ error: 'Email and password are required.' }, 400);
    }

    const emailKey = `login_fail:email:${email}`;
    const ipKey = `login_fail:ip:${ip}`;
    const blockedSec = Math.max(
      await checkRateBlock(db, emailKey, nowMs),
      await checkRateBlock(db, ipKey, nowMs)
    );
    if (blockedSec > 0) {
      return jsonResponse(
        {
          error: `Too many sign-in attempts. Please wait ${blockedSec}s and try again.`,
          retryAfterSec: blockedSec,
        },
        429,
        { 'Retry-After': String(blockedSec) }
      );
    }

    const user = await db
      .prepare(
        'SELECT id, email, password_hash, salt, sync_version FROM users WHERE email = ?'
      )
      .bind(email)
      .first<{
        id: string;
        email: string;
        password_hash: string;
        salt: string;
        sync_version: number;
      }>();

    if (!user) {
      await recordFailedAttemptWithBackoff(db, emailKey, nowMs);
      await recordFailedAttemptWithBackoff(db, ipKey, nowMs);
      return jsonResponse({ error: 'Incorrect email or password.' }, 401);
    }

    const derived = await derivePasswordHash(password, user.salt, pepper);
    if (!constantTimeEqual(fromHex(derived), fromHex(user.password_hash))) {
      const waitEmail = await recordFailedAttemptWithBackoff(db, emailKey, nowMs);
      const waitIp = await recordFailedAttemptWithBackoff(db, ipKey, nowMs);
      const retryAfterSec = Math.max(waitEmail, waitIp);
      if (retryAfterSec > 0) {
        return jsonResponse(
          {
            error: `Too many sign-in attempts. Please wait ${retryAfterSec}s and try again.`,
            retryAfterSec,
          },
          429,
          { 'Retry-After': String(retryAfterSec) }
        );
      }
      return jsonResponse({ error: 'Incorrect email or password.' }, 401);
    }

    await clearRateKey(db, emailKey);
    await clearRateKey(db, ipKey);
    const session = await issueSessionTokens(
      db,
      env,
      { id: user.id, email: user.email, syncVersion: user.sync_version },
      deviceName,
      nowMs
    );
    return jsonResponse(session, 200);
  }

  if (pathname === '/api/auth/refresh' && request.method === 'POST') {
    const rawRefresh = String(body.refreshToken || '').trim();
    if (!rawRefresh) {
      return jsonResponse({ error: 'Session expired. Please sign in again.' }, 401);
    }
    const hash = await sha256Hex(`${pepper}:${rawRefresh}`);
    const row = await db
      .prepare(
        `SELECT rt.token_hash, rt.user_id, rt.expires_at_ms, u.email, u.sync_version
         FROM refresh_tokens rt
         JOIN users u ON u.id = rt.user_id
         WHERE rt.token_hash = ?`
      )
      .bind(hash)
      .first<{
        token_hash: string;
        user_id: string;
        expires_at_ms: number;
        email: string;
        sync_version: number;
      }>();

    if (!row || row.expires_at_ms <= nowMs) {
      if (row) {
        await db.prepare('DELETE FROM refresh_tokens WHERE token_hash = ?').bind(hash).run();
      }
      return jsonResponse({ error: 'Session expired. Please sign in again.' }, 401);
    }

    // Rotate refresh token: revoke old token immediately
    await db.prepare('DELETE FROM refresh_tokens WHERE token_hash = ?').bind(hash).run();
    const nextSession = await issueSessionTokens(
      db,
      env,
      { id: row.user_id, email: row.email, syncVersion: row.sync_version },
      deviceName,
      nowMs
    );
    return jsonResponse(nextSession, 200);
  }

  if (pathname === '/api/auth/logout' && request.method === 'POST') {
    const rawRefresh = String(body.refreshToken || '').trim();
    if (rawRefresh) {
      const hash = await sha256Hex(`${pepper}:${rawRefresh}`);
      await db.prepare('DELETE FROM refresh_tokens WHERE token_hash = ?').bind(hash).run();
    }
    return jsonResponse({ ok: true }, 200);
  }

  if (pathname === '/api/auth/change-password' && request.method === 'POST') {
    const authUser = await authenticateBearerRequest(request, env);
    if (!authUser) {
      return jsonResponse({ error: 'Please sign in first.' }, 401);
    }
    const currentPassword = body.currentPassword ? String(body.currentPassword) : '';
    const confirmTrustedSession = Boolean(body.confirmTrustedSession);
    const newPassword = String(body.newPassword || '');
    const rotateRecoveryKey = Boolean(body.rotateRecoveryKey);

    if (!isStrongPassword(newPassword)) {
      return jsonResponse(
        { error: 'New password must be at least 8 characters long.' },
        400
      );
    }

    const user = await db
      .prepare('SELECT id, email, password_hash, salt, sync_version FROM users WHERE id = ?')
      .bind(authUser.userId)
      .first<{
        id: string;
        email: string;
        password_hash: string;
        salt: string;
        sync_version: number;
      }>();
    if (!user) {
      return jsonResponse({ error: 'Account not found.' }, 404);
    }

    if (currentPassword) {
      const derived = await derivePasswordHash(currentPassword, user.salt, pepper);
      if (!constantTimeEqual(fromHex(derived), fromHex(user.password_hash))) {
        return jsonResponse({ error: 'Current password is incorrect.' }, 401);
      }
    } else if (!confirmTrustedSession) {
      return jsonResponse(
        { error: 'Please enter your current password to continue.' },
        400
      );
    }

    const nextSalt = randomHex(16);
    const nextHash = await derivePasswordHash(newPassword, nextSalt, pepper);
    let nextRecoveryKey: string | undefined;
    if (rotateRecoveryKey) {
      nextRecoveryKey = generateRecoveryKey();
      const nextRecoveryHash = await sha256Hex(`${pepper}:${nextRecoveryKey}`);
      await db
        .prepare(
          'UPDATE users SET password_hash = ?, salt = ?, recovery_hash = ?, updated_at_ms = ? WHERE id = ?'
        )
        .bind(nextHash, nextSalt, nextRecoveryHash, nowMs, user.id)
        .run();
    } else {
      await db
        .prepare(
          'UPDATE users SET password_hash = ?, salt = ?, updated_at_ms = ? WHERE id = ?'
        )
        .bind(nextHash, nextSalt, nowMs, user.id)
        .run();
    }

    // Revoke all previous refresh tokens & issue a fresh pair for this trusted device
    await db.prepare('DELETE FROM refresh_tokens WHERE user_id = ?').bind(user.id).run();
    const session = await issueSessionTokens(
      db,
      env,
      { id: user.id, email: user.email, syncVersion: user.sync_version },
      deviceName,
      nowMs
    );
    return jsonResponse(
      { ok: true, ...session, ...(nextRecoveryKey ? { recoveryKey: nextRecoveryKey } : {}) },
      200
    );
  }

  if (pathname === '/api/auth/forgot/request-otp' && request.method === 'POST') {
    const email = normalizeEmail(body.email);
    if (!isValidEmail(email)) {
      return jsonResponse({ error: 'Please enter a valid email address.' }, 400);
    }

    const emailLimit = await consumeFixedWindowLimit(
      db,
      `otp_req:email:${email}`,
      OTP_MAX_REQUESTS_PER_EMAIL_WINDOW,
      OTP_EMAIL_WINDOW_MS,
      nowMs
    );
    const ipLimit = await consumeFixedWindowLimit(
      db,
      `otp_req:ip:${ip}`,
      OTP_MAX_REQUESTS_PER_IP_WINDOW,
      OTP_IP_WINDOW_MS,
      nowMs
    );
    if (!emailLimit.allowed || !ipLimit.allowed) {
      const retryAfterSec = Math.max(emailLimit.retryAfterSec, ipLimit.retryAfterSec);
      return jsonResponse(
        {
          error: `Please wait ${retryAfterSec}s before requesting another code.`,
          retryAfterSec,
        },
        429,
        { 'Retry-After': String(retryAfterSec) }
      );
    }

    const user = await db
      .prepare('SELECT id, email FROM users WHERE email = ?')
      .bind(email)
      .first<{ id: string; email: string }>();

    if (user) {
      const otp = generateSixDigitOtp();
      const otpHash = await sha256Hex(`${pepper}:${user.id}:${otp}`);
      await db
        .prepare('UPDATE password_reset_otps SET used = 1 WHERE user_id = ? AND used = 0')
        .bind(user.id)
        .run();
      await db
        .prepare(
          `INSERT INTO password_reset_otps (id, user_id, otp_hash, expires_at_ms, attempts, used, created_at_ms)
           VALUES (?, ?, ?, ?, 0, 0, ?)`
        )
        .bind(`otp_${crypto.randomUUID()}`, user.id, otpHash, nowMs + OTP_TTL_MS, nowMs)
        .run();

      if (env.GAS_MAIL_RELAY_URL && env.GAS_MAIL_RELAY_SECRET) {
        const relayPromise = fetch(env.GAS_MAIL_RELAY_URL, {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({
            secret: env.GAS_MAIL_RELAY_SECRET,
            to: user.email,
            otp,
            appName: 'MELØ',
          }),
        }).catch(() => {
          // Never reveal email delivery diagnostics externally
        });
        if (ctx && typeof ctx.waitUntil === 'function') {
          ctx.waitUntil(relayPromise);
        } else {
          void relayPromise;
        }
      }
    }

    // Uniform generic response so account existence is never leaked
    return jsonResponse(
      {
        ok: true,
        message: 'If an account matches that email, a 6-digit verification code has been sent.',
      },
      200
    );
  }

  if (pathname === '/api/auth/forgot/verify-otp' && request.method === 'POST') {
    const email = normalizeEmail(body.email);
    const otp = String(body.otp || '').trim();
    const newPassword = String(body.newPassword || '');

    if (!isValidEmail(email) || !/^\d{6}$/.test(otp)) {
      return jsonResponse({ error: 'Please enter a valid 6-digit verification code.' }, 400);
    }
    if (!isStrongPassword(newPassword)) {
      return jsonResponse(
        { error: 'Password must be at least 8 characters long.' },
        400
      );
    }

    const user = await db
      .prepare('SELECT id, email, sync_version FROM users WHERE email = ?')
      .bind(email)
      .first<{ id: string; email: string; sync_version: number }>();
    if (!user) {
      return jsonResponse({ error: 'Invalid or expired verification code.' }, 400);
    }

    const otpRow = await db
      .prepare(
        `SELECT id, otp_hash, expires_at_ms, attempts
         FROM password_reset_otps
         WHERE user_id = ? AND used = 0
         ORDER BY created_at_ms DESC
         LIMIT 1`
      )
      .bind(user.id)
      .first<{
        id: string;
        otp_hash: string;
        expires_at_ms: number;
        attempts: number;
      }>();

    if (!otpRow || otpRow.expires_at_ms <= nowMs || otpRow.attempts >= OTP_MAX_VERIFY_ATTEMPTS) {
      return jsonResponse({ error: 'Invalid or expired verification code.' }, 400);
    }

    const expectedHash = await sha256Hex(`${pepper}:${user.id}:${otp}`);
    if (!constantTimeEqual(fromHex(expectedHash), fromHex(otpRow.otp_hash))) {
      await db
        .prepare('UPDATE password_reset_otps SET attempts = attempts + 1 WHERE id = ?')
        .bind(otpRow.id)
        .run();
      return jsonResponse({ error: 'Invalid or expired verification code.' }, 400);
    }

    const nextSalt = randomHex(16);
    const nextHash = await derivePasswordHash(newPassword, nextSalt, pepper);
    await db.batch([
      db
        .prepare('UPDATE password_reset_otps SET used = 1 WHERE id = ?')
        .bind(otpRow.id),
      db
        .prepare('UPDATE users SET password_hash = ?, salt = ?, updated_at_ms = ? WHERE id = ?')
        .bind(nextHash, nextSalt, nowMs, user.id),
      db.prepare('DELETE FROM refresh_tokens WHERE user_id = ?').bind(user.id),
    ]);

    const session = await issueSessionTokens(
      db,
      env,
      { id: user.id, email: user.email, syncVersion: user.sync_version },
      deviceName,
      nowMs
    );
    return jsonResponse(session, 200);
  }

  if (pathname === '/api/auth/forgot/recovery-key' && request.method === 'POST') {
    const email = normalizeEmail(body.email);
    const recoveryKeyInput = String(body.recoveryKey || '').trim().toUpperCase();
    const newPassword = String(body.newPassword || '');

    if (!isValidEmail(email) || !recoveryKeyInput) {
      return jsonResponse({ error: 'Email and Recovery Key are required.' }, 400);
    }
    if (!isStrongPassword(newPassword)) {
      return jsonResponse(
        { error: 'Password must be at least 8 characters long.' },
        400
      );
    }

    const rateKey = `recovery_fail:${email}`;
    const blockedSec = await checkRateBlock(db, rateKey, nowMs);
    if (blockedSec > 0) {
      return jsonResponse(
        {
          error: `Too many recovery attempts. Please wait ${blockedSec}s and try again.`,
          retryAfterSec: blockedSec,
        },
        429,
        { 'Retry-After': String(blockedSec) }
      );
    }

    const user = await db
      .prepare('SELECT id, email, recovery_hash, sync_version FROM users WHERE email = ?')
      .bind(email)
      .first<{
        id: string;
        email: string;
        recovery_hash: string;
        sync_version: number;
      }>();

    if (!user) {
      await recordFailedAttemptWithBackoff(db, rateKey, nowMs);
      return jsonResponse({ error: 'Incorrect email or Recovery Key.' }, 401);
    }

    const inputHash = await sha256Hex(`${pepper}:${recoveryKeyInput}`);
    if (!constantTimeEqual(fromHex(inputHash), fromHex(user.recovery_hash))) {
      const waitSec = await recordFailedAttemptWithBackoff(db, rateKey, nowMs);
      if (waitSec > 0) {
        return jsonResponse(
          {
            error: `Too many recovery attempts. Please wait ${waitSec}s and try again.`,
            retryAfterSec: waitSec,
          },
          429,
          { 'Retry-After': String(waitSec) }
        );
      }
      return jsonResponse({ error: 'Incorrect email or Recovery Key.' }, 401);
    }

    await clearRateKey(db, rateKey);
    const nextSalt = randomHex(16);
    const nextHash = await derivePasswordHash(newPassword, nextSalt, pepper);
    const nextRecoveryKey = generateRecoveryKey();
    const nextRecoveryHash = await sha256Hex(`${pepper}:${nextRecoveryKey}`);

    await db.batch([
      db
        .prepare(
          'UPDATE users SET password_hash = ?, salt = ?, recovery_hash = ?, updated_at_ms = ? WHERE id = ?'
        )
        .bind(nextHash, nextSalt, nextRecoveryHash, nowMs, user.id),
      db.prepare('DELETE FROM refresh_tokens WHERE user_id = ?').bind(user.id),
    ]);

    const session = await issueSessionTokens(
      db,
      env,
      { id: user.id, email: user.email, syncVersion: user.sync_version },
      deviceName,
      nowMs
    );
    return jsonResponse({ ...session, recoveryKey: nextRecoveryKey }, 200);
  }

  return null;
}

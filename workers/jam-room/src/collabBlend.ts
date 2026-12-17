import { authenticateBearerRequest } from './auth';
import { BucketPayloadMap, D1DatabaseLike, Env, jsonResponse } from './types';

let tablesEnsured = false;

const INVITE_ALPHABET = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
const DIRTY_TRACK_RE =
  /\b(slowed|reverb|lofi\s+mix|8d\s+audio|nightcore|remix|mashup|megamix|nonstop|jukebox|whatsapp\s+status|#shorts|karaoke|instrumental\s+cover|ringtone)\b/i;

export function formatUsernameDisplay(raw?: string | null, fallbackEmail?: string): string {
  const clean = String(raw || '').trim().replace(/^@+/, '').trim();
  if (clean) {
    return clean.charAt(0).toUpperCase() + clean.slice(1);
  }
  const emailLocal = String(fallbackEmail || '').split('@')[0]?.replace(/[^a-zA-Z0-9._-]/g, '').trim() || 'Listener';
  return emailLocal.charAt(0).toUpperCase() + emailLocal.slice(1);
}

function generateCode(len = 6): string {
  const bytes = new Uint8Array(len);
  crypto.getRandomValues(bytes);
  let out = '';
  for (let i = 0; i < len; i += 1) {
    out += INVITE_ALPHABET[bytes[i] % INVITE_ALPHABET.length];
  }
  return out;
}

function randomId(prefix: string): string {
  const bytes = new Uint8Array(10);
  crypto.getRandomValues(bytes);
  const hex = Array.from(bytes, (b) => b.toString(16).padStart(2, '0')).join('');
  return `${prefix}_${hex}`;
}

export async function ensureCollabBlendTables(db: D1DatabaseLike): Promise<void> {
  if (tablesEnsured) return;
  try {
    await db.batch([
      db.prepare(
        `CREATE TABLE IF NOT EXISTS collab_playlists (
          id TEXT PRIMARY KEY,
          invite_code TEXT UNIQUE NOT NULL,
          owner_id TEXT NOT NULL,
          name TEXT NOT NULL,
          is_locked INTEGER NOT NULL DEFAULT 0,
          version INTEGER NOT NULL DEFAULT 1,
          updated_at INTEGER NOT NULL,
          status TEXT NOT NULL DEFAULT 'active',
          ended_at INTEGER
        )`
      ),
      db.prepare(
        `CREATE TABLE IF NOT EXISTS collab_members (
          playlist_id TEXT NOT NULL,
          user_id TEXT NOT NULL,
          username TEXT NOT NULL,
          role TEXT NOT NULL,
          joined_at INTEGER NOT NULL,
          PRIMARY KEY (playlist_id, user_id)
        )`
      ),
      db.prepare(
        `CREATE TABLE IF NOT EXISTS collab_tracks (
          playlist_id TEXT NOT NULL,
          track_key TEXT NOT NULL,
          track_json TEXT NOT NULL,
          added_by_user_id TEXT NOT NULL,
          added_by_name TEXT NOT NULL,
          added_at INTEGER NOT NULL,
          is_deleted INTEGER NOT NULL DEFAULT 0,
          updated_at INTEGER NOT NULL,
          PRIMARY KEY (playlist_id, track_key)
        )`
      ),
      db.prepare(
        `CREATE TABLE IF NOT EXISTS friend_blends (
          id TEXT PRIMARY KEY,
          invite_code TEXT UNIQUE NOT NULL,
          user_a_id TEXT NOT NULL,
          user_a_name TEXT NOT NULL,
          user_b_id TEXT NOT NULL DEFAULT '',
          user_b_name TEXT NOT NULL DEFAULT '',
          match_percent INTEGER NOT NULL DEFAULT 0,
          shared_vibe_label TEXT NOT NULL DEFAULT '',
          tracks_json TEXT NOT NULL DEFAULT '[]',
          refreshed_at INTEGER NOT NULL DEFAULT 0,
          refresh_date TEXT NOT NULL DEFAULT '',
          refresh_count_today INTEGER NOT NULL DEFAULT 0,
          created_at INTEGER NOT NULL
        )`
      ),
    ]);
    try {
      await db.prepare("ALTER TABLE collab_playlists ADD COLUMN status TEXT NOT NULL DEFAULT 'active'").run();
    } catch {
      // Column already exists via migration 0004
    }
    try {
      await db.prepare('ALTER TABLE collab_playlists ADD COLUMN ended_at INTEGER').run();
    } catch {
      // Column already exists via migration 0004
    }
    tablesEnsured = true;
  } catch {
    // Migration 0003 creates tables in production D1.
  }
}

async function resolveUserDisplayName(
  db: D1DatabaseLike,
  userId: string,
  email: string,
  explicitName?: string
): Promise<string> {
  if (explicitName && explicitName.trim()) {
    return formatUsernameDisplay(explicitName, email);
  }
  try {
    const row = await db
      .prepare('SELECT payload_json FROM sync_buckets WHERE user_id = ? AND bucket_key = ?')
      .bind(userId, 'settings')
      .first<{ payload_json: string }>();
    if (row?.payload_json) {
      const parsed = JSON.parse(row.payload_json) as BucketPayloadMap;
      const usernameEnv = parsed['melo_username'] || parsed['username'];
      const val =
        usernameEnv && typeof usernameEnv.data === 'object' && usernameEnv.data !== null
          ? (usernameEnv.data as Record<string, unknown>).value
          : usernameEnv?.data;
      if (typeof val === 'string' && val.trim()) {
        return formatUsernameDisplay(val, email);
      }
    }
  } catch {
    // Fall back to email prefix
  }
  return formatUsernameDisplay(undefined, email);
}

async function loadCollabDetails(db: D1DatabaseLike, playlistId: string) {
  const pl = await db
    .prepare(
      "SELECT id, invite_code, owner_id, name, is_locked, version, updated_at, COALESCE(status, 'active') AS status, ended_at FROM collab_playlists WHERE id = ?"
    )
    .bind(playlistId)
    .first<{
      id: string;
      invite_code: string;
      owner_id: string;
      name: string;
      is_locked: number;
      version: number;
      updated_at: number;
      status?: string;
      ended_at?: number | null;
    }>();
  if (!pl) return null;

  const membersRes = await db
    .prepare('SELECT playlist_id, user_id, username, role, joined_at FROM collab_members WHERE playlist_id = ?')
    .bind(playlistId)
    .all<{
      playlist_id: string;
      user_id: string;
      username: string;
      role: string;
      joined_at: number;
    }>();

  const tracksRes = await db
    .prepare(
      'SELECT playlist_id, track_key, track_json, added_by_user_id, added_by_name, added_at, is_deleted, updated_at FROM collab_tracks WHERE playlist_id = ?'
    )
    .bind(playlistId)
    .all<{
      playlist_id: string;
      track_key: string;
      track_json: string;
      added_by_user_id: string;
      added_by_name: string;
      added_at: number;
      is_deleted: number;
      updated_at: number;
    }>();

  const activeTracks: unknown[] = [];
  const trackStates: Array<{
    trackKey: string;
    track: Record<string, unknown>;
    addedByUserId: string;
    addedByName: string;
    addedAt: number;
    isDeleted: boolean;
    updatedAt: number;
  }> = [];

  const sortedRows = [...tracksRes.results].sort((a, b) => a.added_at - b.added_at);
  for (const row of sortedRows) {
    let parsedTrack: Record<string, unknown> = {};
    try {
      const obj = JSON.parse(row.track_json);
      if (obj && typeof obj === 'object') parsedTrack = obj as Record<string, unknown>;
    } catch {}
    trackStates.push({
      trackKey: row.track_key,
      track: parsedTrack,
      addedByUserId: row.added_by_user_id,
      addedByName: row.added_by_name,
      addedAt: row.added_at,
      isDeleted: row.is_deleted === 1,
      updatedAt: row.updated_at,
    });
    if (row.is_deleted !== 1) {
      activeTracks.push({
        ...parsedTrack,
        trackKey: row.track_key,
        addedByUserId: row.added_by_user_id,
        addedByName: row.added_by_name,
        addedAt: row.added_at,
      });
    }
  }

  const plStatus = pl.status === 'ended' ? 'ended' : 'active';
  return {
    playlist: {
      id: pl.id,
      inviteCode: plStatus === 'ended' ? '' : pl.invite_code,
      ownerId: pl.owner_id,
      name: pl.name,
      isLocked: pl.is_locked === 1,
      version: pl.version,
      updatedAt: pl.updated_at,
      status: plStatus,
      endedAt: pl.ended_at ?? null,
    },
    members: membersRes.results.map((m) => ({
      userId: m.user_id,
      username: m.username,
      role: m.role,
      joinedAt: m.joined_at,
    })),
    tracks: activeTracks,
    trackStates,
  };
}

function normalizeTrackKeyFromObject(track: Record<string, unknown>): string {
  const explicit = String(track.trackKey || '').trim();
  if (explicit) return explicit;
  const src = String(track.source || track.provider || 'youtube').trim().toLowerCase();
  const id = String(track.sourceId || track.providerTrackId || track.id || '').trim();
  if (id) {
    return id.includes(':') ? id : `${src === 'jiosaavn' ? 'js' : src === 'soundcloud' ? 'sc' : 'yt'}:${id}`;
  }
  const title = String(track.title || '').trim().toLowerCase();
  const artist = String(track.artist || '').trim().toLowerCase();
  return title ? `meta:${title}::${artist}` : randomId('trk');
}

export async function handleCollabRequest(
  request: Request,
  env: Env,
  pathname: string
): Promise<Response | null> {
  if (!pathname.startsWith('/api/collab')) return null;

  const db = env.SYNC_DB;
  if (!db) return jsonResponse({ error: 'Collaborative playlists are unavailable right now.' }, 503);

  const authUser = await authenticateBearerRequest(request, env);
  if (!authUser) return jsonResponse({ error: 'Please sign in to collaborate on playlists.' }, 401);

  await ensureCollabBlendTables(db);
  const nowMs = Date.now();

  if (pathname === '/api/collab' && request.method === 'GET') {
    const memberRows = await db
      .prepare('SELECT playlist_id, role FROM collab_members WHERE user_id = ?')
      .bind(authUser.userId)
      .all<{ playlist_id: string; role: string }>();

    const list: unknown[] = [];
    for (const row of memberRows.results) {
      const details = await loadCollabDetails(db, row.playlist_id);
      if (details) list.push(details);
    }
    return jsonResponse({ ok: true, playlists: list }, 200);
  }

  if (pathname === '/api/collab/create' && request.method === 'POST') {
    let body: Record<string, unknown> = {};
    try {
      body = (await request.json()) as Record<string, unknown>;
    } catch {
      return jsonResponse({ error: 'Invalid request body.' }, 400);
    }

    const name = String(body.name || '').trim().slice(0, 80);
    if (!name) return jsonResponse({ error: 'Playlist name is required.' }, 400);

    const requestedId = String(body.playlistId || '').trim();
    const playlistId = requestedId || randomId('collab');

    // If caller already owns this collaborative playlist, return or re-activate it
    const existing = await db
      .prepare("SELECT id, owner_id, COALESCE(status, 'active') AS status FROM collab_playlists WHERE id = ?")
      .bind(playlistId)
      .first<{ id: string; owner_id: string; status?: string }>();
    if (existing) {
      if (existing.owner_id !== authUser.userId) {
        return jsonResponse({ error: 'Only the playlist owner can convert this playlist.' }, 403);
      }
      if (existing.status === 'ended') {
        const freshCode = generateCode(6);
        await db
          .prepare(
            "UPDATE collab_playlists SET status = 'active', ended_at = NULL, is_locked = 0, invite_code = ?, name = ?, version = version + 1, updated_at = ? WHERE id = ?"
          )
          .bind(freshCode, name, nowMs, playlistId)
          .run();
      }
      const details = await loadCollabDetails(db, playlistId);
      return jsonResponse({ ok: true, ...details }, 200);
    }

    const ownerName = await resolveUserDisplayName(
      db,
      authUser.userId,
      authUser.email,
      typeof body.username === 'string' ? body.username : undefined
    );
    const inviteCode = generateCode(6);

    const stmts = [
      db
        .prepare(
          'INSERT INTO collab_playlists (id, invite_code, owner_id, name, is_locked, version, updated_at) VALUES (?, ?, ?, ?, 0, 1, ?)'
        )
        .bind(playlistId, inviteCode, authUser.userId, name, nowMs),
      db
        .prepare(
          'INSERT INTO collab_members (playlist_id, user_id, username, role, joined_at) VALUES (?, ?, ?, ?, ?)'
        )
        .bind(playlistId, authUser.userId, ownerName, 'owner', nowMs),
    ];

    const initialTracks = Array.isArray(body.tracks) ? body.tracks : [];
    for (let i = 0; i < initialTracks.length && i < 300; i += 1) {
      const tr = initialTracks[i];
      if (!tr || typeof tr !== 'object') continue;
      const trackObj = tr as Record<string, unknown>;
      const trackKey = normalizeTrackKeyFromObject(trackObj);
      stmts.push(
        db
          .prepare(
            `INSERT INTO collab_tracks (playlist_id, track_key, track_json, added_by_user_id, added_by_name, added_at, is_deleted, updated_at)
             VALUES (?, ?, ?, ?, ?, ?, 0, ?)
             ON CONFLICT(playlist_id, track_key) DO UPDATE SET
               track_json = excluded.track_json,
               is_deleted = 0,
               updated_at = excluded.updated_at`
          )
          .bind(playlistId, trackKey, JSON.stringify(trackObj), authUser.userId, ownerName, nowMs + i, nowMs)
      );
    }
    await db.batch(stmts);

    const details = await loadCollabDetails(db, playlistId);
    return jsonResponse({ ok: true, ...details }, 201);
  }

  if (pathname === '/api/collab/join' && request.method === 'POST') {
    let body: Record<string, unknown> = {};
    try {
      body = (await request.json()) as Record<string, unknown>;
    } catch {
      return jsonResponse({ error: 'Invalid request body.' }, 400);
    }
    const inviteCode = String(body.inviteCode || body.code || '').trim().toUpperCase();
    if (!/^[A-Z0-9]{6}$/.test(inviteCode)) {
      return jsonResponse({ error: 'Please enter a valid 6-character invite code.' }, 400);
    }

    const pl = await db
      .prepare(
        "SELECT id, owner_id, COALESCE(status, 'active') AS status FROM collab_playlists WHERE invite_code = ? OR invite_code = ?"
      )
      .bind(inviteCode, `REVOKED_${inviteCode}`)
      .first<{ id: string; owner_id: string; status?: string }>();
    if (!pl) return jsonResponse({ error: 'Collaborative playlist code not found.' }, 404);
    if (pl.status === 'ended') {
      return jsonResponse({ error: 'collab_ended', status: 'ended' }, 409);
    }

    const displayName = await resolveUserDisplayName(
      db,
      authUser.userId,
      authUser.email,
      typeof body.username === 'string' ? body.username : undefined
    );
    const existingMember = await db
      .prepare('SELECT role FROM collab_members WHERE playlist_id = ? AND user_id = ?')
      .bind(pl.id, authUser.userId)
      .first<{ role: string }>();

    const role = existingMember?.role || (pl.owner_id === authUser.userId ? 'owner' : 'editor');
    await db
      .prepare(
        `INSERT INTO collab_members (playlist_id, user_id, username, role, joined_at)
         VALUES (?, ?, ?, ?, ?)
         ON CONFLICT(playlist_id, user_id) DO UPDATE SET username = excluded.username`
      )
      .bind(pl.id, authUser.userId, displayName, role, nowMs)
      .run();

    const details = await loadCollabDetails(db, pl.id);
    return jsonResponse({ ok: true, ...details }, 200);
  }

  const getMatch = pathname.match(/^\/api\/collab\/([A-Za-z0-9_-]+)$/);
  if (getMatch && request.method === 'GET') {
    const playlistId = getMatch[1];
    const member = await db
      .prepare('SELECT role FROM collab_members WHERE playlist_id = ? AND user_id = ?')
      .bind(playlistId, authUser.userId)
      .first<{ role: string }>();
    if (!member) return jsonResponse({ error: 'You are not a member of this playlist.' }, 403);

    const details = await loadCollabDetails(db, playlistId);
    if (!details) return jsonResponse({ error: 'Playlist not found.' }, 404);
    return jsonResponse({ ok: true, ...details }, 200);
  }

  const syncMatch = pathname.match(/^\/api\/collab\/([A-Za-z0-9_-]+)\/sync$/);
  if (syncMatch && request.method === 'POST') {
    const playlistId = syncMatch[1];
    let body: Record<string, unknown> = {};
    try {
      body = (await request.json()) as Record<string, unknown>;
    } catch {
      return jsonResponse({ error: 'Invalid sync payload.' }, 400);
    }

    const member = await db
      .prepare('SELECT role, username FROM collab_members WHERE playlist_id = ? AND user_id = ?')
      .bind(playlistId, authUser.userId)
      .first<{ role: string; username: string }>();
    if (!member) return jsonResponse({ error: 'You are not a member of this playlist.' }, 403);

    const pl = await db
      .prepare("SELECT id, owner_id, is_locked, version, COALESCE(status, 'active') AS status FROM collab_playlists WHERE id = ?")
      .bind(playlistId)
      .first<{ id: string; owner_id: string; is_locked: number; version: number; status?: string }>();
    if (!pl) return jsonResponse({ error: 'Playlist not found.' }, 404);
    if (pl.status === 'ended') {
      return jsonResponse({ error: 'collab_ended', status: 'ended' }, 409);
    }

    if (pl.is_locked === 1 && member.role !== 'owner') {
      return jsonResponse({ error: 'Editing is locked by the playlist owner.' }, 403);
    }

    const displayName = formatUsernameDisplay(
      typeof body.username === 'string' ? body.username : member.username,
      authUser.email
    );

    const existingRows = await db
      .prepare('SELECT track_key, updated_at, added_at FROM collab_tracks WHERE playlist_id = ?')
      .bind(playlistId)
      .all<{ track_key: string; updated_at: number; added_at: number }>();
    const existingMap = new Map(existingRows.results.map((r) => [r.track_key, r]));

    const changes = Array.isArray(body.changes) ? body.changes : [];
    const stmts = [];
    for (let i = 0; i < changes.length && i < 300; i += 1) {
      const ch = changes[i];
      if (!ch || typeof ch !== 'object') continue;
      const entry = ch as Record<string, unknown>;
      const trackObj =
        entry.track && typeof entry.track === 'object'
          ? (entry.track as Record<string, unknown>)
          : {};
      const trackKey =
        String(entry.trackKey || '').trim() || normalizeTrackKeyFromObject(trackObj);
      if (!trackKey) continue;

      const itemUpdatedAt = Number(entry.updatedAt) || nowMs;
      const prev = existingMap.get(trackKey);
      if (prev && prev.updated_at > itemUpdatedAt) {
        continue; // Server already holds a newer edit for this track key (CRDT/LWW per-track safety)
      }

      const isDeleted = entry.isDeleted === true ? 1 : 0;
      const addedAt = prev?.added_at ?? (Number(entry.addedAt) || nowMs + i);
      const addedByName = formatUsernameDisplay(
        typeof entry.addedByName === 'string' ? entry.addedByName : displayName,
        authUser.email
      );

      stmts.push(
        db
          .prepare(
            `INSERT INTO collab_tracks (playlist_id, track_key, track_json, added_by_user_id, added_by_name, added_at, is_deleted, updated_at)
             VALUES (?, ?, ?, ?, ?, ?, ?, ?)
             ON CONFLICT(playlist_id, track_key) DO UPDATE SET
               track_json = CASE WHEN excluded.is_deleted = 0 AND excluded.track_json != '{}' THEN excluded.track_json ELSE collab_tracks.track_json END,
               is_deleted = excluded.is_deleted,
               updated_at = excluded.updated_at`
          )
          .bind(
            playlistId,
            trackKey,
            JSON.stringify(trackObj),
            authUser.userId,
            addedByName,
            addedAt,
            isDeleted,
            itemUpdatedAt
          )
      );
    }

    const nextName =
      typeof body.name === 'string' && body.name.trim() && member.role === 'owner'
        ? body.name.trim().slice(0, 80)
        : null;

    stmts.push(
      nextName
        ? db
            .prepare('UPDATE collab_playlists SET name = ?, version = version + 1, updated_at = ? WHERE id = ?')
            .bind(nextName, nowMs, playlistId)
        : db
            .prepare('UPDATE collab_playlists SET version = version + 1, updated_at = ? WHERE id = ?')
            .bind(nowMs, playlistId)
    );

    await db.batch(stmts);
    const details = await loadCollabDetails(db, playlistId);
    return jsonResponse({ ok: true, ...details }, 200);
  }

  const endMatch = pathname.match(/^\/api\/collab\/([A-Za-z0-9_-]+)\/end$/);
  if (endMatch && request.method === 'POST') {
    const playlistId = endMatch[1];
    const pl = await db
      .prepare("SELECT id, owner_id, invite_code, COALESCE(status, 'active') AS status FROM collab_playlists WHERE id = ?")
      .bind(playlistId)
      .first<{ id: string; owner_id: string; invite_code: string; status?: string }>();
    if (!pl) return jsonResponse({ error: 'Playlist not found.' }, 404);
    if (pl.owner_id !== authUser.userId) {
      return jsonResponse({ error: 'Only the playlist owner can remove collaboration.' }, 403);
    }

    if (pl.status !== 'ended') {
      const revokedCode = pl.invite_code.startsWith('REVOKED_')
        ? pl.invite_code
        : `REVOKED_${pl.invite_code}`;
      await db
        .prepare(
          "UPDATE collab_playlists SET status = 'ended', ended_at = ?, is_locked = 1, invite_code = ?, version = version + 1, updated_at = ? WHERE id = ?"
        )
        .bind(nowMs, revokedCode, nowMs, playlistId)
        .run();
    }

    const details = await loadCollabDetails(db, playlistId);
    return jsonResponse({ ok: true, ...details }, 200);
  }

  const settingsMatch = pathname.match(/^\/api\/collab\/([A-Za-z0-9_-]+)\/settings$/);
  if (settingsMatch && request.method === 'POST') {
    const playlistId = settingsMatch[1];
    let body: Record<string, unknown> = {};
    try {
      body = (await request.json()) as Record<string, unknown>;
    } catch {
      return jsonResponse({ error: 'Invalid settings payload.' }, 400);
    }

    const pl = await db
      .prepare("SELECT id, owner_id, invite_code, is_locked, name, COALESCE(status, 'active') AS status FROM collab_playlists WHERE id = ?")
      .bind(playlistId)
      .first<{ id: string; owner_id: string; invite_code: string; is_locked: number; name: string; status?: string }>();
    if (!pl) return jsonResponse({ error: 'Playlist not found.' }, 404);
    if (pl.status === 'ended') {
      return jsonResponse({ error: 'collab_ended', status: 'ended' }, 409);
    }
    if (pl.owner_id !== authUser.userId) {
      return jsonResponse({ error: 'Only the playlist owner can update settings.' }, 403);
    }

    const nextLocked =
      typeof body.isLocked === 'boolean' ? (body.isLocked ? 1 : 0) : pl.is_locked;
    const nextCode = body.regenerateCode === true ? generateCode(6) : pl.invite_code;
    const nextName =
      typeof body.name === 'string' && body.name.trim() ? body.name.trim().slice(0, 80) : pl.name;

    await db
      .prepare(
        'UPDATE collab_playlists SET is_locked = ?, invite_code = ?, name = ?, version = version + 1, updated_at = ? WHERE id = ?'
      )
      .bind(nextLocked, nextCode, nextName, nowMs, playlistId)
      .run();

    const removeUserId = String(body.removeUserId || '').trim();
    if (removeUserId && removeUserId !== pl.owner_id) {
      await db
        .prepare('DELETE FROM collab_members WHERE playlist_id = ? AND user_id = ?')
        .bind(playlistId, removeUserId)
        .run();
    }

    const details = await loadCollabDetails(db, playlistId);
    return jsonResponse({ ok: true, ...details }, 200);
  }

  return jsonResponse({ error: 'Not found.' }, 404);
}

interface BlendTrackRecord {
  id: string;
  providerTrackId?: string;
  provider?: string;
  title: string;
  artist: string;
  albumArt?: string;
  duration?: number;
  genres?: string[];
  sourceUser: string;
}

interface UserTasteSnapshot {
  tracks: BlendTrackRecord[];
  artists: Set<string>;
  cohorts: string[];
  moodWords: string[];
}

function isCleanStudioTrackRecord(tr: Record<string, unknown>): boolean {
  const title = String(tr.title || '').trim();
  const artist = String(tr.artist || '').trim();
  if (!title || !artist) return false;
  const dur = Number(tr.duration) || 0;
  if (dur > 0 && (dur < 75 || dur > 540)) return false;
  if (DIRTY_TRACK_RE.test(`${title} ${artist}`)) return false;
  return true;
}

function normArtistName(raw: string): string {
  return raw
    .split(/,|&|\bfeat\.?\b|\bft\.?\b|\bx\b/i)[0]
    .trim()
    .toLowerCase();
}

function normTitleArtistKey(title: string, artist: string): string {
  const cleanTitle = title
    .toLowerCase()
    .replace(/\([^)]*\)/g, '')
    .replace(/[^a-z0-9\u0900-\u097F\u0A00-\u0A7F]+/g, ' ')
    .trim();
  return `${cleanTitle}::${normArtistName(artist)}`;
}

function inferVibeTagsForTrack(title: string, artist: string): { cohort: string; mood: string } {
  const txt = `${title} ${artist}`.toLowerCase();
  let cohort = 'Global Pop';
  if (/arijit|pritam|shreya|atif|bollywood|tum hi|kesariya|t-series/i.test(txt)) {
    cohort = 'Hindi Soul';
  } else if (/diljit|karan aujla|ap dhillon|sidhu|shubh|punjabi|softly|brown munde/i.test(txt)) {
    cohort = 'Punjabi';
  } else if (/bts|blackpink|stray kids|newjeans|k-pop/i.test(txt)) {
    cohort = 'K-Pop';
  } else if (/the weeknd|daft punk|justice|drake|sza|billie|taylor|synth|r&b/i.test(txt)) {
    cohort = 'Late Night R&B';
  }
  const mood = /sad|tears|lonely|channa|dard|midnight|hours/i.test(txt)
    ? 'After-Hours'
    : /party|dance|club|blinding|starboy|softly|wavy/i.test(txt)
    ? 'Upbeat Pulse'
    : 'Melodic Groove';
  return { cohort, mood };
}

async function readUserTasteSnapshot(
  db: D1DatabaseLike,
  userId: string,
  label: string
): Promise<UserTasteSnapshot> {
  const rows = await db
    .prepare('SELECT bucket_key, payload_json FROM sync_buckets WHERE user_id = ?')
    .bind(userId)
    .all<{ bucket_key: string; payload_json: string }>();

  const tracks: BlendTrackRecord[] = [];
  const seenKeys = new Set<string>();
  const artists = new Set<string>();
  const cohortCounts = new Map<string, number>();
  const moodCounts = new Map<string, number>();

  const pushTrack = (obj: Record<string, unknown>) => {
    if (!isCleanStudioTrackRecord(obj)) return;
    const title = String(obj.title || '').trim();
    const artist = String(obj.artist || '').trim();
    const key = normTitleArtistKey(title, artist);
    if (seenKeys.has(key)) return;
    seenKeys.add(key);

    const id = String(obj.providerTrackId || obj.id || key).trim();
    const ak = normArtistName(artist);
    if (ak) artists.add(ak);

    const { cohort, mood } = inferVibeTagsForTrack(title, artist);
    cohortCounts.set(cohort, (cohortCounts.get(cohort) || 0) + 1);
    moodCounts.set(mood, (moodCounts.get(mood) || 0) + 1);

    tracks.push({
      id,
      providerTrackId: id,
      provider: String(obj.provider || obj.source || 'youtube'),
      title,
      artist,
      albumArt: String(obj.albumArt || obj.thumbnailUrl || obj.coverUrl || ''),
      duration: Number(obj.duration) || 200,
      genres: Array.isArray(obj.genres) ? (obj.genres as string[]) : undefined,
      sourceUser: label,
    });
  };

  for (const row of rows.results) {
    let parsed: BucketPayloadMap = {};
    try {
      parsed = JSON.parse(row.payload_json) as BucketPayloadMap;
    } catch {
      continue;
    }
    if (row.bucket_key === 'favorites') {
      for (const envItem of Object.values(parsed)) {
        if (!envItem || envItem.deleted || !envItem.data || typeof envItem.data !== 'object') continue;
        pushTrack(envItem.data as Record<string, unknown>);
      }
    } else if (row.bucket_key === 'playlists') {
      for (const envItem of Object.values(parsed)) {
        if (!envItem || envItem.deleted || !envItem.data || typeof envItem.data !== 'object') continue;
        const plObj = envItem.data as Record<string, unknown>;
        const items = Array.isArray(plObj.tracks) ? plObj.tracks : [];
        for (const t of items) {
          if (t && typeof t === 'object') pushTrack(t as Record<string, unknown>);
        }
      }
    } else if (row.bucket_key === 'artists') {
      for (const envItem of Object.values(parsed)) {
        if (!envItem || envItem.deleted || !envItem.data || typeof envItem.data !== 'object') continue;
        const aName = String((envItem.data as Record<string, unknown>).name || '').trim().toLowerCase();
        if (aName) artists.add(aName);
      }
    } else if (row.bucket_key === 'taste_profile') {
      const profEnv = parsed['profile'] || Object.values(parsed)[0];
      const profData = profEnv && typeof profEnv.data === 'object' ? (profEnv.data as Record<string, unknown>) : null;
      if (profData && profData.artists && typeof profData.artists === 'object') {
        for (const k of Object.keys(profData.artists as Record<string, unknown>)) {
          if (k.trim()) artists.add(k.trim().toLowerCase());
        }
      }
    }
  }

  const cohorts = Array.from(cohortCounts.entries())
    .sort((a, b) => b[1] - a[1])
    .map((e) => e[0]);
  const moodWords = Array.from(moodCounts.entries())
    .sort((a, b) => b[1] - a[1])
    .map((e) => e[0]);

  return { tracks, artists, cohorts, moodWords };
}

export function computeFriendBlendMix(
  snapA: UserTasteSnapshot,
  snapB: UserTasteSnapshot,
  nameA: string,
  nameB: string,
  rotationSeed = 0
): { matchPercent: number; sharedVibeLabel: string; tracks: BlendTrackRecord[] } {
  const bKeys = new Map<string, BlendTrackRecord>();
  for (const t of snapB.tracks) {
    bKeys.set(normTitleArtistKey(t.title, t.artist), t);
  }

  const sharedTracks: BlendTrackRecord[] = [];
  const aExclusive: BlendTrackRecord[] = [];
  const bExclusive: BlendTrackRecord[] = [];
  const sharedKeys = new Set<string>();

  for (const t of snapA.tracks) {
    const key = normTitleArtistKey(t.title, t.artist);
    if (bKeys.has(key) || (normArtistName(t.artist) && snapB.artists.has(normArtistName(t.artist)))) {
      sharedTracks.push({ ...t, sourceUser: 'shared' });
      sharedKeys.add(key);
    } else {
      aExclusive.push({ ...t, sourceUser: nameA });
    }
  }
  for (const t of snapB.tracks) {
    const key = normTitleArtistKey(t.title, t.artist);
    if (!sharedKeys.has(key)) {
      if (normArtistName(t.artist) && snapA.artists.has(normArtistName(t.artist))) {
        sharedTracks.push({ ...t, sourceUser: 'shared' });
        sharedKeys.add(key);
      } else {
        bExclusive.push({ ...t, sourceUser: nameB });
      }
    }
  }

  // Rotate slightly on manual refresh so re-blending rotates selections
  const rotate = <T,>(arr: T[]): T[] => {
    if (arr.length <= 1 || rotationSeed <= 0) return arr;
    const off = (rotationSeed * 2) % arr.length;
    return [...arr.slice(off), ...arr.slice(0, off)];
  };

  const sList = rotate(sharedTracks);
  const aList = rotate(aExclusive);
  const bList = rotate(bExclusive);

  const targetTotal = 25;
  const targetShared = Math.min(sList.length, Math.round(targetTotal * 0.4));
  const combined: BlendTrackRecord[] = [];
  const used = new Set<string>();
  const lastArtist = { name: '' };

  const tryAppend = (pool: BlendTrackRecord[]): boolean => {
    for (let i = 0; i < pool.length; i += 1) {
      const cand = pool[i];
      const key = normTitleArtistKey(cand.title, cand.artist);
      if (used.has(key)) continue;
      const ak = normArtistName(cand.artist);
      if (ak && ak === lastArtist.name && pool.length > 2) continue;
      used.add(key);
      lastArtist.name = ak;
      combined.push(cand);
      pool.splice(i, 1);
      return true;
    }
    return false;
  };

  // Seed ~40% shared, ~30% User A, ~30% User B interleaved with artist spacing
  const workingS = [...sList];
  const workingA = [...aList];
  const workingB = [...bList];
  let sharedAdded = 0;

  while (combined.length < targetTotal && (workingS.length > 0 || workingA.length > 0 || workingB.length > 0)) {
    let progressed = false;
    if (sharedAdded < targetShared && workingS.length > 0 && tryAppend(workingS)) {
      sharedAdded += 1;
      progressed = true;
    }
    if (combined.length < targetTotal && workingA.length > 0 && tryAppend(workingA)) {
      progressed = true;
    }
    if (combined.length < targetTotal && workingB.length > 0 && tryAppend(workingB)) {
      progressed = true;
    }
    if (!progressed && workingS.length > 0 && tryAppend(workingS)) {
      progressed = true;
    }
    if (!progressed) {
      // Relax adjacent-artist guard if tiny library
      const rem = [...workingS, ...workingA, ...workingB];
      for (const item of rem) {
        if (combined.length >= targetTotal) break;
        const key = normTitleArtistKey(item.title, item.artist);
        if (!used.has(key)) {
          used.add(key);
          combined.push(item);
        }
      }
      break;
    }
  }

  // Compute taste match % (artist Jaccard + shared track ratio + cohort overlap)
  const unionArtists = new Set([...snapA.artists, ...snapB.artists]);
  let sharedArtists = 0;
  for (const a of snapA.artists) {
    if (snapB.artists.has(a)) sharedArtists += 1;
  }
  const artistRatio = unionArtists.size > 0 ? sharedArtists / unionArtists.size : 0.45;
  const cohortOverlap = snapA.cohorts.some((c) => snapB.cohorts.includes(c)) ? 0.2 : 0;
  const rawMatch = Math.round(48 + artistRatio * 42 + cohortOverlap * 35);
  const matchPercent = Math.max(42, Math.min(98, rawMatch));

  const primaryCohortA = snapA.cohorts[0] || snapB.cohorts[0] || 'Pop';
  const secondaryCohort = snapB.cohorts.find((c) => c !== primaryCohortA) || snapB.cohorts[0] || '';
  const sharedVibeLabel = secondaryCohort && secondaryCohort !== primaryCohortA
    ? `${primaryCohortA} & ${secondaryCohort}`
    : `${snapA.moodWords[0] || 'Late Night'} ${primaryCohortA}`.trim();

  return {
    matchPercent,
    sharedVibeLabel,
    tracks: combined,
  };
}

function serializeBlendRow(row: {
  id: string;
  invite_code: string;
  user_a_id: string;
  user_a_name: string;
  user_b_id: string;
  user_b_name: string;
  match_percent: number;
  shared_vibe_label: string;
  tracks_json: string;
  refreshed_at: number;
  refresh_date: string;
  refresh_count_today: number;
  created_at: number;
}) {
  let tracks: BlendTrackRecord[] = [];
  try {
    const parsed = JSON.parse(row.tracks_json);
    if (Array.isArray(parsed)) tracks = parsed as BlendTrackRecord[];
  } catch {}

  const todayUtc = new Date().toISOString().slice(0, 10);
  const usedToday = row.refresh_date === todayUtc ? row.refresh_count_today : 0;

  return {
    id: row.id,
    inviteCode: row.invite_code,
    userAId: row.user_a_id,
    userAName: row.user_a_name,
    userBId: row.user_b_id,
    userBName: row.user_b_name,
    isPending: !row.user_b_id,
    matchPercent: row.match_percent,
    sharedVibeLabel: row.shared_vibe_label,
    tracks,
    refreshedAt: row.refreshed_at,
    refreshesRemaining: Math.max(0, 3 - usedToday),
    createdAt: row.created_at,
  };
}

export async function handleBlendRequest(
  request: Request,
  env: Env,
  pathname: string
): Promise<Response | null> {
  if (!pathname.startsWith('/api/blend')) return null;

  const db = env.SYNC_DB;
  if (!db) return jsonResponse({ error: 'Friend Blend is unavailable right now.' }, 503);

  const authUser = await authenticateBearerRequest(request, env);
  if (!authUser) return jsonResponse({ error: 'Please sign in to use Friend Blend.' }, 401);

  await ensureCollabBlendTables(db);
  const nowMs = Date.now();
  const todayUtc = new Date(nowMs).toISOString().slice(0, 10);

  if (pathname === '/api/blend' && request.method === 'GET') {
    const rows = await db
      .prepare(
        `SELECT id, invite_code, user_a_id, user_a_name, user_b_id, user_b_name, match_percent, shared_vibe_label, tracks_json, refreshed_at, refresh_date, refresh_count_today, created_at
         FROM friend_blends
         WHERE user_a_id = ? OR user_b_id = ?`
      )
      .bind(authUser.userId, authUser.userId)
      .all<Parameters<typeof serializeBlendRow>[0]>();

    const blends = [...rows.results]
      .sort((a, b) => b.created_at - a.created_at)
      .map(serializeBlendRow);

    return jsonResponse({ ok: true, blends }, 200);
  }

  if (pathname === '/api/blend/create' && request.method === 'POST') {
    let body: Record<string, unknown> = {};
    try {
      body = (await request.json()) as Record<string, unknown>;
    } catch {}

    const userAName = await resolveUserDisplayName(
      db,
      authUser.userId,
      authUser.email,
      typeof body.username === 'string' ? body.username : undefined
    );
    const id = randomId('blend');
    const inviteCode = generateCode(6);

    await db
      .prepare(
        `INSERT INTO friend_blends (id, invite_code, user_a_id, user_a_name, user_b_id, user_b_name, match_percent, shared_vibe_label, tracks_json, refreshed_at, refresh_date, refresh_count_today, created_at)
         VALUES (?, ?, ?, ?, '', '', 0, 'Waiting for friend...', '[]', ?, ?, 0, ?)`
      )
      .bind(id, inviteCode, authUser.userId, userAName, nowMs, todayUtc, nowMs)
      .run();

    const row = await db
      .prepare(
        'SELECT id, invite_code, user_a_id, user_a_name, user_b_id, user_b_name, match_percent, shared_vibe_label, tracks_json, refreshed_at, refresh_date, refresh_count_today, created_at FROM friend_blends WHERE id = ?'
      )
      .bind(id)
      .first<Parameters<typeof serializeBlendRow>[0]>();

    return jsonResponse({ ok: true, blend: row ? serializeBlendRow(row) : null }, 201);
  }

  if (pathname === '/api/blend/join' && request.method === 'POST') {
    let body: Record<string, unknown> = {};
    try {
      body = (await request.json()) as Record<string, unknown>;
    } catch {
      return jsonResponse({ error: 'Invalid request body.' }, 400);
    }

    const inviteCode = String(body.inviteCode || body.code || '').trim().toUpperCase();
    if (!/^[A-Z0-9]{6}$/.test(inviteCode)) {
      return jsonResponse({ error: 'Please enter a valid 6-character Blend code.' }, 400);
    }

    const row = await db
      .prepare(
        'SELECT id, invite_code, user_a_id, user_a_name, user_b_id, user_b_name, match_percent, shared_vibe_label, tracks_json, refreshed_at, refresh_date, refresh_count_today, created_at FROM friend_blends WHERE invite_code = ?'
      )
      .bind(inviteCode)
      .first<Parameters<typeof serializeBlendRow>[0]>();

    if (!row) return jsonResponse({ error: 'Blend code not found.' }, 404);
    if (row.user_a_id === authUser.userId) {
      return jsonResponse({ error: 'Share this Blend code with a friend to join.' }, 400);
    }
    if (row.user_b_id && row.user_b_id !== authUser.userId) {
      return jsonResponse({ error: 'This Friend Blend already has two listeners.' }, 409);
    }

    const userBName = await resolveUserDisplayName(
      db,
      authUser.userId,
      authUser.email,
      typeof body.username === 'string' ? body.username : undefined
    );

    const [snapA, snapB] = await Promise.all([
      readUserTasteSnapshot(db, row.user_a_id, row.user_a_name),
      readUserTasteSnapshot(db, authUser.userId, userBName),
    ]);
    const mixed = computeFriendBlendMix(snapA, snapB, row.user_a_name, userBName, 0);

    await db
      .prepare(
        `UPDATE friend_blends
         SET user_b_id = ?, user_b_name = ?, match_percent = ?, shared_vibe_label = ?, tracks_json = ?, refreshed_at = ?, refresh_date = ?, refresh_count_today = 0
         WHERE id = ?`
      )
      .bind(
        authUser.userId,
        userBName,
        mixed.matchPercent,
        mixed.sharedVibeLabel,
        JSON.stringify(mixed.tracks),
        nowMs,
        todayUtc,
        row.id
      )
      .run();

    const updated = await db
      .prepare(
        'SELECT id, invite_code, user_a_id, user_a_name, user_b_id, user_b_name, match_percent, shared_vibe_label, tracks_json, refreshed_at, refresh_date, refresh_count_today, created_at FROM friend_blends WHERE id = ?'
      )
      .bind(row.id)
      .first<Parameters<typeof serializeBlendRow>[0]>();

    return jsonResponse({ ok: true, blend: updated ? serializeBlendRow(updated) : null }, 200);
  }

  const refreshMatch = pathname.match(/^\/api\/blend\/([A-Za-z0-9_-]+)\/refresh$/);
  if (refreshMatch && request.method === 'POST') {
    const blendId = refreshMatch[1];
    const row = await db
      .prepare(
        'SELECT id, invite_code, user_a_id, user_a_name, user_b_id, user_b_name, match_percent, shared_vibe_label, tracks_json, refreshed_at, refresh_date, refresh_count_today, created_at FROM friend_blends WHERE id = ?'
      )
      .bind(blendId)
      .first<Parameters<typeof serializeBlendRow>[0]>();

    if (!row) return jsonResponse({ error: 'Blend not found.' }, 404);
    if (row.user_a_id !== authUser.userId && row.user_b_id !== authUser.userId) {
      return jsonResponse({ error: 'You are not part of this Blend.' }, 403);
    }
    if (!row.user_b_id) {
      return jsonResponse({ error: 'Waiting for your friend to join before refreshing.' }, 400);
    }

    const usedToday = row.refresh_date === todayUtc ? row.refresh_count_today : 0;
    if (usedToday >= 3) {
      return jsonResponse({ error: 'Daily Blend refresh limit reached (3/3). Try again tomorrow.' }, 429);
    }

    const nextCount = usedToday + 1;
    const [snapA, snapB] = await Promise.all([
      readUserTasteSnapshot(db, row.user_a_id, row.user_a_name),
      readUserTasteSnapshot(db, row.user_b_id, row.user_b_name),
    ]);
    const mixed = computeFriendBlendMix(snapA, snapB, row.user_a_name, row.user_b_name, nextCount);

    await db
      .prepare(
        `UPDATE friend_blends
         SET match_percent = ?, shared_vibe_label = ?, tracks_json = ?, refreshed_at = ?, refresh_date = ?, refresh_count_today = ?
         WHERE id = ?`
      )
      .bind(
        mixed.matchPercent,
        mixed.sharedVibeLabel,
        JSON.stringify(mixed.tracks),
        nowMs,
        todayUtc,
        nextCount,
        row.id
      )
      .run();

    const updated = await db
      .prepare(
        'SELECT id, invite_code, user_a_id, user_a_name, user_b_id, user_b_name, match_percent, shared_vibe_label, tracks_json, refreshed_at, refresh_date, refresh_count_today, created_at FROM friend_blends WHERE id = ?'
      )
      .bind(row.id)
      .first<Parameters<typeof serializeBlendRow>[0]>();

    return jsonResponse(
      {
        ok: true,
        blend: updated ? serializeBlendRow(updated) : null,
        refreshesRemaining: Math.max(0, 3 - nextCount),
      },
      200
    );
  }

  return jsonResponse({ error: 'Not found.' }, 404);
}

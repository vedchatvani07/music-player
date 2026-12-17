import type { Track } from '../store/usePlayerStore';
import { sqliteGetSetting, sqliteSetSetting } from './sqliteBridge';

export const TIME_CAPSULES_STORAGE_KEY = 'melo_time_capsules_v1';

export interface TimeCapsule {
  id: string;
  title: string;
  note: string;
  tracks: Track[];
  unlockAtMs: number;
  createdAtMs: number;
  openedAtMs?: number | null;
}

function toBase64UrlUtf8(input: string): string {
  const bytes = new TextEncoder().encode(input);
  let binary = '';
  for (let i = 0; i < bytes.length; i += 1) {
    binary += String.fromCharCode(bytes[i]);
  }
  return btoa(binary).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
}

function fromBase64UrlUtf8(raw: string): string {
  const padded = raw.replace(/-/g, '+').replace(/_/g, '/') + '==='.slice((raw.length + 3) % 4);
  const binary = atob(padded);
  const bytes = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i += 1) {
    bytes[i] = binary.charCodeAt(i);
  }
  return new TextDecoder().decode(bytes);
}

export function encodeCapsuleLink(capsule: Pick<TimeCapsule, 'title' | 'note' | 'unlockAtMs' | 'tracks'>): string {
  const payload = {
    v: 1,
    t: capsule.title.trim().slice(0, 80),
    n: capsule.note.trim().slice(0, 280),
    u: capsule.unlockAtMs,
    s: capsule.tracks.slice(0, 5).map((tr) => ({
      i: String(tr.providerTrackId || tr.id || ''),
      p: String(tr.provider || 'youtube'),
      t: String(tr.title || ''),
      a: String(tr.artist || ''),
      al: String(tr.album || ''),
      img: String(tr.albumArt || ''),
      d: Number(tr.duration) || 0,
    })),
  };
  return `melo://capsule?d=${toBase64UrlUtf8(JSON.stringify(payload))}`;
}

export function decodeCapsuleLink(rawUrl: string): Omit<TimeCapsule, 'id' | 'createdAtMs'> | null {
  const trimmed = rawUrl.trim();
  const qIndex = trimmed.indexOf('?d=');
  if (!trimmed.startsWith('melo://capsule') || qIndex === -1) {
    return null;
  }
  const encoded = trimmed.slice(qIndex + 3).split('&')[0];
  if (!encoded) return null;
  try {
    const parsed = JSON.parse(fromBase64UrlUtf8(encoded));
    if (!parsed || typeof parsed !== 'object' || !Array.isArray(parsed.s)) return null;
    const title = String(parsed.t || '').trim();
    const unlockAtMs = Number(parsed.u) || 0;
    if (!title || unlockAtMs <= 0) return null;
    const tracks: Track[] = parsed.s
      .slice(0, 5)
      .filter((item: any) => item && typeof item === 'object' && item.t)
      .map((item: any) => ({
        id: String(item.i || `${item.t}-${item.a}`),
        providerTrackId: String(item.i || `${item.t}-${item.a}`),
        title: String(item.t || ''),
        artist: String(item.a || ''),
        album: String(item.al || ''),
        albumArt: String(item.img || ''),
        duration: Number(item.d) || 0,
        provider: (item.p || 'youtube') as Track['provider'],
        isStreamable: true,
        explicit: false,
      }));
    if (tracks.length === 0) return null;
    return {
      title,
      note: String(parsed.n || ''),
      tracks,
      unlockAtMs,
      openedAtMs: null,
    };
  } catch {
    return null;
  }
}

export function isCapsuleUnlocked(capsule: Pick<TimeCapsule, 'unlockAtMs'>, nowMs = Date.now()): boolean {
  return nowMs >= capsule.unlockAtMs;
}

export function formatCapsuleCountdown(unlockAtMs: number, nowMs = Date.now()): string {
  const diffMs = Math.max(0, unlockAtMs - nowMs);
  if (diffMs <= 0) return 'Ready to Open';
  const totalSec = Math.floor(diffMs / 1000);
  const days = Math.floor(totalSec / 86400);
  const hours = Math.floor((totalSec % 86400) / 3600);
  const mins = Math.floor((totalSec % 3600) / 60);
  const secs = totalSec % 60;
  const pad = (n: number) => String(n).padStart(2, '0');
  if (days > 0) {
    return `${days}d ${pad(hours)}h ${pad(mins)}m`;
  }
  return `${pad(hours)}:${pad(mins)}:${pad(secs)}`;
}

export function formatUnlockDateLabel(unlockAtMs: number): string {
  try {
    return new Date(unlockAtMs).toLocaleDateString(undefined, {
      month: 'short',
      day: 'numeric',
      year: 'numeric',
    });
  } catch {
    return 'soon';
  }
}

async function readRawCapsules(): Promise<TimeCapsule[]> {
  let raw: string | null = null;
  const isTauri =
    typeof window !== 'undefined' &&
    Boolean((window as any).__TAURI_INTERNALS__ || (window as any).__TAURI__);
  if (isTauri) {
    try {
      raw = await sqliteGetSetting(TIME_CAPSULES_STORAGE_KEY);
    } catch {}
  }
  if (!raw && typeof window !== 'undefined' && window.localStorage) {
    try {
      raw = window.localStorage.getItem(TIME_CAPSULES_STORAGE_KEY);
    } catch {}
  }
  if (!raw) return [];
  try {
    const parsed = JSON.parse(raw);
    if (!Array.isArray(parsed)) return [];
    return parsed
      .filter((c): c is TimeCapsule => Boolean(c && typeof c === 'object' && c.id && c.title))
      .sort((a, b) => a.unlockAtMs - b.unlockAtMs);
  } catch {
    return [];
  }
}

async function writeRawCapsules(capsules: TimeCapsule[]): Promise<void> {
  const serialized = JSON.stringify(capsules);
  const isTauri =
    typeof window !== 'undefined' &&
    Boolean((window as any).__TAURI_INTERNALS__ || (window as any).__TAURI__);
  if (isTauri) {
    try {
      await sqliteSetSetting(TIME_CAPSULES_STORAGE_KEY, serialized);
    } catch {}
  }
  if (typeof window !== 'undefined' && window.localStorage) {
    try {
      window.localStorage.setItem(TIME_CAPSULES_STORAGE_KEY, serialized);
    } catch {}
  }
}

export async function loadTimeCapsules(): Promise<TimeCapsule[]> {
  return readRawCapsules();
}

export async function createTimeCapsule(params: {
  title: string;
  note: string;
  tracks: Track[];
  unlockAtMs: number;
  nowMs?: number;
}): Promise<TimeCapsule> {
  const nowMs = params.nowMs ?? Date.now();
  const next: TimeCapsule = {
    id: `cap_${nowMs}_${Math.random().toString(36).slice(2, 7)}`,
    title: params.title.trim().slice(0, 80) || 'Sonic Capsule',
    note: params.note.trim().slice(0, 280),
    tracks: params.tracks.slice(0, 5),
    unlockAtMs: params.unlockAtMs,
    createdAtMs: nowMs,
    openedAtMs: null,
  };
  const current = await readRawCapsules();
  await writeRawCapsules([next, ...current]);
  return next;
}

export async function markCapsuleOpened(id: string, nowMs = Date.now()): Promise<TimeCapsule[]> {
  const current = await readRawCapsules();
  const updated = current.map((cap) =>
    cap.id === id && !cap.openedAtMs ? { ...cap, openedAtMs: nowMs } : cap
  );
  await writeRawCapsules(updated);
  return updated;
}

export async function deleteTimeCapsule(id: string): Promise<TimeCapsule[]> {
  const current = await readRawCapsules();
  const filtered = current.filter((cap) => cap.id !== id);
  await writeRawCapsules(filtered);
  return filtered;
}

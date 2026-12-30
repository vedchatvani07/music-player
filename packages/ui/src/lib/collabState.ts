/**
 * Immediate local collab metadata helpers.
 * A playlist is collaborative while its collab id exists and status is not 'ended'
 * (active or null both count, even when memberCount === 1).
 */
export interface LocalCollabMeta {
  playlistId: string;
  status: 'active' | 'ended' | null;
  memberCount: number;
  name?: string;
  updatedAt: number;
}

const COLLAB_META_KEY = 'melo_local_collab_meta_v1';

function storage(): Pick<Storage, 'getItem' | 'setItem'> | null {
  if (typeof localStorage === 'undefined') return null;
  return localStorage;
}

export function readLocalCollabMeta(): Record<string, LocalCollabMeta> {
  const s = storage();
  if (!s) return {};
  try {
    const raw = s.getItem(COLLAB_META_KEY);
    const parsed = raw ? JSON.parse(raw) : {};
    return parsed && typeof parsed === 'object' ? parsed : {};
  } catch {
    return {};
  }
}

export function saveLocalCollabMeta(meta: LocalCollabMeta): void {
  const s = storage();
  if (!s) return;
  try {
    const all = readLocalCollabMeta();
    if (!meta.playlistId) return;
    all[meta.playlistId] = { ...meta, memberCount: Math.max(1, Number(meta.memberCount) || 1), updatedAt: Date.now() };
    s.setItem(COLLAB_META_KEY, JSON.stringify(all));
  } catch {}
}

export function markLocalCollabEndedMeta(playlistId: string, name?: string): void {
  const s = storage();
  if (!s) return;
  try {
    const all = readLocalCollabMeta();
    if (!playlistId) return;
    all[playlistId] = {
      playlistId,
      status: 'ended',
      memberCount: all[playlistId]?.memberCount || 1,
      name: name || all[playlistId]?.name,
      updatedAt: Date.now(),
    };
    s.setItem(COLLAB_META_KEY, JSON.stringify(all));
  } catch {}
}

export function getLocalActiveCollab(playlistId: string): LocalCollabMeta | null {
  const meta = readLocalCollabMeta()[playlistId];
  if (!meta) return null;
  if (!hasActiveCollab({ collabId: meta.playlistId, status: meta.status })) return null;
  return meta;
}

/** Mobile parity: hide only when explicitly ended or collab id is empty. */
export function hasActiveCollab(input: {
  collabId?: string | null;
  id?: string | null;
  status?: string | null;
}): boolean {
  const id = String(input.collabId ?? input.id ?? '').trim();
  if (!id) return false;
  const status = String(input.status ?? '').trim().toLowerCase();
  return status !== 'ended';
}

export function collabDisplayCount(memberCount?: number | null): number {
  return Math.max(1, Number(memberCount) || 1);
}

export function collabPillLabel(memberCount?: number | null): string {
  return `Collab · ${collabDisplayCount(memberCount)}`;
}

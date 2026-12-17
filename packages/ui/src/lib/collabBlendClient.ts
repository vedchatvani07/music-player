import type { Track } from '../store/usePlayerStore';
import {
  authenticatedFetch,
  markLocalCollabEnded,
  recordActiveCollabPlaylist,
  type CloudApiResult,
} from './cloudSync';
import { formatUsername } from './username';
import { useAuthStore } from '../store/useAuthStore';

export interface CollabMember {
  userId: string;
  username: string;
  role: 'owner' | 'editor' | string;
  joinedAt: number;
}

export interface CollabTrackEntry extends Track {
  trackKey: string;
  addedByUserId: string;
  addedByName: string;
  addedAt: number;
}

export interface CollabPlaylistSummary {
  id: string;
  inviteCode: string;
  ownerId: string;
  name: string;
  isLocked: boolean;
  version: number;
  updatedAt: number;
  status?: 'active' | 'ended';
  endedAt?: number | null;
}

export interface CollabPlaylistDetails {
  playlist: CollabPlaylistSummary;
  members: CollabMember[];
  tracks: CollabTrackEntry[];
  trackStates: Array<{
    trackKey: string;
    track: Record<string, unknown>;
    addedByUserId: string;
    addedByName: string;
    addedAt: number;
    isDeleted: boolean;
    updatedAt: number;
  }>;
}

export interface BlendTrackItem extends Track {
  originLabel?: string;
}

export interface FriendBlend {
  id: string;
  inviteCode: string;
  userAId: string;
  userAName: string;
  userBId: string;
  userBName: string;
  isPending: boolean;
  matchPercent: number;
  sharedVibeLabel: string;
  tracks: BlendTrackItem[];
  refreshedAt: number;
  refreshesRemaining: number;
  createdAt: number;
}

function resolveCurrentUsername(): string | undefined {
  const user = useAuthStore.getState().user;
  const raw = user?.username || '';
  const clean = formatUsername(raw);
  return clean || undefined;
}

function normalizeCollabTracks(raw: unknown): CollabTrackEntry[] {
  if (!Array.isArray(raw)) return [];
  return raw
    .filter((item): item is Record<string, unknown> => Boolean(item && typeof item === 'object'))
    .map((item) => {
      const id = String(item.providerTrackId || item.id || item.trackKey || '');
      return {
        ...(item as unknown as Track),
        id: id || String(item.trackKey || ''),
        providerTrackId: String(item.providerTrackId || id || ''),
        title: String(item.title || 'Unknown Track'),
        artist: String(item.artist || 'Unknown Artist'),
        album: String(item.album || ''),
        albumArt: String(item.albumArt || ''),
        duration: Number(item.duration) || 0,
        provider: (item.provider || item.source || 'youtube') as Track['provider'],
        trackKey: String(item.trackKey || id),
        addedByUserId: String(item.addedByUserId || ''),
        addedByName: formatUsername(String(item.addedByName || 'Listener')) || 'Listener',
        addedAt: Number(item.addedAt) || 0,
      };
    });
}

function normalizeCollabDetails(data: any): CollabPlaylistDetails | null {
  if (!data?.playlist) return null;
  return {
    playlist: {
      id: String(data.playlist.id || ''),
      inviteCode: String(data.playlist.inviteCode || ''),
      ownerId: String(data.playlist.ownerId || ''),
      name: String(data.playlist.name || 'Collaborative Playlist'),
      isLocked: Boolean(data.playlist.isLocked),
      version: Number(data.playlist.version) || 1,
      updatedAt: Number(data.playlist.updatedAt) || 0,
      status: data.playlist.status === 'ended' ? 'ended' : 'active',
      endedAt: data.playlist.endedAt != null ? Number(data.playlist.endedAt) : null,
    },
    members: Array.isArray(data.members)
      ? data.members.map((m: any) => ({
          userId: String(m.userId || ''),
          username: formatUsername(String(m.username || 'Listener')) || 'Listener',
          role: String(m.role || 'editor'),
          joinedAt: Number(m.joinedAt) || 0,
        }))
      : [],
    tracks: normalizeCollabTracks(data.tracks),
    trackStates: Array.isArray(data.trackStates) ? data.trackStates : [],
  };
}

function normalizeBlend(raw: any): FriendBlend | null {
  if (!raw?.id) return null;
  const rawTracks = Array.isArray(raw.tracks) ? raw.tracks : [];
  const tracks: BlendTrackItem[] = rawTracks.map((t: any) => ({
    ...(t as Track),
    id: String(t.providerTrackId || t.id || ''),
    providerTrackId: String(t.providerTrackId || t.id || ''),
    title: String(t.title || 'Unknown Track'),
    artist: String(t.artist || 'Unknown Artist'),
    albumArt: String(t.albumArt || ''),
    duration: Number(t.duration) || 0,
    provider: (t.provider || 'youtube') as Track['provider'],
    originLabel: t.originLabel ? String(t.originLabel) : undefined,
  }));
  return {
    id: String(raw.id),
    inviteCode: String(raw.inviteCode || ''),
    userAId: String(raw.userAId || ''),
    userAName: formatUsername(String(raw.userAName || 'Listener')) || 'Listener',
    userBId: String(raw.userBId || ''),
    userBName: raw.userBName ? formatUsername(String(raw.userBName)) : '',
    isPending: Boolean(raw.isPending),
    matchPercent: Number(raw.matchPercent) || 0,
    sharedVibeLabel: String(raw.sharedVibeLabel || ''),
    tracks,
    refreshedAt: Number(raw.refreshedAt) || 0,
    refreshesRemaining:
      typeof raw.refreshesRemaining === 'number' ? raw.refreshesRemaining : 3,
    createdAt: Number(raw.createdAt) || 0,
  };
}

export async function fetchCollabPlaylists(): Promise<CloudApiResult<CollabPlaylistDetails[]>> {
  const res = await authenticatedFetch<{ ok: boolean; playlists: any[] }>('/api/collab');
  if (!res.ok) return { ok: false, status: res.status, error: res.error };
  const list = (res.data?.playlists || [])
    .map(normalizeCollabDetails)
    .filter((x): x is CollabPlaylistDetails => Boolean(x));
  for (const item of list) {
    if (item.playlist.status === 'ended') markLocalCollabEnded(item.playlist.id);
    else recordActiveCollabPlaylist(item.playlist.id);
  }
  return { ok: true, status: res.status, data: list };
}

export async function createCollabPlaylist(params: {
  name: string;
  playlistId?: string;
  tracks?: Track[];
  username?: string;
}): Promise<CloudApiResult<CollabPlaylistDetails>> {
  const res = await authenticatedFetch<any>('/api/collab/create', {
    method: 'POST',
    body: {
      name: params.name,
      playlistId: params.playlistId,
      tracks: params.tracks || [],
      username: params.username || resolveCurrentUsername(),
    },
  });
  if (!res.ok) return { ok: false, status: res.status, error: res.error };
  const normalized = normalizeCollabDetails(res.data);
  if (!normalized) return { ok: false, status: res.status, error: 'Could not load playlist.' };
  recordActiveCollabPlaylist(normalized.playlist.id);
  return { ok: true, status: res.status, data: normalized };
}

export async function joinCollabPlaylist(
  inviteCode: string,
  username?: string
): Promise<CloudApiResult<CollabPlaylistDetails>> {
  const cleanCode = inviteCode.trim().toUpperCase();
  const res = await authenticatedFetch<any>('/api/collab/join', {
    method: 'POST',
    body: {
      inviteCode: cleanCode,
      username: username || resolveCurrentUsername(),
    },
  });
  if (!res.ok) return { ok: false, status: res.status, error: res.error };
  const normalized = normalizeCollabDetails(res.data);
  if (!normalized) return { ok: false, status: res.status, error: 'Could not join playlist.' };
  recordActiveCollabPlaylist(normalized.playlist.id);
  return { ok: true, status: res.status, data: normalized };
}

export async function getCollabPlaylist(
  playlistId: string
): Promise<CloudApiResult<CollabPlaylistDetails>> {
  const res = await authenticatedFetch<any>(`/api/collab/${encodeURIComponent(playlistId)}`);
  if (!res.ok) return { ok: false, status: res.status, error: res.error };
  const normalized = normalizeCollabDetails(res.data);
  if (!normalized) return { ok: false, status: res.status, error: 'Playlist not found.' };
  if (normalized.playlist.status === 'ended') markLocalCollabEnded(normalized.playlist.id);
  else recordActiveCollabPlaylist(normalized.playlist.id);
  return { ok: true, status: res.status, data: normalized };
}

export async function syncCollabPlaylist(
  playlistId: string,
  params: {
    changes: Array<{
      trackKey?: string;
      track?: Partial<Track> & Record<string, unknown>;
      isDeleted?: boolean;
      addedAt?: number;
      updatedAt?: number;
      addedByName?: string;
    }>;
    name?: string;
    username?: string;
  }
): Promise<CloudApiResult<CollabPlaylistDetails>> {
  const res = await authenticatedFetch<any>(
    `/api/collab/${encodeURIComponent(playlistId)}/sync`,
    {
      method: 'POST',
      body: {
        changes: params.changes,
        name: params.name,
        username: params.username || resolveCurrentUsername(),
      },
    }
  );
  if (!res.ok) return { ok: false, status: res.status, error: res.error };
  const normalized = normalizeCollabDetails(res.data);
  if (!normalized) return { ok: false, status: res.status, error: 'Could not sync playlist.' };
  return { ok: true, status: res.status, data: normalized };
}

export async function updateCollabSettings(
  playlistId: string,
  params: {
    isLocked?: boolean;
    regenerateCode?: boolean;
    name?: string;
    removeUserId?: string;
  }
): Promise<CloudApiResult<CollabPlaylistDetails>> {
  const res = await authenticatedFetch<any>(
    `/api/collab/${encodeURIComponent(playlistId)}/settings`,
    {
      method: 'POST',
      body: params,
    }
  );
  if (!res.ok) return { ok: false, status: res.status, error: res.error };
  const normalized = normalizeCollabDetails(res.data);
  if (!normalized) return { ok: false, status: res.status, error: 'Could not update settings.' };
  return { ok: true, status: res.status, data: normalized };
}

export async function endCollabPlaylist(
  playlistId: string
): Promise<CloudApiResult<{ ok: boolean; status?: string; endedAt?: number }>> {
  const res = await authenticatedFetch<{ ok: boolean; status?: string; endedAt?: number }>(
    `/api/collab/${encodeURIComponent(playlistId)}/end`,
    {
      method: 'POST',
      body: {},
    }
  );
  if (!res.ok) {
    if (res.status === 404 || res.status === 409 || res.status === 410) {
      markLocalCollabEnded(playlistId);
    }
    return { ok: false, status: res.status, error: res.error };
  }
  markLocalCollabEnded(playlistId);
  return { ok: true, status: res.status, data: res.data };
}

export async function fetchFriendBlends(): Promise<CloudApiResult<FriendBlend[]>> {
  const res = await authenticatedFetch<{ ok: boolean; blends: any[] }>('/api/blend');
  if (!res.ok) return { ok: false, status: res.status, error: res.error };
  const blends = (res.data?.blends || [])
    .map(normalizeBlend)
    .filter((b): b is FriendBlend => Boolean(b));
  return { ok: true, status: res.status, data: blends };
}

export async function createFriendBlend(
  username?: string
): Promise<CloudApiResult<FriendBlend>> {
  const res = await authenticatedFetch<{ ok: boolean; blend: any }>('/api/blend/create', {
    method: 'POST',
    body: {
      username: username || resolveCurrentUsername(),
    },
  });
  if (!res.ok) return { ok: false, status: res.status, error: res.error };
  const blend = normalizeBlend(res.data?.blend);
  if (!blend) return { ok: false, status: res.status, error: 'Could not create Friend Blend.' };
  return { ok: true, status: res.status, data: blend };
}

export async function joinFriendBlend(
  inviteCode: string,
  username?: string
): Promise<CloudApiResult<FriendBlend>> {
  const cleanCode = inviteCode.trim().toUpperCase();
  const res = await authenticatedFetch<{ ok: boolean; blend: any }>('/api/blend/join', {
    method: 'POST',
    body: {
      inviteCode: cleanCode,
      username: username || resolveCurrentUsername(),
    },
  });
  if (!res.ok) return { ok: false, status: res.status, error: res.error };
  const blend = normalizeBlend(res.data?.blend);
  if (!blend) return { ok: false, status: res.status, error: 'Could not join Friend Blend.' };
  return { ok: true, status: res.status, data: blend };
}

export async function refreshFriendBlend(
  blendId: string
): Promise<CloudApiResult<FriendBlend>> {
  const res = await authenticatedFetch<{ ok: boolean; blend: any }>(
    `/api/blend/${encodeURIComponent(blendId)}/refresh`,
    { method: 'POST', body: {} }
  );
  if (!res.ok) return { ok: false, status: res.status, error: res.error };
  const blend = normalizeBlend(res.data?.blend);
  if (!blend) return { ok: false, status: res.status, error: 'Could not refresh Friend Blend.' };
  return { ok: true, status: res.status, data: blend };
}

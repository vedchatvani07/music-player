import React, { useEffect, useRef, useState } from 'react';
import { createPortal } from 'react-dom';
import {
  Check,
  Clock,
  Copy,
  Link2,
  Loader2,
  Lock,
  LockOpen,
  LogIn,
  Play,
  Plus,
  QrCode,
  RefreshCw,
  Search,
  Sparkles,
  Trash2,
  UserMinus,
  Users,
  X,
} from 'lucide-react';
import { toast } from 'sonner';
import type { Track } from '../../store/usePlayerStore';
import { usePlayerStore } from '../../store/usePlayerStore';
import { useCloudSyncStore } from '../../store/useCloudSyncStore';
import {
  createCollabPlaylist,
  createFriendBlend,
  endCollabPlaylist,
  joinCollabPlaylist,
  joinFriendBlend,
  refreshFriendBlend,
  updateCollabSettings,
  type CollabPlaylistDetails,
  type FriendBlend,
} from '../../lib/collabBlendClient';
import {
  createTimeCapsule,
  decodeCapsuleLink,
  deleteTimeCapsule,
  encodeCapsuleLink,
  formatCapsuleCountdown,
  formatUnlockDateLabel,
  isCapsuleUnlocked,
  loadTimeCapsules,
  markCapsuleOpened,
  type TimeCapsule,
} from '../../lib/timeCapsule';
import { DirectMusicProvider } from '../../lib/providers/DirectMusicProvider';
import { YtMusicProvider } from '../../lib/providers/YtMusicProvider';
import { deduplicateTracks } from '../../lib/trackDeduplication';
import {
  isTauriEnvironment,
  sqliteSavePlaylist,
  sqliteSetPlaylistTracks,
} from '../../lib/sqliteBridge';
import { markCloudSyncItemDirty } from '../../lib/cloudSync';
import { QrCodeCard, QrCodeModal } from './QrCodeCard';

function PortalModal({
  isOpen,
  children,
}: {
  isOpen: boolean;
  children: React.ReactNode;
}) {
  if (!isOpen || typeof document === 'undefined') return null;
  return createPortal(children, document.body);
}

function GuestSignInCallout({
  title,
  description,
  onSignIn,
}: {
  title: string;
  description: string;
  onSignIn: () => void;
}) {
  return (
    <div className="rounded-xl bg-zinc-950/90 border border-white/10 p-4 space-y-3 text-center">
      <div className="w-10 h-10 rounded-full bg-amber-400/15 border border-amber-400/30 text-amber-300 flex items-center justify-center mx-auto">
        <LogIn className="w-4 h-4" />
      </div>
      <div className="space-y-1">
        <p className="text-sm font-bold text-white">{title}</p>
        <p className="text-xs text-zinc-400">{description}</p>
      </div>
      <button
        type="button"
        onClick={onSignIn}
        className="w-full py-2.5 px-4 rounded-full bg-amber-400 text-zinc-950 font-bold text-xs hover:brightness-110 transition-all cursor-pointer inline-flex items-center justify-center gap-1.5"
      >
        <LogIn className="w-3.5 h-3.5" />
        <span>Sign in with Cloud Sync</span>
      </button>
    </div>
  );
}

function parseInviteCodeInput(raw: string, prefix: 'collab' | 'blend'): string {
  const trimmed = raw.trim();
  const re = new RegExp(`^melo://${prefix}/([A-Za-z0-9]{6})$`, 'i');
  const match = trimmed.match(re);
  if (match?.[1]) return match[1].toUpperCase();
  return trimmed.toUpperCase().replace(/[^A-Z0-9]/g, '').slice(0, 6);
}

// ── 1. Join / Share Collab Modals ─────────────────────────────────────────────

export function JoinCollabModal({
  isOpen,
  onClose,
  onJoined,
}: {
  isOpen: boolean;
  onClose: () => void;
  onJoined: (details: CollabPlaylistDetails) => void;
}) {
  const [code, setCode] = useState('');
  const [loading, setLoading] = useState(false);
  const isSignedIn = useCloudSyncStore((s) => s.isSignedIn);
  const openCloudSyncModal = useCloudSyncStore((s) => s.openModal);

  if (!isOpen) return null;

  const handleJoin = async (e: React.FormEvent) => {
    e.preventDefault();
    const clean = parseInviteCodeInput(code, 'collab');
    if (clean.length !== 6) {
      toast.error('Enter a 6-character invite code.');
      return;
    }
    setLoading(true);
    const res = await joinCollabPlaylist(clean);
    setLoading(false);
    if (!res.ok || !res.data) {
      toast.error(res.error || 'Could not join collaborative playlist.');
      return;
    }
    toast.success(`Joined "${res.data.playlist.name}"`);
    setCode('');
    onJoined(res.data);
    onClose();
  };

  return (
    <PortalModal isOpen={isOpen}>
      <div className="fixed inset-0 z-[9999] bg-black/80 backdrop-blur-sm flex items-center justify-center p-4">
        <div className="w-full max-w-md rounded-2xl bg-zinc-900 border border-white/10 p-6 space-y-4 shadow-2xl">
          <div className="flex items-center justify-between">
            <div className="flex items-center gap-2.5">
              <Users className="w-5 h-5 text-cyan-400" />
              <h2 className="text-lg font-bold text-white">Join Collaborative Playlist</h2>
            </div>
            <button
              type="button"
              onClick={onClose}
              className="p-1.5 rounded-full hover:bg-white/10 text-zinc-400 hover:text-white cursor-pointer"
              aria-label="Close modal"
            >
              <X className="w-4 h-4" />
            </button>
          </div>

          {!isSignedIn ? (
            <GuestSignInCallout
              title="Cloud account needed for shared playlists"
              description="You can still browse and play locally as a guest. Sign in to join friends' collaborative playlists."
              onSignIn={() => {
                onClose();
                openCloudSyncModal();
              }}
            />
          ) : (
            <>
              <p className="text-xs text-zinc-400">
                Enter the 6-character code or link shared by a friend to add and play songs together.
              </p>

              <form onSubmit={handleJoin} className="space-y-4">
                <input
                  type="text"
                  value={code}
                  onChange={(e) => setCode(parseInviteCodeInput(e.target.value, 'collab'))}
                  placeholder="e.g. A7K9P2"
                  autoFocus
                  className="w-full px-4 py-3 rounded-xl bg-zinc-950 border border-white/10 text-center text-xl tracking-[0.35em] font-bold text-white uppercase focus:outline-none focus:border-cyan-400/60"
                />
                <div className="flex items-center justify-end gap-2">
                  <button
                    type="button"
                    onClick={onClose}
                    className="px-4 py-2 rounded-full text-xs font-semibold text-zinc-300 hover:bg-white/10 cursor-pointer"
                  >
                    Cancel
                  </button>
                  <button
                    type="submit"
                    disabled={loading || code.trim().length !== 6}
                    className="px-5 py-2 rounded-full text-xs font-bold bg-primary text-zinc-950 hover:brightness-110 disabled:opacity-50 cursor-pointer"
                  >
                    {loading ? 'Joining...' : 'Join Playlist'}
                  </button>
                </div>
              </form>
            </>
          )}
        </div>
      </div>
    </PortalModal>
  );
}

export function CollabManageModal({
  isOpen,
  onClose,
  details,
  currentUserId,
  onUpdated,
  onEnded,
}: {
  isOpen: boolean;
  onClose: () => void;
  details: CollabPlaylistDetails | null;
  currentUserId?: string | null;
  onUpdated: (next: CollabPlaylistDetails) => void;
  onEnded?: () => void;
}) {
  const [busy, setBusy] = useState(false);
  const [confirmRemoveOpen, setConfirmRemoveOpen] = useState(false);
  const [qrOpen, setQrOpen] = useState(false);

  if (!isOpen || !details) return null;

  const isOwner =
    !currentUserId ||
    !details.playlist.ownerId ||
    details.playlist.ownerId === currentUserId;
  const inviteUri = `melo://collab/${details.playlist.inviteCode}`;

  const handleCopyCode = async () => {
    try {
      await navigator.clipboard.writeText(details.playlist.inviteCode);
      toast.success(`Copied invite code ${details.playlist.inviteCode}`);
    } catch {
      toast.info(`Invite code: ${details.playlist.inviteCode}`);
    }
  };

  const handleToggleLock = async () => {
    setBusy(true);
    const res = await updateCollabSettings(details.playlist.id, {
      isLocked: !details.playlist.isLocked,
    });
    setBusy(false);
    if (!res.ok || !res.data) {
      toast.error(res.error || 'Could not update playlist lock.');
      return;
    }
    onUpdated(res.data);
    toast.success(
      res.data.playlist.isLocked ? 'Editing locked to owner' : 'Collaborators can edit again'
    );
  };

  const handleRemoveMember = async (memberUserId: string, username: string) => {
    setBusy(true);
    const res = await updateCollabSettings(details.playlist.id, {
      removeUserId: memberUserId,
    });
    setBusy(false);
    if (!res.ok || !res.data) {
      toast.error(res.error || 'Could not remove collaborator.');
      return;
    }
    onUpdated(res.data);
    toast.success(`Removed ${username}`);
  };

  const handleConfirmEndCollab = async () => {
    setBusy(true);
    try {
      // Snapshot collaborative tracks locally BEFORE detaching
      if (isTauriEnvironment()) {
        await sqliteSavePlaylist({
          id: details.playlist.id,
          name: details.playlist.name,
          description: 'Personal copy',
        }).catch(() => {});
        await sqliteSetPlaylistTracks(details.playlist.id, details.tracks || []).catch(() => {});
      }
      markCloudSyncItemDirty('playlists', details.playlist.id, false, Date.now());

      const res = await endCollabPlaylist(details.playlist.id);
      const safeDetach =
        res.ok || res.status === 404 || res.status === 409 || res.status === 410;
      if (!safeDetach) {
        toast.error(res.error || 'Could not end collaboration right now.');
        return;
      }

      setConfirmRemoveOpen(false);
      onEnded?.();
      onClose();
      toast.success('Collaboration removed — playlist is private again');
    } finally {
      setBusy(false);
    }
  };

  return (
    <>
      <PortalModal isOpen={isOpen}>
        <div className="fixed inset-0 z-[9999] bg-black/80 backdrop-blur-sm flex items-center justify-center p-4">
          <div className="w-full max-w-md rounded-2xl bg-zinc-900 border border-white/10 p-6 space-y-5 shadow-2xl max-h-[88vh] overflow-y-auto">
            <div className="flex items-center justify-between">
              <div>
                <h2 className="text-lg font-bold text-white">{details.playlist.name}</h2>
                <p className="text-xs text-zinc-400">
                  {details.members.length} collaborator{details.members.length !== 1 ? 's' : ''}
                </p>
              </div>
              <button
                type="button"
                onClick={onClose}
                className="p-1.5 rounded-full hover:bg-white/10 text-zinc-400 hover:text-white cursor-pointer"
                aria-label="Close modal"
              >
                <X className="w-4 h-4" />
              </button>
            </div>

            <div className="rounded-xl bg-zinc-950/90 border border-white/10 p-4 flex flex-col sm:flex-row items-center gap-4">
              <QrCodeCard value={inviteUri} size={116} />
              <div className="flex-1 min-w-0 text-center sm:text-left space-y-2">
                <div>
                  <p className="text-[11px] uppercase tracking-wider text-zinc-400 font-semibold">
                    Invite Code
                  </p>
                  <p className="text-2xl font-black tracking-[0.22em] text-white mt-0.5 tabular-nums">
                    {details.playlist.inviteCode}
                  </p>
                </div>
                <div className="flex flex-wrap justify-center sm:justify-start gap-2">
                  <button
                    type="button"
                    onClick={handleCopyCode}
                    className="px-3 py-1.5 rounded-full bg-white/10 hover:bg-white/20 text-xs font-semibold text-white inline-flex items-center gap-1.5 cursor-pointer"
                  >
                    <Copy className="w-3.5 h-3.5" />
                    <span>Copy Code</span>
                  </button>
                  <button
                    type="button"
                    onClick={() => setQrOpen(true)}
                    className="px-3 py-1.5 rounded-full bg-cyan-500/15 hover:bg-cyan-500/25 border border-cyan-400/30 text-xs font-semibold text-cyan-200 inline-flex items-center gap-1.5 cursor-pointer"
                  >
                    <QrCode className="w-3.5 h-3.5" />
                    <span>Expand QR</span>
                  </button>
                </div>
              </div>
            </div>

            {isOwner && (
              <div className="flex items-center justify-between rounded-xl bg-white/[0.03] border border-white/10 px-4 py-3">
                <div>
                  <p className="text-xs font-semibold text-white">Lock editing to owner</p>
                  <p className="text-[11px] text-zinc-400">
                    Prevent other members from adding or removing songs
                  </p>
                </div>
                <button
                  type="button"
                  disabled={busy}
                  onClick={handleToggleLock}
                  className={`px-3 py-1.5 rounded-full text-xs font-bold flex items-center gap-1.5 cursor-pointer ${
                    details.playlist.isLocked
                      ? 'bg-amber-500/20 text-amber-300 border border-amber-500/40'
                      : 'bg-white/10 text-zinc-200 hover:bg-white/20'
                  }`}
                >
                  {details.playlist.isLocked ? (
                    <Lock className="w-3.5 h-3.5" />
                  ) : (
                    <LockOpen className="w-3.5 h-3.5" />
                  )}
                  <span>{details.playlist.isLocked ? 'Locked' : 'Unlocked'}</span>
                </button>
              </div>
            )}

            <div className="space-y-2 max-h-48 overflow-y-auto">
              <p className="text-xs font-semibold text-zinc-400">Members</p>
              {details.members.map((m) => (
                <div
                  key={m.userId}
                  className="flex items-center justify-between px-3 py-2 rounded-xl bg-white/[0.03] border border-white/5"
                >
                  <div className="flex items-center gap-2.5">
                    <span className="w-7 h-7 rounded-full bg-cyan-500/20 text-cyan-300 text-xs font-bold flex items-center justify-center">
                      {m.username.charAt(0).toUpperCase()}
                    </span>
                    <div>
                      <p className="text-xs font-semibold text-white">{m.username}</p>
                      <p className="text-[10px] text-zinc-400 capitalize">{m.role}</p>
                    </div>
                  </div>
                  {isOwner && m.userId !== details.playlist.ownerId && (
                    <button
                      type="button"
                      disabled={busy}
                      onClick={() => handleRemoveMember(m.userId, m.username)}
                      className="p-1.5 rounded-full hover:bg-red-500/15 text-zinc-400 hover:text-red-300 cursor-pointer"
                      title={`Remove ${m.username}`}
                    >
                      <UserMinus className="w-3.5 h-3.5" />
                    </button>
                  )}
                </div>
              ))}
            </div>

            {isOwner && (
              <div className="pt-2 border-t border-white/10">
                <button
                  type="button"
                  disabled={busy}
                  onClick={() => setConfirmRemoveOpen(true)}
                  className="w-full py-2.5 px-4 rounded-xl bg-red-500/10 hover:bg-red-500/20 border border-red-500/25 text-red-300 text-xs font-bold transition-colors cursor-pointer disabled:opacity-50"
                >
                  Remove Collaboration
                </button>
              </div>
            )}
          </div>
        </div>
      </PortalModal>

      <PortalModal isOpen={confirmRemoveOpen}>
        <div className="fixed inset-0 z-[10000] bg-black/85 backdrop-blur-sm flex items-center justify-center p-4">
          <div className="w-full max-w-sm rounded-2xl bg-zinc-900 border border-white/10 p-6 space-y-4 shadow-2xl">
            <h3 className="text-base font-bold text-white">Remove collaboration?</h3>
            <p className="text-xs text-zinc-400 leading-relaxed">
              This ends shared editing for everyone on &ldquo;{details.playlist.name}&rdquo;. You keep all songs privately in your library, and collaborators keep their saved copies without further updates.
            </p>
            <div className="flex items-center justify-end gap-2 pt-1">
              <button
                type="button"
                disabled={busy}
                onClick={() => setConfirmRemoveOpen(false)}
                className="px-4 py-2 rounded-full text-xs font-semibold text-zinc-300 hover:bg-white/10 cursor-pointer"
              >
                Cancel
              </button>
              <button
                type="button"
                disabled={busy}
                onClick={handleConfirmEndCollab}
                className="px-4 py-2 rounded-full text-xs font-bold bg-red-500 text-white hover:bg-red-600 disabled:opacity-50 cursor-pointer"
              >
                {busy ? 'Removing...' : 'Keep Privately'}
              </button>
            </div>
          </div>
        </div>
      </PortalModal>

      <QrCodeModal
        isOpen={qrOpen}
        onClose={() => setQrOpen(false)}
        title="Collaborative Playlist QR"
        subtitle={`Scan on another device or enter code ${details.playlist.inviteCode}`}
        payload={inviteUri}
        badgeText={details.playlist.inviteCode}
      />
    </>
  );
}

// ── 2. Friend Blend Modals & Cards ────────────────────────────────────────────

export function FriendBlendCreateJoinModal({
  isOpen,
  onClose,
  onBlendReady,
}: {
  isOpen: boolean;
  onClose: () => void;
  onBlendReady: (blend: FriendBlend) => void;
}) {
  const [code, setCode] = useState('');
  const [busy, setBusy] = useState(false);
  const isSignedIn = useCloudSyncStore((s) => s.isSignedIn);
  const openCloudSyncModal = useCloudSyncStore((s) => s.openModal);

  if (!isOpen) return null;

  const handleCreate = async () => {
    setBusy(true);
    const res = await createFriendBlend();
    setBusy(false);
    if (!res.ok || !res.data) {
      toast.error(res.error || 'Could not create Friend Blend.');
      return;
    }
    toast.success(`Blend created · Code: ${res.data.inviteCode}`);
    onBlendReady(res.data);
    onClose();
  };

  const handleJoin = async (e: React.FormEvent) => {
    e.preventDefault();
    const clean = parseInviteCodeInput(code, 'blend');
    if (clean.length !== 6) {
      toast.error('Enter a 6-character Blend code.');
      return;
    }
    setBusy(true);
    const res = await joinFriendBlend(clean);
    setBusy(false);
    if (!res.ok || !res.data) {
      toast.error(res.error || 'Could not join Friend Blend.');
      return;
    }
    toast.success(`Blended with ${res.data.userAName} (${res.data.matchPercent}% Match)`);
    setCode('');
    onBlendReady(res.data);
    onClose();
  };

  return (
    <PortalModal isOpen={isOpen}>
      <div className="fixed inset-0 z-[9999] bg-black/80 backdrop-blur-sm flex items-center justify-center p-4">
        <div className="w-full max-w-md rounded-2xl bg-zinc-900 border border-white/10 p-6 space-y-5 shadow-2xl">
          <div className="flex items-center justify-between">
            <div className="flex items-center gap-2.5">
              <Sparkles className="w-5 h-5 text-amber-400" />
              <h2 className="text-lg font-bold text-white">Friend Blend</h2>
            </div>
            <button
              type="button"
              onClick={onClose}
              className="p-1.5 rounded-full hover:bg-white/10 text-zinc-400 hover:text-white cursor-pointer"
              aria-label="Close modal"
            >
              <X className="w-4 h-4" />
            </button>
          </div>

          {!isSignedIn ? (
            <GuestSignInCallout
              title="Sign in to blend taste with friends"
              description="Guest mode keeps all your listening local. Sign in with Cloud Sync to generate or join a 6-character Friend Blend invite."
              onSignIn={() => {
                onClose();
                openCloudSyncModal();
              }}
            />
          ) : (
            <>
              <p className="text-xs text-zinc-400">
                Combine your listening taste with a friend into a shared mix with taste match insights.
              </p>

              <button
                type="button"
                disabled={busy}
                onClick={handleCreate}
                className="w-full py-2.5 rounded-full bg-amber-400 text-zinc-950 font-bold text-xs hover:brightness-110 disabled:opacity-50 cursor-pointer"
              >
                {busy ? 'Creating...' : 'Create New Blend Invite'}
              </button>

              <div className="flex items-center gap-3 text-[11px] text-zinc-500">
                <div className="h-px flex-1 bg-white/10" />
                <span>OR JOIN WITH CODE</span>
                <div className="h-px flex-1 bg-white/10" />
              </div>

              <form onSubmit={handleJoin} className="space-y-3">
                <input
                  type="text"
                  value={code}
                  onChange={(e) => setCode(parseInviteCodeInput(e.target.value, 'blend'))}
                  placeholder="6-CHARACTER CODE"
                  className="w-full px-4 py-2.5 rounded-xl bg-zinc-950 border border-white/10 text-center text-lg tracking-[0.3em] font-bold text-white uppercase focus:outline-none focus:border-amber-400/60"
                />
                <button
                  type="submit"
                  disabled={busy || code.trim().length !== 6}
                  className="w-full py-2.5 rounded-full bg-white/10 hover:bg-white/20 text-white font-semibold text-xs disabled:opacity-40 cursor-pointer"
                >
                  Join Friend Blend
                </button>
              </form>
            </>
          )}
        </div>
      </div>
    </PortalModal>
  );
}

export function BlendDetailModal({
  blend,
  onClose,
  onUpdated,
}: {
  blend: FriendBlend | null;
  onClose: () => void;
  onUpdated: (next: FriendBlend) => void;
}) {
  const setQueue = usePlayerStore((s) => s.setQueue);
  const [refreshing, setRefreshing] = useState(false);
  const [showQrInline, setShowQrInline] = useState(false);
  const [qrModalOpen, setQrModalOpen] = useState(false);

  if (!blend) return null;

  const title = blend.isPending
    ? `${blend.userAName}'s Blend`
    : `${blend.userAName} + ${blend.userBName}`;
  const blendInviteUri = `melo://blend/${blend.inviteCode}`;

  const handleRefresh = async () => {
    setRefreshing(true);
    const res = await refreshFriendBlend(blend.id);
    setRefreshing(false);
    if (!res.ok || !res.data) {
      toast.error(res.error || 'Could not refresh Friend Blend.');
      return;
    }
    onUpdated(res.data);
    toast.success('Friend Blend refreshed');
  };

  const handleCopyInvite = async () => {
    try {
      await navigator.clipboard.writeText(blend.inviteCode);
      toast.success(`Copied code ${blend.inviteCode}`);
    } catch {
      toast.info(`Code: ${blend.inviteCode}`);
    }
  };

  return (
    <>
      <PortalModal isOpen={Boolean(blend)}>
        <div className="fixed inset-0 z-[9999] bg-black/80 backdrop-blur-sm flex items-center justify-center p-4">
          <div className="w-full max-w-2xl rounded-2xl bg-zinc-900 border border-white/10 p-6 space-y-5 shadow-2xl max-h-[85vh] flex flex-col">
            <div className="flex items-start justify-between gap-4">
              <div>
                <div className="flex items-center gap-2 flex-wrap">
                  <h2 className="text-xl font-black text-white">{title}</h2>
                  {!blend.isPending && (
                    <span className="px-2.5 py-0.5 rounded-full bg-amber-400/20 border border-amber-400/30 text-amber-300 text-xs font-bold tabular-nums">
                      {blend.matchPercent}% Match
                    </span>
                  )}
                  {blend.sharedVibeLabel && (
                    <span className="px-2.5 py-0.5 rounded-full bg-cyan-500/15 border border-cyan-400/25 text-cyan-200 text-xs font-semibold">
                      {blend.sharedVibeLabel}
                    </span>
                  )}
                </div>
                <p className="text-xs text-zinc-400 mt-1">
                  {blend.isPending
                    ? `Share code ${blend.inviteCode} so your friend can join and generate your shared mix.`
                    : `${blend.tracks.length} blended songs • ${blend.refreshesRemaining} refreshes left today`}
                </p>
              </div>
              <button
                type="button"
                onClick={onClose}
                className="p-1.5 rounded-full hover:bg-white/10 text-zinc-400 hover:text-white cursor-pointer"
                aria-label="Close modal"
              >
                <X className="w-4 h-4" />
              </button>
            </div>

            <div className="flex flex-wrap items-center gap-2">
              {!blend.isPending && blend.tracks.length > 0 && (
                <button
                  type="button"
                  onClick={() => {
                    setQueue(blend.tracks, 0, { type: 'custom', name: title });
                    toast.success(`Playing ${title}`);
                  }}
                  className="px-4 py-2 rounded-full bg-primary text-zinc-950 font-bold text-xs flex items-center gap-1.5 cursor-pointer"
                >
                  <Play className="w-3.5 h-3.5 fill-current" />
                  <span>Play Blend</span>
                </button>
              )}
              {!blend.isPending && (
                <button
                  type="button"
                  disabled={refreshing || blend.refreshesRemaining <= 0}
                  onClick={handleRefresh}
                  className="px-4 py-2 rounded-full bg-white/10 hover:bg-white/20 text-white font-semibold text-xs flex items-center gap-1.5 disabled:opacity-45 cursor-pointer"
                >
                  <RefreshCw className={`w-3.5 h-3.5 ${refreshing ? 'animate-spin' : ''}`} />
                  <span>Refresh Blend</span>
                </button>
              )}
              <button
                type="button"
                onClick={handleCopyInvite}
                className="px-4 py-2 rounded-full bg-white/5 hover:bg-white/15 border border-white/10 text-zinc-200 font-semibold text-xs flex items-center gap-1.5 cursor-pointer"
              >
                <Copy className="w-3.5 h-3.5" />
                <span>Code: {blend.inviteCode}</span>
              </button>
              <button
                type="button"
                onClick={() => setShowQrInline((v) => !v)}
                className="px-3.5 py-2 rounded-full bg-amber-400/15 hover:bg-amber-400/25 border border-amber-400/30 text-amber-200 font-semibold text-xs flex items-center gap-1.5 cursor-pointer"
              >
                <QrCode className="w-3.5 h-3.5" />
                <span>{showQrInline ? 'Hide QR' : 'Share QR'}</span>
              </button>
            </div>

            {showQrInline && (
              <div className="rounded-xl bg-zinc-950 border border-white/10 p-3 flex items-center justify-between gap-4">
                <QrCodeCard value={blendInviteUri} size={112} />
                <div className="flex-1 min-w-0 space-y-1.5">
                  <p className="text-xs font-bold text-white">Invite by QR Code</p>
                  <p className="text-[11px] text-zinc-400">
                    Scan on another device or enter code{' '}
                    <span className="text-white font-bold">{blend.inviteCode}</span> inside Friend Blend.
                  </p>
                  <button
                    type="button"
                    onClick={() => setQrModalOpen(true)}
                    className="px-3 py-1 rounded-full bg-white/10 hover:bg-white/20 text-[11px] font-semibold text-white cursor-pointer"
                  >
                    Expand Fullscreen QR
                  </button>
                </div>
              </div>
            )}

            <div className="flex-1 overflow-y-auto space-y-1.5 pr-1">
              {blend.tracks.map((tr, idx) => (
                <button
                  key={`${tr.id}-${idx}`}
                  type="button"
                  onClick={() => setQueue(blend.tracks, idx, { type: 'custom', name: title })}
                  className="w-full flex items-center gap-3 p-2.5 rounded-xl bg-white/[0.03] hover:bg-white/[0.08] text-left transition-colors cursor-pointer"
                >
                  {tr.albumArt ? (
                    <img src={tr.albumArt} alt={tr.title} className="w-10 h-10 rounded-lg object-cover shrink-0" />
                  ) : (
                    <div className="w-10 h-10 rounded-lg bg-zinc-800 shrink-0" />
                  )}
                  <div className="flex-1 min-w-0">
                    <p className="text-xs font-bold text-white truncate">{tr.title}</p>
                    <p className="text-[11px] text-zinc-400 truncate">{tr.artist}</p>
                  </div>
                  {tr.originLabel && (
                    <span className="px-2 py-0.5 rounded-full text-[10px] font-semibold bg-white/10 text-zinc-200 shrink-0">
                      {tr.originLabel}
                    </span>
                  )}
                </button>
              ))}
              {blend.tracks.length === 0 && (
                <div className="py-10 text-center text-xs text-zinc-400">
                  Waiting for your friend to join with code{' '}
                  <span className="text-white font-bold">{blend.inviteCode}</span>.
                </div>
              )}
            </div>
          </div>
        </div>
      </PortalModal>

      <QrCodeModal
        isOpen={qrModalOpen}
        onClose={() => setQrModalOpen(false)}
        title="Friend Blend Invite QR"
        subtitle={`Scan to join ${title}`}
        payload={blendInviteUri}
        badgeText={blend.inviteCode}
      />
    </>
  );
}

// ── 3. Sonic Time Capsule (STRICTLY STATIC UI — ZERO CUSTOM ANIMATIONS) ───────

function defaultOffsetMs(months: number): number {
  const d = new Date();
  d.setMonth(d.getMonth() + months);
  return d.getTime();
}

function toLocalDateInputValue(ms: number): string {
  const d = new Date(ms);
  const y = d.getFullYear();
  const m = String(d.getMonth() + 1).padStart(2, '0');
  const day = String(d.getDate()).padStart(2, '0');
  return `${y}-${m}-${day}`;
}

export function TimeCapsulesShelf({
  capsules,
  availableTracks,
  onCapsulesChanged,
}: {
  capsules: TimeCapsule[];
  availableTracks: Track[];
  onCapsulesChanged: (next: TimeCapsule[]) => void;
}) {
  const setQueue = usePlayerStore((s) => s.setQueue);
  const [nowMs, setNowMs] = useState(() => Date.now());
  const [isCreateOpen, setIsCreateOpen] = useState(false);
  const [isImportOpen, setIsImportOpen] = useState(false);
  const [activeCapsule, setActiveCapsule] = useState<TimeCapsule | null>(null);
  const [qrCapsule, setQrCapsule] = useState<TimeCapsule | null>(null);

  useEffect(() => {
    const id = window.setInterval(() => setNowMs(Date.now()), 1000);
    return () => window.clearInterval(id);
  }, []);

  const handleOpenCapsule = async (cap: TimeCapsule) => {
    if (!isCapsuleUnlocked(cap, nowMs)) {
      toast.info(`Sealed until ${formatUnlockDateLabel(cap.unlockAtMs)}`);
      return;
    }
    const updated = await markCapsuleOpened(cap.id, nowMs);
    onCapsulesChanged(updated);
    setActiveCapsule({ ...cap, openedAtMs: cap.openedAtMs ?? nowMs });
  };

  return (
    <div className="space-y-4">
      <div className="flex flex-wrap items-center justify-between gap-3">
        <div>
          <h2 className="text-xl font-bold text-white tracking-tight">Time Capsules</h2>
          <p className="text-xs text-zinc-400">
            Seal 1 to 5 songs with a note for a future date (stored offline on this device)
          </p>
        </div>
        <div className="flex items-center gap-2">
          <button
            type="button"
            onClick={() => setIsImportOpen(true)}
            className="px-3.5 py-2 rounded-full bg-white/5 hover:bg-white/15 border border-white/10 text-zinc-200 text-xs font-semibold flex items-center gap-1.5 cursor-pointer"
          >
            <Link2 className="w-3.5 h-3.5 text-amber-300" />
            <span>Import Capsule</span>
          </button>
          <button
            type="button"
            onClick={() => setIsCreateOpen(true)}
            className="px-4 py-2 rounded-full bg-white/10 hover:bg-white/20 border border-white/15 text-white text-xs font-semibold flex items-center gap-1.5 cursor-pointer"
          >
            <Plus className="w-3.5 h-3.5" />
            <span>Seal Capsule</span>
          </button>
        </div>
      </div>

      {capsules.length === 0 ? (
        <div className="p-6 rounded-2xl bg-white/[0.03] border border-white/10 flex flex-col sm:flex-row sm:items-center justify-between gap-4">
          <div className="flex items-center gap-3">
            <div className="w-11 h-11 rounded-xl bg-white/10 border border-white/15 flex items-center justify-center shrink-0">
              <Lock className="w-5 h-5 text-white" />
            </div>
            <div>
              <p className="text-sm font-bold text-white">No Time Capsules yet</p>
              <p className="text-xs text-zinc-400">
                Lock your current favorite tracks and open them next month or next year.
              </p>
            </div>
          </div>
          <button
            type="button"
            onClick={() => setIsCreateOpen(true)}
            className="px-4 py-2 rounded-full bg-white text-zinc-950 font-bold text-xs shrink-0 cursor-pointer"
          >
            Create First Capsule
          </button>
        </div>
      ) : (
        <div className="grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-3 gap-4">
          {capsules.map((cap) => {
            const unlocked = isCapsuleUnlocked(cap, nowMs);
            return (
              <div
                key={cap.id}
                onClick={() => handleOpenCapsule(cap)}
                className="rounded-2xl bg-white/[0.05] border border-white/10 p-4 space-y-3 cursor-pointer hover:border-white/20 transition-colors"
              >
                <div className="flex items-start justify-between gap-2">
                  <div className="min-w-0">
                    <div className="flex items-center gap-1.5 text-[11px] font-semibold text-zinc-300">
                      {unlocked ? (
                        <LockOpen className="w-3.5 h-3.5 text-emerald-400 shrink-0" />
                      ) : (
                        <Lock className="w-3.5 h-3.5 text-amber-300 shrink-0" />
                      )}
                      <span>
                        {unlocked ? 'Unlocked' : `Sealed until ${formatUnlockDateLabel(cap.unlockAtMs)}`}
                      </span>
                    </div>
                    <h3 className="text-base font-bold text-white truncate mt-1">{cap.title}</h3>
                  </div>
                  <div className="flex items-center gap-1 shrink-0">
                    <button
                      type="button"
                      onClick={(e) => {
                        e.stopPropagation();
                        setQrCapsule(cap);
                      }}
                      className="p-1.5 rounded-full hover:bg-white/10 text-zinc-400 hover:text-amber-300 cursor-pointer"
                      title="Share capsule QR"
                      aria-label={`Share ${cap.title} QR`}
                    >
                      <QrCode className="w-3.5 h-3.5" />
                    </button>
                    <button
                      type="button"
                      onClick={async (e) => {
                        e.stopPropagation();
                        const updated = await deleteTimeCapsule(cap.id);
                        onCapsulesChanged(updated);
                      }}
                      className="p-1.5 rounded-full hover:bg-white/10 text-zinc-500 hover:text-red-300 cursor-pointer"
                      title="Delete capsule"
                      aria-label={`Delete ${cap.title}`}
                    >
                      <Trash2 className="w-3.5 h-3.5" />
                    </button>
                  </div>
                </div>

                <div className="flex items-center justify-between pt-1">
                  <span className="text-xs text-zinc-400">
                    {cap.tracks.length} song{cap.tracks.length !== 1 ? 's' : ''}
                  </span>
                  {unlocked ? (
                    <span className="px-3 py-1 rounded-full bg-emerald-500 text-zinc-950 text-xs font-bold">
                      Open Capsule
                    </span>
                  ) : (
                    <span className="px-3 py-1 rounded-full bg-white/10 text-zinc-200 text-xs font-semibold tabular-nums flex items-center gap-1.5">
                      <Clock className="w-3 h-3" />
                      {formatCapsuleCountdown(cap.unlockAtMs, nowMs)}
                    </span>
                  )}
                </div>
              </div>
            );
          })}
        </div>
      )}

      <SealCapsuleModal
        isOpen={isCreateOpen}
        onClose={() => setIsCreateOpen(false)}
        availableTracks={availableTracks}
        onCreated={(next, created) => {
          onCapsulesChanged(next);
          if (created) setQrCapsule(created);
        }}
      />

      <ImportCapsuleModal
        isOpen={isImportOpen}
        onClose={() => setIsImportOpen(false)}
        onImported={(next) => onCapsulesChanged(next)}
      />

      <PortalModal isOpen={Boolean(activeCapsule)}>
        {activeCapsule && (
          <div className="fixed inset-0 z-[9999] bg-black/80 backdrop-blur-sm flex items-center justify-center p-4">
            <div className="w-full max-w-lg rounded-2xl bg-zinc-900 border border-white/10 p-6 space-y-4 shadow-2xl">
              <div className="flex items-start justify-between gap-3">
                <div>
                  <p className="text-[11px] uppercase tracking-wider text-emerald-400 font-bold">
                    Opened Time Capsule
                  </p>
                  <h2 className="text-xl font-black text-white mt-0.5">{activeCapsule.title}</h2>
                </div>
                <button
                  type="button"
                  onClick={() => setActiveCapsule(null)}
                  className="p-1.5 rounded-full hover:bg-white/10 text-zinc-400 hover:text-white cursor-pointer"
                  aria-label="Close capsule"
                >
                  <X className="w-4 h-4" />
                </button>
              </div>

              {activeCapsule.note && (
                <div className="p-3.5 rounded-xl bg-zinc-950/90 border border-white/10 text-xs text-zinc-200 whitespace-pre-wrap">
                  {activeCapsule.note}
                </div>
              )}

              <div className="space-y-1.5 max-h-60 overflow-y-auto">
                {activeCapsule.tracks.map((tr, idx) => (
                  <button
                    key={`${tr.id}-${idx}`}
                    type="button"
                    onClick={() => {
                      setQueue(activeCapsule.tracks, idx, {
                        type: 'custom',
                        name: activeCapsule.title,
                      });
                    }}
                    className="w-full flex items-center gap-3 p-2 rounded-xl bg-white/[0.03] hover:bg-white/[0.08] text-left cursor-pointer"
                  >
                    {tr.albumArt ? (
                      <img
                        src={tr.albumArt}
                        alt={tr.title}
                        className="w-10 h-10 rounded-lg object-cover shrink-0"
                      />
                    ) : (
                      <div className="w-10 h-10 rounded-lg bg-zinc-800 shrink-0" />
                    )}
                    <div className="flex-1 min-w-0">
                      <p className="text-xs font-bold text-white truncate">{tr.title}</p>
                      <p className="text-[11px] text-zinc-400 truncate">{tr.artist}</p>
                    </div>
                  </button>
                ))}
              </div>

              <div className="flex flex-wrap items-center justify-between gap-2 pt-2">
                <div className="flex items-center gap-2">
                  <button
                    type="button"
                    onClick={async () => {
                      const link = encodeCapsuleLink(activeCapsule);
                      try {
                        await navigator.clipboard.writeText(link);
                        toast.success('Copied capsule link');
                      } catch {
                        toast.info(link);
                      }
                    }}
                    className="px-3.5 py-2 rounded-full bg-white/10 hover:bg-white/20 text-white text-xs font-semibold flex items-center gap-1.5 cursor-pointer"
                  >
                    <Copy className="w-3.5 h-3.5" />
                    <span>Copy Link</span>
                  </button>
                  <button
                    type="button"
                    onClick={() => setQrCapsule(activeCapsule)}
                    className="px-3.5 py-2 rounded-full bg-amber-400/15 hover:bg-amber-400/25 border border-amber-400/30 text-amber-200 text-xs font-semibold flex items-center gap-1.5 cursor-pointer"
                  >
                    <QrCode className="w-3.5 h-3.5" />
                    <span>Share QR</span>
                  </button>
                </div>
                <button
                  type="button"
                  onClick={() => {
                    setQueue(activeCapsule.tracks, 0, {
                      type: 'custom',
                      name: activeCapsule.title,
                    });
                    setActiveCapsule(null);
                  }}
                  className="px-5 py-2 rounded-full bg-primary text-zinc-950 font-bold text-xs flex items-center gap-1.5 cursor-pointer"
                >
                  <Play className="w-3.5 h-3.5 fill-current" />
                  <span>Play All</span>
                </button>
              </div>
            </div>
          </div>
        )}
      </PortalModal>

      <QrCodeModal
        isOpen={Boolean(qrCapsule)}
        onClose={() => setQrCapsule(null)}
        title={qrCapsule ? `Share "${qrCapsule.title}"` : 'Share Time Capsule'}
        subtitle={
          qrCapsule
            ? `Unlocks ${formatUnlockDateLabel(qrCapsule.unlockAtMs)} · Offline link QR (works anywhere)`
            : undefined
        }
        payload={qrCapsule ? encodeCapsuleLink(qrCapsule) : ''}
      />
    </div>
  );
}

function ImportCapsuleModal({
  isOpen,
  onClose,
  onImported,
}: {
  isOpen: boolean;
  onClose: () => void;
  onImported: (next: TimeCapsule[]) => void;
}) {
  const [linkInput, setLinkInput] = useState('');
  const [busy, setBusy] = useState(false);

  if (!isOpen) return null;

  const handleImport = async (e: React.FormEvent) => {
    e.preventDefault();
    const decoded = decodeCapsuleLink(linkInput);
    if (!decoded) {
      toast.error('Paste a valid MELØ Time Capsule link (melo://capsule?d=...).');
      return;
    }
    setBusy(true);
    try {
      await createTimeCapsule(decoded);
      const updated = await loadTimeCapsules();
      onImported(updated);
      toast.success(`Imported capsule "${decoded.title}"`);
      setLinkInput('');
      onClose();
    } finally {
      setBusy(false);
    }
  };

  return (
    <PortalModal isOpen={isOpen}>
      <div className="fixed inset-0 z-[9999] bg-black/80 backdrop-blur-sm flex items-center justify-center p-4">
        <div className="w-full max-w-md rounded-2xl bg-zinc-900 border border-white/10 p-6 space-y-4 shadow-2xl">
          <div className="flex items-center justify-between">
            <div className="flex items-center gap-2">
              <Link2 className="w-4 h-4 text-amber-400" />
              <h2 className="text-lg font-bold text-white">Import Capsule Link</h2>
            </div>
            <button
              type="button"
              onClick={onClose}
              className="p-1.5 rounded-full hover:bg-white/10 text-zinc-400 hover:text-white cursor-pointer"
              aria-label="Close modal"
            >
              <X className="w-4 h-4" />
            </button>
          </div>
          <p className="text-xs text-zinc-400">
            Paste a friend&apos;s <code className="text-zinc-200">melo://capsule?d=...</code> link or decoded QR text to save their capsule offline on this device.
          </p>
          <form onSubmit={handleImport} className="space-y-3">
            <textarea
              value={linkInput}
              onChange={(e) => setLinkInput(e.target.value)}
              rows={3}
              placeholder="melo://capsule?d=..."
              autoFocus
              className="w-full px-3.5 py-2.5 rounded-xl bg-zinc-950 border border-white/10 text-xs text-white focus:outline-none focus:border-amber-400/60 resize-none font-mono"
            />
            <div className="flex items-center justify-end gap-2">
              <button
                type="button"
                onClick={onClose}
                className="px-4 py-2 rounded-full text-xs font-semibold text-zinc-300 hover:bg-white/10 cursor-pointer"
              >
                Cancel
              </button>
              <button
                type="submit"
                disabled={busy || !linkInput.trim()}
                className="px-5 py-2 rounded-full bg-amber-400 text-zinc-950 font-bold text-xs disabled:opacity-50 cursor-pointer"
              >
                {busy ? 'Importing...' : 'Save Capsule'}
              </button>
            </div>
          </form>
        </div>
      </div>
    </PortalModal>
  );
}

function SealCapsuleModal({
  isOpen,
  onClose,
  availableTracks,
  onCreated,
}: {
  isOpen: boolean;
  onClose: () => void;
  availableTracks: Track[];
  onCreated: (next: TimeCapsule[], created?: TimeCapsule) => void;
}) {
  const [title, setTitle] = useState('');
  const [note, setNote] = useState('');
  const [unlockPreset, setUnlockPreset] = useState<'1m' | '6m' | '1y' | 'custom'>('1m');
  const [unlockAt, setUnlockAt] = useState<number>(() => defaultOffsetMs(1));
  const [songTab, setSongTab] = useState<'search' | 'library'>('search');
  const [catalogQuery, setCatalogQuery] = useState('');
  const [catalogResults, setCatalogResults] = useState<Track[]>([]);
  const [isSearchingCatalog, setIsSearchingCatalog] = useState(false);
  const [libraryFilter, setLibraryFilter] = useState('');
  const [selectedTracks, setSelectedTracks] = useState<Track[]>([]);
  const [importLink, setImportLink] = useState('');
  const searchSeqRef = useRef(0);

  // Live debounced catalog search across providers for Time Capsule song picking
  useEffect(() => {
    if (!isOpen || songTab !== 'search') return;
    const q = catalogQuery.trim();
    if (q.length < 2) {
      setCatalogResults([]);
      setIsSearchingCatalog(false);
      return;
    }
    const seq = ++searchSeqRef.current;
    setIsSearchingCatalog(true);
    const timer = window.setTimeout(async () => {
      try {
        const [ytRes, directRes] = await Promise.all([
          YtMusicProvider.searchSongs(q).catch(() => []),
          DirectMusicProvider.searchSongs(q).catch(() => []),
        ]);
        if (searchSeqRef.current !== seq) return;
        setCatalogResults(deduplicateTracks([...ytRes, ...directRes], 25));
      } catch {
        if (searchSeqRef.current === seq) setCatalogResults([]);
      } finally {
        if (searchSeqRef.current === seq) setIsSearchingCatalog(false);
      }
    }, 220);
    return () => window.clearTimeout(timer);
  }, [catalogQuery, isOpen, songTab]);

  if (!isOpen) return null;

  const filteredLibrary = availableTracks
    .filter((t) => {
      if (!libraryFilter.trim()) return true;
      const q = libraryFilter.trim().toLowerCase();
      return t.title.toLowerCase().includes(q) || t.artist.toLowerCase().includes(q);
    })
    .slice(0, 30);

  const visibleChoices = songTab === 'search' ? catalogResults : filteredLibrary;

  const toggleTrack = (track: Track) => {
    const id = track.providerTrackId || track.id;
    const exists = selectedTracks.some((t) => (t.providerTrackId || t.id) === id);
    if (exists) {
      setSelectedTracks((prev) => prev.filter((t) => (t.providerTrackId || t.id) !== id));
      return;
    }
    if (selectedTracks.length >= 5) {
      toast.info('Select up to 5 songs for a Time Capsule.');
      return;
    }
    setSelectedTracks((prev) => [...prev, track]);
  };

  const selectPreset = (preset: '1m' | '6m' | '1y' | 'custom') => {
    setUnlockPreset(preset);
    if (preset === '1m') setUnlockAt(defaultOffsetMs(1));
    else if (preset === '6m') setUnlockAt(defaultOffsetMs(6));
    else if (preset === '1y') setUnlockAt(defaultOffsetMs(12));
    else {
      // Preserve or ensure future date when switching to custom
      if (!unlockAt || unlockAt <= Date.now()) {
        setUnlockAt(defaultOffsetMs(1));
      }
    }
  };

  const handleDateChange = (rawDate: string) => {
    const parts = rawDate.split('-').map((n) => Number(n));
    if (parts.length !== 3 || parts.some((n) => !Number.isFinite(n))) return;
    const [year, month, day] = parts;
    const chosen = new Date(year, month - 1, day, 9, 0, 0, 0).getTime();
    if (Number.isFinite(chosen)) {
      setUnlockAt(chosen);
    }
  };

  const handleImportLink = async () => {
    const decoded = decodeCapsuleLink(importLink);
    if (!decoded) {
      toast.error('Invalid Time Capsule link.');
      return;
    }
    await createTimeCapsule(decoded);
    onCreated(await loadTimeCapsules());
    toast.success(`Imported capsule "${decoded.title}"`);
    setImportLink('');
    onClose();
  };

  const handleSubmit = async (e: React.FormEvent) => {
    e.preventDefault();
    if (!title.trim()) {
      toast.error('Give your capsule a title.');
      return;
    }
    if (selectedTracks.length === 0) {
      toast.error('Pick 1 to 5 songs to seal inside.');
      return;
    }
    const safeUnlockMs =
      Number.isFinite(unlockAt) && unlockAt > Date.now() + 60_000
        ? unlockAt
        : Date.now() + 86400 * 1000;
    const created = await createTimeCapsule({
      title,
      note,
      tracks: selectedTracks,
      unlockAtMs: safeUnlockMs,
    });
    const list = await loadTimeCapsules();
    onCreated(list, created);
    toast.success(`Sealed "${title.trim()}"`);
    setTitle('');
    setNote('');
    setSelectedTracks([]);
    setCatalogQuery('');
    setLibraryFilter('');
    onClose();
  };

  const minTomorrow = toLocalDateInputValue(Date.now() + 86400 * 1000);
  const currentDateInput = toLocalDateInputValue(
    unlockAt > Date.now() ? unlockAt : Date.now() + 86400 * 1000
  );

  return (
    <PortalModal isOpen={isOpen}>
      <div className="fixed inset-0 z-[9999] bg-black/80 backdrop-blur-sm flex items-center justify-center p-4">
        <div className="w-full max-w-lg rounded-2xl bg-zinc-900 border border-white/10 p-6 space-y-4 shadow-2xl max-h-[88vh] overflow-y-auto">
          <div className="flex items-center justify-between">
            <h2 className="text-lg font-bold text-white">Seal a Time Capsule</h2>
            <button
              type="button"
              onClick={onClose}
              className="p-1.5 rounded-full hover:bg-white/10 text-zinc-400 hover:text-white cursor-pointer"
              aria-label="Close modal"
            >
              <X className="w-4 h-4" />
            </button>
          </div>

          <form onSubmit={handleSubmit} className="space-y-3.5">
            <input
              type="text"
              value={title}
              onChange={(e) => setTitle(e.target.value)}
              placeholder="Capsule title (e.g. Late Night 2026)"
              className="w-full px-3.5 py-2.5 rounded-xl bg-zinc-950 border border-white/10 text-sm text-white focus:outline-none focus:border-white/40"
            />
            <textarea
              value={note}
              onChange={(e) => setNote(e.target.value)}
              rows={2}
              placeholder="Write a personal note for your future self..."
              className="w-full px-3.5 py-2 rounded-xl bg-zinc-950 border border-white/10 text-xs text-white focus:outline-none focus:border-white/40 resize-none"
            />

            <div className="space-y-1.5">
              <div className="flex items-center justify-between gap-2">
                <p className="text-xs font-semibold text-zinc-300">Unlock Date</p>
                <span className="text-[11px] font-semibold text-amber-300">
                  Unlocks on {formatUnlockDateLabel(unlockAt)}
                </span>
              </div>
              <div className="flex flex-wrap gap-2">
                {(
                  [
                    { id: '1m', label: '1 Month' },
                    { id: '6m', label: '6 Months' },
                    { id: '1y', label: '1 Year' },
                    { id: 'custom', label: 'Custom Date' },
                  ] as const
                ).map((opt) => (
                  <button
                    key={opt.id}
                    type="button"
                    onClick={() => selectPreset(opt.id)}
                    className={`px-3 py-1.5 rounded-full text-xs font-semibold cursor-pointer ${
                      unlockPreset === opt.id
                        ? 'bg-white text-zinc-950 font-bold'
                        : 'bg-white/5 text-zinc-300 border border-white/10'
                    }`}
                  >
                    {opt.label}
                  </button>
                ))}
              </div>
              {unlockPreset === 'custom' && (
                <input
                  type="date"
                  min={minTomorrow}
                  value={currentDateInput}
                  onChange={(e) => handleDateChange(e.target.value)}
                  className="w-full mt-2 px-3 py-2 rounded-xl bg-zinc-950 border border-white/10 text-xs text-white focus:outline-none focus:border-amber-400/60"
                />
              )}
            </div>

            {selectedTracks.length > 0 && (
              <div className="flex flex-wrap gap-1.5">
                {selectedTracks.map((tr) => {
                  const id = tr.providerTrackId || tr.id;
                  return (
                    <button
                      key={id}
                      type="button"
                      onClick={() => toggleTrack(tr)}
                      className="inline-flex items-center gap-1.5 px-2.5 py-1 rounded-full bg-amber-400/15 border border-amber-400/30 text-[11px] font-semibold text-amber-200 hover:bg-amber-400/25 cursor-pointer max-w-[210px]"
                    >
                      <span className="truncate">{tr.title}</span>
                      <X className="w-3 h-3 shrink-0" />
                    </button>
                  );
                })}
              </div>
            )}

            <div className="space-y-2">
              <div className="flex items-center justify-between gap-2">
                <p className="text-xs font-semibold text-zinc-300">
                  Select Songs ({selectedTracks.length}/5)
                </p>
                <div className="inline-flex p-0.5 rounded-full bg-zinc-950 border border-white/10 text-[11px]">
                  <button
                    type="button"
                    onClick={() => setSongTab('search')}
                    className={`px-2.5 py-1 rounded-full font-semibold cursor-pointer ${
                      songTab === 'search' ? 'bg-white text-zinc-950 font-bold' : 'text-zinc-400 hover:text-white'
                    }`}
                  >
                    Search Any Song
                  </button>
                  <button
                    type="button"
                    onClick={() => setSongTab('library')}
                    className={`px-2.5 py-1 rounded-full font-semibold cursor-pointer ${
                      songTab === 'library' ? 'bg-white text-zinc-950 font-bold' : 'text-zinc-400 hover:text-white'
                    }`}
                  >
                    Your Library
                  </button>
                </div>
              </div>

              <div className="relative">
                <Search className="w-3.5 h-3.5 text-zinc-400 absolute left-3 top-1/2 -translate-y-1/2" />
                <input
                  type="text"
                  value={songTab === 'search' ? catalogQuery : libraryFilter}
                  onChange={(e) =>
                    songTab === 'search'
                      ? setCatalogQuery(e.target.value)
                      : setLibraryFilter(e.target.value)
                  }
                  placeholder={
                    songTab === 'search'
                      ? 'Search any artist or song across catalog...'
                      : 'Filter your saved songs...'
                  }
                  className="w-full pl-8 pr-8 py-2 rounded-xl bg-zinc-950 border border-white/10 text-xs text-white focus:outline-none focus:border-white/30"
                />
                {isSearchingCatalog && songTab === 'search' && (
                  <Loader2 className="w-3.5 h-3.5 text-amber-300 animate-spin absolute right-3 top-1/2 -translate-y-1/2" />
                )}
              </div>

              <div className="max-h-44 overflow-y-auto space-y-1 rounded-xl border border-white/10 p-1.5 bg-zinc-950/70">
                {visibleChoices.map((tr, idx) => {
                  const id = tr.providerTrackId || tr.id;
                  const picked = selectedTracks.some((s) => (s.providerTrackId || s.id) === id);
                  return (
                    <button
                      key={`${id}-${idx}`}
                      type="button"
                      onClick={() => toggleTrack(tr)}
                      className={`w-full flex items-center justify-between gap-2 px-2.5 py-1.5 rounded-lg text-left text-xs cursor-pointer ${
                        picked ? 'bg-white/15 text-white' : 'hover:bg-white/5 text-zinc-300'
                      }`}
                    >
                      <span className="truncate flex-1">
                        {tr.title} <span className="text-zinc-500">· {tr.artist}</span>
                      </span>
                      {picked && <Check className="w-3.5 h-3.5 text-emerald-400 shrink-0" />}
                    </button>
                  );
                })}
                {visibleChoices.length === 0 && (
                  <p className="text-[11px] text-zinc-500 text-center py-4">
                    {songTab === 'search'
                      ? catalogQuery.trim().length < 2
                        ? 'Type at least 2 letters to search any song in the catalog.'
                        : isSearchingCatalog
                        ? 'Searching catalog...'
                        : 'No matching tracks found.'
                      : 'Favorite or play a few songs first to add them from your library.'}
                  </p>
                )}
              </div>
            </div>

            <button
              type="submit"
              className="w-full py-2.5 rounded-full bg-white text-zinc-950 font-bold text-xs cursor-pointer"
            >
              Seal Capsule
            </button>
          </form>

          <div className="pt-2 border-t border-white/10 space-y-2">
            <p className="text-[11px] text-zinc-400 font-semibold">
              Or open a friend&apos;s capsule link
            </p>
            <div className="flex gap-2">
              <input
                type="text"
                value={importLink}
                onChange={(e) => setImportLink(e.target.value)}
                placeholder="melo://capsule?d=..."
                className="flex-1 px-3 py-1.5 rounded-xl bg-zinc-950 border border-white/10 text-xs text-white"
              />
              <button
                type="button"
                onClick={handleImportLink}
                className="px-3.5 py-1.5 rounded-xl bg-white/10 hover:bg-white/20 text-xs font-semibold text-white cursor-pointer"
              >
                Add
              </button>
            </div>
          </div>
        </div>
      </div>
    </PortalModal>
  );
}

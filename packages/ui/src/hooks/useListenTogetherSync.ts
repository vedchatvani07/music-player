import { useEffect, useRef } from 'react';
import { useListenTogetherStore } from '../store/useListenTogetherStore';
import { usePlayerStore, getTrackId } from '../store/usePlayerStore';
import { useAudioPlayer, getCurrentAudioTime } from './useAudioPlayer';
import { listenTogetherRelay, buildCanonicalJamTrack } from '../lib/listenTogetherRelay';
import { toast } from 'sonner';

// Anti-Echo sync lock timestamp (module-level guard against ping-pong playback loops)
let isApplyingRemoteSyncUntil = 0;

export function isApplyingRemoteSync(): boolean {
  return Date.now() < isApplyingRemoteSyncUntil;
}

export function resetRemoteSyncLockForTests(): void {
  isApplyingRemoteSyncUntil = 0;
}

export function engageRemoteSyncLock(durationMs = 350) {
  isApplyingRemoteSyncUntil = Math.max(isApplyingRemoteSyncUntil, Date.now() + durationMs);
}

export function computeJamTargetSec(payload: any): number | null {
  const posMs = Number(payload?.positionMs);
  if (!Number.isFinite(posMs) || posMs < 0) return null;

  const isPlaying = Boolean(payload?.isPlaying);
  if (!isPlaying) return posMs / 1000;

  const updatedAt = Number(payload?.updatedAtServerMs ?? payload?.updatedAt);
  const clockOffsetMs = useListenTogetherStore.getState().clockOffsetMs || 0;
  const elapsedMs = updatedAt > 0 ? Math.max(0, Date.now() + clockOffsetMs - updatedAt) : 0;
  return Math.max(0, (posMs + elapsedMs) / 1000);
}

export interface ReconcileTrackResult {
  switched: boolean;
  remoteId: string | null;
}

/**
 * Reconciles the local player track and play/pause state to an authoritative remote track.
 * Only engages the anti-echo lock (350ms) when state is actually mutated.
 */
export function reconcileRemoteJamTrack(
  remoteTrack: any,
  targetIsPlaying?: boolean,
  senderName?: string,
  showToast = false,
  onApplied?: (remoteId: string, appliedPlaying?: boolean) => void
): ReconcileTrackResult {
  if (!remoteTrack || typeof remoteTrack !== 'object') {
    return { switched: false, remoteId: null };
  }
  const remoteId = String(remoteTrack.providerTrackId || remoteTrack.id || '').trim();
  if (!remoteId) {
    return { switched: false, remoteId: null };
  }

  const player = usePlayerStore.getState();
  const localId = player.currentTrack ? getTrackId(player.currentTrack) : null;
  if (localId === remoteId) {
    return { switched: false, remoteId };
  }

  const safeTitle =
    typeof remoteTrack.title === 'string' && remoteTrack.title.trim()
      ? remoteTrack.title.trim()
      : 'Untitled Track';
  const safeArtist =
    typeof remoteTrack.artist === 'string' && remoteTrack.artist.trim()
      ? remoteTrack.artist.trim()
      : 'Unknown Artist';
  const safeDuration = Number.isFinite(Number(remoteTrack.duration))
    ? Math.max(0, Number(remoteTrack.duration))
    : 0;

  const cover =
    typeof remoteTrack.thumbnail === 'string' && remoteTrack.thumbnail
      ? remoteTrack.thumbnail
      : typeof remoteTrack.albumArt === 'string' && remoteTrack.albumArt
      ? remoteTrack.albumArt
      : typeof remoteTrack.coverUrl === 'string'
      ? remoteTrack.coverUrl
      : '';

  engageRemoteSyncLock(350);

  if (showToast) {
    toast.info(`${senderName || 'Host'} switched to "${safeTitle}"`);
  }

  player.setCurrentTrack({
    id: remoteId,
    providerTrackId: remoteId,
    title: safeTitle,
    artist: safeArtist,
    album: typeof remoteTrack.album === 'string' ? remoteTrack.album : '',
    albumId: typeof remoteTrack.albumId === 'string' ? remoteTrack.albumId : '',
    albumArt: cover,
    duration: safeDuration,
    provider:
      typeof remoteTrack.source === 'string'
        ? remoteTrack.source
        : typeof remoteTrack.provider === 'string'
        ? remoteTrack.provider
        : 'youtube',
    explicit: false,
    isStreamable: true,
  } as any);

  let appliedPlaying: boolean | undefined;
  if (typeof targetIsPlaying === 'boolean') {
    engageRemoteSyncLock(350);
    player.setIsPlaying(targetIsPlaying);
    appliedPlaying = targetIsPlaying;
  }

  onApplied?.(remoteId, appliedPlaying);
  return { switched: true, remoteId };
}

export interface ApplyJamSyncCallbacks {
  seek: (sec: number) => void;
  getCurrentTimeSec: () => number;
  lastTrackIdRef: { current: string | null };
  lastPlayingRef: { current: boolean };
  lastRemoteMutationAtRef: { current: number };
}

/**
 * Applies a single incoming Jam action (`TRACK_CHANGE`, `PLAYBACK_STATE`, `SYNC_STATE`).
 * Never engages the anti-echo lock when local track, play state, and drift already match.
 */
export function applyIncomingJamAction(
  action: string,
  payload: any,
  senderName: string | undefined,
  callbacks: ApplyJamSyncCallbacks
): boolean {
  const { seek, getCurrentTimeSec, lastTrackIdRef, lastPlayingRef, lastRemoteMutationAtRef } =
    callbacks;

  const syncTrackState = (remoteId: string, appliedPlaying?: boolean) => {
    lastTrackIdRef.current = remoteId;
    if (typeof appliedPlaying === 'boolean') {
      lastPlayingRef.current = appliedPlaying;
    }
    lastRemoteMutationAtRef.current = Date.now();
  };

  if (action === 'TRACK_CHANGE' && payload?.track) {
    const res = reconcileRemoteJamTrack(
      payload.track,
      payload.isPlaying,
      senderName,
      true,
      syncTrackState
    );
    const targetSec = computeJamTargetSec(payload);
    if (res.switched && targetSec !== null && targetSec > 0.6) {
      setTimeout(() => {
        engageRemoteSyncLock(350);
        seek(targetSec);
      }, 550);
    }
    return res.switched;
  }

  if (action === 'PLAYBACK_STATE' || action === 'SYNC_STATE') {
    let mutated = false;
    let trackSwitched = false;

    if (payload?.track) {
      const res = reconcileRemoteJamTrack(
        payload.track,
        payload.isPlaying,
        senderName,
        false,
        syncTrackState
      );
      if (res.switched) {
        mutated = true;
        trackSwitched = true;
      } else if (res.remoteId) {
        lastTrackIdRef.current = res.remoteId;
      }
    }

    const updatedPlayer = usePlayerStore.getState();
    const storeUserId = useListenTogetherStore.getState().userId;
    if (
      typeof payload?.isPlaying === 'boolean' &&
      payload.isPlaying !== updatedPlayer.isPlaying
    ) {
      engageRemoteSyncLock(350);
      lastPlayingRef.current = payload.isPlaying;
      updatedPlayer.setIsPlaying(payload.isPlaying);
      lastRemoteMutationAtRef.current = Date.now();
      mutated = true;

      const isRemotePeer = Boolean(payload?.senderId && payload.senderId !== storeUserId);
      if (action === 'PLAYBACK_STATE' && !payload?.heartbeat && isRemotePeer) {
        const actor = senderName || 'Listener';
        toast.info(payload.isPlaying ? `Resumed by ${actor}` : `Paused by ${actor}`);
      }
    } else if (typeof payload?.isPlaying === 'boolean') {
      lastPlayingRef.current = payload.isPlaying;
    }

    const targetSec = computeJamTargetSec(payload);
    if (targetSec !== null) {
      const localMs = (getCurrentTimeSec() || 0) * 1000;
      const targetMs = targetSec * 1000;
      if (trackSwitched && targetSec > 0.6) {
        setTimeout(() => {
          engageRemoteSyncLock(350);
          seek(targetSec);
        }, 550);
      } else if (!trackSwitched && Math.abs(localMs - targetMs) > 450) {
        engageRemoteSyncLock(350);
        seek(targetSec);
        lastRemoteMutationAtRef.current = Date.now();
        mutated = true;
      }
    }
    return mutated;
  }

  return false;
}

export function useListenTogetherSync() {
  const { isInRoom, isHost, allowGuestControl, controlMode } = useListenTogetherStore();
  const canControlRoom = isHost || allowGuestControl || controlMode === 'shared';
  const currentTrack = usePlayerStore((s) => s.currentTrack);
  const isPlaying = usePlayerStore((s) => s.isPlaying);
  const { seek } = useAudioPlayer();

  const lastTrackId = useRef<string | null>(null);
  const lastPlayingRef = useRef<boolean>(isPlaying);
  const latestAppliedSeqRef = useRef<number>(0);
  const lastRemoteMutationAtRef = useRef<number>(0);

  // Reset guards when joining or leaving a room
  useEffect(() => {
    if (!isInRoom) {
      lastTrackId.current = null;
      lastPlayingRef.current = usePlayerStore.getState().isPlaying;
      latestAppliedSeqRef.current = 0;
      lastRemoteMutationAtRef.current = 0;
      return;
    }
    const cur = usePlayerStore.getState().currentTrack;
    if (cur && !lastTrackId.current) {
      lastTrackId.current = getTrackId(cur);
    }
    lastPlayingRef.current = usePlayerStore.getState().isPlaying;
  }, [isInRoom]);

  // 1. Broadcast authorized local track switches (host OR equal-control listener)
  useEffect(() => {
    if (!isInRoom || isApplyingRemoteSync()) return;

    const currentId = currentTrack ? getTrackId(currentTrack) : null;
    if (currentId && currentId !== lastTrackId.current) {
      lastTrackId.current = currentId;
      if (canControlRoom) {
        const canonical = buildCanonicalJamTrack(currentTrack);
        const liveIsPlaying = usePlayerStore.getState().isPlaying;
        listenTogetherRelay.sendAction('TRACK_CHANGE', {
          track: canonical,
          isPlaying: liveIsPlaying,
          position: 0,
        });
      }
    }
  }, [isInRoom, canControlRoom, currentTrack]);

  // 1b. Broadcast authorized local Play/Pause state transitions (e.g. TrackCard / MediaSession / PlayerBar)
  useEffect(() => {
    const prev = lastPlayingRef.current;
    lastPlayingRef.current = isPlaying;
    if (!isInRoom || !canControlRoom || isApplyingRemoteSync() || prev === isPlaying) {
      return;
    }
    const cur = usePlayerStore.getState().currentTrack;
    if (!cur) return;
    listenTogetherRelay.sendAction(isPlaying ? 'PLAY' : 'PAUSE', {
      isPlaying,
      position: getCurrentAudioTime(),
      trackId: getTrackId(cur),
    });
  }, [isInRoom, canControlRoom, isPlaying]);

  // 2. Host lightweight drift heartbeat (every 6s while playing & no recent remote mutation)
  useEffect(() => {
    if (!isInRoom || !isHost) return;

    const interval = setInterval(() => {
      if (isApplyingRemoteSync()) return;
      if (Date.now() - lastRemoteMutationAtRef.current < 5000) return;
      const player = usePlayerStore.getState();
      if (!player.currentTrack || !player.isPlaying) return;
      const jam = useListenTogetherStore.getState();
      const liveTime = getCurrentAudioTime();
      listenTogetherRelay.sendAction('PLAY', {
        isPlaying: true,
        position: liveTime,
        trackId: getTrackId(player.currentTrack),
        heartbeat: true,
        expectedSeqId: jam.seqId,
      });
    }, 6000);

    return () => clearInterval(interval);
  }, [isInRoom, isHost]);

  // 3. Reconcile any pre-mount ROOM_SNAPSHOT state & subscribe to incoming room updates
  useEffect(() => {
    if (!isInRoom) return;

    const initialJamState = useListenTogetherStore.getState();
    if (initialJamState.currentTrack) {
      reconcileRemoteJamTrack(
        initialJamState.currentTrack,
        initialJamState.isPlaying,
        initialJamState.hostName,
        false,
        (remoteId, appliedPlaying) => {
          lastTrackId.current = remoteId;
          if (typeof appliedPlaying === 'boolean') {
            lastPlayingRef.current = appliedPlaying;
          }
          lastRemoteMutationAtRef.current = Date.now();
        }
      );
      if (initialJamState.seqId > latestAppliedSeqRef.current) {
        latestAppliedSeqRef.current = initialJamState.seqId;
      }
    }

    const handleAction = (e: any) => {
      const data = e.detail;
      if (!data) return;

      const { action, payload, senderName } = data;
      const seqId = Number(payload?.seqId) || 0;
      if (seqId > 0 && seqId < latestAppliedSeqRef.current) {
        return;
      }
      if (seqId > latestAppliedSeqRef.current) {
        latestAppliedSeqRef.current = seqId;
      }

      try {
        applyIncomingJamAction(action, payload, senderName, {
          seek,
          getCurrentTimeSec: getCurrentAudioTime,
          lastTrackIdRef: lastTrackId,
          lastPlayingRef,
          lastRemoteMutationAtRef,
        });
      } catch (err) {
        console.warn('[ListenTogetherSync] Error handling remote action:', err);
      }
    };

    window.addEventListener('melo_jam_action', handleAction);
    return () => window.removeEventListener('melo_jam_action', handleAction);
  }, [isInRoom, seek]);
}

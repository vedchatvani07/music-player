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

export function engageRemoteSyncLock(durationMs = 2500) {
  isApplyingRemoteSyncUntil = Math.max(isApplyingRemoteSyncUntil, Date.now() + durationMs);
}

export function useListenTogetherSync() {
  const { isInRoom, isHost, allowGuestControl } = useListenTogetherStore();
  const currentTrack = usePlayerStore((s) => s.currentTrack);
  const { seek } = useAudioPlayer();

  const lastTrackId = useRef<string | null>(null);

  // Initialize lastTrackId when joining a room so initial track isn't spuriously re-broadcast
  useEffect(() => {
    if (!isInRoom) {
      lastTrackId.current = null;
      return;
    }
    const cur = usePlayerStore.getState().currentTrack;
    if (cur && !lastTrackId.current) {
      lastTrackId.current = getTrackId(cur);
    }
  }, [isInRoom]);

  // 1. Authorized peer (Host, or any Listener when allowGuestControl is ON) broadcasting local track changes
  useEffect(() => {
    if (!isInRoom) return;
    if (isApplyingRemoteSync()) return;

    const currentId = currentTrack ? getTrackId(currentTrack) : null;
    if (currentId && currentId !== lastTrackId.current) {
      lastTrackId.current = currentId;
      if (isHost || allowGuestControl) {
        const canonical = buildCanonicalJamTrack(currentTrack);
        const liveIsPlaying = usePlayerStore.getState().isPlaying;
        listenTogetherRelay.sendAction('TRACK_CHANGE', {
          track: canonical,
          isPlaying: liveIsPlaying,
          currentTime: 0,
          position: 0,
        });
      }
    }
  }, [isInRoom, isHost, allowGuestControl, currentTrack]);

  // 2. Periodic heartbeat sync from Host (stable interval, reads fresh store state)
  useEffect(() => {
    if (!isInRoom || !isHost) return;

    const interval = setInterval(() => {
      if (isApplyingRemoteSync()) return;
      const player = usePlayerStore.getState();
      if (!player.currentTrack) return;

      const canonical = buildCanonicalJamTrack(player.currentTrack);
      const liveTime = getCurrentAudioTime();

      listenTogetherRelay.sendAction('SYNC_STATE', {
        isPlaying: player.isPlaying,
        currentTime: liveTime,
        position: liveTime,
        trackId: canonical?.id,
        track: canonical,
        timestamp: Date.now(),
      });
    }, 4000);

    return () => clearInterval(interval);
  }, [isInRoom, isHost]);

  // 3. Listening to remote events received via trystero P2P
  useEffect(() => {
    if (!isInRoom) return;

    const applyRemoteTrack = (remoteTrack: any, targetIsPlaying?: boolean, senderName?: string, showToast = false) => {
      const remoteId = remoteTrack?.providerTrackId || remoteTrack?.id;
      if (!remoteId) return false;

      const player = usePlayerStore.getState();
      const localId = player.currentTrack ? getTrackId(player.currentTrack) : null;

      // Deduplicate: ignore if this canonical track is already active
      if (localId === remoteId) {
        return false;
      }

      // Engage extended sync lock (2500ms) and update lastTrackId BEFORE mutating store
      // so async stream resolution never triggers a false TRACK_CHANGE echo back
      engageRemoteSyncLock(2500);
      lastTrackId.current = remoteId;

      if (showToast) {
        toast.info(`🎵 ${senderName || 'DJ'} switched to "${remoteTrack.title}"`);
      }

      const rawAudio = remoteTrack.audioUrl || remoteTrack.streamUrl || '';
      const sanitizedAudio = rawAudio.includes('googlevideo.com') ? undefined : (rawAudio || undefined);
      const cover = remoteTrack.albumArt || remoteTrack.coverUrl || '';

      player.setCurrentTrack({
        id: remoteId,
        providerTrackId: remoteId,
        title: remoteTrack.title,
        artist: remoteTrack.artist,
        album: remoteTrack.album || '',
        albumId: remoteTrack.albumId || '',
        albumArt: cover,
        duration: Number(remoteTrack.duration) || 0,
        provider: remoteTrack.provider || 'youtube',
        explicit: false,
        isStreamable: true,
        audioUrl: sanitizedAudio,
        streamUrl: sanitizedAudio,
      } as any);

      // setCurrentTrack defaults isPlaying to true; preserve paused state if remote is paused
      if (targetIsPlaying === false) {
        player.setIsPlaying(false);
      }

      return true;
    };

    const handleAction = (e: any) => {
      const data = e.detail;
      if (!data) return;

      const { action, payload, senderName } = data;
      const player = usePlayerStore.getState();
      const liveTime = getCurrentAudioTime();

      try {
        if (action === 'TRACK_CHANGE' && payload?.track) {
          const switched = applyRemoteTrack(payload.track, payload.isPlaying, senderName, true);
          const targetPos = payload.position ?? payload.currentTime;
          if (switched && typeof targetPos === 'number' && targetPos > 1.5) {
            setTimeout(() => {
              engageRemoteSyncLock(1000);
              seek(targetPos);
            }, 600);
          }
        } else if (action === 'PLAY') {
          engageRemoteSyncLock(900);
          if (payload?.track) {
            applyRemoteTrack(payload.track, true, senderName, false);
          }
          if (!usePlayerStore.getState().isPlaying) {
            usePlayerStore.getState().setIsPlaying(true);
          }
          const targetPos = payload?.position ?? payload?.currentTime;
          if (typeof targetPos === 'number' && Math.abs(liveTime - targetPos) > 2.5) {
            seek(targetPos);
          }
        } else if (action === 'PAUSE') {
          engageRemoteSyncLock(900);
          if (usePlayerStore.getState().isPlaying) {
            usePlayerStore.getState().setIsPlaying(false);
          }
          const targetPos = payload?.position ?? payload?.currentTime;
          if (typeof targetPos === 'number' && Math.abs(liveTime - targetPos) > 2.5) {
            seek(targetPos);
          }
        } else if (action === 'SEEK') {
          engageRemoteSyncLock(900);
          const targetPos = payload?.position ?? payload?.currentTime;
          if (typeof targetPos === 'number') {
            seek(targetPos);
          }
        } else if (action === 'SYNC_STATE') {
          const { isHost: currentlyHost, allowGuestControl: equalControl } = useListenTogetherStore.getState();
          // Host ignores SYNC_STATE; only listeners apply SYNC_STATE
          if (currentlyHost) return;

          engageRemoteSyncLock(900);

          if (payload?.track) {
            applyRemoteTrack(payload.track, payload.isPlaying, senderName, false);
          }

          const updatedPlayer = usePlayerStore.getState();
          if (typeof payload?.isPlaying === 'boolean' && payload.isPlaying !== updatedPlayer.isPlaying) {
            // If equalControl is on and user just acted locally, relay already dropped stale SYNC_STATE via updatedAt
            if (!equalControl || payload.isPlaying !== updatedPlayer.isPlaying) {
              updatedPlayer.setIsPlaying(payload.isPlaying);
            }
          }

          const targetPos = payload?.position ?? payload?.currentTime;
          if (typeof targetPos === 'number' && Math.abs(getCurrentAudioTime() - targetPos) > 2.5) {
            seek(targetPos);
          }
        }
      } catch (err) {
        console.warn('[ListenTogetherSync] Error handling remote action:', err);
      }
    };

    window.addEventListener('melo_jam_action', handleAction);
    return () => window.removeEventListener('melo_jam_action', handleAction);
  }, [isInRoom, seek]);
}

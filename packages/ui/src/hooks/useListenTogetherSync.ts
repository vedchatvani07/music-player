import { useEffect, useRef } from 'react';
import { useListenTogetherStore } from '../store/useListenTogetherStore';
import { usePlayerStore } from '../store/usePlayerStore';
import { useAudioPlayer, useAudioStateStore } from './useAudioPlayer';
import { listenTogetherRelay } from '../lib/listenTogetherRelay';
import { toast } from 'sonner';

// Anti-Echo sync lock timestamp (module-level guard against ping-pong playback loops)
let isApplyingRemoteSyncUntil = 0;

export function useListenTogetherSync() {
  const { isInRoom, isHost, roomCode, allowGuestControl } = useListenTogetherStore();
  const { currentTrack, isPlaying, setCurrentTrack } = usePlayerStore();
  const { currentTime, duration } = useAudioStateStore();
  const { seek, togglePlay } = useAudioPlayer();

  const lastTrackId = useRef<string | null>(null);

  // 1. Host (or authorized guest) broadcasting track changes to the room
  useEffect(() => {
    if (!isInRoom) return;
    if (Date.now() < isApplyingRemoteSyncUntil) return;

    // Track Change Broadcast
    if (currentTrack?.providerTrackId && currentTrack.providerTrackId !== lastTrackId.current) {
      lastTrackId.current = currentTrack.providerTrackId;
      if (isHost || allowGuestControl) {
        // Strip host-specific IP-locked googlevideo.com URLs so guests resolve fresh playable streams
        const rawAudio = (currentTrack as any).streamUrl || currentTrack.audioUrl || '';
        const cleanAudioUrl = rawAudio.includes('googlevideo.com') ? undefined : (rawAudio || undefined);

        listenTogetherRelay.sendAction('TRACK_CHANGE', {
          track: {
            id: currentTrack.providerTrackId,
            providerTrackId: currentTrack.providerTrackId,
            title: currentTrack.title,
            artist: currentTrack.artist,
            albumArt: currentTrack.albumArt,
            duration: currentTrack.duration,
            provider: currentTrack.provider,
            audioUrl: cleanAudioUrl,
            streamUrl: cleanAudioUrl,
          },
          currentTime: 0,
        });
      }
    }
  }, [isInRoom, isHost, allowGuestControl, currentTrack]);

  // Periodic heartbeat sync from Host
  useEffect(() => {
    if (!isInRoom || !isHost) return;

    const interval = setInterval(() => {
      if (Date.now() < isApplyingRemoteSyncUntil || !currentTrack) return;
      listenTogetherRelay.sendAction('SYNC_STATE', {
        isPlaying,
        currentTime,
        trackId: currentTrack.providerTrackId,
        timestamp: Date.now(),
      });
    }, 4000);

    return () => clearInterval(interval);
  }, [isInRoom, isHost, isPlaying, currentTime, currentTrack]);

  // 2. Listening to remote events received via WebSocket / REST
  useEffect(() => {
    if (!isInRoom) return;

    const handleAction = (e: any) => {
      const data = e.detail;
      if (!data) return;

      const { action, payload, senderName } = data;
      // Engage anti-echo sync lock for 650ms BEFORE executing state mutations
      isApplyingRemoteSyncUntil = Date.now() + 650;

      try {
        if (action === 'TRACK_CHANGE' && payload?.track) {
          const remoteTrack = payload.track;
          const remoteId = remoteTrack.id || remoteTrack.providerTrackId;
          if (remoteId && remoteId !== currentTrack?.providerTrackId) {
            toast.info(`🎵 ${senderName || 'DJ'} queued "${remoteTrack.title}"`);
            // Strip host IP-locked stream URLs so guest's audio engine triggers fresh native resolution
            const rawAudio = remoteTrack.audioUrl || remoteTrack.streamUrl || '';
            const sanitizedAudio = rawAudio.includes('googlevideo.com') ? undefined : (rawAudio || undefined);

            setCurrentTrack({
              id: remoteId,
              providerTrackId: remoteId,
              title: remoteTrack.title,
              artist: remoteTrack.artist,
              albumArt: remoteTrack.albumArt || '',
              duration: Number(remoteTrack.duration) || 0,
              provider: remoteTrack.provider || 'youtube',
              explicit: false,
              isStreamable: true,
              audioUrl: sanitizedAudio,
              streamUrl: sanitizedAudio,
            } as any);
          }
        } else if (action === 'PLAY') {
          if (!isPlaying) {
            togglePlay();
          }
          if (payload?.currentTime !== undefined && Math.abs(currentTime - payload.currentTime) > 2.5) {
            seek(payload.currentTime);
          }
        } else if (action === 'PAUSE') {
          if (isPlaying) {
            togglePlay();
          }
          if (payload?.currentTime !== undefined && Math.abs(currentTime - payload.currentTime) > 2.5) {
            seek(payload.currentTime);
          }
        } else if (action === 'SEEK') {
          if (payload?.currentTime !== undefined) {
            seek(payload.currentTime);
          }
        } else if (action === 'SYNC_STATE' && !isHost) {
          // Sync play state
          if (payload.isPlaying !== undefined && payload.isPlaying !== isPlaying) {
            togglePlay();
          }
          // 2.5-Second Drift Tolerance: only seek if drift exceeds 2.5s to prevent micro-stutters
          if (payload.currentTime !== undefined && Math.abs(currentTime - payload.currentTime) > 2.5) {
            seek(payload.currentTime);
          }
        }
      } catch (err) {
        console.warn('[ListenTogetherSync] Error handling remote action:', err);
      }
    };

    window.addEventListener('melo_jam_action', handleAction);
    return () => window.removeEventListener('melo_jam_action', handleAction);
  }, [isInRoom, isHost, currentTrack, isPlaying, currentTime, setCurrentTrack, togglePlay, seek]);
}


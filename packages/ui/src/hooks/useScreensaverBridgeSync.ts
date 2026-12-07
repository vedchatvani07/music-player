import { useEffect, useMemo, useRef } from 'react';
import { usePlayerStore } from '../store/usePlayerStore';
import { getCurrentAudioTime, getAudioDuration } from './useAudioPlayer';
import { useLyrics } from './queries';
import { useLyricsStyleStore } from '../lyrics/useLyricsStyleStore';
import { parseTimelineFromLrc, getPlaybackSnapshot } from '../lyrics/wordTimeline';
import { getHighResArtworkUrl } from '../lib/artworkUtils';

function isDesktopTauri(): boolean {
  return typeof window !== 'undefined' && Boolean((window as any).__TAURI_INTERNALS__ || (window as any).__TAURI__);
}

export function useScreensaverBridgeSync() {
  const currentTrack = usePlayerStore((s) => s.currentTrack);
  const isPlaying = usePlayerStore((s) => s.isPlaying);
  const timingOffsets = useLyricsStyleStore((s) => s.timingOffsets);

  const { data: lyricsData } = useLyrics(
    currentTrack?.title,
    currentTrack?.artist,
    currentTrack?.duration
  );

  const timeline = useMemo(() => {
    if (!lyricsData) return null;
    return parseTimelineFromLrc(lyricsData);
  }, [lyricsData]);

  const invokeRef = useRef<((cmd: string, args: any) => Promise<unknown>) | null>(null);
  const latestPayloadRef = useRef<{
    trackId: string;
    title: string;
    artist: string;
    albumArt: string;
    isPlaying: boolean;
    durationFallback: number;
    timingOffset: number;
  }>({
    trackId: '',
    title: '',
    artist: '',
    albumArt: '',
    isPlaying: false,
    durationFallback: 0,
    timingOffset: 0,
  });

  const trackId = currentTrack?.id || '';
  const timingOffset = (trackId && timingOffsets[trackId]) || 0;

  latestPayloadRef.current = {
    trackId,
    title: currentTrack?.title || '',
    artist: currentTrack?.artist || '',
    albumArt: getHighResArtworkUrl(currentTrack?.albumArt || (currentTrack as any)?.thumbnail || '') || '',
    isPlaying,
    durationFallback: currentTrack?.duration || 0,
    timingOffset,
  };

  useEffect(() => {
    if (!isDesktopTauri()) return;
    let cancelled = false;

    const pushState = async () => {
      try {
        if (!invokeRef.current) {
          const core = await import('@tauri-apps/api/core');
          invokeRef.current = core.invoke;
        }
        if (cancelled || !invokeRef.current) return;

        const meta = latestPayloadRef.current;
        const curTime = getCurrentAudioTime() || 0;
        const dur = getAudioDuration() || meta.durationFallback || 0;

        let currentLyric = '';
        let nextLyric = '';
        if (timeline && timeline.mode !== 'unsynced' && timeline.lines.length > 0) {
          const snap = getPlaybackSnapshot(timeline, curTime, meta.timingOffset);
          if (snap.activeLineIndex >= 0 && snap.activeLineIndex < timeline.lines.length) {
            currentLyric = timeline.lines[snap.activeLineIndex]?.text || '';
            nextLyric = timeline.lines[snap.activeLineIndex + 1]?.text || '';
          } else if (snap.activeLineIndex === -1 && timeline.lines.length > 0) {
            nextLyric = timeline.lines[0]?.text || '';
          }
        }

        await invokeRef.current('update_screensaver_state', {
          state: {
            title: meta.title,
            artist: meta.artist,
            albumArt: meta.albumArt,
            isPlaying: meta.isPlaying,
            currentTime: Number.isFinite(curTime) ? curTime : 0,
            duration: Number.isFinite(dur) ? dur : 0,
            updatedAt: Date.now(),
            currentLyric,
            nextLyric,
          },
        });
      } catch {
        // Ignore bridge errors when running on non-Tauri preview targets
      }
    };

    pushState();
    if (!isPlaying) {
      return () => {
        cancelled = true;
      };
    }

    const timer = setInterval(pushState, 1000);
    return () => {
      cancelled = true;
      clearInterval(timer);
    };
  }, [trackId, currentTrack?.title, currentTrack?.artist, currentTrack?.albumArt, isPlaying, timeline, timingOffset]);
}

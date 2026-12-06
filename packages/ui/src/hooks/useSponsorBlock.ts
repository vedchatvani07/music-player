import { useEffect, useRef } from 'react';
import { toast } from 'sonner';
import { usePlayerStore } from '../store/usePlayerStore';
import { useUIStore } from '../store/useUIStore';
import { useListenTogetherStore } from '../store/useListenTogetherStore';
import { extractYouTubeVideoId, fetchSponsorBlockSegments, SponsorSegment } from '../lib/sponsorBlock';
import { getCurrentAudioTime, useAudioPlayer } from './useAudioPlayer';

export function useSponsorBlock() {
  const currentTrack = usePlayerStore((s) => s.currentTrack);
  const isPlaying = usePlayerStore((s) => s.isPlaying);
  const sponsorBlockEnabled = useUIStore((s) => s.sponsorBlockEnabled);
  const { seek } = useAudioPlayer();

  const segmentsRef = useRef<SponsorSegment[]>([]);
  const skippedIdsRef = useRef<Set<string>>(new Set());
  const activeVideoIdRef = useRef<string | null>(null);

  const videoId = extractYouTubeVideoId(currentTrack);

  useEffect(() => {
    segmentsRef.current = [];
    skippedIdsRef.current.clear();
    activeVideoIdRef.current = videoId;

    if (!sponsorBlockEnabled || !videoId) return;

    let cancelled = false;
    fetchSponsorBlockSegments(videoId).then((segs) => {
      if (!cancelled && activeVideoIdRef.current === videoId) {
        segmentsRef.current = segs;
      }
    });

    return () => {
      cancelled = true;
    };
  }, [videoId, sponsorBlockEnabled]);

  useEffect(() => {
    if (!sponsorBlockEnabled || !isPlaying || !videoId) return;

    const interval = setInterval(() => {
      const segs = segmentsRef.current;
      if (!segs.length) return;

      // Never auto-seek when following a P2P Jam host
      const jam = useListenTogetherStore.getState();
      if (jam.isInRoom && !jam.isHost) return;

      const cur = getCurrentAudioTime();
      if (!Number.isFinite(cur) || cur <= 0) return;

      for (const seg of segs) {
        if (skippedIdsRef.current.has(seg.uuid)) continue;
        if (cur >= seg.start && cur < seg.end - 0.65) {
          skippedIdsRef.current.add(seg.uuid);
          seek(seg.end);
          toast.info('Skipped non-music segment', { duration: 2200 });
          break;
        }
      }
    }, 350);

    return () => clearInterval(interval);
  }, [sponsorBlockEnabled, isPlaying, videoId, seek]);
}

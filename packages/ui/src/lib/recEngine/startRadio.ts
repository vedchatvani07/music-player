import { getTrackId, Track, usePlayerStore } from '../../store/usePlayerStore';
import { useListenTogetherStore } from '../../store/useListenTogetherStore';
import { fetchSeedCoherentRadioBatch } from '../../hooks/useAutoplay';
import { filterRadioBatchForQueue } from '../radioDedup';
import { toast } from 'sonner';

/**
 * Launches a dedicated, seed-coherent Radio Mix starting from [seedTrack].
 * Automatically disabled when listening inside an active Wavelength room so room
 * synchronization remains authoritative.
 */
export async function startTrackRadio(seedTrack: Track): Promise<void> {
  if (!seedTrack) return;
  const jam = useListenTogetherStore.getState();
  if (jam.isInRoom) {
    toast.info('Radio mixes are disabled during a Wavelength session');
    return;
  }

  const seedId = getTrackId(seedTrack);
  const store = usePlayerStore.getState();

  // Start playing seed immediately with clear Radio source metadata
  store.setQueue([seedTrack], 0, {
    type: 'radio',
    name: `${seedTrack.title} Radio`,
    id: seedId,
  });

  if (!store.isAutoplayEnabled) {
    usePlayerStore.setState((s) => ({
      isAutoplayEnabled: true,
      autoplaySessionId: s.autoplaySessionId + 1,
    }));
  } else {
    usePlayerStore.setState((s) => ({
      autoplaySessionId: s.autoplaySessionId + 1,
    }));
  }

  toast.success(`Starting Radio · ${seedTrack.title}`);

  try {
    const excludeIds = new Set<string>(seedId ? [seedId] : []);
    const batch = await fetchSeedCoherentRadioBatch(seedTrack, {
      excludeIds,
      limit: 18,
    });
    if (batch.length > 0 && usePlayerStore.getState().queueSource?.type === 'radio') {
      const state = usePlayerStore.getState();
      const currentQueueIds = new Set(
        state.queue.map((t) => getTrackId(t)).filter(Boolean)
      );
      const unique = batch.filter((t) => {
        const id = getTrackId(t);
        return Boolean(id) && !currentQueueIds.has(id);
      });
      const guarded = filterRadioBatchForQueue({
        candidates: unique,
        seedTrack,
        currentTrack: state.currentTrack,
        queuedTracks: state.queue,
        limit: 18,
      });
      if (guarded.length > 0) {
        state.appendAutoplayTracks(guarded);
      }
    }
  } catch (err) {
    console.warn('[Radio] Failed to populate initial radio mix:', err);
  }
}

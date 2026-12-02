import { useEffect, useRef } from 'react';
import { getAudioAnalyser } from './useAudioPlayer';
import { useAuroStore, syncTauriOverlay } from '../store/useAuroStore';
import { usePlayerStore } from '../store/usePlayerStore';
import { isSpiderManTrack } from '../lyrics/styles/spiderManEasterEgg';
import { extractAlbumColors } from '../lib/colorExtractor';

export { extractAlbumColors };

export const SPIDERMAN_AURO_COLORS: [string, string] = ['#E11D48', '#2563EB'];

export function resolveActiveAuroColors(
  auroState: { colorMode: string; albumColor1: string; albumColor2: string; customColor1: string; customColor2: string },
  track?: { title?: string; artist?: string; album?: string } | null
): [string, string] {
  if (track && isSpiderManTrack(track.title, track.artist, track.album)) {
    return SPIDERMAN_AURO_COLORS;
  }
  return auroState.colorMode === 'album'
    ? [auroState.albumColor1, auroState.albumColor2]
    : [auroState.customColor1, auroState.customColor2];
}

export interface AuroTelemetry {
  bass: number;
  mid: number;
  high: number;
  energy: number;
  beat: number;
  highBeat: number;
  isPlaying: boolean;
}

// Module-level mutable state — ZERO React re-renders per animation frame
let latestTelemetry: AuroTelemetry = {
  bass: 0,
  mid: 0,
  high: 0,
  energy: 0,
  beat: 0,
  highBeat: 0,
  isPlaying: false,
};

export function getLatestAuroTelemetry(): AuroTelemetry {
  return latestTelemetry;
}

// Reusable buffers
const FFT_SIZE = 256;
const freqData = new Uint8Array(FFT_SIZE / 2);
let smoothedBass = 0;
let smoothedMid = 0;
let smoothedHigh = 0;
let smoothedEnergy = 0;
let beatPulse = 0;
let highBeatPulse = 0;
let lastEmitTime = 0;
let lastIpcPushTime = 0;

/**
 * Hook that taps the master audio node in parallel (zero-lag, no duplicate media sources)
 * and samples telemetry cleanly while AURØ is enabled.
 */
export function useAuroAudioTap() {
  const enabled = useAuroStore((s) => s.enabled);
  const scope = useAuroStore((s) => s.scope);
  const currentTrack = usePlayerStore((s) => s.currentTrack);
  const isPlaying = usePlayerStore((s) => s.isPlaying);

  const prevCoverRef = useRef<string | null>(null);

  // Extract album colors once per track change
  useEffect(() => {
    const coverUrl = currentTrack?.albumArt || (currentTrack as any)?.coverUrl || (currentTrack as any)?.thumbnail || '';
    if (coverUrl && coverUrl !== prevCoverRef.current) {
      prevCoverRef.current = coverUrl;
      extractAlbumColors(coverUrl).then(([c1, c2]) => {
        useAuroStore.getState().setAlbumColors(c1, c2);
      });
    }
  }, [currentTrack]);

  // Auto-start & re-sync AURØ overlay on mount, play transition, or track change while enabled
  useEffect(() => {
    if (!enabled) return;

    latestTelemetry = {
      ...latestTelemetry,
      isPlaying: !!isPlaying,
    };

    if (scope === 'screen') {
      syncTauriOverlay(true, 'screen');
    }
    pushAuroFrameToOverlay();

    // Retry once after 450ms in case the Tauri overlay WebView is still warming up on cold launch
    const retryTimer = setTimeout(() => {
      if (useAuroStore.getState().enabled) {
        if (useAuroStore.getState().scope === 'screen') {
          syncTauriOverlay(true, 'screen');
        }
        pushAuroFrameToOverlay();
      }
    }, 450);

    return () => clearTimeout(retryTimer);
  }, [enabled, scope, isPlaying, currentTrack?.id, currentTrack?.providerTrackId]);

  // Audio sampling and Tauri IPC forwarding loop
  useEffect(() => {
    if (!enabled) {
      latestTelemetry = { bass: 0, mid: 0, high: 0, energy: 0, beat: 0, highBeat: 0, isPlaying: false };
      return;
    }

    let rafId: number;
    const isDesktop = typeof window !== 'undefined' && !!(window as any).__TAURI_INTERNALS__;

    const sampleLoop = (now: number) => {
      rafId = requestAnimationFrame(sampleLoop);

      // ~60Hz telemetry sampling for crisp beat transients without sluggish averaging
      if (now - lastEmitTime < 16) return;
      lastEmitTime = now;

      const analyser = getAudioAnalyser();
      let bass = 0;
      let mid = 0;
      let high = 0;
      let energy = 0;
      let beat = 0;
      let highBeat = 0;

      if (analyser && isPlaying) {
        analyser.getByteFrequencyData(freqData);

        // Bass / Kick: bins 1..6 (~170Hz..1000Hz punch)
        let bassSum = 0;
        for (let i = 1; i <= 6; i++) {
          bassSum += freqData[i];
        }
        const rawBass = bassSum / (6 * 255);

        // Mid / Vocals: bins 7..28
        let midSum = 0;
        for (let i = 7; i <= 28; i++) {
          midSum += freqData[i];
        }
        const rawMid = midSum / (22 * 255);

        // Highs / Snares / Hats / Shimmer: bins 29..84
        let highSum = 0;
        for (let i = 29; i <= 84; i++) {
          highSum += freqData[i];
        }
        const rawHigh = highSum / (56 * 255);

        // Energy: overall mean across active music spectrum
        let totalSum = 0;
        for (let i = 1; i < 72; i++) {
          totalSum += freqData[i];
        }
        const rawEnergy = totalSum / (71 * 255);

        // True silence gate so silent gaps/intros cleanly drop to 0
        const isSilentFrame = rawEnergy < 0.008 && rawBass < 0.012 && rawHigh < 0.008;
        if (isSilentFrame) {
          smoothedBass *= 0.65;
          smoothedMid *= 0.65;
          smoothedHigh *= 0.65;
          smoothedEnergy *= 0.65;
          beatPulse *= 0.65;
          highBeatPulse *= 0.65;
        } else {
          // Fast-attack / smooth-decay envelope (never crushes kick or snare transients)
          const prevBassFloor = smoothedBass;
          const prevHighFloor = smoothedHigh;
          smoothedBass += (rawBass - smoothedBass) * (rawBass > smoothedBass ? 0.62 : 0.16);
          smoothedMid += (rawMid - smoothedMid) * (rawMid > smoothedMid ? 0.52 : 0.15);
          smoothedHigh += (rawHigh - smoothedHigh) * (rawHigh > smoothedHigh ? 0.64 : 0.18);
          smoothedEnergy += (rawEnergy - smoothedEnergy) * (rawEnergy > smoothedEnergy ? 0.48 : 0.14);

          const bassDiff = rawBass - prevBassFloor;
          if (bassDiff > 0.065 && rawBass > 0.14) {
            beatPulse = Math.min(1.0, Math.max(beatPulse, bassDiff * 2.7 + rawBass * 0.35));
          } else {
            beatPulse *= 0.84;
          }

          const highDiff = rawHigh - prevHighFloor;
          if (highDiff > 0.038 && rawHigh > 0.075) {
            highBeatPulse = Math.min(1.0, Math.max(highBeatPulse, highDiff * 3.4 + rawHigh * 0.4));
          } else {
            highBeatPulse *= 0.82;
          }
        }

        bass = smoothedBass < 0.005 ? 0 : smoothedBass;
        mid = smoothedMid < 0.005 ? 0 : smoothedMid;
        high = smoothedHigh < 0.004 ? 0 : smoothedHigh;
        energy = smoothedEnergy < 0.005 ? 0 : smoothedEnergy;
        beat = beatPulse < 0.008 ? 0 : beatPulse;
        highBeat = highBeatPulse < 0.008 ? 0 : highBeatPulse;
      } else {
        beatPulse *= 0.72;
        highBeatPulse *= 0.72;
        smoothedBass *= 0.72;
        smoothedMid *= 0.72;
        smoothedHigh *= 0.72;
        smoothedEnergy *= 0.72;
      }

      latestTelemetry = {
        bass,
        mid,
        high,
        energy,
        beat,
        highBeat,
        isPlaying: !!isPlaying,
      };

      // Forward frames to Whole Screen desktop overlay at ~45Hz while playing or settling to zero
      if (isDesktop && scope === 'screen' && now - lastIpcPushTime >= 22) {
        lastIpcPushTime = now;
        pushAuroFrameToOverlay();
      }
    };

    let unlistenReady: (() => void) | undefined;
    if (isDesktop) {
      import('@tauri-apps/api/event')
        .then(({ listen }) => {
          listen('auro-overlay-ready', () => {
            pushAuroFrameToOverlay();
          }).then((fn) => {
            unlistenReady = fn;
          });
        })
        .catch(() => {});
    }

    rafId = requestAnimationFrame(sampleLoop);
    return () => {
      cancelAnimationFrame(rafId);
      if (unlistenReady) unlistenReady();
    };
  }, [enabled, scope, isPlaying]);
}

/**
 * Pushes the current telemetry and store state immediately to the overlay window
 */
export function pushAuroFrameToOverlay() {
  if (typeof window === 'undefined') return;
  const isDesktop = !!(window as any).__TAURI_INTERNALS__;
  if (!isDesktop) return;

  const store = useAuroStore.getState();
  const currentTrack = usePlayerStore.getState().currentTrack;
  const [activeColor1, activeColor2] = resolveActiveAuroColors(store, currentTrack);

  import('@tauri-apps/api/core')
    .then(({ invoke }) => {
      invoke('emit_auro_frame', {
        payload: {
          bass: latestTelemetry.bass,
          mid: latestTelemetry.mid,
          high: latestTelemetry.high,
          energy: latestTelemetry.energy,
          beat: latestTelemetry.beat,
          high_beat: latestTelemetry.highBeat,
          is_playing: latestTelemetry.isPlaying,
          color1: activeColor1,
          color2: activeColor2,
          style: store.style,
          thickness: store.thickness,
          brightness: store.brightness,
          reactivity: Math.max(0, Math.min(1, store.reactivity / 100)),
        },
      }).catch(() => {});
    })
    .catch(() => {});
}

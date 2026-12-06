import { useEffect, useRef } from 'react';
import { getAudioAnalyser } from './useAudioPlayer';
import { useAuroStore, syncTauriOverlay } from '../store/useAuroStore';
import { usePlayerStore } from '../store/usePlayerStore';
import { isSpiderManTrack } from '../lyrics/styles/spiderManEasterEgg';
import { extractAlbumColors } from '../lib/colorExtractor';
import { resolveDistinctAuroColors } from '../lib/auroColorUtils';

export { extractAlbumColors };

export const SPIDERMAN_AURO_COLORS: [string, string] = ['#E11D48', '#2563EB'];

export function resolveActiveAuroColors(
  auroState: { colorMode: string; albumColor1: string; albumColor2: string; customColor1: string; customColor2: string },
  track?: { title?: string; artist?: string; album?: string } | null
): [string, string] {
  if (track && isSpiderManTrack(track.title, track.artist, track.album)) {
    return SPIDERMAN_AURO_COLORS;
  }
  if (auroState.colorMode === 'album') {
    return resolveDistinctAuroColors(auroState.albumColor1, auroState.albumColor2, false);
  }
  return resolveDistinctAuroColors(auroState.customColor1, auroState.customColor2, true);
}

export interface AuroTelemetry {
  bass: number;
  mid: number;
  vocalFlux: number;
  high: number;
  energy: number;
  beat: number;
  highBeat: number;
  tempoFactor: number;
  isPlaying: boolean;
}

// Module-level mutable state — ZERO React re-renders per animation frame
let latestTelemetry: AuroTelemetry = {
  bass: 0,
  mid: 0,
  vocalFlux: 0,
  high: 0,
  energy: 0,
  beat: 0,
  highBeat: 0,
  tempoFactor: 0.85,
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
let prevRawMid = 0;
let smoothedVocalFlux = 0;
let avgMidFlux = 0;
let smoothedHigh = 0;
let smoothedEnergy = 0;
let beatPulse = 0;
let highBeatPulse = 0;
let smoothedTempoFactor = 0.85;
const recentTransientTimes: number[] = [];
let lastDrumTransientMs = 0;
let lastVocalTransientMs = 0;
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
      recentTransientTimes.length = 0;
      smoothedTempoFactor = 0.85;
      prevRawMid = 0;
      smoothedVocalFlux = 0;
      avgMidFlux = 0;
      latestTelemetry = { bass: 0, mid: 0, vocalFlux: 0, high: 0, energy: 0, beat: 0, highBeat: 0, tempoFactor: 0.85, isPlaying: false };
      return;
    }

    let rafId: number;
    const isDesktop = typeof window !== 'undefined' && !!(window as any).__TAURI_INTERNALS__;

    const sampleLoop = (now: number) => {
      rafId = requestAnimationFrame(sampleLoop);

      // ~60Hz telemetry sampling for crisp vocal/drum transients
      if (now - lastEmitTime < 16) return;
      lastEmitTime = now;

      const analyser = getAudioAnalyser();
      let bass = 0;
      let mid = 0;
      let vocalFlux = 0;
      let high = 0;
      let energy = 0;
      let beat = 0;
      let highBeat = 0;

      // Prune transients older than rolling 2.5s cadence window
      const windowCutoff = now - 2500;
      while (recentTransientTimes.length > 0 && recentTransientTimes[0] < windowCutoff) {
        recentTransientTimes.shift();
      }

      if (analyser && isPlaying) {
        analyser.getByteFrequencyData(freqData);

        // Bass / Kick: bins 1..4 (~170Hz..750Hz punch)
        let bassSum = 0;
        for (let i = 1; i <= 4; i++) {
          bassSum += freqData[i];
        }
        const rawBass = bassSum / (4 * 255);

        // Midrange Vocal / Melody Cadence: bins 2..17 (~300Hz..3kHz)
        let midSum = 0;
        for (let i = 2; i <= 17; i++) {
          midSum += freqData[i];
        }
        const rawMid = midSum / (16 * 255);

        // Positive frame-to-frame spectral flux in the vocal band
        const rawMidFlux = Math.max(0, rawMid - prevRawMid);
        prevRawMid = rawMid;
        avgMidFlux += (rawMidFlux - avgMidFlux) * 0.08;

        // Highs / Snares / Hats: bins 18..76 (~3kHz..13kHz)
        let highSum = 0;
        for (let i = 18; i <= 76; i++) {
          highSum += freqData[i];
        }
        const rawHigh = highSum / (59 * 255);

        // Overall RMS-like active spectral energy
        let totalSum = 0;
        for (let i = 1; i < 76; i++) {
          totalSum += freqData[i];
        }
        const rawEnergy = totalSum / (75 * 255);

        // True silence gate so silent gaps/intros drop cleanly to 0
        const isSilentFrame = rawEnergy < 0.008 && rawBass < 0.012 && rawMid < 0.01 && rawHigh < 0.008;
        if (isSilentFrame) {
          smoothedBass *= 0.6;
          smoothedMid *= 0.6;
          smoothedVocalFlux *= 0.6;
          smoothedHigh *= 0.6;
          smoothedEnergy *= 0.6;
          beatPulse *= 0.6;
          highBeatPulse *= 0.6;
          smoothedTempoFactor += (0.85 - smoothedTempoFactor) * 0.045;
        } else {
          // Fast-attack / smooth-decay envelopes
          const prevBassFloor = smoothedBass;
          const prevHighFloor = smoothedHigh;
          smoothedBass += (rawBass - smoothedBass) * (rawBass > smoothedBass ? 0.64 : 0.16);
          smoothedMid += (rawMid - smoothedMid) * (rawMid > smoothedMid ? 0.56 : 0.15);
          smoothedHigh += (rawHigh - smoothedHigh) * (rawHigh > smoothedHigh ? 0.64 : 0.18);
          smoothedEnergy += (rawEnergy - smoothedEnergy) * (rawEnergy > smoothedEnergy ? 0.48 : 0.14);

          const scaledFlux = Math.min(1.0, rawMidFlux * 6.5);
          smoothedVocalFlux += (scaledFlux - smoothedVocalFlux) * (scaledFlux > smoothedVocalFlux ? 0.7 : 0.22);

          let hitDrumTransient = false;
          const bassDiff = rawBass - prevBassFloor;
          if (bassDiff > 0.055 && rawBass > 0.13) {
            beatPulse = Math.min(1.0, Math.max(beatPulse, bassDiff * 2.9 + rawBass * 0.35));
            hitDrumTransient = true;
          } else {
            beatPulse *= 0.84;
          }

          const highDiff = rawHigh - prevHighFloor;
          if (highDiff > 0.035 && rawHigh > 0.07) {
            highBeatPulse = Math.min(1.0, Math.max(highBeatPulse, highDiff * 3.4 + rawHigh * 0.4));
            hitDrumTransient = true;
          } else {
            highBeatPulse *= 0.82;
          }

          if (hitDrumTransient && now - lastDrumTransientMs >= 115) {
            lastDrumTransientMs = now;
            recentTransientTimes.push(now);
          }

          // Rapid-fire vocal/cadence detection (55ms debounce captures fast rap/melody syllables)
          const vocalThreshold = Math.max(0.015, avgMidFlux * 1.95);
          if (rawMidFlux > vocalThreshold && rawMid > 0.06 && now - lastVocalTransientMs >= 55) {
            lastVocalTransientMs = now;
            recentTransientTimes.push(now);
          }

          // Two-layer tempoFactor: sustained RMS floor (0.85..1.8) + rolling 2.5s cadence boost (up to 4.2)
          const basePace = 0.85 + Math.min(0.95, smoothedEnergy * 2.2);
          const transientsPerSec = recentTransientTimes.length / 2.5;
          const cadenceBurst = Math.min(2.4, transientsPerSec * 0.26);
          const targetTempo = Math.max(0.85, Math.min(4.2, basePace + cadenceBurst));

          // Asymmetric Physics Inertia: fast acceleration (0.22), smooth gradual coasting release (0.045)
          const inertiaLerp = targetTempo > smoothedTempoFactor ? 0.22 : 0.045;
          smoothedTempoFactor += (targetTempo - smoothedTempoFactor) * inertiaLerp;
        }

        bass = smoothedBass < 0.005 ? 0 : smoothedBass;
        mid = smoothedMid < 0.005 ? 0 : smoothedMid;
        vocalFlux = smoothedVocalFlux < 0.006 ? 0 : smoothedVocalFlux;
        high = smoothedHigh < 0.004 ? 0 : smoothedHigh;
        energy = smoothedEnergy < 0.005 ? 0 : smoothedEnergy;
        beat = beatPulse < 0.008 ? 0 : beatPulse;
        highBeat = highBeatPulse < 0.008 ? 0 : highBeatPulse;
      } else {
        prevRawMid = 0;
        avgMidFlux = 0;
        beatPulse *= 0.68;
        highBeatPulse *= 0.68;
        smoothedBass *= 0.68;
        smoothedMid *= 0.68;
        smoothedVocalFlux *= 0.68;
        smoothedHigh *= 0.68;
        smoothedEnergy *= 0.68;
        smoothedTempoFactor += (0.85 - smoothedTempoFactor) * 0.045;
      }

      latestTelemetry = {
        bass,
        mid,
        vocalFlux,
        high,
        energy,
        beat,
        highBeat,
        tempoFactor: Number(smoothedTempoFactor.toFixed(3)),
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
          vocal_flux: latestTelemetry.vocalFlux,
          high: latestTelemetry.high,
          energy: latestTelemetry.energy,
          beat: latestTelemetry.beat,
          high_beat: latestTelemetry.highBeat,
          tempo_factor: latestTelemetry.tempoFactor,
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

import { useEffect, useRef } from 'react';
import { getAudioAnalyser } from './useAudioPlayer';
import { useAuroStore, syncTauriOverlay } from '../store/useAuroStore';
import { usePlayerStore } from '../store/usePlayerStore';
import { isSpiderManTrack } from '../lyrics/styles/spiderManEasterEgg';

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
  energy: number;
  beat: number;
  isPlaying: boolean;
}

// Module-level mutable state — ZERO React re-renders per animation frame
let latestTelemetry: AuroTelemetry = {
  bass: 0,
  mid: 0,
  energy: 0,
  beat: 0,
  isPlaying: false,
};

export function getLatestAuroTelemetry(): AuroTelemetry {
  return latestTelemetry;
}

// Reusable buffers
const FFT_SIZE = 256;
const freqData = new Uint8Array(FFT_SIZE / 2);
let smoothedBass = 0;
let beatPulse = 0;
let lastEmitTime = 0;

/**
 * Extracts 2 richest vibrant complementary colors from album cover art
 * using an offscreen 32x32 canvas, skipping muddy/monochrome tones.
 */
export async function extractAlbumColors(imageUrl?: string): Promise<[string, string]> {
  const fallback: [string, string] = ['#ff4d94', '#4d88ff'];
  if (!imageUrl) return fallback;

  return new Promise((resolve) => {
    const img = new Image();
    img.crossOrigin = 'anonymous';

    const timer = setTimeout(() => {
      resolve(fallback);
    }, 2000);

    img.onload = () => {
      clearTimeout(timer);
      try {
        const canvas = document.createElement('canvas');
        canvas.width = 32;
        canvas.height = 32;
        const ctx = canvas.getContext('2d', { willReadFrequently: true });
        if (!ctx) return resolve(fallback);

        ctx.drawImage(img, 0, 0, 32, 32);
        const imgData = ctx.getImageData(0, 0, 32, 32).data;

        // Group pixels into 12 hue bins (30 deg each) with high saturation
        interface ColorBin {
          count: number;
          totalR: number;
          totalG: number;
          totalB: number;
          maxSat: number;
        }

        const bins: ColorBin[] = Array.from({ length: 12 }, () => ({
          count: 0,
          totalR: 0,
          totalG: 0,
          totalB: 0,
          maxSat: 0,
        }));

        for (let i = 0; i < imgData.length; i += 4) {
          const r = imgData[i];
          const g = imgData[i + 1];
          const b = imgData[i + 2];
          const a = imgData[i + 3];
          if (a < 128) continue;

          // RGB to HSL
          const rN = r / 255;
          const gN = g / 255;
          const bN = b / 255;
          const max = Math.max(rN, gN, bN);
          const min = Math.min(rN, gN, bN);
          const l = (max + min) / 2;

          if (max === min) continue; // Pure grey

          const d = max - min;
          const s = l > 0.5 ? d / (2 - max - min) : d / (max + min);

          // Discard muddy/gray tones (low saturation or extreme darkness/brightness)
          if (s < 0.28 || l < 0.16 || l > 0.88) continue;

          let h = 0;
          if (max === rN) {
            h = ((gN - bN) / d + (gN < bN ? 6 : 0)) / 6;
          } else if (max === gN) {
            h = ((bN - rN) / d + 2) / 6;
          } else {
            h = ((rN - gN) / d + 4) / 6;
          }

          const binIdx = Math.min(11, Math.floor(h * 12));
          const bin = bins[binIdx];
          bin.count++;
          bin.totalR += r;
          bin.totalG += g;
          bin.totalB += b;
          if (s > bin.maxSat) bin.maxSat = s;
        }

        // Sort bins by score (count weighted by saturation)
        const scoredBins = bins
          .map((b, idx) => ({ ...b, idx, score: b.count * (1 + b.maxSat * 2) }))
          .filter((b) => b.count > 4)
          .sort((a, b) => b.score - a.score);

        if (scoredBins.length === 0) return resolve(fallback);

        const toHex = (r: number, g: number, b: number) => {
          const clampByte = (v: number) => Math.max(0, Math.min(255, Math.round(v)));
          return `#${clampByte(r).toString(16).padStart(2, '0')}${clampByte(g).toString(16).padStart(2, '0')}${clampByte(b).toString(16).padStart(2, '0')}`;
        };

        const primary = scoredBins[0];
        const color1 = toHex(primary.totalR / primary.count, primary.totalG / primary.count, primary.totalB / primary.count);

        // Find a second distinct color at least 2 bins (60 degrees) away
        let secondary = scoredBins.find((b) => {
          const diff = Math.abs(b.idx - primary.idx);
          const circularDiff = Math.min(diff, 12 - diff);
          return circularDiff >= 2;
        });

        if (!secondary && scoredBins.length > 1) {
          secondary = scoredBins[1];
        }

        const color2 = secondary
          ? toHex(secondary.totalR / secondary.count, secondary.totalG / secondary.count, secondary.totalB / secondary.count)
          : color1;

        resolve([color1, color2]);
      } catch {
        resolve(fallback);
      }
    };

    img.onerror = () => {
      clearTimeout(timer);
      resolve(fallback);
    };

    img.src = imageUrl;
  });
}

/**
 * Hook that taps the master audio node in parallel (zero-lag, no duplicate media sources)
 * and samples telemetry at ~30Hz only while AURØ is enabled.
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
      latestTelemetry = { bass: 0, mid: 0, energy: 0, beat: 0, isPlaying: false };
      return;
    }

    let rafId: number;
    const isDesktop = typeof window !== 'undefined' && !!(window as any).__TAURI_INTERNALS__;

    const sampleLoop = (now: number) => {
      rafId = requestAnimationFrame(sampleLoop);

      // Target ~30Hz sampling to keep CPU/IPC overhead near zero
      if (now - lastEmitTime < 32) return;
      lastEmitTime = now;

      const analyser = getAudioAnalyser();
      let bass = 0;
      let mid = 0;
      let energy = 0;
      let beat = 0;

      if (analyser && isPlaying) {
        analyser.getByteFrequencyData(freqData);

        // Bass: bins 1..7 (~20..160Hz)
        let bassSum = 0;
        for (let i = 1; i <= 7; i++) {
          bassSum += freqData[i];
        }
        bass = bassSum / (7 * 255);

        // Mid: bins 8..32 (~180..2000Hz)
        let midSum = 0;
        for (let i = 8; i <= 32; i++) {
          midSum += freqData[i];
        }
        mid = midSum / (25 * 255);

        // Energy: overall mean
        let totalSum = 0;
        for (let i = 1; i < 64; i++) {
          totalSum += freqData[i];
        }
        energy = totalSum / (63 * 255);

        // Beat onset detection
        const bassDiff = bass - smoothedBass;
        if (bassDiff > 0.12 && bass > 0.25) {
          beatPulse = Math.min(1.0, beatPulse + bassDiff * 1.8);
        } else {
          beatPulse *= 0.85; // fast decay
        }
        beat = beatPulse;
        smoothedBass = smoothedBass * 0.8 + bass * 0.2;
      } else {
        beatPulse *= 0.8;
        smoothedBass *= 0.8;
      }

      latestTelemetry = {
        bass,
        mid,
        energy,
        beat,
        isPlaying: !!isPlaying,
      };

      // If Whole Screen desktop overlay is active, forward frame to Rust Tauri
      if (isDesktop && scope === 'screen') {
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
          energy: latestTelemetry.energy,
          beat: latestTelemetry.beat,
          is_playing: latestTelemetry.isPlaying,
          color1: activeColor1,
          color2: activeColor2,
          style: store.style,
          thickness: store.thickness,
          brightness: store.brightness,
        },
      }).catch(() => {});
    })
    .catch(() => {});
}

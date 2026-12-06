import React, { useEffect, useState } from 'react';
import { AuroEdgeCanvas, AuroFrameData } from './AuroEdgeCanvas';

export const AuroOverlayApp: React.FC = () => {
  const [frameData, setFrameData] = useState<AuroFrameData>({
    bass: 0,
    mid: 0,
    vocalFlux: 0,
    high: 0,
    energy: 0,
    beat: 0,
    highBeat: 0,
    tempoFactor: 0.85,
    isPlaying: false, // Wait for real audio/play state so reactive moods stay dark on silence
    color1: '#FFFFFF',
    color2: '#CBD5E1',
    style: 'cadence',
    thickness: 0.55,
    brightness: 0.75,
    reactivity: 0.7,
  });

  useEffect(() => {
    let unlisten: (() => void) | undefined;

    if (typeof window !== 'undefined' && (window as any).__TAURI_INTERNALS__) {
      // 1. Fetch initial state immediately via tiny Tauri command
      import('@tauri-apps/api/core')
        .then(({ invoke }) => {
          invoke<AuroFrameData | null>('get_auro_state')
            .then((initialState) => {
              if (initialState) {
                setFrameData(initialState);
              }
            })
            .catch(() => {});
        })
        .catch(() => {});

      // 2. Listen for real-time frame telemetry
      import('@tauri-apps/api/event')
        .then(({ listen, emit }) => {
          listen<AuroFrameData>('auro-frame', (event) => {
            if (event.payload) {
              setFrameData(event.payload);
            }
          }).then((fn) => {
            unlisten = fn;
          });

          // 3. Handshake: Notify main window that overlay has mounted and is ready
          emit('auro-overlay-ready', {}).catch(() => {});
        })
        .catch(() => {});
    }

    return () => {
      if (unlisten) unlisten();
    };
  }, []);

  return (
    <AuroEdgeCanvas
      externalFrame={frameData}
      className="fixed inset-0 w-screen h-screen bg-transparent pointer-events-none select-none overflow-hidden"
    />
  );
};

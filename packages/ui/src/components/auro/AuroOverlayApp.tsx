import React, { useEffect, useState } from 'react';
import { AuroEdgeCanvas, AuroFrameData } from './AuroEdgeCanvas';

export const AuroOverlayApp: React.FC = () => {
  const [frameData, setFrameData] = useState<AuroFrameData>({
    bass: 0,
    mid: 0,
    energy: 0,
    beat: 0,
    isPlaying: true, // Default to true on overlay so edge glow illuminates immediately
    color1: '#ff4d94',
    color2: '#4d88ff',
    style: 'music_sync',
    thickness: 0.55,
    brightness: 0.75,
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

import React, { useEffect } from 'react';
import { WifiOff, RefreshCw } from 'lucide-react';
import { useOfflineModeStore } from '../../store/useOfflineModeStore';
import { warmupDesktopPoTokenSession } from '../../lib/poTokenClient';

export const OfflineBannerStrip: React.FC = () => {
  const manualOfflineMode = useOfflineModeStore((s) => s.manualOfflineMode);
  const autoOfflineMode = useOfflineModeStore((s) => s.autoOfflineMode);
  const effectiveOfflineMode = useOfflineModeStore((s) => s.effectiveOfflineMode);
  const setManualOfflineMode = useOfflineModeStore((s) => s.setManualOfflineMode);
  const verifyReachabilityNow = useOfflineModeStore((s) => s.verifyReachabilityNow);

  useEffect(() => {
    const cleanup = useOfflineModeStore.getState().initMonitor();
    void warmupDesktopPoTokenSession();
    return cleanup;
  }, []);

  if (!effectiveOfflineMode) return null;

  const isManual = manualOfflineMode;
  const label = isManual
    ? 'Offline Mode'
    : 'Offline · Showing Downloads';

  return (
    <div
      role="status"
      aria-live="polite"
      className="z-20 shrink-0 px-6 py-1.5 bg-zinc-900/95 border-b border-white/10 flex items-center justify-between gap-3 text-xs text-zinc-200 select-none"
    >
      <div className="flex items-center gap-2 min-w-0">
        <WifiOff className="w-3.5 h-3.5 text-zinc-300 shrink-0" />
        <span className="truncate font-medium tracking-tight">{label}</span>
        <span className="hidden sm:inline text-zinc-400 truncate">
          {isManual
            ? 'Network requests paused · Playing downloaded and local music'
            : 'Connection lost · Active stream finishes cleanly'}
        </span>
      </div>
      <div className="flex items-center gap-2 shrink-0">
        {isManual ? (
          <button
            type="button"
            onClick={() => void setManualOfflineMode(false)}
            className="px-2.5 py-1 rounded-md bg-white/10 hover:bg-white/15 border border-white/15 text-white font-medium transition-colors"
          >
            Go Online
          </button>
        ) : (
          <button
            type="button"
            onClick={() => void verifyReachabilityNow()}
            className="px-2.5 py-1 rounded-md bg-white/10 hover:bg-white/15 border border-white/15 text-zinc-200 font-medium inline-flex items-center gap-1.5 transition-colors"
          >
            <RefreshCw className="w-3 h-3" />
            <span>Retry</span>
          </button>
        )}
      </div>
    </div>
  );
};

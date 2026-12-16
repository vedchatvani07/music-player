import { isTauriEnvironment } from './sqliteBridge';

export const APP_VERSION = '1.0.0';
const LAST_UPDATE_CHECK_KEY = 'melo_last_desktop_update_check_ms';
const CHECK_THROTTLE_MS = 24 * 60 * 60 * 1000;

export interface DesktopUpdateHandle {
  available: boolean;
  version?: string;
  body?: string;
  install: (onProgress?: (percent: number | null) => void) => Promise<void>;
}

export async function checkDesktopForUpdates(
  options: { manual?: boolean } = {}
): Promise<DesktopUpdateHandle> {
  if (!isTauriEnvironment()) {
    return { available: false, install: async () => {} };
  }

  const now = Date.now();
  if (!options.manual && typeof window !== 'undefined' && window.localStorage) {
    try {
      const last = Number(window.localStorage.getItem(LAST_UPDATE_CHECK_KEY) || '0');
      if (last > 0 && now - last < CHECK_THROTTLE_MS) {
        return { available: false, install: async () => {} };
      }
      window.localStorage.setItem(LAST_UPDATE_CHECK_KEY, String(now));
    } catch {}
  } else if (typeof window !== 'undefined' && window.localStorage) {
    try {
      window.localStorage.setItem(LAST_UPDATE_CHECK_KEY, String(now));
    } catch {}
  }

  const { check } = await import('@tauri-apps/plugin-updater');
  const { relaunch } = await import('@tauri-apps/plugin-process');
  const update = await check();
  if (!update) {
    return { available: false, install: async () => {} };
  }

  return {
    available: true,
    version: update.version,
    body: update.body || undefined,
    install: async (onProgress) => {
      let downloaded = 0;
      let total = 0;
      await update.downloadAndInstall((event) => {
        if (event.event === 'Started') {
          total = event.data.contentLength || 0;
          downloaded = 0;
          onProgress?.(0);
        } else if (event.event === 'Progress') {
          downloaded += event.data.chunkLength || 0;
          if (total > 0) {
            onProgress?.(Math.min(100, Math.round((downloaded / total) * 100)));
          } else {
            onProgress?.(null);
          }
        } else if (event.event === 'Finished') {
          onProgress?.(100);
        }
      });
      await relaunch();
    },
  };
}

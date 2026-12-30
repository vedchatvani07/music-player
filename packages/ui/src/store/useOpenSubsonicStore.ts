import { create } from 'zustand';
import { persist } from 'zustand/middleware';
import type { Track } from './usePlayerStore';
import {
  fetchOpenSubsonicLibraryIndex,
  normalizeServerUrl,
  pingOpenSubsonic,
  resetOpenSubsonicActiveHost,
  type OpenSubsonicCredentials,
  type OpenSubsonicPingResult,
} from '../lib/opensubsonic';
import { useOfflineModeStore } from './useOfflineModeStore';

export interface OpenSubsonicAlbumSummary {
  id: string;
  title: string;
  artist: string;
  year: string;
  thumbnail: string;
  trackCount?: number;
}

interface OpenSubsonicState {
  enabled: boolean;
  primaryUrl: string;
  alternateUrl: string;
  username: string;
  password: string;
  preferRawDownloads: boolean;
  connectionStatus: 'idle' | 'checking' | 'connected' | 'error';
  connectionMessage: string | null;
  activeHostUrl: string | null;
  albums: OpenSubsonicAlbumSummary[];
  tracks: Track[];
  lastRefreshedAt: number | null;

  setConfig: (patch: Partial<OpenSubsonicCredentials> & { enabled?: boolean; preferRawDownloads?: boolean }) => void;
  updateUrlsLive: (urls: { primaryUrl: string; alternateUrl?: string }) => void;
  setEnabled: (enabled: boolean) => void;
  setPreferRawDownloads: (raw: boolean) => void;
  disconnect: () => void;
  getCredentials: () => OpenSubsonicCredentials | null;
  testConnection: () => Promise<OpenSubsonicPingResult>;
  refreshLibraryIndex: () => Promise<void>;
}

export const useOpenSubsonicStore = create<OpenSubsonicState>()(
  persist(
    (set, get) => ({
      enabled: false,
      primaryUrl: '',
      alternateUrl: '',
      username: '',
      password: '',
      preferRawDownloads: true,
      connectionStatus: 'idle',
      connectionMessage: null,
      activeHostUrl: null,
      albums: [],
      tracks: [],
      lastRefreshedAt: null,

      setConfig: (patch) => {
        const nextPrimary =
          patch.primaryUrl !== undefined
            ? normalizeServerUrl(patch.primaryUrl) || patch.primaryUrl.trim()
            : get().primaryUrl;
        const nextAlternate =
          patch.alternateUrl !== undefined
            ? normalizeServerUrl(patch.alternateUrl) || patch.alternateUrl.trim()
            : get().alternateUrl;
        resetOpenSubsonicActiveHost();
        set({
          ...(patch.enabled !== undefined ? { enabled: patch.enabled } : {}),
          primaryUrl: nextPrimary,
          alternateUrl: nextAlternate,
          ...(patch.username !== undefined ? { username: patch.username.trim() } : {}),
          ...(patch.password !== undefined ? { password: patch.password } : {}),
          ...(patch.preferRawDownloads !== undefined
            ? { preferRawDownloads: patch.preferRawDownloads }
            : {}),
        });
      },

      // Live URL editing WITHOUT clearing credentials, library index, or logging out
      updateUrlsLive: ({ primaryUrl, alternateUrl }) => {
        resetOpenSubsonicActiveHost();
        set({
          primaryUrl: normalizeServerUrl(primaryUrl) || primaryUrl.trim(),
          alternateUrl:
            alternateUrl !== undefined
              ? normalizeServerUrl(alternateUrl) || alternateUrl.trim()
              : get().alternateUrl,
        });
      },

      setEnabled: (enabled) => set({ enabled }),

      setPreferRawDownloads: (preferRawDownloads) => set({ preferRawDownloads }),

      disconnect: () => {
        resetOpenSubsonicActiveHost();
        set({
          enabled: false,
          username: '',
          password: '',
          primaryUrl: '',
          alternateUrl: '',
          connectionStatus: 'idle',
          connectionMessage: null,
          activeHostUrl: null,
          albums: [],
          tracks: [],
          lastRefreshedAt: null,
        });
      },

      getCredentials: () => {
        const s = get();
        const primary = normalizeServerUrl(s.primaryUrl);
        const alternate = normalizeServerUrl(s.alternateUrl);
        if (!s.enabled || (!primary && !alternate) || !s.username || !s.password) {
          return null;
        }
        return {
          primaryUrl: primary || alternate,
          alternateUrl: alternate || undefined,
          username: s.username,
          password: s.password,
        };
      },

      testConnection: async () => {
        const s = get();
        const primary = normalizeServerUrl(s.primaryUrl);
        const alternate = normalizeServerUrl(s.alternateUrl);
        if ((!primary && !alternate) || !s.username || !s.password) {
          set({
            connectionStatus: 'error',
            connectionMessage: 'Enter server address, username, and password.',
          });
          return { ok: false, error: 'Enter server address, username, and password.' };
        }
        set({ connectionStatus: 'checking', connectionMessage: null });
        const res = await pingOpenSubsonic({
          primaryUrl: primary || alternate,
          alternateUrl: alternate || undefined,
          username: s.username,
          password: s.password,
        });
        if (res.ok) {
          set({
            enabled: true,
            connectionStatus: 'connected',
            connectionMessage: `Connected${res.serverType ? ` · ${res.serverType}` : ''}`,
            activeHostUrl: res.usedUrl || primary || alternate,
          });
        } else {
          set({
            connectionStatus: 'error',
            connectionMessage: res.error || 'Could not connect.',
          });
        }
        return res;
      },

      refreshLibraryIndex: async () => {
        if (useOfflineModeStore.getState().effectiveOfflineMode) return;
        const creds = get().getCredentials();
        if (!creds) return;
        try {
          const { albums, tracks } = await fetchOpenSubsonicLibraryIndex(creds, 40);
          set({
            albums,
            tracks,
            lastRefreshedAt: Date.now(),
          });
        } catch {}
      },
    }),
    {
      name: 'melo-opensubsonic-settings',
      partialize: (s) => ({
        enabled: s.enabled,
        primaryUrl: s.primaryUrl,
        alternateUrl: s.alternateUrl,
        username: s.username,
        password: s.password,
        preferRawDownloads: s.preferRawDownloads,
        albums: s.albums,
        tracks: s.tracks.slice(0, 60),
        lastRefreshedAt: s.lastRefreshedAt,
      }),
    }
  )
);

import { create } from 'zustand';
import {
  autoSyncOnAppOpen,
  fetchCloudSyncQuota,
  flushDirtySyncOnClose,
  loadSecureAuthSession,
  MANUAL_SYNC_COOLDOWN_MS,
  performCloudChangePassword,
  performCloudLogin,
  performCloudLogout,
  performCloudSignup,
  readSyncMeta,
  requestPasswordResetOtp,
  resetPasswordWithRecoveryKey,
  syncLibraryNow,
  SyncQuotaStatus,
  verifyPasswordResetOtp,
  writeSyncMeta,
} from '../lib/cloudSync';

interface CloudSyncState {
  isModalOpen: boolean;
  isSignedIn: boolean;
  email: string | null;
  syncDirty: boolean;
  autoSyncEnabled: boolean;
  lastSyncedAtMs: number | null;
  syncVersion: number;
  quota: SyncQuotaStatus | null;
  isSyncing: boolean;
  cooldownUntilMs: number;
  statusHint: string | null;

  openModal: () => void;
  closeModal: () => void;
  hydrate: () => Promise<void>;
  refreshMeta: () => void;
  setAutoSyncEnabled: (enabled: boolean) => void;

  signUp: (
    email: string,
    password: string
  ) => Promise<{ ok: boolean; recoveryKey?: string; error?: string }>;
  signIn: (email: string, password: string) => Promise<{ ok: boolean; error?: string }>;
  signOut: () => Promise<void>;
  changePassword: (params: {
    currentPassword?: string;
    confirmTrustedSession?: boolean;
    newPassword: string;
    rotateRecoveryKey?: boolean;
  }) => Promise<{ ok: boolean; recoveryKey?: string; error?: string }>;
  sendResetCode: (email: string) => Promise<{ ok: boolean; message?: string; error?: string }>;
  verifyResetCode: (
    email: string,
    otp: string,
    newPassword: string
  ) => Promise<{ ok: boolean; error?: string }>;
  resetViaRecoveryKey: (
    email: string,
    recoveryKey: string,
    newPassword: string
  ) => Promise<{ ok: boolean; recoveryKey?: string; error?: string }>;

  syncNow: () => Promise<{ ok: boolean; error?: string; retryAfterSec?: number }>;
  syncOnOpen: () => Promise<void>;
  flushOnClose: () => Promise<void>;
}

export const useCloudSyncStore = create<CloudSyncState>((set, get) => ({
  isModalOpen: false,
  isSignedIn: false,
  email: null,
  syncDirty: false,
  autoSyncEnabled: true,
  lastSyncedAtMs: null,
  syncVersion: 0,
  quota: null,
  isSyncing: false,
  cooldownUntilMs: 0,
  statusHint: null,

  openModal: () => set({ isModalOpen: true }),
  closeModal: () => set({ isModalOpen: false }),

  hydrate: async () => {
    const session = await loadSecureAuthSession();
    const meta = readSyncMeta();
    const isSignedIn = Boolean(session?.accessToken && session?.email);
    set({
      isSignedIn,
      email: session?.email || null,
      syncDirty: meta.syncDirty,
      autoSyncEnabled: meta.autoSyncEnabled,
      lastSyncedAtMs: meta.lastSyncedAtMs,
      syncVersion: meta.syncVersion,
      quota: meta.quota || null,
    });
    if (isSignedIn) {
      const q = await fetchCloudSyncQuota().catch(() => null);
      if (q) set({ quota: q });
    }
  },

  refreshMeta: () => {
    const meta = readSyncMeta();
    set({
      syncDirty: meta.syncDirty,
      autoSyncEnabled: meta.autoSyncEnabled,
      lastSyncedAtMs: meta.lastSyncedAtMs,
      syncVersion: meta.syncVersion,
      quota: meta.quota || get().quota,
    });
  },

  setAutoSyncEnabled: (enabled) => {
    const meta = readSyncMeta();
    meta.autoSyncEnabled = enabled;
    writeSyncMeta(meta);
    set({ autoSyncEnabled: enabled });
  },

  signUp: async (email, password) => {
    set({ isSyncing: true, statusHint: null });
    try {
      const res = await performCloudSignup(email, password);
      if (!res.ok || !res.data) {
        return { ok: false, error: res.error || 'Could not create account.' };
      }
      set({
        isSignedIn: true,
        email: res.data.user.email,
      });
      await syncLibraryNow('first_signin');
      get().refreshMeta();
      return { ok: true, recoveryKey: res.data.recoveryKey };
    } catch {
      return { ok: false, error: 'Could not reach Cloud Sync right now.' };
    } finally {
      set({ isSyncing: false });
    }
  },

  signIn: async (email, password) => {
    set({ isSyncing: true, statusHint: null });
    try {
      const res = await performCloudLogin(email, password);
      if (!res.ok || !res.data) {
        return { ok: false, error: res.error || 'Incorrect email or password.' };
      }
      set({
        isSignedIn: true,
        email: res.data.user.email,
      });
      const mergeRes = await syncLibraryNow('first_signin');
      set({
        statusHint: mergeRes.ok ? 'Library synced cleanly.' : mergeRes.error || null,
      });
      get().refreshMeta();
      return { ok: true };
    } catch {
      return { ok: false, error: 'Could not reach Cloud Sync right now.' };
    } finally {
      set({ isSyncing: false });
    }
  },

  signOut: async () => {
    await performCloudLogout();
    set({
      isSignedIn: false,
      email: null,
      statusHint: 'Signed out. Your local music library stays saved on this device.',
    });
  },

  changePassword: async (params) => {
    const res = await performCloudChangePassword(params);
    if (!res.ok) {
      return { ok: false, error: res.error || 'Could not update password.' };
    }
    return { ok: true, recoveryKey: res.data?.recoveryKey };
  },

  sendResetCode: async (email) => {
    const res = await requestPasswordResetOtp(email);
    if (!res.ok) return { ok: false, error: res.error };
    return { ok: true, message: res.data?.message };
  },

  verifyResetCode: async (email, otp, newPassword) => {
    const res = await verifyPasswordResetOtp(email, otp, newPassword);
    if (!res.ok || !res.data) return { ok: false, error: res.error };
    set({ isSignedIn: true, email: res.data.user.email });
    await syncLibraryNow('first_signin');
    get().refreshMeta();
    return { ok: true };
  },

  resetViaRecoveryKey: async (email, recoveryKey, newPassword) => {
    const res = await resetPasswordWithRecoveryKey(email, recoveryKey, newPassword);
    if (!res.ok || !res.data) return { ok: false, error: res.error };
    set({ isSignedIn: true, email: res.data.user.email });
    await syncLibraryNow('first_signin');
    get().refreshMeta();
    return { ok: true, recoveryKey: res.data.recoveryKey };
  },

  syncNow: async () => {
    const state = get();
    if (!state.isSignedIn) {
      set({ isModalOpen: true });
      return { ok: false, error: 'Sign in to sync across devices.' };
    }
    if (state.isSyncing) return { ok: false, error: 'Sync already in progress.' };
    const now = Date.now();
    if (state.cooldownUntilMs > now) {
      const waitSec = Math.ceil((state.cooldownUntilMs - now) / 1000);
      const hint = `Up to date · try again in ${waitSec}s`;
      set({ statusHint: hint });
      return { ok: false, retryAfterSec: waitSec, error: hint };
    }

    set({ isSyncing: true, statusHint: 'Syncing library...' });
    try {
      const res = await syncLibraryNow('manual', now);
      get().refreshMeta();
      if (res.ok) {
        set({
          cooldownUntilMs: Date.now() + MANUAL_SYNC_COOLDOWN_MS,
          statusHint: 'All caught up',
        });
        return { ok: true };
      }
      const retryMs = (res.retryAfterSec || 0) * 1000;
      set({
        cooldownUntilMs: retryMs > 0 ? Date.now() + retryMs : state.cooldownUntilMs,
        statusHint: res.error || 'Could not sync right now.',
      });
      return { ok: false, error: res.error, retryAfterSec: res.retryAfterSec };
    } catch {
      set({ statusHint: 'Could not reach Cloud Sync right now.' });
      return { ok: false, error: 'Could not reach Cloud Sync right now.' };
    } finally {
      set({ isSyncing: false });
    }
  },

  syncOnOpen: async () => {
    await get().hydrate();
    if (!get().isSignedIn) return;
    await autoSyncOnAppOpen();
    get().refreshMeta();
  },

  flushOnClose: async () => {
    await flushDirtySyncOnClose();
    get().refreshMeta();
  },
}));

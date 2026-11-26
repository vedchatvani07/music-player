import { useState, useEffect } from 'react';
import localforage from 'localforage';
import { toast } from 'sonner';
import { encryptBlob, decryptBlob, generateOrLoadKey } from '../lib/crypto';
import { useAuthStore } from '../store/useAuthStore';
import { create } from 'zustand';

export interface OfflineTrackMetadata {
  id: string; // The provider track ID (e.g. YouTube ID)
  title: string;
  artist: string;
  albumArt: string;
  duration: number;
  downloadedAt: number;
}

const metadataStore = localforage.createInstance({
  name: 'MELØPlayer',
  storeName: 'offline_metadata',
});

const blobStore = localforage.createInstance({
  name: 'MELØPlayer',
  storeName: 'offline_blobs',
});

// We store the directory handle here
const configStore = localforage.createInstance({
  name: 'MELØPlayer',
  storeName: 'config',
});

// Singleton in-memory handle to avoid querying IDB constantly
let cachedDirHandle: FileSystemDirectoryHandle | null = null;

const getDirectoryHandle = async () => {
  if (cachedDirHandle) return cachedDirHandle;
  try {
    const handle = await configStore.getItem<FileSystemDirectoryHandle>('downloads_directory_handle');
    if (handle) {
      const permission = await (handle as any).queryPermission({ mode: 'readwrite' });
      if (permission === 'granted') {
        cachedDirHandle = handle;
        return handle;
      }
    }
  } catch (e) {
    console.error('Failed to get directory handle', e);
  }
  return null;
};

export const checkLocalFolderPermission = async (): Promise<boolean> => {
  try {
    const handle = await configStore.getItem<FileSystemDirectoryHandle>('downloads_directory_handle');
    if (handle) {
      const permission = await (handle as any).queryPermission({ mode: 'readwrite' });
      return permission === 'granted';
    }
  } catch (e) {}
  return false;
};

export const grantLocalFolderPermission = async (): Promise<boolean> => {
  try {
    const handle = await configStore.getItem<FileSystemDirectoryHandle>('downloads_directory_handle');
    if (handle) {
      const requested = await (handle as any).requestPermission({ mode: 'readwrite' });
      if (requested === 'granted') {
        cachedDirHandle = handle;
        toast.success('Folder access granted!');
        return true;
      }
    }
  } catch (e) {
    toast.error('Failed to grant folder access.');
  }
  return false;
};

export const linkLocalFolder = async () => {
  try {
    if (!('showDirectoryPicker' in window)) {
      toast.error('Your browser does not support Local Folder Downloads.');
      return false;
    }
    // @ts-ignore
    const handle = await window.showDirectoryPicker({
      id: 'melo_downloads',
      mode: 'readwrite',
    });

    const permission = await (handle as any).queryPermission({ mode: 'readwrite' });
    if (permission !== 'granted') {
      const requested = await (handle as any).requestPermission({ mode: 'readwrite' });
      if (requested !== 'granted') {
        toast.error('You must allow file editing to save downloads.');
        return false;
      }
    }

    await configStore.setItem('downloads_directory_handle', handle);
    cachedDirHandle = handle;

    const stored: Record<string, OfflineTrackMetadata> = {};
    await metadataStore.iterate<OfflineTrackMetadata, void>((value, key) => {
      stored[key] = value;
    });

    let foundNewFiles = false;
    // @ts-ignore
    for await (const entry of handle.values()) {
      if (entry.kind === 'file' && entry.name.endsWith('.melo')) {
        const trackId = entry.name.replace('.melo', '');

        if (!stored[trackId]) {
          try {
            const fileHandle = await (handle as any).getFileHandle(entry.name);
            const file = await fileHandle.getFile();

            const magicBytesBlob = file.slice(0, 4);
            const magicBytesText = await magicBytesBlob.text();

            if (magicBytesText === 'MELO') {
              const lengthBlob = file.slice(4, 8);
              const lengthBuffer = await lengthBlob.arrayBuffer();
              const metadataLength = new DataView(lengthBuffer).getUint32(0, true);

              const metadataBlob = file.slice(8, 8 + metadataLength);
              const metadataText = await metadataBlob.text();
              const metadata = JSON.parse(metadataText);

              await metadataStore.setItem(trackId, metadata);
              foundNewFiles = true;
            } else {
              const res = await fetch(`http://localhost:3001/music/track/youtube/${trackId}`);
              if (res.ok) {
                const trackData = await res.json();
                const metadata: OfflineTrackMetadata = {
                  id: trackId,
                  title: trackData.title || 'Unknown Title',
                  artist: trackData.artist || 'Unknown Artist',
                  albumArt: trackData.albumArt || '',
                  duration: trackData.duration || 0,
                  downloadedAt: Date.now(),
                };
                await metadataStore.setItem(trackId, metadata);
                foundNewFiles = true;
              }
            }
          } catch (e) {
            console.error(`Failed to restore metadata for ${trackId}`, e);
          }
        }
      }
    }

    if (foundNewFiles) {
      toast.success('Download folder linked! We restored your tracks.');
    } else {
      toast.success('Download folder linked successfully!');
    }
    return true;
  } catch (e: any) {
    if (e.name !== 'AbortError') {
      console.error(e);
    }
    return false;
  }
};

interface OfflineSyncStoreState {
  downloadedTracks: Record<string, OfflineTrackMetadata>;
  downloadingIds: Set<string>;
  needsPermission: boolean;
  initialized: boolean;
  setDownloadedTracks: (
    updater:
      | Record<string, OfflineTrackMetadata>
      | ((prev: Record<string, OfflineTrackMetadata>) => Record<string, OfflineTrackMetadata>)
  ) => void;
  setDownloadingIds: (updater: (prev: Set<string>) => Set<string>) => void;
  setNeedsPermission: (val: boolean) => void;
}

const useOfflineSyncStore = create<OfflineSyncStoreState>((set) => ({
  downloadedTracks: {},
  downloadingIds: new Set(),
  needsPermission: false,
  initialized: false,
  setDownloadedTracks: (updater) =>
    set((state) => ({
      downloadedTracks:
        typeof updater === 'function' ? updater(state.downloadedTracks) : updater,
    })),
  setDownloadingIds: (updater) =>
    set((state) => ({
      downloadingIds: updater(state.downloadingIds),
    })),
  setNeedsPermission: (val) => set({ needsPermission: val }),
}));

let metadataInitPromise: Promise<void> | null = null;

function ensureOfflineMetadataLoaded() {
  if (metadataInitPromise || typeof window === 'undefined') return;
  metadataInitPromise = (async () => {
    try {
      const stored: Record<string, OfflineTrackMetadata> = {};
      await metadataStore.iterate<OfflineTrackMetadata, void>((value, key) => {
        stored[key] = value;
      });
      useOfflineSyncStore.getState().setDownloadedTracks(stored);

      const hasPerm = await checkLocalFolderPermission();
      if (Object.keys(stored).length > 0 && !hasPerm && 'showDirectoryPicker' in window) {
        const handle = await configStore.getItem<FileSystemDirectoryHandle>('downloads_directory_handle');
        if (handle) {
          useOfflineSyncStore.getState().setNeedsPermission(true);
        }
      }
    } catch (e) {
      console.warn('Failed to init offline metadata:', e);
    }
  })();
}

export const useOfflineSync = () => {
  const downloadedTracks = useOfflineSyncStore((s) => s.downloadedTracks);
  const downloadingIds = useOfflineSyncStore((s) => s.downloadingIds);
  const needsPermission = useOfflineSyncStore((s) => s.needsPermission);
  const setDownloadedTracks = useOfflineSyncStore((s) => s.setDownloadedTracks);
  const setDownloadingIds = useOfflineSyncStore((s) => s.setDownloadingIds);
  const setNeedsPermission = useOfflineSyncStore((s) => s.setNeedsPermission);

  useEffect(() => {
    ensureOfflineMetadataLoaded();
  }, []);

  const downloadTrack = async (track: any) => {
    const trackId = track.providerTrackId || track.id;
    if (!trackId) return;

    if (downloadedTracks[trackId] || downloadingIds.has(trackId)) return;

    let dirHandle = await getDirectoryHandle();
    if (!dirHandle && typeof window !== 'undefined' && 'showDirectoryPicker' in window) {
      try {
        // @ts-ignore
        dirHandle = await window.showDirectoryPicker({ mode: 'readwrite', id: 'melo_downloads' });
        const permission = await (dirHandle as any).queryPermission({ mode: 'readwrite' });
        if (permission === 'granted') {
          await configStore.setItem('downloads_directory_handle', dirHandle);
          cachedDirHandle = dirHandle;
        }
      } catch (e: any) {
        // User cancelled or picker unavailable - will save to IndexedDB blobStore fallback
      }
    }

    setDownloadingIds((prev) => new Set(prev).add(trackId));
    const toastId = toast.loading(`Downloading ${track.title}...`);

    try {
      const token = useAuthStore.getState().token || (typeof localStorage !== 'undefined' ? localStorage.getItem('token') : null);
      const res = await fetch(`http://localhost:3001/music/proxy/youtube/${trackId}`, {
        headers: token ? { Authorization: `Bearer ${token}` } : {},
      });

      if (!res.ok) throw new Error('Failed to fetch audio stream');
      const blob = await res.blob();
      if (blob.size < 50000) throw new Error('Blob too small, likely an error response');

      // Encrypt the blob
      const key = await generateOrLoadKey();
      const encryptedBlob = await encryptBlob(blob, key);

      const metadata: OfflineTrackMetadata = {
        id: trackId,
        title: track.title,
        artist: track.artist,
        albumArt: track.albumArt,
        duration: track.duration,
        downloadedAt: Date.now(),
      };

      const metadataString = JSON.stringify(metadata);
      const metadataBytes = new TextEncoder().encode(metadataString);
      const magicBytes = new TextEncoder().encode('MELO');
      const lengthBuffer = new ArrayBuffer(4);
      new DataView(lengthBuffer).setUint32(0, metadataBytes.length, true);

      // 1. If directory handle is available, write .melo file to user folder
      if (dirHandle) {
        try {
          const fileHandle = await (dirHandle as FileSystemDirectoryHandle).getFileHandle(`${trackId}.melo`, { create: true });
          // @ts-ignore
          const writable = await fileHandle.createWritable();
          await writable.write(magicBytes);
          await writable.write(lengthBuffer);
          await writable.write(metadataBytes);
          await writable.write(encryptedBlob);
          await writable.close();
        } catch (fileErr) {
          console.warn('Could not write to local folder directory handle, saving to offline storage', fileErr);
        }
      }

      // 2. If running under Tauri, save to native offline folder as well
      if (typeof window !== 'undefined' && ('__TAURI_INTERNALS__' in window || '__TAURI__' in window)) {
        try {
          const { invoke } = await import('@tauri-apps/api/core');
          const fullArrayBuffer = await new Blob([magicBytes, lengthBuffer, metadataBytes, encryptedBlob]).arrayBuffer();
          await invoke('save_offline_melo', {
            filename: `${trackId}.melo`,
            data: Array.from(new Uint8Array(fullArrayBuffer)),
          });
        } catch (tauriErr) {
          console.warn('Could not save to Tauri offline storage', tauriErr);
        }
      }

      // 3. Always save encrypted blob & metadata into local IndexedDB
      await blobStore.setItem(trackId, encryptedBlob);
      await metadataStore.setItem(trackId, metadata);

      setDownloadedTracks((prev) => ({ ...prev, [trackId]: metadata }));
      toast.success(`${track.title} downloaded`, { id: toastId });
    } catch (error: any) {
      toast.error(`Failed to download ${track.title}: ${error.message}`, { id: toastId });
    } finally {
      setDownloadingIds((prev) => {
        const next = new Set(prev);
        next.delete(trackId);
        return next;
      });
    }
  };

  const removeTrack = async (trackId: string) => {
    try {
      const dirHandle = await getDirectoryHandle();
      if (dirHandle) {
        await dirHandle.removeEntry(`${trackId}.melo`).catch(() => {});
      }
      await blobStore.removeItem(trackId).catch(() => {});
      await metadataStore.removeItem(trackId);

      setDownloadedTracks((prev) => {
        const next = { ...prev };
        delete next[trackId];
        return next;
      });
      toast.success('Track removed from offline storage');
    } catch (e) {
      toast.error('Failed to remove offline track');
    }
  };

  const isDownloaded = (trackId: string) => !!downloadedTracks[trackId];
  const isDownloading = (trackId: string) => downloadingIds.has(trackId);

  return {
    downloadedTracks,
    downloadTrack,
    removeTrack,
    isDownloaded,
    isDownloading,
    needsPermission,
    setNeedsPermission,
  };
};

export const getOfflineAudioBlobUrl = async (trackId: string): Promise<string | null> => {
  try {
    let encryptedBlob: Blob | null = null;

    // 1. Try directory handle
    const dirHandle = await getDirectoryHandle();
    if (dirHandle) {
      try {
        const fileHandle = await dirHandle.getFileHandle(`${trackId}.melo`);
        const file = await fileHandle.getFile();
        const magicBytesBlob = file.slice(0, 4);
        const magicBytesText = await magicBytesBlob.text();
        if (magicBytesText === 'MELO') {
          const lengthBlob = file.slice(4, 8);
          const lengthBuffer = await lengthBlob.arrayBuffer();
          const metadataLength = new DataView(lengthBuffer).getUint32(0, true);
          encryptedBlob = file.slice(8 + metadataLength);
        } else {
          encryptedBlob = file;
        }
      } catch {}
    }

    // 2. Try Tauri offline files
    if (!encryptedBlob && typeof window !== 'undefined' && ('__TAURI_INTERNALS__' in window || '__TAURI__' in window)) {
      try {
        const { invoke } = await import('@tauri-apps/api/core');
        const bytes = await invoke<number[]>('read_offline_melo', { filename: `${trackId}.melo` });
        if (bytes && bytes.length > 0) {
          const file = new Blob([new Uint8Array(bytes)]);
          const magicBytesBlob = file.slice(0, 4);
          const magicBytesText = await magicBytesBlob.text();
          if (magicBytesText === 'MELO') {
            const lengthBlob = file.slice(4, 8);
            const lengthBuffer = await lengthBlob.arrayBuffer();
            const metadataLength = new DataView(lengthBuffer).getUint32(0, true);
            encryptedBlob = file.slice(8 + metadataLength);
          } else {
            encryptedBlob = file;
          }
        }
      } catch {}
    }

    // 3. Try IndexedDB blobStore
    if (!encryptedBlob) {
      encryptedBlob = await blobStore.getItem<Blob>(trackId);
    }

    if (!encryptedBlob) return null;

    const key = await generateOrLoadKey();
    const decryptedBlob = await decryptBlob(encryptedBlob, key);
    return URL.createObjectURL(decryptedBlob);
  } catch (e) {
    console.error('Failed to get offline audio blob URL', e);
    return null;
  }
};

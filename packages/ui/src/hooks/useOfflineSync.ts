import { useState, useEffect } from 'react';
import localforage from 'localforage';
import { toast } from 'sonner';
import { useDownloadProgressStore } from '../store/useDownloadProgressStore';
import { encryptBlob, decryptBlob, generateOrLoadKey } from '../lib/crypto';
import { useAuthStore } from '../store/useAuthStore';
import { useOfflineModeStore } from '../store/useOfflineModeStore';
import { registerDownloadedAudioKey } from '../lib/audioCache';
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
              const isTauri = typeof window !== 'undefined' && Boolean((window as any).__TAURI_INTERNALS__ || (window as any).__TAURI__);
              if (!isTauri) {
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

export function slugifyFolderNameWithEmojis(name: string): string {
  if (!name || !name.trim()) return 'playlist';

  const emojiMap: Record<string, string> = {
    '🔥': 'fire',
    '❤️': 'heart',
    '💖': 'heart',
    '💕': 'hearts',
    '💓': 'heartbeat',
    '🎧': 'headphones',
    '🎵': 'music',
    '🎶': 'notes',
    '💿': 'album',
    '🌙': 'moon',
    '⚡': 'lightning',
    '🌟': 'star',
    '⭐': 'star',
    '✨': 'sparkles',
    '🎉': 'party',
    '🎸': 'guitar',
    '🎹': 'piano',
    '☕': 'coffee',
    '🌊': 'ocean',
    '🚀': 'rocket',
    '💤': 'sleep',
    '💀': 'skull',
    '👑': 'crown',
    '💎': 'diamond',
    '🚗': 'drive',
    '🏎️': 'speed',
    '☀️': 'sun',
    '🏖️': 'beach',
    '🌧️': 'rain',
    '🧘': 'chill',
    '🏋️': 'workout',
    '🕺': 'dance',
    '💃': 'dance',
    '🔊': 'bass',
    '🖤': 'black-heart',
    '🤍': 'white-heart',
    '💯': 'hundred',
    '🕊️': 'peace',
  };

  let converted = name;
  for (const [emoji, word] of Object.entries(emojiMap)) {
    converted = converted.split(emoji).join(`-${word}-`);
  }

  // Replace remaining unicode emojis with descriptor
  converted = converted.replace(/[\u{1F300}-\u{1F9FF}\u{2600}-\u{26FF}\u{2700}-\u{27BF}]/gu, (match) => {
    return `-emoji-${match.codePointAt(0)?.toString(16) || 'icon'}-`;
  });

  // Strip invalid Windows filesystem characters: \ / : * ? " < > |
  const sanitized = converted
    .replace(/[\\/:*?"<>|]/g, '-')
    .replace(/[\s_]+/g, '-')
    .replace(/-+/g, '-')
    .replace(/^-|-$/g, '')
    .trim();

  return sanitized || 'playlist';
}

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
        void registerDownloadedAudioKey(key, { title: value?.title, artist: value?.artist });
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

export function getDownloadedTracksSnapshot(): Record<string, OfflineTrackMetadata> {
  return useOfflineSyncStore.getState().downloadedTracks;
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

  const downloadTrack = async (track: any, collectionName?: string) => {
    const trackId = track.providerTrackId || track.id;
    if (!trackId) return;

    if (useOfflineModeStore.getState().effectiveOfflineMode) {
      toast.info('Downloads are paused in Offline Mode');
      return;
    }

    if (downloadedTracks[trackId] || downloadingIds.has(trackId)) return;

    const subFolderName = collectionName ? slugifyFolderNameWithEmojis(collectionName) : undefined;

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
      // 1. Resolve Audio Stream URL across OpenSubsonic raw, Direct CDN, yt-dlp sidecar, and backend
      let streamUrl: string | null = null;
      if (track.provider === 'opensubsonic' || String(trackId).startsWith('os:')) {
        try {
          const [{ useOpenSubsonicStore }, { resolveOpenSubsonicStreamUrl }] = await Promise.all([
            import('../store/useOpenSubsonicStore'),
            import('../lib/opensubsonic'),
          ]);
          const creds = useOpenSubsonicStore.getState().getCredentials();
          if (creds) {
            // Raw Download Guard: always enforce format=raw for OpenSubsonic downloads
            streamUrl = await resolveOpenSubsonicStreamUrl(creds, String(trackId), {
              rawDownload: true,
              preferRaw: true,
            });
          }
        } catch {}
      }

      if (!streamUrl && track.audioUrl && track.audioUrl.startsWith('http') && !track.audioUrl.includes('localhost:3001')) {
        streamUrl = track.audioUrl;
      }

      if (!streamUrl) {
        try {
          const { DirectMusicProvider } = await import('../lib/providers/DirectMusicProvider');
          streamUrl = await DirectMusicProvider.resolveDirectAudioUrl(track);
        } catch {}
      }

      if (!streamUrl) {
        try {
          const { YoutubeStreamProvider } = await import('../lib/providers/YoutubeStreamProvider');
          const resolved = await YoutubeStreamProvider.resolveDirectStream(track);
          if (resolved?.streamUrl) {
            streamUrl = resolved.streamUrl;
          }
        } catch {}
      }

      // Helper for native or CORS-free smart fetch
      let smartFetch: typeof fetch = fetch;
      if (typeof window !== 'undefined') {
        const w = window as any;
        if (w.__TAURI_INTERNALS__ || w.__TAURI__) {
          try {
            const httpPlugin = await import('@tauri-apps/plugin-http');
            if (httpPlugin && typeof httpPlugin.fetch === 'function') {
              smartFetch = httpPlugin.fetch as any;
            }
          } catch {}
        }
      }

      let blob: Blob | null = null;

      // 2. Fetch Audio Bytes from direct CDN / yt-dlp with throttled progress updates
      if (streamUrl) {
        try {
          const progressStore = useDownloadProgressStore.getState();
          progressStore.setProgress({
            trackId,
            kind: 'standard',
            bytesDownloaded: 0,
            totalBytes: 0,
            percent: 0,
          });
          const res = await smartFetch(streamUrl);
          if (res.ok && res.status === 200) {
            const totalBytes = Number(res.headers.get('content-length') || 0) || 0;
            const reader = res.body?.getReader();
            if (reader) {
              const chunks: BlobPart[] = [];
              let received = 0;
              let lastEmitAt = 0;
              while (true) {
                const { done, value } = await reader.read();
                if (done) break;
                if (value) {
                  chunks.push(new Uint8Array(value));
                  received += value.byteLength;
                  const now = Date.now();
                  if (now - lastEmitAt >= 80) {
                    lastEmitAt = now;
                    const percent =
                      totalBytes > 0 ? Math.min(100, (received / totalBytes) * 100) : 0;
                    progressStore.setProgress({
                      trackId,
                      kind: 'standard',
                      bytesDownloaded: received,
                      totalBytes,
                      percent,
                    });
                  }
                }
              }
              const b = new Blob(chunks);
              if (b.size > 600000) {
                blob = b;
              }
            } else {
              const b = await res.blob();
              if (b.size > 600000) {
                blob = b;
              }
            }
          }
        } catch (fetchErr) {
          console.warn('[useOfflineSync] Direct stream fetch failed, trying fallback:', fetchErr);
        }
      }

      // 3. Fallback: Backend streaming proxy (Web only)
      if (!blob) {
        const isTauri = typeof window !== 'undefined' && Boolean((window as any).__TAURI_INTERNALS__ || (window as any).__TAURI__);
        if (!isTauri) {
          try {
            const token = useAuthStore.getState().token || (typeof localStorage !== 'undefined' ? localStorage.getItem('token') : null);
            const res = await fetch(`http://localhost:3001/music/proxy/youtube/${trackId}`, {
              headers: token ? { Authorization: `Bearer ${token}` } : {},
            });
            if (res.ok && res.status === 200) {
              const b = await res.blob();
              if (b.size > 600000) {
                blob = b;
              }
            }
          } catch {}
        }
      }

      if (!blob) throw new Error('Could not resolve or download playable audio stream for this track');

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
          let targetDir = dirHandle as FileSystemDirectoryHandle;
          if (subFolderName) {
            targetDir = await (dirHandle as FileSystemDirectoryHandle).getDirectoryHandle(subFolderName, { create: true });
          }
          const fileHandle = await targetDir.getFileHandle(`${trackId}.melo`, { create: true });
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

      // 2. If running under Tauri, save to native offline folder as well (with playlist subfolder)
      if (typeof window !== 'undefined' && ('__TAURI_INTERNALS__' in window || '__TAURI__' in window)) {
        try {
          const { invoke } = await import('@tauri-apps/api/core');
          const fullArrayBuffer = await new Blob([magicBytes, lengthBuffer, metadataBytes, encryptedBlob]).arrayBuffer();
          await invoke('save_offline_melo', {
            filename: `${trackId}.melo`,
            data: Array.from(new Uint8Array(fullArrayBuffer)),
            folderName: subFolderName || null,
          });
        } catch (tauriErr) {
          console.warn('Could not save to Tauri offline storage', tauriErr);
        }
      }

      // 3. Always save encrypted blob & metadata into local IndexedDB
      await blobStore.setItem(trackId, encryptedBlob);
      await metadataStore.setItem(trackId, metadata);

      await registerDownloadedAudioKey(trackId, { title: metadata.title, artist: metadata.artist });
      setDownloadedTracks((prev) => ({ ...prev, [trackId]: metadata }));
      toast.success(`${track.title} downloaded`, { id: toastId });
    } catch (error: any) {
      toast.error(`Failed to download ${track.title}: ${error.message}`, { id: toastId });
    } finally {
      useDownloadProgressStore.getState().clearProgress(trackId);
      setDownloadingIds((prev) => {
        const next = new Set(prev);
        next.delete(trackId);
        return next;
      });
    }
  };

  // 1-Click Batch Playlist / Album Downloader
  const downloadPlaylistOrAlbum = async (tracks: any[], collectionName: string) => {
    if (!tracks || tracks.length === 0) {
      toast.error('No tracks to download in this collection');
      return;
    }

    const safeFolderName = slugifyFolderNameWithEmojis(collectionName);
    toast.info(`Queued ${tracks.length} tracks from "${collectionName}" to folder "${safeFolderName}" 📥`);

    for (const track of tracks) {
      const trackId = track.providerTrackId || track.id;
      if (downloadedTracks[trackId]) continue;
      await downloadTrack(track, collectionName);
    }

    toast.success(`Completed downloading tracks from "${collectionName}"! ✨`);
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
    downloadPlaylistOrAlbum,
    removeTrack,
    isDownloaded,
    isDownloading,
    needsPermission,
    setNeedsPermission,
  };
};

// Session cache for track IDs whose encrypted blobs fail to decrypt (key mismatch or corrupted)
const failedDecryptTrackIds = new Set<string>();

export const getOfflineAudioBlobUrl = async (trackId: string): Promise<string | null> => {
  if (!trackId) return null;
  const cleanId = trackId.replace(/^yt-/, '');
  if (failedDecryptTrackIds.has(trackId) || failedDecryptTrackIds.has(cleanId)) {
    return null;
  }

  // Only attempt getOfflineAudioBlobUrl(trackId) if trackId is actually present in the downloaded offline tracks index
  const downloaded = useOfflineSyncStore.getState().downloadedTracks;
  const isDownloaded = Boolean(downloaded[trackId] || downloaded[cleanId] || downloaded[`yt-${cleanId}`]);
  if (!isDownloaded) {
    return null;
  }

  const resolvePromise = (async (): Promise<string | null> => {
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

      try {
        const key = await generateOrLoadKey();
        const decryptedBlob = await decryptBlob(encryptedBlob, key);
        return URL.createObjectURL(decryptedBlob);
      } catch (decryptErr: any) {
        failedDecryptTrackIds.add(trackId);
        failedDecryptTrackIds.add(cleanId);
        // Suppress OperationError console storm (zero retries, zero console spam)
        if (decryptErr?.name !== 'OperationError') {
          console.warn('Failed to decrypt offline audio blob for', trackId, decryptErr?.message || decryptErr);
        }
        return null;
      }
    } catch (e) {
      return null;
    }
  })();

  const timeoutPromise = new Promise<null>((r) => setTimeout(() => r(null), 2500));
  return Promise.race([resolvePromise, timeoutPromise]);
};

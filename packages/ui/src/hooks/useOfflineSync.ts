import { useState, useEffect } from 'react';
import localforage from 'localforage';
import { toast } from 'sonner';
import { encryptBlob, decryptBlob, generateOrLoadKey } from '../lib/crypto';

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
      // Check permission, but do NOT request it automatically (requires user gesture)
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
      mode: 'readwrite'
    });
    
    // Explicitly verify and request edit permission right after picking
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
    
    // Scan folder for .melo files and update metadata
    const stored: Record<string, OfflineTrackMetadata> = {};
    await metadataStore.iterate<OfflineTrackMetadata, void>((value, key) => {
      stored[key] = value;
    });

    let foundNewFiles = false;
    // @ts-ignore - TS doesn't have standard async iterable types for FileSystemDirectoryHandle yet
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
              // Fallback for legacy files without the header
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

export const useOfflineSync = () => {
  const [downloadedTracks, setDownloadedTracks] = useState<Record<string, OfflineTrackMetadata>>({});
  const [downloadingIds, setDownloadingIds] = useState<Set<string>>(new Set());
  const [needsPermission, setNeedsPermission] = useState(false);

  // Load metadata on mount
  useEffect(() => {
    const loadMetadata = async () => {
      const stored: Record<string, OfflineTrackMetadata> = {};
      await metadataStore.iterate<OfflineTrackMetadata, void>((value, key) => {
        stored[key] = value;
      });
      setDownloadedTracks(stored);

      // Check permission
      const hasPerm = await checkLocalFolderPermission();
      // If we have downloaded tracks in IDB, but no permission to the handle, we need permission
      if (Object.keys(stored).length > 0 && !hasPerm) {
        setNeedsPermission(true);
      }
    };
    loadMetadata();
  }, []);

  const downloadTrack = async (track: any) => {
    const trackId = track.providerTrackId || track.id;
    if (!trackId) return;

    if (downloadedTracks[trackId] || downloadingIds.has(trackId)) return;

    let dirHandle = await getDirectoryHandle();
    if (!dirHandle) {
      if (!('showDirectoryPicker' in window)) {
        toast.error('Your browser does not support Local Folder Downloads. Use Chrome or Edge.');
        return;
      }
      toast.info('Please select a folder to save your music.');
      try {
        // @ts-ignore
        dirHandle = await window.showDirectoryPicker({ mode: 'readwrite', id: 'melo_downloads' });
        
        // Explicitly verify and request edit permission right after picking
        const permission = await (dirHandle as any).queryPermission({ mode: 'readwrite' });
        if (permission !== 'granted') {
          const requested = await (dirHandle as any).requestPermission({ mode: 'readwrite' });
          if (requested !== 'granted') {
            toast.error('You must allow file editing to save downloads.');
            return;
          }
        }

        await configStore.setItem('downloads_directory_handle', dirHandle);
        cachedDirHandle = dirHandle;
      } catch (e: any) {
        if (e.name !== 'AbortError') {
          console.error(e);
        }
        toast.error('Download cancelled.');
        return;
      }
    }

    setDownloadingIds((prev) => new Set(prev).add(trackId));
    const toastId = toast.loading(`Downloading ${track.title}...`);

    try {
      const token = localStorage.getItem('token');
      const res = await fetch(`http://localhost:3001/music/proxy/youtube/${trackId}`, {
        headers: token ? { Authorization: `Bearer ${token}` } : {},
      });

      if (!res.ok) throw new Error('Failed to fetch audio stream');
      const blob = await res.blob();
      if (blob.size < 100000) throw new Error('Blob too small, likely an error response');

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
      new DataView(lengthBuffer).setUint32(0, metadataBytes.length, true); // little endian

      // Write to file
      const fileHandle = await (dirHandle as FileSystemDirectoryHandle).getFileHandle(`${trackId}.melo`, { create: true });
      // @ts-ignore
      const writable = await fileHandle.createWritable();
      
      await writable.write(magicBytes);
      await writable.write(lengthBuffer);
      await writable.write(metadataBytes);
      await writable.write(encryptedBlob);
      
      await writable.close();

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
    const dirHandle = await getDirectoryHandle();
    if (!dirHandle) return null;

    const fileHandle = await dirHandle.getFileHandle(`${trackId}.melo`);
    const file = await fileHandle.getFile();

    let encryptedBlob: Blob = file;
    const magicBytesBlob = file.slice(0, 4);
    const magicBytesText = await magicBytesBlob.text();
    
    if (magicBytesText === 'MELO') {
      const lengthBlob = file.slice(4, 8);
      const lengthBuffer = await lengthBlob.arrayBuffer();
      const metadataLength = new DataView(lengthBuffer).getUint32(0, true);
      encryptedBlob = file.slice(8 + metadataLength);
    }

    const key = await generateOrLoadKey();
    const decryptedBlob = await decryptBlob(encryptedBlob, key);
    
    return URL.createObjectURL(decryptedBlob);
  } catch (e) {
    return null;
  }
};

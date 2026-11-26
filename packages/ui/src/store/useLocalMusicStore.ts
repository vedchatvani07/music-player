import { create } from 'zustand';
import { Track } from './usePlayerStore';
import { sqliteScanLocalFolder, sqlitePickMusicFolder, sqliteGetSetting, sqliteSetSetting, isTauriEnvironment } from '../lib/sqliteBridge';
import { toast } from 'sonner';

interface LocalMusicState {
  folderPath: string;
  tracks: Track[];
  isScanning: boolean;
  isModalOpen: boolean;

  setFolderPath: (path: string) => void;
  setIsModalOpen: (open: boolean) => void;
  pickFolder: () => Promise<string | null>;
  scanFolder: (targetPath?: string) => Promise<Track[]>;
  loadInitialLocalMusic: () => Promise<void>;
}

export const useLocalMusicStore = create<LocalMusicState>((set, get) => ({
  folderPath: typeof window !== 'undefined' ? (localStorage.getItem('melo_local_folder_path') || 'C:\\Users\\VED\\Music') : 'C:\\Users\\VED\\Music',
  tracks: typeof window !== 'undefined' ? (() => {
    try {
      const raw = localStorage.getItem('melo_local_tracks');
      return raw ? JSON.parse(raw) : [];
    } catch {
      return [];
    }
  })() : [],
  isScanning: false,
  isModalOpen: false,

  setFolderPath: (path: string) => {
    set({ folderPath: path });
    if (typeof window !== 'undefined') {
      localStorage.setItem('melo_local_folder_path', path);
    }
  },

  setIsModalOpen: (open: boolean) => set({ isModalOpen: open }),

  pickFolder: async () => {
    try {
      const selected = await sqlitePickMusicFolder();
      if (selected) {
        get().setFolderPath(selected);
        return selected;
      }
    } catch (e) {
      console.warn('Folder picker cancelled or failed', e);
    }
    return null;
  },

  scanFolder: async (targetPath?: string) => {
    const path = targetPath || get().folderPath;
    if (!path || !path.trim()) {
      toast.error('Please specify a valid folder path to scan');
      return [];
    }

    set({ isScanning: true });
    const toastId = toast.loading(`Scanning folder for audio files: ${path}...`);

    try {
      const scanned = await sqliteScanLocalFolder(path);
      const converted: Track[] = scanned.map((t) => ({
        id: t.id,
        title: t.title,
        artist: t.artist,
        album: t.album || 'Local Music',
        duration: Math.round(t.duration) || 180,
        albumArt: 'https://images.unsplash.com/photo-1511671782779-c97d3d27a1d4?w=500&q=80',
        audioUrl: t.file_path,
        provider: 'local' as any,
        providerTrackId: t.file_path,
        isLocal: true as any,
      }));

      set({ tracks: converted, folderPath: path, isScanning: false });
      if (typeof window !== 'undefined') {
        localStorage.setItem('melo_local_folder_path', path);
        localStorage.setItem('melo_local_tracks', JSON.stringify(converted));
      }

      toast.success(`Discovered ${converted.length} offline track${converted.length !== 1 ? 's' : ''} (.mp3, .flac, .wav)! 📁`, { id: toastId });
      return converted;
    } catch (err: any) {
      set({ isScanning: false });
      toast.error(`Folder scan failed: ${err?.message || err}`, { id: toastId });
      return [];
    }
  },

  loadInitialLocalMusic: async () => {
    if (!isTauriEnvironment()) return;
    try {
      const saved = await sqliteGetSetting('local_music_folder');
      if (saved && saved !== get().folderPath) {
        set({ folderPath: saved });
      }
      // If we don't have tracks loaded yet and a saved path exists, scan once
      if (get().tracks.length === 0 && saved) {
        get().scanFolder(saved);
      }
    } catch {}
  },
}));

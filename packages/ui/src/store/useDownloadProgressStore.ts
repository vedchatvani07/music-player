import { create } from 'zustand';
import { Track, getTrackId } from './usePlayerStore';
import {
  DownloadedFlacEntry,
  downloadTrackAsFlac,
  listDownloadedFlacs,
  normalizeExternalAddonBaseUrl,
} from '../lib/externalLosslessAddon';
import { useUIStore } from './useUIStore';
import { toast } from 'sonner';

export type DownloadKind = 'flac' | 'standard';

export interface ActiveDownloadEntry {
  trackId: string;
  kind: DownloadKind;
  bytesDownloaded: number;
  totalBytes: number;
  percent: number;
  updatedAt: number;
}

export interface BatchFlacState {
  isRunning: boolean;
  total: number;
  completed: number;
  skipped: number;
  failed: number;
  currentTitle: string;
}

function normalizeTextForMatch(raw: string | undefined | null): string {
  return (raw || '')
    .toLowerCase()
    .replace(/\([^)]*\)|\[[^\]]*\]/g, ' ')
    .replace(/[^a-z0-9]+/g, ' ')
    .trim();
}

export function formatDownloadMegabytes(bytesDownloaded: number, totalBytes: number): string {
  const downloadedMb = (Math.max(0, bytesDownloaded) / (1024 * 1024)).toFixed(1);
  if (totalBytes > 0) {
    const totalMb = (totalBytes / (1024 * 1024)).toFixed(1);
    return `${downloadedMb} / ${totalMb} MB`;
  }
  return `${downloadedMb} MB`;
}

export function matchLocalFlacEntry(
  track: Track | null | undefined,
  entries: DownloadedFlacEntry[]
): DownloadedFlacEntry | null {
  if (!track || entries.length === 0) return null;

  const candidateIds = new Set<string>();
  const primaryId = getTrackId(track);
  if (primaryId) candidateIds.add(primaryId);
  if (track.providerTrackId) candidateIds.add(track.providerTrackId);
  if (track.id) {
    candidateIds.add(track.id);
    if (track.id.startsWith('yt-')) candidateIds.add(track.id.slice(3));
  }

  for (const entry of entries) {
    if (entry.track_id && candidateIds.has(entry.track_id)) {
      return entry;
    }
  }

  const targetTitle = normalizeTextForMatch(track.title);
  const targetArtist = normalizeTextForMatch((track.artist || '').split(/[,&/]/)[0]);
  if (!targetTitle) return null;

  for (const entry of entries) {
    const entryTitle = normalizeTextForMatch(entry.title);
    const entryArtist = normalizeTextForMatch((entry.artist || '').split(/[,&/]/)[0]);
    if (entryTitle && entryTitle === targetTitle) {
      if (!targetArtist || !entryArtist || entryArtist.includes(targetArtist) || targetArtist.includes(entryArtist)) {
        return entry;
      }
    }
  }
  return null;
}

interface DownloadProgressStoreState {
  activeDownloads: Record<string, ActiveDownloadEntry>;
  downloadedFlacs: DownloadedFlacEntry[];
  flacIndexLoaded: boolean;
  batchFlac: BatchFlacState | null;
  cancelBatchRequested: boolean;

  setProgress: (entry: Omit<ActiveDownloadEntry, 'updatedAt'>) => void;
  clearProgress: (trackId: string) => void;
  refreshFlacIndex: () => Promise<DownloadedFlacEntry[]>;
  setDownloadedFlacs: (entries: DownloadedFlacEntry[]) => void;
  startBatchFlacDownload: (tracks: Track[]) => Promise<void>;
  cancelBatchFlacDownload: () => void;
}

export const useDownloadProgressStore = create<DownloadProgressStoreState>((set, get) => ({
  activeDownloads: {},
  downloadedFlacs: [],
  flacIndexLoaded: false,
  batchFlac: null,
  cancelBatchRequested: false,

  setProgress: (entry) =>
    set((state) => {
      const existing = state.activeDownloads[entry.trackId];
      const incomingPercent = Math.min(100, Math.max(0, Number(entry.percent) || 0));
      const incomingBytes = Math.max(0, Number(entry.bytesDownloaded) || 0);
      const incomingTotal = Math.max(0, Number(entry.totalBytes) || 0);

      let clampedPercent = incomingPercent;
      let clampedBytes = incomingBytes;
      if (existing && (incomingTotal === 0 || existing.totalBytes === 0 || incomingTotal === existing.totalBytes)) {
        clampedPercent = Math.max(existing.percent, incomingPercent);
        clampedBytes = Math.max(existing.bytesDownloaded, incomingBytes);
      }

      return {
        activeDownloads: {
          ...state.activeDownloads,
          [entry.trackId]: {
            ...entry,
            bytesDownloaded: clampedBytes,
            totalBytes: incomingTotal || existing?.totalBytes || 0,
            percent: Math.min(100, Math.max(0, clampedPercent)),
            updatedAt: Date.now(),
          },
        },
      };
    }),

  clearProgress: (trackId) =>
    set((state) => {
      if (!state.activeDownloads[trackId]) return state;
      const next = { ...state.activeDownloads };
      delete next[trackId];
      return { activeDownloads: next };
    }),

  setDownloadedFlacs: (entries) => set({ downloadedFlacs: entries, flacIndexLoaded: true }),

  refreshFlacIndex: async () => {
    const entries = await listDownloadedFlacs();
    set({ downloadedFlacs: entries, flacIndexLoaded: true });
    return entries;
  },

  cancelBatchFlacDownload: () => set({ cancelBatchRequested: true }),

  startBatchFlacDownload: async (tracks) => {
    if (!tracks || tracks.length === 0) return;
    const base = normalizeExternalAddonBaseUrl(useUIStore.getState().externalLosslessUrl);
    if (!base) {
      toast.info('Add your Lossless Server URL in Settings to download FLAC.');
      return;
    }
    if (get().batchFlac?.isRunning) {
      toast.info('A FLAC batch download is already in progress.');
      return;
    }

    const existing = await get().refreshFlacIndex();
    const pending: Track[] = [];
    let skipped = 0;

    for (const track of tracks) {
      if (matchLocalFlacEntry(track, existing)) {
        skipped += 1;
      } else {
        pending.push(track);
      }
    }

    if (pending.length === 0) {
      toast.success(`All ${tracks.length} tracks are already saved as Local FLAC.`);
      return;
    }

    set({
      cancelBatchRequested: false,
      batchFlac: {
        isRunning: true,
        total: pending.length,
        completed: 0,
        skipped,
        failed: 0,
        currentTitle: pending[0]?.title || '',
      },
    });

    let completed = 0;
    let failed = 0;
    const toastId = toast.loading(
      `Downloading FLAC 1/${pending.length}: ${pending[0]?.title || 'Track'}...`
    );

    try {
      for (let i = 0; i < pending.length; i++) {
        if (get().cancelBatchRequested) break;
        const track = pending[i];
        const trackKey = getTrackId(track) || track.providerTrackId || track.id;

        set({
          batchFlac: {
            isRunning: true,
            total: pending.length,
            completed,
            skipped,
            failed,
            currentTitle: track.title,
          },
        });
        toast.loading(`Downloading FLAC ${i + 1}/${pending.length}: ${track.title}...`, {
          id: toastId,
        });

        if (trackKey) {
          get().setProgress({
            trackId: trackKey,
            kind: 'flac',
            bytesDownloaded: 0,
            totalBytes: 0,
            percent: 0,
          });
        }

        const res = await downloadTrackAsFlac(track);
        if (trackKey) {
          get().clearProgress(trackKey);
        }

        if (res.ok) {
          completed += 1;
        } else {
          failed += 1;
        }
      }

      await get().refreshFlacIndex();

      if (get().cancelBatchRequested) {
        toast.info(
          `FLAC download paused: ${completed} saved${skipped > 0 ? `, ${skipped} already local` : ''}.`,
          { id: toastId }
        );
      } else if (failed > 0 && completed === 0) {
        toast.error(`Could not download FLAC tracks (${failed} unavailable).`, { id: toastId });
      } else {
        const parts = [`Downloaded ${completed} FLAC${completed !== 1 ? 's' : ''}`];
        if (skipped > 0) parts.push(`${skipped} already local`);
        if (failed > 0) parts.push(`${failed} unavailable`);
        toast.success(parts.join(' • '), { id: toastId });
      }
    } finally {
      set({ batchFlac: null, cancelBatchRequested: false });
    }
  },
}));

export function getActiveDownloadForTrack(
  activeDownloads: Record<string, ActiveDownloadEntry>,
  track: Track | null | undefined
): ActiveDownloadEntry | null {
  if (!track) return null;
  const primary = getTrackId(track);
  if (primary && activeDownloads[primary]) return activeDownloads[primary];
  if (track.providerTrackId && activeDownloads[track.providerTrackId]) {
    return activeDownloads[track.providerTrackId];
  }
  if (track.id && activeDownloads[track.id]) return activeDownloads[track.id];
  if (track.id?.startsWith('yt-') && activeDownloads[track.id.slice(3)]) {
    return activeDownloads[track.id.slice(3)];
  }
  return null;
}

let listenerInitialized = false;

export function initDownloadProgressListener(): void {
  if (listenerInitialized || typeof window === 'undefined') return;
  listenerInitialized = true;

  const onFlacDone = () => {
    useDownloadProgressStore.getState().refreshFlacIndex().catch(() => {});
  };
  window.addEventListener('melo_flac_downloaded', onFlacDone);

  const isTauri = Boolean((window as any).__TAURI_INTERNALS__ || (window as any).__TAURI__);
  if (!isTauri) return;

  useDownloadProgressStore.getState().refreshFlacIndex().catch(() => {});

  import('@tauri-apps/api/event')
    .then(({ listen }) => {
      listen<{
        trackId: string;
        kind: DownloadKind;
        status?: 'progress' | 'complete' | 'error';
        bytesDownloaded: number;
        totalBytes: number;
        percent: number;
        error?: string;
      }>('download-progress', (event) => {
        const payload = event.payload;
        if (!payload?.trackId) return;
        const store = useDownloadProgressStore.getState();

        if (payload.status === 'error') {
          store.clearProgress(payload.trackId);
          return;
        }

        if (
          payload.status === 'complete' ||
          (payload.totalBytes > 0 &&
            payload.bytesDownloaded >= payload.totalBytes &&
            payload.percent >= 100)
        ) {
          store.setProgress({
            trackId: payload.trackId,
            kind: payload.kind || 'standard',
            bytesDownloaded: payload.bytesDownloaded || payload.totalBytes || 0,
            totalBytes: payload.totalBytes || payload.bytesDownloaded || 0,
            percent: 100,
          });
          setTimeout(() => {
            useDownloadProgressStore.getState().clearProgress(payload.trackId);
          }, 500);
        } else {
          store.setProgress({
            trackId: payload.trackId,
            kind: payload.kind || 'standard',
            bytesDownloaded: payload.bytesDownloaded || 0,
            totalBytes: payload.totalBytes || 0,
            percent: payload.percent || 0,
          });
        }
      }).catch(() => {});
    })
    .catch(() => {});
}

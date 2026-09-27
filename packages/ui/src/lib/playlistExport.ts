import { Track, getTrackId } from '../store/usePlayerStore';

function getBaseApiUrl(): string {
  if (typeof window !== 'undefined') {
    const win = window as any;
    if (win.__API_URL__) return win.__API_URL__;
    try {
      if ((import.meta as any)?.env?.VITE_API_URL) return (import.meta as any).env.VITE_API_URL;
    } catch {}
  }
  return (typeof process !== 'undefined' && process.env?.NEXT_PUBLIC_API_URL) || 'http://localhost:3001';
}

function resolveTrackUrl(track: Track): string {
  if (track.audioUrl && (track.audioUrl.startsWith('http') || track.audioUrl.startsWith('file://'))) {
    return track.audioUrl;
  }
  const apiUrl = getBaseApiUrl();
  const trackId = getTrackId(track);
  if (track.provider === 'youtube' || !track.provider) {
    return `${apiUrl}/music/proxy/youtube/${encodeURIComponent(trackId)}`;
  }
  return `${apiUrl}/music/stream/${encodeURIComponent(trackId)}`;
}

function formatDuration(seconds?: number): string {
  if (!seconds || isNaN(seconds) || seconds < 0) return '0:00';
  const mins = Math.floor(seconds / 60);
  const secs = Math.floor(seconds % 60);
  return `${mins}:${secs.toString().padStart(2, '0')}`;
}

export function downloadBlob(blob: Blob, filename: string): void {
  const url = URL.createObjectURL(blob);
  const a = document.createElement('a');
  a.href = url;
  a.download = filename;
  document.body.appendChild(a);
  a.click();
  setTimeout(() => {
    document.body.removeChild(a);
    URL.revokeObjectURL(url);
  }, 100);
}

/**
 * Exports playlist to industry-standard Extended M3U8 format.
 * Compatible with VLC, Foobar2000, Apple Music, Android/iOS players.
 */
export function exportPlaylistToM3U8(playlistName: string, tracks: Track[]): void {
  const cleanName = (playlistName || 'Playlist').replace(/[<>:"/\\|?*]/g, '_');
  const lines: string[] = [
    '#EXTM3U',
    `#PLAYLIST:${cleanName}`,
  ];

  for (const track of tracks) {
    const duration = Math.round(track.duration || 0);
    const artist = track.artist || 'Unknown Artist';
    const title = track.title || 'Untitled Track';
    const streamUrl = resolveTrackUrl(track);

    lines.push(`#EXTINF:${duration},${artist} - ${title}`);
    lines.push(streamUrl);
  }

  const content = lines.join('\n');
  const blob = new Blob([content], { type: 'application/x-mpegurl;charset=utf-8' });
  downloadBlob(blob, `${cleanName}.m3u8`);
}

/**
 * Exports playlist as a clean JSON backup manifest.
 * Can be used to restore or migrate playlists across MELØ devices.
 */
export function exportPlaylistToJson(playlist: { name: string; description?: string; tracks: Track[] }): void {
  const cleanName = (playlist.name || 'Playlist').replace(/[<>:"/\\|?*]/g, '_');
  const exportPayload = {
    app: 'MELØ',
    version: '2.0.0',
    exportedAt: new Date().toISOString(),
    playlist: {
      name: playlist.name,
      description: playlist.description || '',
      trackCount: playlist.tracks?.length || 0,
      tracks: (playlist.tracks || []).map((t, idx) => ({
        position: idx + 1,
        id: getTrackId(t),
        providerTrackId: t.providerTrackId || t.id,
        title: t.title,
        artist: t.artist,
        album: t.album,
        duration: t.duration,
        albumArt: t.albumArt,
        provider: t.provider || 'youtube',
      })),
    },
  };

  const content = JSON.stringify(exportPayload, null, 2);
  const blob = new Blob([content], { type: 'application/json;charset=utf-8' });
  downloadBlob(blob, `${cleanName}_backup.json`);
}

/**
 * Exports playlist as a clean plain text tracklist.
 */
export function exportPlaylistToText(playlistName: string, tracks: Track[]): void {
  const cleanName = (playlistName || 'Playlist').replace(/[<>:"/\\|?*]/g, '_');
  const lines: string[] = [
    `🎵 MELØ Playlist: ${cleanName}`,
    `Total Tracks: ${tracks.length}`,
    `Exported: ${new Date().toLocaleDateString()}`,
    '─'.repeat(40),
    '',
  ];

  tracks.forEach((track, idx) => {
    const num = (idx + 1).toString().padStart(2, '0');
    const artist = track.artist || 'Unknown Artist';
    const title = track.title || 'Untitled Track';
    const dur = formatDuration(track.duration);
    lines.push(`${num}. ${artist} — ${title} [${dur}]`);
  });

  const content = lines.join('\n');
  const blob = new Blob([content], { type: 'text/plain;charset=utf-8' });
  downloadBlob(blob, `${cleanName}_tracklist.txt`);
}

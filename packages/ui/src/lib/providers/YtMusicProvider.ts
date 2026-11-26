import { Innertube, UniversalCache } from 'youtubei.js';
import type { Track } from '../../store/usePlayerStore';
import type { ArtistData, AlbumData, MusicSuggestion } from '../../hooks/queries';
import { deduplicateTracks, normalizeTrackTitle } from '../trackDeduplication';

// Custom Tauri Fetch for youtubei.js to bypass CORS
const getTauriFetch = (): typeof fetch | undefined => {
  if (typeof window !== 'undefined' && (window as any).__TAURI_INTERNALS__) {
    return async (input: RequestInfo | URL, init?: RequestInit) => {
      const { fetch: tauriFetch } = await import('@tauri-apps/plugin-http');
      return tauriFetch(input, init);
    };
  }
  return undefined;
};

let ytInstance: Innertube | null = null;

export async function getYTMusicClient() {
  if (ytInstance) return ytInstance;
  try {
    const customFetch = getTauriFetch() || fetch;
    ytInstance = await Innertube.create({
      fetch: customFetch,
      cache: new UniversalCache(false),
      generate_session_locally: true,
    });
    return ytInstance;
  } catch (err) {
    console.error('[YtMusicProvider] Failed to init youtubei.js:', err);
    return null;
  }
}

/**
 * Fetch iTunes high-res album art
 */
export async function getITunesArtwork(query: string): Promise<string | null> {
  try {
    const isTauri = typeof window !== 'undefined' && (window as any).__TAURI_INTERNALS__;
    let smartFetch: any = fetch;
    if (isTauri) {
      try {
        const { fetch: f } = await import('@tauri-apps/plugin-http');
        if (typeof f === 'function') smartFetch = f;
      } catch {}
    }
    const url = `https://itunes.apple.com/search?term=${encodeURIComponent(query)}&media=music&entity=song&limit=1`;
    const res = await smartFetch(url);
    if (res.ok) {
      const data = await res.json();
      if (data && data.results && data.results.length > 0) {
        const art = data.results[0].artworkUrl100;
        if (art) return art.replace('100x100bb', '600x600bb');
      }
    }
  } catch {}
  return null;
}

function upgradeYtThumbnail(url: string | undefined): string {
  if (!url) return '';
  // Convert standard YTM small thumbnails into pristine 1200x1200 studio covers
  return url.replace(/([=\/])[ws]\d+-h\d+-?[a-zA-Z0-9_-]*/, '$1w1200-h1200-l90-rj');
}

export async function searchNativeYtMusicSongs(query: string): Promise<Track[]> {
  if (typeof window !== 'undefined' && ((window as any).__TAURI_INTERNALS__ || (window as any).__TAURI__)) {
    try {
      const { invoke } = await import('@tauri-apps/api/core');
      const results = await invoke<any[]>('search_ytmusic_native', { query });
      if (Array.isArray(results) && results.length > 0) {
        return results.map((r) => ({
          id: r.id || `yt-${r.videoId}`,
          providerTrackId: r.providerTrackId || `yt-${r.videoId}`,
          provider: 'youtube' as const,
          title: r.title,
          artist: r.artist,
          album: r.album || r.title,
          albumArt: upgradeYtThumbnail(r.albumArt) || r.albumArt || '',
          duration: Number(r.duration) || 0,
          source: 'youtube' as const,
        }));
      }
    } catch (e) {
      console.warn('[YtMusicProvider] search_ytmusic_native failed:', e);
    }
  }
  return [];
}

export class YtMusicProvider {
  /**
   * Official YouTube Music Search Suggestions (Autocomplete)
   */
  public static async getSearchSuggestions(query: string): Promise<MusicSuggestion[]> {
    const yt = await getYTMusicClient();
    if (!yt || !query || query.trim().length < 2) return [];

    try {
      const suggestions: MusicSuggestion[] = [];
      const cleanQ = query.trim();

      // 1. Primary: Official YouTube Music Search Suggestions
      try {
        const sections = await yt.music.getSearchSuggestions(cleanQ);
        if (Array.isArray(sections)) {
          for (const section of sections as any[]) {
            const contents = section?.contents || [];
            for (const item of contents) {
              if (item?.type === 'SearchSuggestion' && item.suggestion) {
                const text = item.suggestion.toString().trim();
                if (text && !suggestions.some((s) => s.type === 'query' && s.text.toLowerCase() === text.toLowerCase())) {
                  suggestions.push({ type: 'query', text });
                }
              } else if (item?.type === 'MusicResponsiveListItem') {
                const id = item.id || item.video_id;
                const title = item.title?.toString() || item.name?.toString() || '';
                const artist = item.artists?.map((a: any) => a.name).join(', ') || item.author?.name || item.author?.toString() || item.subtitle?.toString() || 'Artist';
                if (id && title && !suggestions.some((s) => s.type === 'song' && s.id === id)) {
                  suggestions.push({
                    type: 'song',
                    id,
                    title,
                    artist,
                  });
                }
              }
            }
          }
        }
      } catch (ytmErr) {
        console.debug('[YtMusicProvider] ytm search suggestions skipped:', ytmErr);
      }

      // 2. Fallback: General YouTube search suggestions
      if (suggestions.length === 0) {
        try {
          const gen = await yt.getSearchSuggestions(cleanQ);
          if (Array.isArray(gen)) {
            for (const text of gen.slice(0, 8)) {
              if (text && typeof text === 'string' && !suggestions.some((s) => s.type === 'query' && s.text.toLowerCase() === text.toLowerCase())) {
                suggestions.push({ type: 'query', text: text.trim() });
              }
            }
          }
        } catch {}
      }

      return suggestions;
    } catch (err) {
      console.warn('[YtMusicProvider] getSearchSuggestions error:', err);
      return [];
    }
  }

  /**
   * Search Songs via YTM (Comprehensive: includes both official label tracks & video audio releases)
   */
  public static async searchSongs(query: string, limit = 25): Promise<Track[]> {
    const nativeSongsPromise = searchNativeYtMusicSongs(query);
    const yt = await getYTMusicClient();
    if (!yt) {
      const nativeOnly = await nativeSongsPromise;
      return deduplicateTracks(nativeOnly, limit);
    }
    
    try {
      // Option 1: Official studio master songs only (no video audio intros, dialogue, or video stills)
      const [nativeSongs, songRes] = await Promise.all([
        nativeSongsPromise,
        yt.music.search(query, { type: 'song' }).catch(() => null),
      ]);

      const rawItems: any[] = [
        ...((songRes as any)?.songs?.contents || (Array.isArray(songRes?.contents) && (songRes.contents[0] as any)?.contents) || (Array.isArray(songRes?.contents) ? songRes.contents : [])),
      ];

      // Query expansion: if studio songs are sparse, search clean query without noisy words
      if (rawItems.length < 10) {
        try {
          const cleanQ = query
            .replace(/\[[^\]]*\]|\([^\)]*\)/g, ' ')
            .replace(/\b(by|feat\.?|ft\.?|from|official\s+audio|lyrics?|full\s+song)\b/gi, ' ')
            .replace(/[-_–—|:/\\]/g, ' ')
            .replace(/\s+/g, ' ')
            .trim();
          if (cleanQ && cleanQ.toLowerCase() !== query.toLowerCase().trim()) {
            const expRes = await yt.music.search(cleanQ, { type: 'song' }).catch(() => null);
            const expSongs = (expRes as any)?.songs?.contents || (Array.isArray(expRes?.contents) && (expRes.contents[0] as any)?.contents) || (Array.isArray(expRes?.contents) ? expRes.contents : []);
            if (Array.isArray(expSongs)) {
              rawItems.push(...expSongs);
            }
          }
        } catch {}
      }

      const tracks: Track[] = [];

      for (let i = 0; i < rawItems.length; i++) {
        const item: any = rawItems[i];
        if (!item.id && !item.video_id) continue;
        const id = item.id || item.video_id;
        
        const artistsStr = item.artists?.map((a: any) => a.name).join(', ') || item.author?.name || item.author?.toString() || item.short_byline?.text || '';
        const titleStr = item.title?.text || item.title?.toString() || item.name?.toString() || (typeof item.title === 'string' ? item.title : '') || '';
        if (!titleStr) continue;

        let durSec = 180;
        if (item.duration?.seconds) {
          durSec = item.duration.seconds;
        } else if (typeof item.duration === 'string') {
          const parts = item.duration.split(':').map(Number);
          if (parts.length === 2) durSec = parts[0] * 60 + parts[1];
          else if (parts.length === 3) durSec = parts[0] * 3600 + parts[1] * 60 + parts[2];
        }

        const thumbs = item.thumbnails || item.thumbnail || [];
        const rawThumb = Array.isArray(thumbs) && thumbs.length > 0
          ? (thumbs[thumbs.length - 1]?.url || thumbs[0]?.url)
          : (typeof thumbs === 'string' ? thumbs : '');

        tracks.push({
          id,
          providerTrackId: id,
          provider: 'youtubei',
          title: titleStr,
          artist: artistsStr || 'Artist',
          album: item.album?.name || '',
          albumArt: upgradeYtThumbnail(rawThumb),
          duration: durSec,
        });

        if (tracks.length >= limit * 2) break;
      }

      const combined = [...nativeSongs, ...tracks];
      return deduplicateTracks(combined, limit);
    } catch (err) {
      console.error('[YtMusicProvider] searchSongs error:', err);
      const fallbackNative = await nativeSongsPromise.catch(() => []);
      return deduplicateTracks(fallbackNative, limit);
    }
  }

  public static async searchTracks(query: string, limit = 25): Promise<Track[]> {
    return this.searchSongs(query, limit);
  }

  /**
   * Search Categorized via YTM (Comprehensive Songs, Music Videos, Artists, Albums)
   */
  public static async searchCategorized(query: string, filter = 'all'): Promise<any> {
    const isSongs = filter === 'all' || filter === 'song' || filter === 'songs';
    const isArtists = filter === 'all' || filter === 'artist' || filter === 'artists';
    const isAlbums = filter === 'all' || filter === 'album' || filter === 'albums';
    const isPlaylists = filter === 'all' || filter === 'playlist' || filter === 'playlists';

    const nativeSongsPromise = isSongs ? searchNativeYtMusicSongs(query) : Promise.resolve([]);
    const yt = await getYTMusicClient();
    if (!yt) {
      const nativeOnly = await nativeSongsPromise;
      return {
        songs: isSongs ? deduplicateTracks(nativeOnly, 35) : [],
        artists: [],
        albums: [],
        playlists: [],
        podcasts: []
      };
    }

    try {
      // Parallel searches across requested categories
      const [nativeSongs, songRes, artistRes, albumRes, playlistRes] = await Promise.all([
        nativeSongsPromise,
        isSongs ? yt.music.search(query, { type: 'song' }).catch(() => null) : Promise.resolve(null),
        isArtists ? yt.music.search(query, { type: 'artist' }).catch(() => null) : Promise.resolve(null),
        isAlbums ? yt.music.search(query, { type: 'album' }).catch(() => null) : Promise.resolve(null),
        isPlaylists ? yt.music.search(query, { type: 'playlist' }).catch(() => null) : Promise.resolve(null),
      ]);

      const rawSongItems: any[] = isSongs ? [
        ...((songRes as any)?.songs?.contents || (Array.isArray(songRes?.contents) && (songRes.contents[0] as any)?.contents) || (Array.isArray(songRes?.contents) ? songRes.contents : [])),
      ] : [];

      // Query expansion: if studio songs are sparse, search clean query without noisy words
      if (isSongs && rawSongItems.length < 8) {
        try {
          const cleanQ = query
            .replace(/\[[^\]]*\]|\([^\)]*\)/g, ' ')
            .replace(/\b(by|feat\.?|ft\.?|from|official\s+audio|lyrics?|full\s+song)\b/gi, ' ')
            .replace(/[-_–—|:/\\]/g, ' ')
            .replace(/\s+/g, ' ')
            .trim();
          if (cleanQ && cleanQ.toLowerCase() !== query.toLowerCase().trim()) {
            const expRes = await yt.music.search(cleanQ, { type: 'song' }).catch(() => null);
            const expSongs = (expRes as any)?.songs?.contents || (Array.isArray(expRes?.contents) && (expRes.contents[0] as any)?.contents) || (Array.isArray(expRes?.contents) ? expRes.contents : []);
            if (Array.isArray(expSongs)) {
              rawSongItems.push(...expSongs);
            }
          }
        } catch {}
      }

      const rawSongs: Track[] = [];
      if (isSongs) {
        for (const item of rawSongItems) {
          const id = item.id || item.video_id;
          if (!id) continue;
          const title = item.title?.text || item.title?.toString() || item.name?.toString() || (typeof item.title === 'string' ? item.title : '') || '';
          if (!title) continue;

          const artist = item.artists?.map((a: any) => a.name).join(', ') || item.author?.name || item.author || '';
          const thumbs = item.thumbnails || item.thumbnail || [];
          const rawThumb = Array.isArray(thumbs) && thumbs.length > 0
            ? (thumbs[thumbs.length - 1]?.url || thumbs[0]?.url)
            : (typeof thumbs === 'string' ? thumbs : '');

          let durSec = 180;
          if (item.duration?.seconds) {
            durSec = item.duration.seconds;
          } else if (typeof item.duration === 'string') {
            const parts = item.duration.split(':').map(Number);
            if (parts.length === 2) durSec = parts[0] * 60 + parts[1];
          }

          rawSongs.push({
            id,
            providerTrackId: id,
            provider: 'youtubei',
            title,
            artist: artist || 'Artist',
            album: item.album?.name || '',
            albumArt: upgradeYtThumbnail(rawThumb),
            duration: durSec,
          });
        }
      }

      const songs = isSongs ? deduplicateTracks([...nativeSongs, ...rawSongs], 35) : [];

      const artists: any[] = [];
      if (isArtists) {
        const aItems = (artistRes as any)?.artists?.contents || (Array.isArray(artistRes?.contents) && (artistRes.contents[0] as any)?.contents) || [];
        for (const item of aItems.slice(0, 10) as any[]) {
          if (!item.id) continue;
          artists.push({
            id: item.id,
            name: item.name,
            thumbnail: upgradeYtThumbnail(item.thumbnails?.[item.thumbnails.length - 1]?.url),
          });
        }
      }

      const albums: any[] = [];
      if (isAlbums) {
        const alItems = (albumRes as any)?.albums?.contents || (Array.isArray(albumRes?.contents) && (albumRes.contents[0] as any)?.contents) || [];
        for (const item of alItems.slice(0, 10) as any[]) {
          if (!item.id) continue;
          albums.push({
            id: item.id,
            title: item.title,
            year: item.year || '2024',
            thumbnail: upgradeYtThumbnail(item.thumbnails?.[item.thumbnails.length - 1]?.url),
          });
        }
      }

      const playlists: any[] = [];
      if (isPlaylists) {
        const pItems = (playlistRes as any)?.playlists?.contents || (Array.isArray(playlistRes?.contents) && (playlistRes.contents[0] as any)?.contents) || [];
        for (const item of pItems.slice(0, 10) as any[]) {
          if (!item.id) continue;
          const pTitle = item.title?.text || item.title?.toString() || item.name?.toString() || '';
          if (!pTitle) continue;
          playlists.push({
            id: item.id,
            title: pTitle,
            author: item.author?.name || item.author?.toString() || 'Community Curator',
            itemCount: item.song_count || `${item.item_count || '25'} songs`,
            thumbnail: upgradeYtThumbnail(item.thumbnails?.[item.thumbnails.length - 1]?.url),
          });
        }
      }

      let topResult: any = undefined;
      if (isArtists && !isSongs && artists[0]) {
        topResult = {
          type: 'artist',
          id: artists[0].id,
          name: artists[0].name,
          thumbnail: artists[0].thumbnail,
        };
      } else if (isAlbums && !isSongs && albums[0]) {
        topResult = {
          type: 'album',
          id: albums[0].id,
          title: albums[0].title,
          thumbnail: albums[0].thumbnail,
        };
      } else if (songs[0]) {
        topResult = {
          type: 'song',
          id: songs[0].id,
          title: songs[0].title,
          artist: songs[0].artist,
          thumbnail: songs[0].albumArt,
          providerTrackId: songs[0].providerTrackId,
          duration: songs[0].duration,
        };
      }

      return {
        topResult,
        songs,
        artists,
        albums,
        playlists,
        podcasts: []
      };
    } catch (e) {
      console.warn('YtMusicProvider searchCategorized err', e);
      return { songs: [], artists: [], albums: [], playlists: [], podcasts: [] };
    }
  }

  /**
   * Get Artist via YTM
   */
  public static async getArtist(artistId: string): Promise<ArtistData | null> {
    const yt = await getYTMusicClient();
    if (!yt) return null;

    try {
      let realArtistId = artistId;
      if (!artistId.startsWith('UC')) {
        const search = await yt.music.search(artistId, { type: 'artist' });
        const artistItems = (search as any)?.artists?.contents || (Array.isArray(search?.contents) && (search.contents[0] as any)?.contents) || [];
        const artistItem: any = artistItems[0];
        if (artistItem && artistItem.id) {
          realArtistId = artistItem.id;
        }
      }

      if (!realArtistId.startsWith('UC')) return null;

      const artistPage = await yt.music.getArtist(realArtistId);
      if (!artistPage) return null;

      const rawTopSongs: Track[] = [];
      const topSongsShelf = artistPage.sections.find((s: any) => s.title === 'Songs' || s.title?.text === 'Songs');
      const songsList = topSongsShelf?.contents || [];
      
      for (const song of songsList as any[]) {
        rawTopSongs.push({
          id: song.id,
          providerTrackId: song.id,
          provider: 'youtubei',
          title: song.title || '',
          artist: song.artists?.map((a: any) => a.name).join(', ') || artistPage.header?.title?.text || '',
          album: song.album?.name || '',
          albumArt: upgradeYtThumbnail(song.thumbnails?.[song.thumbnails.length - 1]?.url),
          duration: song.duration?.seconds || 180,
        });
      }
      const topSongs = deduplicateTracks(rawTopSongs, 15);

      const albums: any[] = [];
      const singles: any[] = [];
      
      const albumsShelf = artistPage.sections.find((s: any) => s.title === 'Albums' || s.title?.text === 'Albums');
      const singlesShelf = artistPage.sections.find((s: any) => s.title === 'Singles' || s.title?.text === 'Singles');

      if (albumsShelf?.contents) {
        for (const a of albumsShelf.contents.slice(0, 10) as any[]) {
          albums.push({
            id: a.id,
            title: a.title,
            year: a.year || '2024',
            thumbnail: upgradeYtThumbnail(a.thumbnails?.[a.thumbnails.length - 1]?.url),
            type: 'album',
          });
        }
      }

      if (singlesShelf?.contents) {
        for (const s of singlesShelf.contents.slice(0, 10) as any[]) {
          singles.push({
            id: s.id,
            title: s.title,
            year: s.year || '2024',
            thumbnail: upgradeYtThumbnail(s.thumbnails?.[s.thumbnails.length - 1]?.url),
            type: 'single',
          });
        }
      }

      return {
        id: realArtistId,
        name: (artistPage.header as any)?.title?.text || artistId,
        subscribers: (artistPage.header as any)?.subscribers?.text || 'Verified Artist',
        description: (artistPage.header as any)?.description?.text || '',
        thumbnail: upgradeYtThumbnail((artistPage.header as any)?.thumbnails?.[(artistPage.header as any)?.thumbnails.length - 1]?.url) || topSongs[0]?.albumArt || '',
        topSongs,
        albums,
        singles,
      };

    } catch (err) {
      console.error('[YtMusicProvider] getArtist error:', err);
      return null;
    }
  }

  /**
   * Get Album via YTM
   */
  public static async getAlbum(albumId: string): Promise<AlbumData | null> {
    const yt = await getYTMusicClient();
    if (!yt) return null;

    try {
      const albumPage = await yt.music.getAlbum(albumId);
      if (!albumPage) return null;

      const tracks: Track[] = [];
      const items = albumPage.contents || [];

      for (const song of items as any[]) {
        tracks.push({
          id: song.id,
          providerTrackId: song.id,
          provider: 'youtubei',
          title: song.title || '',
          artist: song.artists?.map((a: any) => a.name).join(', ') || (albumPage.header as any)?.author?.name || '',
          album: (albumPage.header as any)?.title?.text || '',
          albumArt: upgradeYtThumbnail((albumPage.header as any)?.thumbnails?.[(albumPage.header as any)?.thumbnails.length - 1]?.url),
          duration: song.duration?.seconds || 180,
        });
      }

      return {
        id: albumId,
        title: (albumPage.header as any)?.title?.text || 'Album',
        artist: (albumPage.header as any)?.author?.name || 'Artist',
        year: (albumPage.header as any)?.year || '2024',
        thumbnail: upgradeYtThumbnail((albumPage.header as any)?.thumbnails?.[(albumPage.header as any)?.thumbnails.length - 1]?.url),
        trackCount: tracks.length,
        tracks,
      };
    } catch (err) {
      console.error('[YtMusicProvider] getAlbum error:', err);
      return null;
    }
  }

  /**
   * Fetch Infinite DJ / Up Next Related Songs via YouTube Music
   * Replicates InnerTubeMusicApi.fetchRelatedSongs from developer mode app
   */
  public static async getUpNext(seed: string | Track, limit = 50): Promise<Track[]> {
    const yt = await getYTMusicClient();
    if (!yt) return [];

    try {
      let targetVideoId = '';
      let seedArtist = '';
      let seedTitle = '';

      if (typeof seed === 'string') {
        targetVideoId = seed.trim();
      } else if (seed) {
        targetVideoId = seed.providerTrackId || seed.id || '';
        seedArtist = seed.artist || '';
        seedTitle = seed.title || '';
      }

      // If seed is not a standard 11-char video ID, resolve video ID via search
      if (!targetVideoId || targetVideoId.length !== 11 || targetVideoId.includes(' ')) {
        const query = `${seedTitle} ${seedArtist}`.trim() || targetVideoId;
        if (query) {
          const search = await yt.music.search(query, { type: 'song' });
          const items = (search as any)?.songs?.contents || (Array.isArray(search?.contents) && (search.contents[0] as any)?.contents) || [];
          if (items[0]?.id) {
            targetVideoId = items[0].id;
          }
        }
      }

      if (!targetVideoId || targetVideoId.length !== 11) {
        if (seedArtist || seedTitle) {
          return await this.searchSongs(`${seedArtist || seedTitle}`, limit);
        }
        return [];
      }

      const upNext = await yt.music.getUpNext(targetVideoId);
      const items = (upNext?.contents || []) as any[];
      const tracks: Track[] = [];
      const cleanSeedTitle = normalizeTrackTitle(seedTitle);

      for (const item of items) {
        if (!item.video_id || item.video_id === targetVideoId) continue;
        const artist = (Array.isArray(item.artists) ? item.artists.map((a: any) => a.name).join(', ') : '') || item.author?.name || item.author || '';
        const title = item.title?.text || (typeof item.title === 'string' ? item.title : '') || item.title?.runs?.[0]?.text || '';
        
        // Skip identical song versions to seed track
        if (cleanSeedTitle && normalizeTrackTitle(title) === cleanSeedTitle) {
          continue;
        }

        const thumbs = item.thumbnails || item.thumbnail || [];
        const rawThumb = (Array.isArray(thumbs) && thumbs.length > 0)
          ? (thumbs[0]?.url || thumbs[thumbs.length - 1]?.url || '')
          : (typeof thumbs === 'string' ? thumbs : '');

        tracks.push({
          id: item.video_id,
          providerTrackId: item.video_id,
          provider: 'youtubei',
          title,
          artist,
          album: item.album?.name || '',
          albumArt: upgradeYtThumbnail(rawThumb),
          duration: item.duration?.seconds || 180,
          isAutoplay: true,
        });

        if (tracks.length >= limit) break;
      }

      if (tracks.length === 0 && (seedArtist || seedTitle)) {
        return await this.searchSongs(`${seedArtist || seedTitle}`, limit);
      }

      return deduplicateTracks(tracks, limit);
    } catch (err) {
      console.warn('[YtMusicProvider] getUpNext error:', err);
      if (typeof seed !== 'string' && (seed?.artist || seed?.title)) {
        return await this.searchSongs(`${seed.artist || seed.title}`, limit);
      }
      return [];
    }
  }
}


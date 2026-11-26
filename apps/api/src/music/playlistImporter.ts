import { Injectable, Logger } from '@nestjs/common';
import { JSDOM } from 'jsdom';

export interface ImportedTrack {
  title: string;
  artist: string;
  albumArt?: string;
  duration?: number;
}

export interface ImportedPlaylist {
  title: string;
  author: string;
  thumbnail: string;
  tracks: ImportedTrack[];
}

@Injectable()
export class PlaylistImporterService {
  private readonly logger = new Logger(PlaylistImporterService.name);
  private readonly DESKTOP_UA =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/128.0.0.0 Safari/537.36';

  async importFromUrl(url: string): Promise<ImportedPlaylist> {
    try {
      const cleanUrl = url.trim();
      const isSpotify = cleanUrl.includes('spotify.com') || cleanUrl.includes('spotify.link');
      const isAppleMusic = cleanUrl.includes('music.apple.com');
      const isYouTube = cleanUrl.includes('youtube.com') || cleanUrl.includes('youtu.be');

      if (isSpotify) {
        return await this.importFromSpotify(cleanUrl);
      } else if (isAppleMusic) {
        return await this.importFromAppleMusic(cleanUrl);
      } else if (isYouTube) {
        return await this.importFromYouTube(cleanUrl);
      }

      throw new Error('Unsupported URL. Please provide a Spotify, Apple Music, or YouTube playlist link.');
    } catch (error: any) {
      this.logger.error(`Import failed for ${url}: ${error.message}`);
      throw error;
    }
  }

  /**
   * Keyless Spotify Embed Importer:
   * Scrapes https://open.spotify.com/embed/playlist/<id> or /embed/album/<id>
   * Reads the __NEXT_DATA__ JSON tree containing all track metadata without needing Spotify API keys.
   */
  private async importFromSpotify(url: string): Promise<ImportedPlaylist> {
    // 1. Extract playlist or album ID
    const match = url.match(/(?:playlist|album)[\/:]([a-zA-Z0-9]+)/);
    const isAlbum = url.includes('/album/');
    const id = match ? match[1] : null;

    const embedUrl = id
      ? `https://open.spotify.com/embed/${isAlbum ? 'album' : 'playlist'}/${id}`
      : url;

    this.logger.log(`Fetching Spotify embed: ${embedUrl}`);
    const res = await fetch(embedUrl, {
      headers: {
        'User-Agent': this.DESKTOP_UA,
        'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
        'Accept-Language': 'en-US,en;q=0.9',
      },
    });

    if (!res.ok) {
      throw new Error(`Spotify returned HTTP ${res.status}: ${res.statusText}`);
    }

    const html = await res.text();
    const tracks: ImportedTrack[] = [];
    let title = 'Spotify Playlist';
    let author = 'Spotify';
    let thumbnail = '';

    // Look for __NEXT_DATA__ script payload
    const nextDataMatch = html.match(/<script id="__NEXT_DATA__" type="application\/json">([\s\S]*?)<\/script>/);
    if (nextDataMatch && nextDataMatch[1]) {
      try {
        const nextData = JSON.parse(nextDataMatch[1]);
        const entity =
          nextData?.props?.pageProps?.state?.data?.entity ||
          nextData?.props?.pageProps?.entity ||
          nextData?.props?.pageProps;

        if (entity) {
          title = entity.name || entity.title || title;
          author = entity.owner?.display_name || entity.author || author;
          thumbnail = entity.coverArt?.sources?.[0]?.url || entity.images?.[0]?.url || '';

          // Track list parsing
          const rawTracks =
            entity.trackList ||
            entity.tracks?.items ||
            entity.tracks ||
            [];

          for (const raw of rawTracks) {
            const trackObj = raw.track || raw;
            const trackTitle = trackObj.name || trackObj.title;
            if (!trackTitle) continue;

            let artistName = 'Unknown Artist';
            if (Array.isArray(trackObj.artists)) {
              artistName = trackObj.artists.map((a: any) => a.name).filter(Boolean).join(', ');
            } else if (trackObj.artist) {
              artistName = trackObj.artist;
            } else if (typeof trackObj.subtitle === 'string') {
              artistName = trackObj.subtitle;
            }

            const trackArt =
              trackObj.album?.images?.[0]?.url ||
              trackObj.coverArt?.sources?.[0]?.url ||
              thumbnail;

            const durationSec = trackObj.duration_ms
              ? Math.round(trackObj.duration_ms / 1000)
              : trackObj.duration;

            tracks.push({
              title: trackTitle.trim(),
              artist: artistName.trim(),
              albumArt: trackArt,
              duration: durationSec,
            });
          }
        }
      } catch (e: any) {
        this.logger.warn(`Failed parsing Spotify __NEXT_DATA__: ${e.message}`);
      }
    }

    // Fallback: If __NEXT_DATA__ yielded nothing, parse via JSDOM Open Graph & ld+json
    if (tracks.length === 0) {
      const dom = new JSDOM(html);
      const doc = dom.window.document;
      title = doc.querySelector('meta[property="og:title"]')?.getAttribute('content') || title;
      thumbnail = doc.querySelector('meta[property="og:image"]')?.getAttribute('content') || thumbnail;

      const scripts = doc.querySelectorAll('script[type="application/ld+json"]');
      for (const script of scripts) {
        if (!script.textContent) continue;
        try {
          const data = JSON.parse(script.textContent);
          const processEntity = (ent: any) => {
            if (ent['@type'] === 'MusicPlaylist' || ent['@type'] === 'MusicAlbum') {
              title = ent.name || title;
              if (Array.isArray(ent.track)) {
                for (const t of ent.track) {
                  let artist = 'Unknown Artist';
                  if (t.byArtist) {
                    artist = Array.isArray(t.byArtist)
                      ? t.byArtist.map((a: any) => a.name).join(', ')
                      : t.byArtist.name || artist;
                  }
                  tracks.push({
                    title: t.name,
                    artist,
                    albumArt: t.image || thumbnail,
                  });
                }
              }
            }
          };
          if (Array.isArray(data)) data.forEach(processEntity);
          else processEntity(data);
        } catch {
          // ignore
        }
      }
    }

    return { title, author, thumbnail, tracks };
  }

  /**
   * Keyless Apple Music Importer:
   * Scrapes public Apple Music web pages via desktop User-Agent
   * Reads the serialized-server-data hydration payload for complete tracklists.
   */
  private async importFromAppleMusic(url: string): Promise<ImportedPlaylist> {
    this.logger.log(`Fetching Apple Music playlist: ${url}`);
    const res = await fetch(url, {
      headers: {
        'User-Agent': this.DESKTOP_UA,
        'Accept-Language': 'en-US,en;q=0.9',
      },
    });

    if (!res.ok) {
      throw new Error(`Apple Music returned HTTP ${res.status}: ${res.statusText}`);
    }

    const html = await res.text();
    const tracks: ImportedTrack[] = [];
    let title = 'Apple Music Playlist';
    let author = 'Apple Music';
    let thumbnail = '';

    // 1. Try serialized-server-data hydration script
    const serializedMatch = html.match(/<script id="serialized-server-data" type="application\/json">([\s\S]*?)<\/script>/);
    if (serializedMatch && serializedMatch[1]) {
      try {
        const parsed = JSON.parse(serializedMatch[1]);
        const walk = (node: any) => {
          if (!node || typeof node !== 'object') return;
          if (node.title && (node.artistName || node.curatorName)) {
            const trackTitle = typeof node.title === 'string' ? node.title : node.name;
            const artist = node.artistName || node.curatorName || 'Unknown Artist';
            const art = node.artwork?.url
              ? node.artwork.url.replace('{w}x{h}bb', '600x600bb')
              : thumbnail;
            if (trackTitle && !tracks.some((t) => t.title === trackTitle && t.artist === artist)) {
              tracks.push({
                title: trackTitle,
                artist,
                albumArt: art,
                duration: node.durationInMillis ? Math.round(node.durationInMillis / 1000) : undefined,
              });
            }
          }
          for (const key of Object.keys(node)) {
            walk(node[key]);
          }
        };
        walk(parsed);
      } catch (e: any) {
        this.logger.warn(`Failed parsing Apple Music serialized data: ${e.message}`);
      }
    }

    // 2. Open-Graph metadata fallback
    const dom = new JSDOM(html);
    const doc = dom.window.document;
    title = doc.querySelector('meta[property="og:title"]')?.getAttribute('content') || title;
    thumbnail = doc.querySelector('meta[property="og:image"]')?.getAttribute('content') || thumbnail;

    // 3. schema.org ld+json fallback if tracks is still empty
    if (tracks.length === 0) {
      const scripts = doc.querySelectorAll('script[type="application/ld+json"]');
      for (const script of scripts) {
        if (!script.textContent) continue;
        try {
          const data = JSON.parse(script.textContent);
          if (data['@type'] === 'MusicPlaylist' && Array.isArray(data.track)) {
            for (const t of data.track) {
              tracks.push({
                title: t.name,
                artist: t.byArtist?.name || 'Unknown Artist',
                albumArt: thumbnail,
              });
            }
          }
        } catch {
          // ignore
        }
      }
    }

    return { title, author, thumbnail, tracks };
  }

  /**
   * YouTube Playlist Importer:
   * Extracts playlist items from YouTube Music / YouTube playlist links.
   */
  private async importFromYouTube(url: string): Promise<ImportedPlaylist> {
    const urlObj = new URL(url);
    const listId = urlObj.searchParams.get('list');
    if (!listId) {
      throw new Error('Invalid YouTube playlist URL: missing "list" parameter.');
    }

    const { getAlbumDetails } = await import('../scraper/youtubeScraper.js');
    const albumDetails = await getAlbumDetails('VL' + listId);

    if (!albumDetails) {
      throw new Error(`Failed to resolve YouTube playlist for ID ${listId}`);
    }

    const tracks: ImportedTrack[] = (albumDetails.tracks || []).map((t: any) => ({
      title: t.title,
      artist: t.artist || albumDetails.artist || 'Unknown Artist',
      albumArt: t.thumbnail || albumDetails.thumbnail || '',
      duration: t.duration,
    }));

    return {
      title: albumDetails.title || 'YouTube Playlist',
      author: albumDetails.artist || 'YouTube',
      thumbnail: albumDetails.thumbnail || '',
      tracks,
    };
  }
}

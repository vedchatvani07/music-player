import {
  Controller,
  Get,
  Post,
  Body,
  Query,
  Param,
  BadRequestException,
  UseGuards,
  Request as Req,
  Res,
  UseInterceptors,
} from '@nestjs/common';
import { CacheInterceptor, CacheTTL } from '@nestjs/cache-manager';
import { MusicService } from './music.service';
import { JwtAuthGuard } from '../auth/guards/jwt-auth.guard';
import type { Response, Request } from 'express';
import { Readable } from 'node:stream';
import {
  YtDlpDaemonService,
  keepAliveAgent,
  ANDROID_HEADERS,
} from './ytdlp-daemon.service';
import { PlaylistImporterService } from './playlistImporter';

@Controller('music')
export class MusicController {
  constructor(
    private readonly musicService: MusicService,
    private readonly ytDlp: YtDlpDaemonService,
    private readonly playlistImporter: PlaylistImporterService,
  ) {}

  // ── Endpoints ───────────────────────────────────────────────────────────────

  @Get('search')
  @UseInterceptors(CacheInterceptor)
  @CacheTTL(3600000)
  async search(@Query('q') query: string, @Query('type') type?: string) {
    if (!query)
      throw new BadRequestException('Query parameter "q" is required');

    // If a specific category or 'all' is requested
    if (type && ['all', 'song', 'album', 'artist', 'playlist'].includes(type)) {
      const data = await this.musicService.searchCategorized(
        query,
        type as any,
      );

      // Speculative instant prefetch for top search result on server
      try {
        const anyData = data as any;
        const topSongId =
          anyData?.topResult?.type === 'song' && anyData?.topResult?.providerTrackId
            ? anyData?.topResult?.providerTrackId
            : anyData?.songs?.[0]?.providerTrackId;

        if (topSongId) {
          this.ytDlp.prefetch(topSongId);
        }
      } catch {}

      return { success: true, data };
    }

    const data = await this.musicService.searchTracks(query);

    // Only prefetch the #1 top match so daemon queue remains completely clear for user hover/click
    if (data?.length && data[0]?.providerTrackId) {
      this.ytDlp.prefetch(data[0].providerTrackId);
    }

    return { success: true, data };
  }

  @Get('jiosaavn/search')
  async searchJioSaavn(
    @Query('q') query: string,
    @Query('limit') limit?: string,
  ) {
    if (!query) throw new BadRequestException('Query parameter "q" is required');
    const data = await this.musicService.searchJioSaavn(
      query,
      limit ? parseInt(limit, 10) : 15,
    );
    return { success: true, data };
  }

  @Get('archive/search')
  async searchArchive(
    @Query('q') query: string,
    @Query('limit') limit?: string,
  ) {
    if (!query) throw new BadRequestException('Query parameter "q" is required');
    const data = await this.musicService.searchArchive(
      query,
      limit ? parseInt(limit, 10) : 15,
    );
    return { success: true, data };
  }

  @Get('itunes/search')
  async searchItunes(
    @Query('q') query: string,
    @Query('limit') limit?: string,
  ) {
    if (!query) throw new BadRequestException('Query parameter "q" is required');
    const data = await this.musicService.searchItunes(
      query,
      limit ? parseInt(limit, 10) : 15,
    );
    return { success: true, data };
  }

  @Get('itunes/artwork')
  async getItunesArtwork(
    @Query('title') title: string,
    @Query('artist') artist?: string,
  ) {
    if (!title) throw new BadRequestException('Query parameter "title" is required');
    const artworkUrl = await this.musicService.getItunesArtwork(title, artist);
    return { success: true, data: { artworkUrl } };
  }

  @Get('artist/:id')
  @UseInterceptors(CacheInterceptor)
  @CacheTTL(3600000)
  async getArtist(@Param('id') id: string) {
    if (!id) throw new BadRequestException('Artist ID is required');
    const data = (await this.musicService.getArtist(id)) as any;
    if (data?.topSongs?.length) {
      const ids = data.topSongs
        .map((s: any) => s.providerTrackId)
        .filter(Boolean);
      this.ytDlp.prefetchBatch(ids);
    }
    return { success: true, data };
  }

  @Get('album/:id')
  @UseInterceptors(CacheInterceptor)
  @CacheTTL(3600000)
  async getAlbum(@Param('id') id: string) {
    if (!id) throw new BadRequestException('Album ID is required');
    const data = (await this.musicService.getAlbum(id)) as any;
    if (data?.tracks?.length) {
      const ids = data.tracks
        .map((t: any) => t.providerTrackId)
        .filter(Boolean);
      this.ytDlp.prefetchBatch(ids);
    }
    return { success: true, data };
  }

  @Get('track/:provider/:id')
  async getTrack(@Param('provider') provider: string, @Param('id') id: string) {
    return {
      success: true,
      data: await this.musicService.getTrack(provider, id),
    };
  }

  @UseGuards(JwtAuthGuard)
  @Get('stream/:provider/:id')
  async getStreamUrl(
    @Param('provider') provider: string,
    @Param('id') id: string,
    @Req() req: any,
  ) {
    return {
      success: true,
      data: await this.musicService.getStreamUrl(provider, id, req.user._id),
    };
  }

  @Get('suggest')
  async getSuggestions(@Query('q') query: string) {
    if (!query || query.trim().length < 2) return { success: true, data: [] };
    try {
      const { getClient } = await import('../scraper/youtubeScraper.js');
      const yt = await getClient();
      const sections = await yt.music.getSearchSuggestions(query);

      const textSuggestions: Array<{ type: 'query'; text: string }> = [];
      const songSuggestions: Array<{
        type: 'song';
        id: string;
        title: string;
        artist: string;
      }> = [];

      for (const section of sections) {
        if (!section.contents) continue;
        for (const item of section.contents) {
          const anyItem = item as any;
          if (item.type === 'SearchSuggestion') {
            const text =
              anyItem.suggestion?.toString?.() || anyItem.query || '';
            if (text) textSuggestions.push({ type: 'query', text });
          } else if (item.type === 'MusicResponsiveListItem') {
            const id = anyItem.id;
            const title = anyItem.title?.toString?.() || '';
            const artist =
              anyItem.artists?.map((a: any) => a.name).join(', ') || '';
            if (id && title)
              songSuggestions.push({ type: 'song', id, title, artist });
          }
        }
      }

      return {
        success: true,
        data: [...textSuggestions.slice(0, 5), ...songSuggestions.slice(0, 4)],
      };
    } catch {
      return { success: true, data: [] };
    }
  }

  @Get('proxy/image')
  async proxyImage(@Query('url') url: string, @Res() res: Response) {
    if (!url) throw new BadRequestException('Query parameter "url" is required');
    try {
      const response = await fetch(url);
      if (!response.ok) {
        res.status(response.status).end();
        return;
      }
      res.setHeader('Content-Type', response.headers.get('content-type') || 'image/jpeg');
      res.setHeader('Access-Control-Allow-Origin', '*');
      res.setHeader('Cross-Origin-Resource-Policy', 'cross-origin');
      res.setHeader('Cache-Control', 'public, max-age=86400');
      const arrayBuffer = await response.arrayBuffer();
      res.send(Buffer.from(arrayBuffer));
    } catch {
      res.status(500).end();
    }
  }

  @Get('proxy/youtube/:id/prefetch')
  async prefetchYoutubeStream(
    @Param('id') id: string,
    @Query('title') queryTitle?: string,
    @Query('artist') queryArtist?: string,
  ) {
    if (!id) throw new BadRequestException('Missing YouTube ID');

    const existing = this.ytDlp.cache.get(id);
    if (existing?.url) {
      if (!existing.firstChunk) {
        this.ytDlp.bufferFirstChunk(existing).catch(() => {});
      }
      return { success: true, message: 'Already cached in RAM', cached: true };
    }

    // 1. Proactively prefetch primary YouTube stream via daemon
    this.ytDlp.prefetch(id).then(async (entry) => {
      // If YouTube resolution fails, pre-warm JioSaavn fallback immediately
      if (!entry?.url && queryTitle) {
        try {
          const fallback = await this.musicService.resolveFallbackStream(queryTitle, queryArtist);
          if (fallback?.streamUrl) {
            const fbEntry = {
              url: fallback.streamUrl,
              headers: {
                'User-Agent':
                  'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
                Referer: 'https://www.jiosaavn.com/',
              },
              expiresAt: Date.now() + 4 * 60 * 60 * 1000,
            };
            this.ytDlp.cache.set(id, fbEntry);
            this.ytDlp.scheduleSaveCache();
            await this.ytDlp.bufferFirstChunk(fbEntry);
          }
        } catch {}
      }
    }).catch(() => {});

    // 2. Proactively warm fallback metadata cache
    if (queryTitle) {
      this.musicService.resolveFallbackStream(queryTitle, queryArtist).catch(() => {});
    }

    return {
      success: true,
      message: 'Prefetch initiated with dual-tier lookahead',
      cached: this.ytDlp.cache.has(id),
    };
  }

  @Get('proxy/youtube/:id/status')
  async getStreamStatus(@Param('id') id: string) {
    if (!id) throw new BadRequestException('Missing YouTube ID');
    const cached = this.ytDlp.cache.get(id);
    return {
      success: true,
      ready: !!cached?.url,
      hasFirstChunk: !!cached?.firstChunk,
    };
  }

  @Get('resolve/:id')
  async resolveTrackStream(@Param('id') id: string) {
    if (!id) throw new BadRequestException('Missing Track ID');
    const cached = await this.ytDlp.resolve(id, 'HIGH');
    if (cached?.url) {
      return {
        success: true,
        data: {
          streamUrl: cached.url,
          format: 'opus/webm',
          expiresAt: cached.expiresAt,
          hasFirstChunk: !!cached.firstChunk,
          totalLength: cached.totalLength,
          source: 'youtube',
        },
      };
    }

    // Auto-fallback when YouTube fails or rate limits
    try {
      const trackMeta = await this.musicService.getTrack('youtube', id).catch(() => null);
      const title = trackMeta?.title || id;
      const artist = trackMeta?.artist || '';

      const fallback = await this.musicService.resolveFallbackStream(title, artist);
      if (fallback?.streamUrl) {
        return {
          success: true,
          data: {
            streamUrl: fallback.streamUrl,
            format: 'm4a/320k',
            expiresAt: Date.now() + 4 * 3600 * 1000,
            hasFirstChunk: false,
            source: fallback.source,
          },
        };
      }
    } catch {}

    return { success: false, message: 'Stream resolution failed' };
  }

  /**
   * Universal audio streaming handler supporting instant first-chunk RAM dispatch and HTTP Range headers
   */
  private async streamAudioToResponse(
    streamUrl: string,
    headers: Record<string, string>,
    req: Request,
    res: Response,
    _firstChunk?: Buffer,
    _firstChunkHeaders?: Record<string, string>,
    _totalLength?: number,
  ) {
    const upstreamHeaders: Record<string, string> = { ...headers };
    if (req.headers.range) upstreamHeaders['Range'] = req.headers.range;

    const abort = new AbortController();
    req.on('close', () => abort.abort());

    const upstreamRes = await fetch(streamUrl, {
      headers: upstreamHeaders,
      signal: abort.signal,
      // @ts-ignore
      dispatcher: keepAliveAgent,
    });

    if (!upstreamRes.ok && upstreamRes.status !== 206) {
      throw new Error(`Upstream returned ${upstreamRes.status}`);
    }

    res.status(upstreamRes.status);
    upstreamRes.headers.forEach((value, key) => {
      if (
        [
          'content-type',
          'content-length',
          'content-range',
          'accept-ranges',
        ].includes(key.toLowerCase())
      ) {
        res.setHeader(key, value);
      }
    });
    res.setHeader('Access-Control-Allow-Origin', '*');
    res.setHeader('Cross-Origin-Resource-Policy', 'cross-origin');

    if (upstreamRes.body) {
      // @ts-ignore
      const readable = Readable.fromWeb(upstreamRes.body);
      readable.on('error', () => {
        if (!res.headersSent) res.status(500).end();
      });
      readable.pipe(res);
    } else {
      res.end();
    }
  }

  @Get('proxy/youtube/:id')
  async proxyYoutubeStream(
    @Param('id') id: string,
    @Query('title') queryTitle: string,
    @Query('artist') queryArtist: string,
    @Req() req: Request,
    @Res() res: Response,
  ) {
    if (!id) throw new BadRequestException('Missing YouTube ID');

    let title = queryTitle?.trim();
    let artist = queryArtist?.trim() || '';

    // If title wasn't passed in query, try fetching track metadata from service or cache
    if (!title) {
      try {
        const trackMeta = await this.musicService.getTrack('youtube', id).catch(() => null);
        if (trackMeta?.title) {
          title = trackMeta.title;
          artist = trackMeta.artist || artist;
        }
      } catch {}
    }

    try {
      // 1. Instant Cache Check (< 1ms hit)
      let cached: any = this.ytDlp.cache.get(id);
      if (cached?.url) {
        // If googlevideo URL has expired token, drop it immediately
        if (cached.url.includes('googlevideo.com')) {
          const match = cached.url.match(/[?&]expire=(\d+)/);
          if (match && Number(match[1]) * 1000 <= Date.now() + 60000) {
            console.log(`[ProxyYouTube] Expired googlevideo token for ${id}. Evicting from cache.`);
            this.ytDlp.cache.delete(id);
            cached = null;
          }
        }
      }

      // If valid cached URL exists, try streaming it with safety wrapper
      if (cached?.url) {
        try {
          return await this.streamAudioToResponse(
            cached.url,
            cached.headers,
            req,
            res,
            cached.firstChunk,
            cached.firstChunkHeaders,
            cached.totalLength,
          );
        } catch (cachedErr: any) {
          if (res.headersSent) return res.end();
          console.warn(`[ProxyYouTube] Cached URL failed (${cachedErr.message}) for ${id}. Evicting and activating fallback...`);
          this.ytDlp.cache.delete(id);
          cached = null;
        }
      }

      // 2. High-speed Live YouTube Resolution
      let ytResolved: any = null;
      try {
        ytResolved = await this.ytDlp.resolve(id, 'HIGH');
      } catch (ytErr: any) {
        console.warn(`[ProxyYouTube] ytDlp.resolve error for ${id}:`, ytErr?.message || ytErr);
      }

      if (ytResolved?.url) {
        try {
          return await this.streamAudioToResponse(
            ytResolved.url,
            ytResolved.headers,
            req,
            res,
            ytResolved.firstChunk,
            ytResolved.firstChunkHeaders,
            ytResolved.totalLength,
          );
        } catch (liveYtErr: any) {
          if (res.headersSent) return res.end();
          console.warn(`[ProxyYouTube] Live YouTube stream failed (${liveYtErr.message}) for ${id}.`);
        }
      }

      // 3. Multi-Tier Auto-Fallback Pipeline (JioSaavn -> SoundCloud -> Alt YouTube -> Archive)
      if (title) {
        console.log(`[ProxyYouTube] Activating Multi-Tier Fallback for: "${title}" by "${artist}"`);

        // Tier 1: JioSaavn 320kbps CDNs (Global, Pop, Bollywood, Western hits)
        try {
          const fallback = await this.musicService.resolveFallbackStream(title, artist);
          if (fallback?.streamUrl) {
            console.log(`[ProxyYouTube] Tier-1 Fallback Succeeded via JioSaavn for: "${title}"`);
            const fbHeaders = {
              'User-Agent':
                'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
              Referer: 'https://www.jiosaavn.com/',
            };
            const fbEntry = {
              url: fallback.streamUrl,
              headers: fbHeaders,
              expiresAt: Date.now() + 4 * 60 * 60 * 1000,
            };
            this.ytDlp.cache.set(id, fbEntry);
            this.ytDlp.scheduleSaveCache();
            this.ytDlp.bufferFirstChunk(fbEntry).catch(() => {});

            return await this.streamAudioToResponse(
              fallback.streamUrl,
              fbHeaders,
              req,
              res,
            );
          }
        } catch (fbErr: any) {
          if (res.headersSent) return res.end();
          console.warn(`[ProxyYouTube] Tier-1 (JioSaavn) fallback error: ${fbErr.message}`);
        }

        // Tier 2: SoundCloud search resolution (EDM, remixes, phonk, indie)
        try {
          const scQuery = artist ? `${title} ${artist}` : title;
          const scResult = await this.ytDlp.resolveSoundCloud(scQuery, 'HIGH').catch(() => null);
          if (scResult?.url) {
            console.log(`[ProxyYouTube] Tier-2 Fallback Succeeded via SoundCloud for: "${title}"`);
            this.ytDlp.cache.set(id, scResult);
            this.ytDlp.scheduleSaveCache();
            this.ytDlp.bufferFirstChunk(scResult).catch(() => {});

            return await this.streamAudioToResponse(
              scResult.url,
              scResult.headers,
              req,
              res,
              scResult.firstChunk,
              scResult.firstChunkHeaders,
              scResult.totalLength,
            );
          }
        } catch (scErr: any) {
          if (res.headersSent) return res.end();
          console.warn(`[ProxyYouTube] Tier-2 (SoundCloud) fallback error: ${scErr.message}`);
        }

        // Tier 3: Alternate YouTube Video Search
        try {
          const altTracks: any[] = await this.musicService.searchTracks(`${title} ${artist}`).catch(() => []);
          const alt = altTracks.find((t) => t?.providerTrackId && t.providerTrackId !== id);
          if (alt?.providerTrackId) {
            console.log(`[ProxyYouTube] Found alternate YouTube ID: ${alt.providerTrackId} for "${title}"`);
            const altCached = await this.ytDlp.resolve(alt.providerTrackId, 'HIGH').catch(() => null);
            if (altCached?.url) {
              console.log(`[ProxyYouTube] Tier-3 Fallback Succeeded via alternate YouTube video`);
              return await this.streamAudioToResponse(
                altCached.url,
                altCached.headers,
                req,
                res,
                altCached.firstChunk,
                altCached.firstChunkHeaders,
                altCached.totalLength,
              );
            }
          }
        } catch (altErr: any) {
          if (res.headersSent) return res.end();
          console.warn(`[ProxyYouTube] Tier-3 (Alternate YouTube) error: ${altErr.message}`);
        }

        // Tier 4: Internet Archive Fallback
        try {
          const archTracks: any[] = await this.musicService.searchArchive(`${title} ${artist}`, 3).catch(() => []);
          if (archTracks.length > 0 && archTracks[0]?.providerTrackId) {
            const archUrl = await this.musicService.getArchiveStream(archTracks[0].providerTrackId).catch(() => null);
            if (archUrl) {
              console.log(`[ProxyYouTube] Tier-4 Fallback Succeeded via Archive.org for: "${title}"`);
              return await this.streamAudioToResponse(archUrl, { 'User-Agent': 'Mozilla/5.0' }, req, res);
            }
          }
        } catch (archErr: any) {
          if (res.headersSent) return res.end();
          console.warn(`[ProxyYouTube] Tier-4 (Archive) error: ${archErr.message}`);
        }
      }

      throw new Error(
        `Failed to resolve stream URL for "${title || id}" from YouTube or any auto-fallback providers`,
      );
    } catch (err: any) {
      if (err.name === 'AbortError') return res.end();
      console.error('[ProxyYouTube] Streaming error:', err.message);
      if (!res.headersSent) res.status(500).json({ error: err.message });
      else res.end();
    }
  }

  @Get('proxy/jiosaavn/:id')
  async proxyJioSaavnStream(
    @Param('id') id: string,
    @Req() req: Request,
    @Res() res: Response,
  ) {
    if (!id) throw new BadRequestException('Missing JioSaavn ID');
    try {
      const streamUrl = await this.musicService.getJioSaavnStream(id);
      if (!streamUrl) {
        throw new BadRequestException('Could not resolve JioSaavn 320kbps stream URL');
      }

      return this.streamAudioToResponse(
        streamUrl,
        {
          'User-Agent':
            'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
          Referer: 'https://www.jiosaavn.com/',
        },
        req,
        res,
      );
    } catch (err: any) {
      if (err.name === 'AbortError') return res.end();
      if (!res.headersSent) res.status(500).json({ error: err.message });
      else res.end();
    }
  }

  @Get('proxy/archive/:id')
  async proxyArchiveStream(
    @Param('id') id: string,
    @Req() req: Request,
    @Res() res: Response,
  ) {
    if (!id) throw new BadRequestException('Missing Archive Identifier');
    try {
      const streamUrl = await this.musicService.getArchiveStream(id);
      if (!streamUrl) {
        throw new BadRequestException('Could not resolve Internet Archive audio stream');
      }

      return this.streamAudioToResponse(
        streamUrl,
        {
          'User-Agent':
            'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
        },
        req,
        res,
      );
    } catch (err: any) {
      if (err.name === 'AbortError') return res.end();
      if (!res.headersSent) res.status(500).json({ error: err.message });
      else res.end();
    }
  }

  @Get('proxy/soundcloud')
  async proxySoundCloudStream(
    @Query('q') query: string,
    @Req() req: Request,
    @Res() res: Response,
  ) {
    if (!query) throw new BadRequestException('Query "q" is required');
    try {
      const result = await this.ytDlp.resolveSoundCloud(query, 'HIGH');
      if (!result?.url) {
        throw new BadRequestException('Could not resolve SoundCloud stream');
      }

      return this.streamAudioToResponse(
        result.url,
        result.headers,
        req,
        res,
        result.firstChunk,
        result.firstChunkHeaders,
        result.totalLength,
      );
    } catch (err: any) {
      if (err.name === 'AbortError') return res.end();
      if (!res.headersSent) res.status(500).json({ error: err.message });
      else res.end();
    }
  }

  @Get('proxy/bilibili/:bvid')
  async proxyBilibiliStream(
    @Param('bvid') bvid: string,
    @Req() req: Request,
    @Res() res: Response,
  ) {
    if (!bvid) throw new BadRequestException('Missing Bilibili video ID');
    try {
      const result = await this.ytDlp.resolveBilibili(bvid, 'HIGH');
      if (!result?.url) {
        throw new BadRequestException('Could not resolve Bilibili audio stream');
      }

      return this.streamAudioToResponse(
        result.url,
        result.headers,
        req,
        res,
        result.firstChunk,
        result.firstChunkHeaders,
        result.totalLength,
      );
    } catch (err: any) {
      if (err.name === 'AbortError') return res.end();
      if (!res.headersSent) res.status(500).json({ error: err.message });
      else res.end();
    }
  }

  @Get('proxy/niconico/:smid')
  async proxyNiconicoStream(
    @Param('smid') smid: string,
    @Req() req: Request,
    @Res() res: Response,
  ) {
    if (!smid) throw new BadRequestException('Missing Niconico video ID');
    try {
      const result = await this.ytDlp.resolveNiconico(smid, 'HIGH');
      if (!result?.url) {
        throw new BadRequestException('Could not resolve Niconico audio stream');
      }

      return this.streamAudioToResponse(
        result.url,
        result.headers,
        req,
        res,
        result.firstChunk,
        result.firstChunkHeaders,
        result.totalLength,
      );
    } catch (err: any) {
      if (err.name === 'AbortError') return res.end();
      if (!res.headersSent) res.status(500).json({ error: err.message });
      else res.end();
    }
  }

  @Get('lyrics')
  @UseInterceptors(CacheInterceptor)
  @CacheTTL(3600000)
  async getLyrics(
    @Query('track') track: string,
    @Query('artist') artist: string,
    @Query('duration') duration: string,
  ) {
    if (!track || !artist)
      throw new BadRequestException('track and artist are required');
    const durNum = duration ? parseInt(duration, 10) : undefined;
    return {
      success: true,
      data: await this.musicService.getLyrics(track, artist, durNum),
    };
  }

  @Post('playlist/import')
  async importPlaylist(@Body('url') url: string) {
    if (!url) throw new BadRequestException('Playlist URL is required');
    try {
      const data = await this.playlistImporter.importFromUrl(url);
      return { success: true, data };
    } catch (error: any) {
      throw new BadRequestException(error.message || 'Failed to import playlist');
    }
  }
}

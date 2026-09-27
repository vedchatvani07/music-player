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
import { YtDlpDaemonService, keepAliveAgent } from './ytdlp-daemon.service';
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

      // Speculative instant prefetch for top search result on server!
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
  async prefetchYoutubeStream(@Param('id') id: string) {
    if (!id) throw new BadRequestException('Missing YouTube ID');
    this.ytDlp.prefetch(id);
    return {
      success: true,
      message: 'Prefetch initiated',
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
    if (!cached?.url) {
      return { success: false, message: 'Stream resolution failed' };
    }
    return {
      success: true,
      data: {
        streamUrl: cached.url,
        format: 'opus/webm',
        expiresAt: cached.expiresAt,
        hasFirstChunk: !!cached.firstChunk,
        totalLength: cached.totalLength,
      },
    };
  }

  @Get('proxy/youtube/:id')
  async proxyYoutubeStream(
    @Param('id') id: string,
    @Req() req: Request,
    @Res() res: Response,
  ) {
    if (!id) throw new BadRequestException('Missing YouTube ID');

    try {
      // Resolve — instant cache hit if prefetched, otherwise prioritized HIGH in daemon
      const cached = await this.ytDlp.resolve(id, 'HIGH');
      if (!cached?.url) throw new Error('Failed to fetch stream URL');

      const rangeHeader = req.headers.range;

      // ── Instant First-Chunk RAM Dispatch (< 15ms TTFB) ──────────────────────
      // If client requests from byte 0 (or standard initial start), and firstChunk is buffered in RAM:
      if (
        (!rangeHeader ||
          rangeHeader === 'bytes=0-' ||
          rangeHeader.startsWith('bytes=0-')) &&
        cached.firstChunk
      ) {
        const chunkSize = cached.firstChunk.length;
        const total = cached.totalLength || '';

        res.status(206);
        res.setHeader(
          'Content-Type',
          cached.firstChunkHeaders?.['content-type'] || 'audio/webm',
        );
        res.setHeader('Accept-Ranges', 'bytes');
        if (total) {
          res.setHeader('Content-Range', `bytes 0-${total - 1}/${total}`);
          res.setHeader('Content-Length', total);
        }
        res.setHeader('Access-Control-Allow-Origin', '*');
        res.setHeader('Cross-Origin-Resource-Policy', 'cross-origin');

        // Immediately write the first 256 KB from RAM (< 15ms TTFB!)
        res.write(cached.firstChunk);

        // Pipe the remainder of the stream starting from byte `chunkSize`
        const upstreamHeaders: Record<string, string> = {
          ...cached.headers,
          Range: `bytes=${chunkSize}-`,
        };

        const abort = new AbortController();
        req.on('close', () => abort.abort());

        const upstreamRes = await fetch(cached.url, {
          headers: upstreamHeaders,
          signal: abort.signal,
          // @ts-ignore
          dispatcher: keepAliveAgent,
        });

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
        return;
      }

      // ── Standard Range Request with Persistent Keep-Alive Dispatcher ──────────
      const upstreamHeaders: Record<string, string> = { ...cached.headers };
      if (req.headers.range) upstreamHeaders['Range'] = req.headers.range;

      const abort = new AbortController();
      req.on('close', () => abort.abort());

      console.log(
        `[StreamProxy] ${id} | Range: ${req.headers.range ?? 'none'}`,
      );
      const upstreamRes = await fetch(cached.url, {
        headers: upstreamHeaders,
        signal: abort.signal,
        // @ts-ignore
        dispatcher: keepAliveAgent,
      });

      if (!upstreamRes.ok && upstreamRes.status !== 206) {
        console.error(
          `[StreamProxy] Upstream ${upstreamRes.status} for ${id}`,
          {
            urlDomain: new URL(cached.url).hostname,
          },
        );
        // Evict stale entry and let the next request re-fetch
        this.ytDlp.cache.delete(id);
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
    } catch (err: any) {
      if (err.name === 'AbortError') return res.end();
      console.error('Streaming error:', err.message);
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
      if (url.includes('spotify.com') || url.includes('music.apple.com')) {
        const data = await this.playlistImporter.importFromUrl(url);
        return { success: true, data };
      } else if (url.includes('youtube.com') || url.includes('youtu.be')) {
        // Use existing getAlbum method for YouTube playlists if it's a playlist URL
        const urlObj = new URL(url);
        const listId = urlObj.searchParams.get('list');
        if (listId) {
          const data = await this.musicService.getAlbum('VL' + listId);
          return { success: true, data };
        }
        throw new BadRequestException('Invalid YouTube playlist URL');
      } else {
        throw new BadRequestException('Unsupported playlist URL provider');
      }
    } catch (error: any) {
      throw new BadRequestException(error.message || 'Failed to import playlist');
    }
  }
}

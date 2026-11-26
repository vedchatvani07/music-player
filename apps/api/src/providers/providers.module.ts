import { Module } from '@nestjs/common';
import { HttpModule } from '@nestjs/axios';
import { ConfigModule } from '@nestjs/config';
import { CacheModule } from '@nestjs/cache-manager';

import { AudiusService } from './audius/audius.service';
import { JamendoService } from './jamendo/jamendo.service';
import { MusicbrainzService } from './musicbrainz/musicbrainz.service';
import { LrclibService } from './lrclib/lrclib.service';

import { YoutubeService } from './youtube/youtube.service';
import { ItunesService } from './itunes/itunes.service';
import { JioSaavnService } from './jiosaavn/jiosaavn.service';
import { ArchiveService } from './archive/archive.service';

@Module({
  imports: [HttpModule, ConfigModule, CacheModule.register()],
  providers: [
    AudiusService,
    JamendoService,
    MusicbrainzService,
    LrclibService,
    YoutubeService,
    ItunesService,
    JioSaavnService,
    ArchiveService,
  ],
  exports: [
    AudiusService,
    JamendoService,
    MusicbrainzService,
    LrclibService,
    YoutubeService,
    ItunesService,
    JioSaavnService,
    ArchiveService,
  ],
})
export class ProvidersModule {}


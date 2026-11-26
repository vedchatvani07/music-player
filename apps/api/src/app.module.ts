import { Module } from '@nestjs/common';
import { ConfigModule } from '@nestjs/config';
import { ThrottlerModule, ThrottlerGuard } from '@nestjs/throttler';
import { APP_GUARD } from '@nestjs/core';
import { CacheModule } from '@nestjs/cache-manager';
import { AppController } from './app.controller';
import { AppService } from './app.service';
import { DatabaseModule } from './database/database.module';
import { UsersModule } from './users/users.module';
import { EmailModule } from './email/email.module';
import { AuthModule } from './auth/auth.module';
import { ProvidersModule } from './providers/providers.module';
import { MusicModule } from './music/music.module';
import { LyricsModule } from './lyrics/lyrics.module';
import { HistoryModule } from './history/history.module';
import { PlaylistsModule } from './playlists/playlists.module';
import { FavoritesModule } from './favorites/favorites.module';
import { RecommendationsModule } from './recommendations/recommendations.module';
import { JamModule } from './jam/jam.module';

@Module({
  imports: [
    ConfigModule.forRoot({
      isGlobal: true,
      envFilePath: ['../../.env', '.env', '../.env', 'apps/api/.env'],
    }),
    CacheModule.register({
      isGlobal: true,
      ttl: 3600000, // 1 hour
    }),
    ThrottlerModule.forRoot([
      {
        ttl: 60000,
        limit: 100, // Limit each IP to 100 requests per minute max
      },
    ]),
    DatabaseModule,
    UsersModule,
    EmailModule,
    AuthModule,
    ProvidersModule,
    HistoryModule,
    MusicModule,
    PlaylistsModule,
    FavoritesModule,
    LyricsModule,
    RecommendationsModule,
    JamModule,
  ],
  controllers: [AppController],
  providers: [
    AppService,
    {
      provide: APP_GUARD,
      useClass: ThrottlerGuard,
    },
  ],
})
export class AppModule {}

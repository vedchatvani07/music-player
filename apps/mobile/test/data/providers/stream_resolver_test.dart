import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:mobile/core/constants/app_constants.dart';
import 'package:mobile/data/db/app_database.dart';
import 'package:mobile/data/models/download_item.dart';
import 'package:mobile/data/models/track.dart';
import 'package:mobile/data/providers/audio_provider.dart';
import 'package:mobile/data/providers/lossless_addon_provider.dart';
import 'package:mobile/data/providers/stream_resolver.dart';

class _FakeCacheLookup implements StreamCacheLookup {
  _FakeCacheLookup(this.entry);
  final ResolvedStream? entry;

  @override
  Future<ResolvedStream?> getCachedStream(String trackId) async => entry;
}

class _FakeAudioProvider implements AudioSourceProvider {
  _FakeAudioProvider({
    required this.sourceKey,
    this.searchResults = const [],
    this.streamResult,
    this.onResolve,
  });

  @override
  final String sourceKey;
  final List<Track> searchResults;
  final ResolvedStream? streamResult;
  final void Function(AudioQualityPreset quality)? onResolve;

  @override
  Future<List<Track>> search(
    String query, {
    int limit = 20,
    CancelToken? cancelToken,
  }) async => searchResults;

  @override
  Future<ResolvedStream?> resolveStream(
    Track track, {
    required AudioQualityPreset quality,
    CancelToken? cancelToken,
  }) async {
    onResolve?.call(quality);
    return streamResult;
  }
}

class _AddonAdapter implements HttpClientAdapter {
  _AddonAdapter(this.streamUrl);
  final String? streamUrl;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (streamUrl == null) {
      return ResponseBody.fromString('err', 503);
    }
    if (options.path.endsWith('/search')) {
      return ResponseBody.fromString(
        jsonEncode({
          'results': [
            {
              'id': 'a1',
              'title': 'Midnight City',
              'artist': 'M83',
              'durationMs': 243000,
            },
          ],
        }),
        200,
        headers: {
          Headers.contentTypeHeader: [Headers.jsonContentType],
        },
      );
    }
    return ResponseBody.fromString(
      jsonEncode({'url': streamUrl, 'format': 'flac', 'bitrateKbps': 1411}),
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  late AppDatabase db;
  late Directory tempDir;

  const baseTrack = Track(
    id: 'yt:m83',
    title: 'Midnight City',
    artist: 'M83',
    durationMs: 243000,
    source: 'youtube',
    sourceId: 'm83',
  );

  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues(<String, Object>{});
    db = AppDatabase(NativeDatabase.memory());
    tempDir = await Directory.systemTemp.createTemp('melo_resolver_test_');
    await db.tracksDao.upsertTrack(baseTrack);
  });

  tearDown(() async {
    await db.close();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('enforces strict priority: Tier 2 Download > Tier 1 Cache (bypassed by forceRefresh) > Addon > Core', () async {
    final tier2File = File('${tempDir.path}/tier2.m4a')
      ..writeAsBytesSync(const [1, 2, 3]);
    final tier1File = File('${tempDir.path}/tier1.opus')
      ..writeAsBytesSync(const [4, 5, 6]);

    await db.settingsDao.setSetting(
      AppConstants.settingLosslessAddonUrl,
      'https://addon.local',
    );

    final addonProvider = LosslessAddonProvider(
      dio: Dio()..httpClientAdapter = _AddonAdapter('https://addon.local/flac'),
    );
    final coreYoutube = _FakeAudioProvider(
      sourceKey: 'youtube',
      streamResult: const ResolvedStream(
        uri: 'https://yt.example/audio.m4a',
        isLocal: false,
        format: 'm4a',
        bitrateKbps: 128,
        source: 'youtube',
      ),
    );

    // 1. Tier 2 Download exists on disk -> wins over everything
    await db.downloadsDao.upsertDownload(
      DownloadItem(
        trackId: baseTrack.id,
        filePath: tier2File.path,
        format: 'm4a',
        sizeBytes: 3,
        status: DownloadStatus.completed,
        progress: 1.0,
        downloadedAt: DateTime(2026, 12, 9),
      ),
    );

    final resolverWithTier1 = StreamResolver(
      downloadsDao: db.downloadsDao,
      tracksDao: db.tracksDao,
      settingsDao: db.settingsDao,
      cacheLookup: _FakeCacheLookup(
        ResolvedStream(
          uri: tier1File.path,
          isLocal: true,
          format: 'opus',
          bitrateKbps: 160,
          source: 'youtube',
        ),
      ),
      losslessAddon: addonProvider,
      providers: [coreYoutube],
    );

    var resolved = await resolverWithTier1.resolve(baseTrack);
    expect(resolved?.resolvedFromTier, 'tier2_download');
    expect(resolved?.uri, tier2File.path);

    // 2. Delete Tier 2 record -> Tier 1 Cache wins when forceRefresh=false
    await db.downloadsDao.deleteDownload(baseTrack.id);
    resolved = await resolverWithTier1.resolve(baseTrack, forceRefresh: false);
    expect(resolved?.resolvedFromTier, 'tier1_cache');
    expect(resolved?.uri, tier1File.path);

    // 3. Default `high` skips Lossless Addon and resolves straight from YouTube (#1)
    resolved = await resolverWithTier1.resolve(baseTrack, forceRefresh: true);
    expect(resolved?.resolvedFromTier, 'network');
    expect(resolved?.source, 'youtube');

    // 4. Explicit `lossless` quality + forceRefresh=true hits Lossless Addon
    resolved = await resolverWithTier1.resolve(
      baseTrack,
      forceRefresh: true,
      qualityOverride: AudioQualityPreset.lossless,
    );
    expect(resolved?.resolvedFromTier, 'addon');
    expect(resolved?.format, 'flac');

    // 5. Addon returns null/fails -> falls back cleanly to Built-in Core
    final failingAddonResolver = StreamResolver(
      downloadsDao: db.downloadsDao,
      tracksDao: db.tracksDao,
      settingsDao: db.settingsDao,
      cacheLookup: const NoOpStreamCacheLookup(),
      losslessAddon: LosslessAddonProvider(
        dio: Dio()..httpClientAdapter = _AddonAdapter(null),
      ),
      providers: [coreYoutube],
    );
    resolved = await failingAddonResolver.resolve(
      baseTrack,
      qualityOverride: AudioQualityPreset.lossless,
    );
    expect(resolved?.resolvedFromTier, 'network');
    expect(resolved?.uri, 'https://yt.example/audio.m4a');
  });

  test('resolves local files directly and lazily maps spotify_import placeholders +-8s to Core', () async {
    final localFile = File('${tempDir.path}/local_song.flac')
      ..writeAsBytesSync(const [7, 8, 9]);
    final localTrack = Track(
      id: 'local:1',
      title: 'Local Hit',
      artist: 'Indie Artist',
      durationMs: 180000,
      source: 'local',
      sourceId: localFile.path,
      localPath: localFile.path,
    );

    const spotifyTrack = Track(
      id: 'sp:track99',
      title: 'Blinding Lights',
      artist: 'The Weeknd',
      durationMs: 200000,
      source: 'spotify_import',
      sourceId: 'track99',
    );
    await db.tracksDao.upsertTrack(spotifyTrack);

    final coreJio = _FakeAudioProvider(
      sourceKey: 'jiosaavn',
      searchResults: const [
        Track(
          id: 'js:wrong',
          title: 'Blinding Lights',
          artist: 'The Weeknd',
          durationMs: 250000, // outside +-8s
          source: 'jiosaavn',
          sourceId: 'wrong',
        ),
        Track(
          id: 'js:right',
          title: 'Blinding Lights',
          artist: 'The Weeknd',
          durationMs: 202000, // within +-8s
          artworkUrl: 'https://saavn.example/500x500.jpg',
          source: 'jiosaavn',
          sourceId: 'right',
        ),
      ],
      streamResult: const ResolvedStream(
        uri: 'https://saavn.example/320.mp4',
        isLocal: false,
        format: 'm4a',
        bitrateKbps: 320,
        source: 'jiosaavn',
      ),
    );

    AudioQualityPreset? observedQuality;
    final coreYt = _FakeAudioProvider(
      sourceKey: 'youtube',
      onResolve: (q) => observedQuality = q,
    );

    await db.settingsDao.setSetting(
      AppConstants.settingCellularQuality,
      AudioQualityPreset.dataSaver.storageKey,
    );

    final resolver = StreamResolver(
      downloadsDao: db.downloadsDao,
      tracksDao: db.tracksDao,
      settingsDao: db.settingsDao,
      losslessAddon: LosslessAddonProvider(
        dio: Dio()..httpClientAdapter = _AddonAdapter(null),
      ),
      providers: [coreYt, coreJio],
      isWifiConnection: () async => false, // cellular
    );

    final localResolved = await resolver.resolve(localTrack);
    expect(localResolved?.resolvedFromTier, 'local');
    expect(localResolved?.isLocal, isTrue);

    final spotifyResolved = await resolver.resolve(spotifyTrack);
    expect(spotifyResolved?.uri, 'https://saavn.example/320.mp4');

    // Verify lazy persistence back to TracksDao
    final saved = await db.tracksDao.getTrackById(spotifyTrack.id);
    expect(saved?.source, 'jiosaavn');
    expect(saved?.sourceId, 'right');

    // Verify quality preset came from Cellular setting when on cellular
    await resolver.resolve(baseTrack);
    expect(observedQuality, AudioQualityPreset.dataSaver);
  });

  test('routes fresh DB through default external addon URL and disables when explicitly cleared to ""', () async {
    final observedBaseUrls = <String>[];
    final capturingAdapter = Dio()
      ..httpClientAdapter = _CapturingAddonAdapter(
        onRequest: (options) => observedBaseUrls.add('${options.uri.scheme}://${options.uri.host}'),
        streamUrl: 'https://addon.example/song.flac',
      );
    final coreYt = _FakeAudioProvider(
      sourceKey: 'youtube',
      streamResult: const ResolvedStream(
        uri: 'https://yt.example/fallback.m4a',
        isLocal: false,
        format: 'm4a',
        bitrateKbps: 128,
        source: 'youtube',
      ),
    );

    final resolver = StreamResolver(
      downloadsDao: db.downloadsDao,
      tracksDao: db.tracksDao,
      settingsDao: db.settingsDao,
      losslessAddon: LosslessAddonProvider(dio: capturingAdapter),
      providers: [coreYt],
    );

    // 1. Default `high` skips addon; explicit `lossless` uses defaultExternalAddonUrl
    final onHigh = await resolver.resolve(baseTrack);
    expect(onHigh?.source, 'youtube');
    expect(observedBaseUrls, isEmpty);

    final fromDefault = await resolver.resolve(
      baseTrack,
      qualityOverride: AudioQualityPreset.lossless,
    );
    expect(fromDefault?.resolvedFromTier, 'addon');
    expect(observedBaseUrls, contains(AppConstants.defaultExternalAddonUrl));

    // 2. Clearing URL to "" disables addon even in `lossless` and skips directly to Core
    observedBaseUrls.clear();
    await db.settingsDao.setExternalAddonUrl('');
    final afterClear = await resolver.resolve(
      baseTrack,
      forceRefresh: true,
      qualityOverride: AudioQualityPreset.lossless,
    );
    expect(afterClear?.resolvedFromTier, 'network');
    expect(afterClear?.uri, 'https://yt.example/fallback.m4a');
    expect(observedBaseUrls, isEmpty);
  });

  test('respects excludedSources cleanly across lossless_addon, youtube, and jiosaavn', () async {
    final addonProvider = LosslessAddonProvider(
      dio: Dio()..httpClientAdapter = _AddonAdapter('https://addon.local/flac'),
    );
    final coreYt = _FakeAudioProvider(
      sourceKey: 'youtube',
      searchResults: const [
        Track(
          id: 'yt:m83',
          title: 'Midnight City',
          artist: 'M83',
          durationMs: 243000,
          source: 'youtube',
          sourceId: 'm83',
        ),
      ],
      streamResult: const ResolvedStream(
        uri: 'https://yt.example/audio.opus',
        isLocal: false,
        format: 'opus',
        bitrateKbps: 160,
        source: 'youtube',
      ),
    );
    final coreJio = _FakeAudioProvider(
      sourceKey: 'jiosaavn',
      searchResults: const [
        Track(
          id: 'js:m83',
          title: 'Midnight City',
          artist: 'M83',
          durationMs: 243000,
          source: 'jiosaavn',
          sourceId: 'js_m83',
        ),
      ],
      streamResult: const ResolvedStream(
        uri: 'https://jio.example/audio.m4a',
        isLocal: false,
        format: 'm4a',
        bitrateKbps: 320,
        source: 'jiosaavn',
      ),
    );

    final resolver = StreamResolver(
      downloadsDao: db.downloadsDao,
      tracksDao: db.tracksDao,
      settingsDao: db.settingsDao,
      losslessAddon: addonProvider,
      providers: [coreYt, coreJio],
    );

    final noExclusions = await resolver.resolve(
      baseTrack,
      qualityOverride: AudioQualityPreset.lossless,
    );
    expect(noExclusions?.source, 'addon');

    final excludeAddon = await resolver.resolve(
      baseTrack,
      forceRefresh: true,
      qualityOverride: AudioQualityPreset.lossless,
      excludedSources: const {'lossless_addon'},
    );
    expect(excludeAddon?.source, 'youtube');
    expect(excludeAddon?.uri, 'https://yt.example/audio.opus');

    final excludeAddonAndYt = await resolver.resolve(
      baseTrack,
      forceRefresh: true,
      qualityOverride: AudioQualityPreset.lossless,
      excludedSources: const {'lossless_addon', 'youtube'},
    );
    expect(excludeAddonAndYt?.source, 'jiosaavn');
    expect(excludeAddonAndYt?.uri, 'https://jio.example/audio.m4a');
  });

  test('jiosaavn track with multi-artist & (From) tag cascades across youtube and soundcloud when excluded', () async {
    const jioTrack = Track(
      id: 'js:TnHcBrKF',
      title: 'Kesariya (From "Brahmastra")',
      artist: 'Pritam, Arijit Singh, Amitabh Bhattacharya',
      durationMs: 268000,
      source: 'jiosaavn',
      sourceId: 'TnHcBrKF',
    );
    await db.tracksDao.upsertTrack(jioTrack);

    String? capturedYtQuery;
    final coreYt = _FakeAudioProviderWithCapture(
      sourceKey: 'youtube',
      onSearch: (q) => capturedYtQuery = q,
      searchResults: const [
        Track(
          id: 'yt:kesariya',
          title: 'Kesariya',
          artist: 'Arijit Singh',
          durationMs: 269000,
          source: 'youtube',
          sourceId: 'yt_kesariya',
        ),
      ],
      streamResult: const ResolvedStream(
        uri: 'https://yt.example/kesariya.opus',
        isLocal: false,
        format: 'opus',
        bitrateKbps: 160,
        source: 'youtube',
      ),
    );
    final coreSc = _FakeAudioProvider(
      sourceKey: 'soundcloud',
      searchResults: const [
        Track(
          id: 'sc:kesariya',
          title: 'Kesariya',
          artist: 'Arijit Singh',
          durationMs: 268000,
          source: 'soundcloud',
          sourceId: 'sc_kesariya',
        ),
      ],
      streamResult: const ResolvedStream(
        uri: 'https://sc.example/kesariya.mp3',
        isLocal: false,
        format: 'mp3',
        bitrateKbps: 128,
        source: 'soundcloud',
      ),
    );
    final coreJio = _FakeAudioProvider(sourceKey: 'jiosaavn');

    final resolver = StreamResolver(
      downloadsDao: db.downloadsDao,
      tracksDao: db.tracksDao,
      settingsDao: db.settingsDao,
      losslessAddon: LosslessAddonProvider(
        dio: Dio()..httpClientAdapter = _AddonAdapter(null),
      ),
      providers: [coreYt, coreJio, coreSc],
    );

    final ytResolved = await resolver.resolve(
      jioTrack,
      excludedSources: const {'addon', 'lossless_addon', 'jiosaavn'},
    );
    expect(capturedYtQuery, 'Kesariya Pritam');
    expect(ytResolved?.source, 'youtube');
    expect(ytResolved?.uri, 'https://yt.example/kesariya.opus');

    final scResolved = await resolver.resolve(
      jioTrack,
      forceRefresh: true,
      excludedSources: const {'addon', 'lossless_addon', 'jiosaavn', 'youtube'},
    );
    expect(scResolved?.source, 'soundcloud');
    expect(scResolved?.uri, 'https://sc.example/kesariya.mp3');
  });

  test('addon cooldown skips addon after markAddonTemporarilyUnavailable and resets cleanly on clearAddonCooldown', () async {
    var addonCalls = 0;
    final addonDio = Dio()
      ..httpClientAdapter = _CountingAddonAdapter(
        onCall: () => addonCalls++,
        streamUrl: 'https://addon.local/song.flac',
      );
    final coreYt = _FakeAudioProvider(
      sourceKey: 'youtube',
      streamResult: const ResolvedStream(
        uri: 'https://yt.example/audio.opus',
        isLocal: false,
        format: 'opus',
        bitrateKbps: 160,
        source: 'youtube',
      ),
    );

    final resolver = StreamResolver(
      downloadsDao: db.downloadsDao,
      tracksDao: db.tracksDao,
      settingsDao: db.settingsDao,
      losslessAddon: LosslessAddonProvider(dio: addonDio),
      providers: [coreYt],
    );

    // 1. Addon works initially when quality is `lossless`
    final first = await resolver.resolve(
      baseTrack,
      qualityOverride: AudioQualityPreset.lossless,
    );
    expect(first?.source, 'addon');
    expect(addonCalls, 2); // /search + /stream

    // 2. Upstream fails -> mark cooldown -> subsequent tracks skip addon in 0 HTTP calls
    resolver.markAddonTemporarilyUnavailable();
    expect(resolver.isAddonOnCooldown, isTrue);

    final duringCooldown = await resolver.resolve(
      baseTrack,
      forceRefresh: true,
      qualityOverride: AudioQualityPreset.lossless,
    );
    expect(duringCooldown?.source, 'youtube');
    expect(addonCalls, 2);

    // 3. Clearing cooldown re-enables addon resolution
    resolver.clearAddonCooldown();
    expect(resolver.isAddonOnCooldown, isFalse);

    final afterClear = await resolver.resolve(
      baseTrack,
      forceRefresh: true,
      qualityOverride: AudioQualityPreset.lossless,
    );
    expect(afterClear?.source, 'addon');
    expect(addonCalls, greaterThanOrEqualTo(2));
  });

  test('searchAll places YouTube Music (#1) results first ahead of JioSaavn, SoundCloud, and Bandcamp', () async {
    final coreJio = _FakeAudioProvider(
      sourceKey: 'jiosaavn',
      searchResults: const [
        Track(
          id: 'js:1',
          title: 'Starboy',
          artist: 'The Weeknd',
          durationMs: 230000,
          source: 'jiosaavn',
          sourceId: 'js1',
        ),
        Track(
          id: 'js:2',
          title: 'Save Your Tears',
          artist: 'The Weeknd',
          durationMs: 215000,
          source: 'jiosaavn',
          sourceId: 'js2',
        ),
      ],
    );
    final coreYt = _FakeAudioProvider(
      sourceKey: 'youtube',
      searchResults: const [
        Track(
          id: 'yt:1',
          title: 'Starboy',
          artist: 'The Weeknd',
          durationMs: 230000,
          source: 'youtube',
          sourceId: 'yt1',
        ),
        Track(
          id: 'yt:2',
          title: 'Blinding Lights',
          artist: 'The Weeknd',
          durationMs: 200000,
          source: 'youtube',
          sourceId: 'yt2',
        ),
      ],
    );
    final coreBc = _FakeAudioProvider(
      sourceKey: 'bandcamp',
      searchResults: const [
        Track(
          id: 'bc:1',
          title: 'Starboy Acoustic',
          artist: 'Indie Cover',
          durationMs: 190000,
          source: 'bandcamp',
          sourceId: 'https://a.bandcamp.com/track/starboy',
        ),
      ],
    );

    final resolver = StreamResolver(
      downloadsDao: db.downloadsDao,
      tracksDao: db.tracksDao,
      settingsDao: db.settingsDao,
      providers: [coreJio, coreBc, coreYt], // scrambled input order
    );

    final results = await resolver.searchAll('The Weeknd');
    // YouTube tracks are emitted first; secondary sources are interleaved & deduplicated below.
    expect(results.take(2).map((t) => t.id), ['yt:1', 'yt:2']);
    expect(results.skip(2).map((t) => t.id), ['bc:1', 'js:2']);
  });
}

class _FakeAudioProviderWithCapture implements AudioSourceProvider {
  _FakeAudioProviderWithCapture({
    required this.sourceKey,
    required this.onSearch,
    required this.searchResults,
    required this.streamResult,
  });

  @override
  final String sourceKey;
  final void Function(String query) onSearch;
  final List<Track> searchResults;
  final ResolvedStream? streamResult;

  @override
  Future<List<Track>> search(
    String query, {
    int limit = 20,
    CancelToken? cancelToken,
  }) async {
    onSearch(query);
    return searchResults;
  }

  @override
  Future<ResolvedStream?> resolveStream(
    Track track, {
    required AudioQualityPreset quality,
    CancelToken? cancelToken,
  }) async => streamResult;
}

class _CountingAddonAdapter implements HttpClientAdapter {
  _CountingAddonAdapter({
    required this.onCall,
    required this.streamUrl,
  });

  final void Function() onCall;
  final String streamUrl;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    onCall();
    if (options.path.endsWith('/search')) {
      return ResponseBody.fromString(
        jsonEncode({
          'results': [
            {
              'id': 'c1',
              'title': 'Midnight City',
              'artist': 'M83',
              'durationMs': 243000,
            },
          ],
        }),
        200,
        headers: {
          Headers.contentTypeHeader: [Headers.jsonContentType],
        },
      );
    }
    return ResponseBody.fromString(
      jsonEncode({'url': streamUrl, 'format': 'flac', 'bitrateKbps': 1411}),
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

class _CapturingAddonAdapter implements HttpClientAdapter {
  _CapturingAddonAdapter({
    required this.onRequest,
    required this.streamUrl,
  });

  final void Function(RequestOptions options) onRequest;
  final String streamUrl;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    onRequest(options);
    if (options.path.endsWith('/search')) {
      return ResponseBody.fromString(
        jsonEncode({
          'results': [
            {
              'id': 'def-1',
              'title': 'Midnight City',
              'artist': 'M83',
              'durationMs': 243000,
            },
          ],
        }),
        200,
        headers: {
          Headers.contentTypeHeader: [Headers.jsonContentType],
        },
      );
    }
    return ResponseBody.fromString(
      jsonEncode({'url': streamUrl, 'format': 'flac', 'bitrateKbps': 1411}),
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

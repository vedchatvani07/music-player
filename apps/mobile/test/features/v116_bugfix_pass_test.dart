import 'dart:async';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:mobile/audio/audio_session_setup.dart';
import 'package:mobile/audio/audio_telemetry.dart';
import 'package:mobile/audio/cache_manager.dart';
import 'package:mobile/audio/melo_audio_handler.dart';
import 'package:mobile/audio/playback_session_store.dart';
import 'package:mobile/core/recommendations/recommendation_engine.dart';
import 'package:mobile/core/startup/safe_startup.dart';
import 'package:mobile/data/db/app_database.dart';
import 'package:mobile/data/integrations/sponsorblock_service.dart';
import 'package:mobile/data/lyrics/lrclib_service.dart';
import 'package:mobile/data/models/track.dart';
import 'package:mobile/data/providers/audio_provider.dart';
import 'package:mobile/data/providers/innertube_provider.dart';
import 'package:mobile/data/providers/lossless_addon_provider.dart';
import 'package:mobile/data/providers/po_token_service.dart';
import 'package:mobile/data/providers/stream_resolver.dart';
import 'package:mobile/data/services/fresh_finds_service.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

class _FakeDeck implements MeloAudioPlayer {
  final StreamController<PlaybackEvent> _eventCtrl =
      StreamController<PlaybackEvent>.broadcast();
  final StreamController<PlayerException> _errorCtrl =
      StreamController<PlayerException>.broadcast();
  final StreamController<Duration> _positionCtrl =
      StreamController<Duration>.broadcast();
  final StreamController<Duration?> _durationCtrl =
      StreamController<Duration?>.broadcast();
  final StreamController<bool> _playingCtrl =
      StreamController<bool>.broadcast();
  final StreamController<ProcessingState> _procCtrl =
      StreamController<ProcessingState>.broadcast();
  final StreamController<int?> _sessionIdCtrl =
      StreamController<int?>.broadcast();

  bool _playing = false;
  ProcessingState _processingState = ProcessingState.idle;
  Duration _position = Duration.zero;
  Duration? _duration;
  double _speed = 1.0;

  @override
  Stream<PlaybackEvent> get playbackEventStream => _eventCtrl.stream;
  @override
  Stream<PlayerException> get errorStream => _errorCtrl.stream;
  @override
  Stream<Duration> get positionStream => _positionCtrl.stream;
  @override
  Stream<Duration?> get durationStream => _durationCtrl.stream;
  @override
  Stream<bool> get playingStream => _playingCtrl.stream;
  @override
  Stream<ProcessingState> get processingStateStream => _procCtrl.stream;
  @override
  Stream<int?> get androidAudioSessionIdStream => _sessionIdCtrl.stream;
  @override
  bool get playing => _playing;
  @override
  ProcessingState get processingState => _processingState;
  @override
  Duration get position => _position;
  @override
  Duration get bufferedPosition => Duration.zero;
  @override
  Duration? get duration => _duration;
  @override
  double get speed => _speed;
  @override
  int? get androidAudioSessionId => 42;

  @override
  Future<Duration?> setResolvedSource(
    ResolvedStream stream, {
    required MediaItem mediaItem,
    Duration initialPosition = Duration.zero,
  }) async {
    // Simulate just_audio dropping `playing` to false while it loads.
    _playing = false;
    _playingCtrl.add(false);
    _processingState = ProcessingState.loading;
    _procCtrl.add(ProcessingState.loading);
    _position = initialPosition;
    _duration = mediaItem.duration ?? const Duration(minutes: 3);
    _processingState = ProcessingState.ready;
    _procCtrl.add(ProcessingState.ready);
    _durationCtrl.add(_duration);
    _positionCtrl.add(_position);
    return _duration;
  }

  @override
  Future<void> play() async {
    _playing = true;
    _playingCtrl.add(true);
  }

  @override
  Future<void> pause() async {
    _playing = false;
    _playingCtrl.add(false);
  }

  @override
  Future<void> stop() async {
    _playing = false;
    _processingState = ProcessingState.idle;
    _playingCtrl.add(false);
    _procCtrl.add(ProcessingState.idle);
  }

  @override
  Future<void> seek(Duration position) async {
    _position = position;
    _positionCtrl.add(position);
  }

  @override
  Future<void> setVolume(double volume) async {}
  @override
  Future<void> setSpeed(double speed) async {
    _speed = speed;
  }

  void emitCompleted() {
    _playing = false;
    _processingState = ProcessingState.completed;
    _playingCtrl.add(false);
    _procCtrl.add(ProcessingState.completed);
  }

  void emitBuffering() {
    _playing = false;
    _processingState = ProcessingState.buffering;
    _playingCtrl.add(false);
    _procCtrl.add(ProcessingState.buffering);
  }

  @override
  Future<void> dispose() async {
    await _eventCtrl.close();
    await _errorCtrl.close();
    await _positionCtrl.close();
    await _durationCtrl.close();
    await _playingCtrl.close();
    await _procCtrl.close();
    await _sessionIdCtrl.close();
  }
}

class _CallbackProvider implements AudioSourceProvider {
  _CallbackProvider(this._onResolve);
  final Future<ResolvedStream?> Function(
    Track track,
    AudioQualityPreset quality,
    CancelToken? cancelToken,
  ) _onResolve;

  @override
  String get sourceKey => 'youtube';
  @override
  Future<List<Track>> search(
    String query, {
    int limit = 20,
    CancelToken? cancelToken,
  }) async => const [];
  @override
  Future<ResolvedStream?> resolveStream(
    Track track, {
    required AudioQualityPreset quality,
    CancelToken? cancelToken,
  }) => _onResolve(track, quality, cancelToken);
}

class _StubHttpAdapter implements HttpClientAdapter {
  @override
  void close({bool force = false}) {}
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (options.uri.path.contains('skipSegments')) {
      return ResponseBody.fromString('[]', 200);
    }
    return ResponseBody.fromString('FAKE_AUDIO_BYTES', 200);
  }
}

class _RecordingAudioSession implements AudioSession {
  final List<bool> setActiveCalls = [];
  @override
  dynamic noSuchMethod(Invocation invocation) {
    if (invocation.memberName == #setActive) {
      setActiveCalls.add(invocation.positionalArguments.first as bool);
      return Future<bool>.value(true);
    }
    return null;
  }

  @override
  Future<void> configure(AudioSessionConfiguration configuration) async {}
  @override
  Stream<AudioInterruptionEvent> get interruptionEventStream =>
      const Stream.empty();
  @override
  Stream<void> get becomingNoisyEventStream => const Stream.empty();
}

class _HandlerHarness {
  _HandlerHarness({
    required this.db,
    required this.deck,
    required this.handler,
    required this.session,
    required this.rootDir,
  });
  final AppDatabase db;
  final _FakeDeck deck;
  final MeloAudioHandler handler;
  final _RecordingAudioSession session;
  final Directory rootDir;

  Future<void> dispose() async {
    await handler.dispose();
    await db.close();
    try {
      if (rootDir.existsSync()) rootDir.deleteSync(recursive: true);
    } catch (_) {}
  }
}

Future<_HandlerHarness> _createHarness({
  Duration pauseCleanupDuration = const Duration(seconds: 25),
  Future<ResolvedStream?> Function(
    Track track,
    AudioQualityPreset quality,
    CancelToken? cancelToken,
  )? onResolve,
}) async {
  final root = await Directory.systemTemp.createTemp('melo_v116_test_');
  final tempDir = Directory(p.join(root.path, 'tmp'))..createSync();
  final docsDir = Directory(p.join(root.path, 'docs'))..createSync();
  final db = AppDatabase(NativeDatabase.memory());
  final dio = Dio()..httpClientAdapter = _StubHttpAdapter();
  final deck = _FakeDeck();
  final session = _RecordingAudioSession();
  final resolver = StreamResolver(
    downloadsDao: db.downloadsDao,
    tracksDao: db.tracksDao,
    settingsDao: db.settingsDao,
    losslessAddon: LosslessAddonProvider(dio: dio),
    providers: [
      _CallbackProvider(
        onResolve ??
            (track, quality, cancelToken) async => ResolvedStream(
              uri: 'https://example.com/${track.id}.m4a',
              isLocal: false,
              format: 'm4a',
              bitrateKbps: 256,
              source: 'youtube',
            ),
      ),
    ],
    isWifiConnection: () async => true,
  );
  final lrclib = LrclibService(dio: dio, lyricsDao: db.lyricsDao);
  final cacheManager = CacheManager(
    dio: dio,
    downloadsDao: db.downloadsDao,
    tracksDao: db.tracksDao,
    settingsDao: db.settingsDao,
    lrclibService: lrclib,
    resolveForDownload: (
      track, {
      qualityOverride,
      forceRefresh = false,
      excludedSources = const <String>{},
      cancelToken,
    }) => resolver.resolve(
      track,
      qualityOverride: qualityOverride,
      forceRefresh: forceRefresh,
      excludedSources: excludedSources,
      cancelToken: cancelToken,
    ),
    tempDirProvider: () async => tempDir,
    docsDirProvider: () async => docsDir,
  );
  final sponsorBlock = SponsorBlockService(
    dio: dio,
    settingsDao: db.settingsDao,
  );
  final telemetry = AudioTelemetry(
    channel: const EventChannel('com.melo.mobile/v116_telemetry'),
    hasRecordAudioPermission: () async => false,
  );
  final sessionSetup = AudioSessionSetup(
    isPlaying: () => deck.playing,
    onPause: () => deck.pause(),
    onResume: () => deck.play(),
    onVolumeChange: deck.setVolume,
    session: session,
  );
  final handler = MeloAudioHandler(
    player: deck,
    streamResolver: resolver,
    cacheManager: cacheManager,
    tracksDao: db.tracksDao,
    libraryDao: db.libraryDao,
    sponsorBlockService: sponsorBlock,
    audioTelemetry: telemetry,
    audioSessionSetup: sessionSetup,
    playbackSessionStore: InMemoryPlaybackSessionStore(),
    pauseCleanupDuration: pauseCleanupDuration,
  );
  await handler.initialize();
  return _HandlerHarness(
    db: db,
    deck: deck,
    handler: handler,
    session: session,
    rootDir: root,
  );
}

Track _track(String id, String title, String artist, {int? year}) => Track(
  id: 'yt:$id',
  title: title,
  artist: artist,
  durationMs: 210000,
  source: 'youtube',
  sourceId: id,
  releaseYear: year,
);

class _FakeInnerTube extends InnerTubeProvider {
  _FakeInnerTube(this.onSearch) : super(verifyStreamBytes: false);

  final Future<List<Track>> Function(String query, String gl, String hl)
  onSearch;
  final List<({String query, String gl, String hl})> calls = [];

  @override
  Future<List<Track>> searchStudioAudioRegional(
    String query, {
    int limit = 10,
    CancelToken? cancelToken,
    String gl = 'US',
    String hl = 'en',
  }) async {
    calls.add((query: query, gl: gl, hl: hl));
    return onSearch(query, gl, hl);
  }

  @override
  Future<int?> lookupTrackReleaseYear({
    required String title,
    required String artist,
    String gl = 'US',
    String hl = 'en',
    CancelToken? cancelToken,
  }) async => 1990;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('v1.1.6 Bug 1 — no splash freeze', () {
    test('main.dart never awaits Activity-bound SystemChrome before runApp', () {
      final source = File('lib/main.dart').readAsStringSync();
      expect(source.contains('await SystemChrome.setPreferredOrientations'), isFalse);
      expect(source.contains('await SystemChrome.setEnabledSystemUIMode'), isFalse);
      expect(source.contains('await SystemChrome.setSystemUIOverlayStyle'), isFalse);
      expect(source.contains('guardedStartupStep'), isTrue);
      final manifest = File(
        'android/app/src/main/AndroidManifest.xml',
      ).readAsStringSync();
      expect(manifest.contains('android:screenOrientation="portrait"'), isTrue);
    });

    test('guardedStartupStep falls back on throw and timeout', () async {
      expect(
        await guardedStartupStep<int>(
          'throws',
          () async => throw StateError('plugin failed'),
          fallback: 7,
        ),
        7,
      );
      expect(
        await guardedStartupStep<int>(
          'hangs',
          () => Completer<int>().future,
          fallback: 9,
          timeout: const Duration(milliseconds: 20),
        ),
        9,
      );
      expect(
        await guardedStartupStep<int>(
          'ok',
          () async => 3,
          fallback: 0,
        ),
        3,
      );
    });

    test('SingleFlightGuard runs AudioService-style init once and resets on error', () async {
      var runs = 0;
      final guard = SingleFlightGuard<String>();
      Future<String> action() async {
        runs++;
        await Future<void>.delayed(const Duration(milliseconds: 10));
        return 'handler';
      }

      final results = await Future.wait([
        guard.run(action),
        guard.run(action),
        guard.run(action),
      ]);
      expect(runs, 1);
      expect(results, ['handler', 'handler', 'handler']);

      final failing = SingleFlightGuard<int>();
      await expectLater(
        failing.run(() async => throw StateError('boom')),
        throwsStateError,
      );
      expect(await failing.run(() async => 5), 5);
    });

    test('MainActivity and PoTokenMinter use safe app context, main looper, Throwable guards, once-only reply', () {
      final minter = File(
        'android/app/src/main/kotlin/com/melo/mobile/PoTokenMinter.kt',
      ).readAsStringSync();
      expect(minter.contains('applicationContext'), isTrue);
      expect(minter.contains('MutableContextWrapper'), isTrue);
      expect(minter.contains('Looper.getMainLooper()'), isTrue);
      expect(minter.contains('AtomicBoolean'), isTrue);
      expect(minter.contains('catch (_: Throwable)'), isTrue);
      expect(minter.contains('WebView(activity)'), isFalse);
      final activity = File(
        'android/app/src/main/kotlin/com/melo/mobile/MainActivity.kt',
      ).readAsStringSync();
      expect(activity.contains('PoTokenMinter(applicationContext)'), isTrue);
      expect(activity.contains('com.melo.mobile/system'), isTrue);
    });

    test('PoTokenService converts native errors to null without throwing', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      var calls = 0;
      final service = PoTokenService(
        sharedPreferencesFactory: SharedPreferences.getInstance,
        nativeInvoker: (visitor, video, timeout) async {
          calls++;
          if (calls == 1) {
            throw StateError('Reply already submitted');
          }
          return null;
        },
      );
      expect(
        await service.mintToken(visitorData: 'v', videoId: 'a'),
        isNull,
      );
      expect(await service.getOrMintGvsToken(visitorData: 'v', videoId: 'b'), isNull);
      expect(calls, 2);
    });
  });

  group('v1.1.6 Bug 2 — continuous background playback', () {
    test('playbackState.playing stays true across queue load and track-to-track transition', () async {
      final harness = await _createHarness();
      addTearDown(harness.dispose);
      final states = <PlaybackState>[];
      final sub = harness.handler.playbackState.listen(states.add);
      addTearDown(sub.cancel);

      final a = _track('a', 'First Song', 'Artist One');
      final b = _track('b', 'Second Song', 'Artist Two');
      await harness.handler.playQueue([a, b]);
      expect(harness.handler.playbackState.value.playing, isTrue);

      states.clear();
      harness.deck.emitCompleted();
      await Future<void>.delayed(const Duration(milliseconds: 80));

      expect(states, isNotEmpty);
      expect(
        states.every((s) => s.playing),
        isTrue,
        reason: 'playing must never flash false during transitions',
      );
      expect(harness.handler.playbackState.value.playing, isTrue);
      expect(harness.handler.currentTrack?.id, b.id);
    });

    test('stall recovery keeps playing true and reports buffering while re-resolving', () async {
      final harness = await _createHarness();
      addTearDown(harness.dispose);
      final states = <PlaybackState>[];
      final sub = harness.handler.playbackState.listen(states.add);
      addTearDown(sub.cancel);

      await harness.handler.playQueue([
        _track('a', 'Stall Song', 'Artist One'),
        _track('b', 'Next Song', 'Artist Two'),
      ]);
      states.clear();
      harness.deck.emitBuffering();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await harness.handler.recoverFromMidSongStall(resumeAtMs: 4000);
      await Future<void>.delayed(const Duration(milliseconds: 40));

      expect(states, isNotEmpty);
      expect(states.every((s) => s.playing), isTrue);
      expect(
        states.any((s) => s.processingState == AudioProcessingState.buffering),
        isTrue,
      );
      expect(harness.handler.playbackState.value.playing, isTrue);
    });

    test('pause cleanup timer is cancelled by play and never deactivates AudioSession during playback', () async {
      final harness = await _createHarness(
        pauseCleanupDuration: const Duration(milliseconds: 40),
      );
      addTearDown(harness.dispose);
      await harness.handler.playQueue([_track('a', 'Song', 'Artist')]);
      await harness.handler.pause();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await harness.handler.play();
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(harness.session.setActiveCalls.contains(false), isFalse);

      await harness.handler.pause();
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(harness.session.setActiveCalls.contains(false), isTrue);
    });

    test('AudioSessionSetup duck restores previous user volume and never pauses', () async {
      final volumes = <double>[];
      var userVolume = 0.6;
      var paused = 0;
      final setup = AudioSessionSetup(
        isPlaying: () => true,
        onPause: () async => paused++,
        onResume: () async {},
        onVolumeChange: (v) async {
          volumes.add(v);
          userVolume = v;
        },
        currentVolume: () => userVolume,
      );
      await setup.handleInterruption(
        AudioInterruptionEvent(true, AudioInterruptionType.duck),
      );
      expect(volumes.last, closeTo(0.15, 0.0001));
      expect(paused, 0);
      await setup.handleInterruption(
        AudioInterruptionEvent(false, AudioInterruptionType.duck),
      );
      expect(volumes.last, closeTo(0.6, 0.0001));
      expect(paused, 0);
    });

    test('background reliability settings channel and manifest permissions exist', () {
      final manifest = File(
        'android/app/src/main/AndroidManifest.xml',
      ).readAsStringSync();
      for (final permission in [
        'android.permission.WAKE_LOCK',
        'android.permission.FOREGROUND_SERVICE',
        'android.permission.FOREGROUND_SERVICE_MEDIA_PLAYBACK',
        'android.permission.POST_NOTIFICATIONS',
      ]) {
        expect(manifest.contains(permission), isTrue, reason: permission);
      }
      expect(manifest.contains('android:foregroundServiceType="mediaPlayback"'), isTrue);
      expect(manifest.contains('android:exported="true"'), isTrue);
      final settings = File(
        'lib/features/settings/settings_screen.dart',
      ).readAsStringSync();
      expect(settings.contains('Background Playback Reliability'), isTrue);
      expect(settings.contains('openBatterySettings'), isTrue);
    });
  });

  group('v1.1.6 Bug 3 — Fresh Finds non-empty recovery', () {
    Future<({AppDatabase db, RecommendationEngine engine})> setupEnglish(
      List<String> languages,
    ) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final db = AppDatabase(NativeDatabase.memory());
      final engine = RecommendationEngine(db: db, libraryDao: db.libraryDao);
      await engine.saveTasteProfile(languages: languages, seedArtists: const []);
      return (db: db, engine: engine);
    }

    test('English + Mix broadens queries automatically and returns tracks when strict pass is sparse', () async {
      final ctx = await setupEnglish(const ['English']);
      addTearDown(ctx.db.close);
      final fake = _FakeInnerTube((query, gl, hl) async {
        final isBroad = query.contains('songs hits') ||
            query.contains('popular') ||
            query.contains('trending');
        if (!isBroad) return const <Track>[];
        return [
          _track('b1', 'Modern Indie One', 'Broad Artist One', year: 2024),
          _track('b2', 'Modern Indie Two', 'Broad Artist Two', year: 2023),
          _track('b3', 'Modern Indie Three', 'Broad Artist Three'),
          _track('b4', 'Modern Indie Four', 'Broad Artist Four'),
        ];
      });
      final service = FreshFindsService(
        libraryDao: ctx.db.libraryDao,
        downloadsDao: ctx.db.downloadsDao,
        engine: ctx.engine,
        innerTube: fake,
      );
      final result = await service.loadFreshFinds(
        requestedLanguage: 'English',
        requestedGenre: FreshFindsGenre.mix,
        forceRefresh: true,
      );
      expect(result.tracks.length, greaterThanOrEqualTo(4));
      expect(fake.calls.every((c) => c.gl == 'US' && c.hl == 'en'), isTrue);
      expect(result.tracks.any((t) => t.releaseYear == 2024), isTrue);
      expect(result.usedStaleFallback, isFalse);
    });

    test('Old Songs strict pre-2000 gate never leaks into other genres', () async {
      final ctx = await setupEnglish(const ['English']);
      addTearDown(ctx.db.close);
      final fake = _FakeInnerTube((query, gl, hl) async => [
            _track('modern1', 'Modern Pop One', 'Modern Artist One', year: 2015),
            _track('modern2', 'Modern Pop Two', 'Modern Artist Two', year: 2022),
          ]);
      final service = FreshFindsService(
        libraryDao: ctx.db.libraryDao,
        downloadsDao: ctx.db.downloadsDao,
        engine: ctx.engine,
        innerTube: fake,
      );
      final mix = await service.loadFreshFinds(
        requestedLanguage: 'English',
        requestedGenre: FreshFindsGenre.indie,
        forceRefresh: true,
      );
      expect(mix.tracks.length, 2);

      SharedPreferences.setMockInitialValues(<String, Object>{});
      final old = await service.loadFreshFinds(
        requestedLanguage: 'English',
        requestedGenre: FreshFindsGenre.old,
        forceRefresh: true,
      );
      expect(old.tracks, isEmpty);
    });

    test('ring buffer relaxes before showing an empty shelf on repeat refresh', () async {
      final ctx = await setupEnglish(const ['English']);
      addTearDown(ctx.db.close);
      final fake = _FakeInnerTube((query, gl, hl) async => [
            _track('r1', 'Repeat Song One', 'Repeat Artist One'),
            _track('r2', 'Repeat Song Two', 'Repeat Artist Two'),
            _track('r3', 'Repeat Song Three', 'Repeat Artist Three'),
          ]);
      final service = FreshFindsService(
        libraryDao: ctx.db.libraryDao,
        downloadsDao: ctx.db.downloadsDao,
        engine: ctx.engine,
        innerTube: fake,
      );
      final first = await service.loadFreshFinds(
        requestedLanguage: 'English',
        requestedGenre: FreshFindsGenre.mix,
        forceRefresh: true,
      );
      expect(first.tracks.length, 3);
      final second = await service.loadFreshFinds(
        requestedLanguage: 'English',
        requestedGenre: FreshFindsGenre.mix,
        forceRefresh: true,
      );
      expect(second.tracks.length, 3);
    });

    test('frequently played track returns in relaxation but favorites never do', () async {
      final ctx = await setupEnglish(const ['English']);
      addTearDown(ctx.db.close);
      final played = _track('played', 'Played Song', 'Played Artist');
      final fav = _track('fav', 'Favorite Song', 'Favorite Artist');
      await ctx.db.tracksDao.upsertTrack(played);
      await ctx.db.tracksDao.upsertTrack(fav);
      await ctx.db.libraryDao.recordHistory(trackId: played.id);
      await ctx.db.libraryDao.recordHistory(trackId: played.id);
      await ctx.db.libraryDao.ensureTrackAndToggleFavorite(fav);

      final fake = _FakeInnerTube((query, gl, hl) async => [played, fav]);
      final service = FreshFindsService(
        libraryDao: ctx.db.libraryDao,
        downloadsDao: ctx.db.downloadsDao,
        engine: ctx.engine,
        innerTube: fake,
      );
      final result = await service.loadFreshFinds(
        requestedLanguage: 'English',
        requestedGenre: FreshFindsGenre.mix,
        forceRefresh: true,
      );
      expect(result.tracks.any((t) => t.id == played.id), isTrue);
      expect(result.tracks.any((t) => t.id == fav.id), isFalse);
    });

    test('one failing query does not wipe results from sibling queries', () async {
      final ctx = await setupEnglish(const ['English']);
      addTearDown(ctx.db.close);
      final fake = _FakeInnerTube((query, gl, hl) async {
        if (query.contains('underrated')) {
          throw StateError('query timeout');
        }
        return [
          _track('s1', 'Sibling Song One', 'Sibling Artist One'),
          _track('s2', 'Sibling Song Two', 'Sibling Artist Two'),
          _track('s3', 'Sibling Song Three', 'Sibling Artist Three'),
        ];
      });
      final service = FreshFindsService(
        libraryDao: ctx.db.libraryDao,
        downloadsDao: ctx.db.downloadsDao,
        engine: ctx.engine,
        innerTube: fake,
      );
      final result = await service.loadFreshFinds(
        requestedLanguage: 'English',
        requestedGenre: FreshFindsGenre.mix,
        forceRefresh: true,
      );
      expect(result.tracks.length, 3);
      expect(result.tracks.any((t) => t.id == 'yt:s1'), isTrue);
    });

    test('refresh failure keeps the existing shelf instead of empty state', () async {
      final ctx = await setupEnglish(const ['English']);
      addTearDown(ctx.db.close);
      var fail = false;
      final fake = _FakeInnerTube((query, gl, hl) async {
        if (fail) throw StateError('offline');
        return [
          _track('k1', 'Saved Song One', 'Saved Artist One'),
          _track('k2', 'Saved Song Two', 'Saved Artist Two'),
        ];
      });
      final service = FreshFindsService(
        libraryDao: ctx.db.libraryDao,
        downloadsDao: ctx.db.downloadsDao,
        engine: ctx.engine,
        innerTube: fake,
      );
      final first = await service.loadFreshFinds(
        requestedLanguage: 'English',
        requestedGenre: FreshFindsGenre.mix,
        forceRefresh: true,
      );
      expect(first.tracks.length, 2);
      fail = true;
      final second = await service.loadFreshFinds(
        requestedLanguage: 'English',
        requestedGenre: FreshFindsGenre.mix,
        forceRefresh: true,
      );
      expect(second.tracks.length, 2);
      expect(second.usedStaleFallback, isTrue);
    });

    test('home refresh handlers bust the in-memory Fresh Finds cache', () {
      final home = File('lib/screens/home_screen.dart').readAsStringSync();
      final invalidations = 'invalidateMemoryCache'.allMatches(home).length;
      expect(invalidations, greaterThanOrEqualTo(3));
      expect(home.contains('usedStaleFallback'), isTrue);
    });
  });

  test('version is bumped to 1.0.0+118', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    expect(pubspec, contains('version: 1.0.0+118'));
  });

  test('no temporary debug prints exist in mobile lib or test', () {
    for (final dir in ['lib', 'test']) {
      final matches = Directory(dir)
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart'))
          .where((f) => f.readAsStringSync().contains('DB' 'G'));
      expect(matches, isEmpty);
    }
  });
}

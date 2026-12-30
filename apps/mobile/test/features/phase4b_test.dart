import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile/audio/audio_providers.dart';
import 'package:mobile/audio/audio_session_setup.dart';
import 'package:mobile/audio/audio_telemetry.dart';
import 'package:mobile/audio/cache_manager.dart';
import 'package:mobile/audio/melo_audio_handler.dart';
import 'package:mobile/core/audio/osmosis_transition_engine.dart';
import 'package:mobile/core/jam/wavelength_controller.dart';
import 'package:mobile/core/jam/wavelength_service.dart';
import 'package:mobile/core/recommendations/radio_service.dart';
import 'package:mobile/core/recommendations/recommendation_engine.dart';
import 'package:mobile/core/sync/cloud_sync_controller.dart';
import 'package:mobile/core/sync/cloud_sync_models.dart';
import 'package:mobile/core/sync/cloud_sync_service.dart';
import 'package:mobile/data/db/app_database.dart';
import 'package:mobile/data/db/daos/library_dao.dart';
import 'package:mobile/data/integrations/sponsorblock_service.dart';
import 'package:mobile/data/lyrics/lrclib_service.dart';
import 'package:mobile/data/models/download_item.dart';
import 'package:mobile/data/models/track.dart';
import 'package:mobile/data/providers/audio_provider.dart';
import 'package:mobile/data/providers/lossless_addon_provider.dart';
import 'package:mobile/data/providers/stream_resolver.dart';
import 'package:mobile/data/services/recommendation_service.dart';
import 'package:mobile/data/vault/melo_vault_crypto.dart';
import 'package:mobile/data/vault/melo_vault_server.dart';
import 'package:mobile/features/player/queue_sheet.dart';
import 'package:mobile/features/settings/settings_screen.dart';
import 'package:mobile/features/sync/cloud_sync_sheet.dart';
import 'package:mobile/screens/library_screen.dart';
// ignore: depend_on_referenced_packages
import 'package:rxdart/rxdart.dart' show BehaviorSubject;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

class _StaticAudioProvider implements AudioSourceProvider {
  _StaticAudioProvider(this.streams);

  final Map<String, ResolvedStream> streams;

  @override
  String get sourceKey => 'youtube';

  @override
  Future<List<Track>> search(
    String query, {
    int limit = 20,
    CancelToken? cancelToken,
  }) async => streams.keys.map((id) => Track(id: id, title: 'Track A', artist: 'Artist A', durationMs: 200000, source: 'youtube', sourceId: 'trackA')).toList();

  @override
  Future<ResolvedStream?> resolveStream(
    Track track, {
    required AudioQualityPreset quality,
    CancelToken? cancelToken,
  }) async => streams[track.id];
}

class _InMemoryCacheLookup implements StreamCacheLookup {
  _InMemoryCacheLookup(this.streams);

  final Map<String, ResolvedStream> streams;

  @override
  Future<ResolvedStream?> getCachedStream(String trackId) async =>
      streams[trackId];
}

class _TestSink implements WebSocketSink {
  final List<String> sent = <String>[];
  final Completer<void> _done = Completer<void>();

  @override
  void add(dynamic data) {
    if (data is String) sent.add(data);
  }

  @override
  void addError(Object error, [StackTrace? stackTrace]) {}

  @override
  Future<void> addStream(Stream<dynamic> stream) async {
    await for (final item in stream) {
      add(item);
    }
  }

  @override
  Future<void> close([int? closeCode, String? closeReason]) async {
    if (!_done.isCompleted) _done.complete();
  }

  @override
  Future<void> get done => _done.future;
}

class _TestWsChannel extends Fake implements WebSocketChannel {
  final StreamController<dynamic> incoming =
      StreamController<dynamic>.broadcast();
  final _TestSink _sink = _TestSink();
  final Completer<void> _ready = Completer<void>()..complete();

  List<Map<String, dynamic>> get decodedSent =>
      _sink.sent.map((e) => jsonDecode(e) as Map<String, dynamic>).toList();

  @override
  Future<void> get ready => _ready.future;

  @override
  WebSocketSink get sink => _sink;

  @override
  Stream<dynamic> get stream => incoming.stream;

  Future<void> dispose() async {
    await incoming.close();
  }
}

class _FakePlayer implements MeloAudioPlayer {
  final _playbackEvent = StreamController<PlaybackEvent>.broadcast();
  final _error = StreamController<PlayerException>.broadcast();
  final _positionCtrl = StreamController<Duration>.broadcast();
  final _durationCtrl = StreamController<Duration?>.broadcast();
  final _playingCtrl = StreamController<bool>.broadcast();
  final _procCtrl = StreamController<ProcessingState>.broadcast();
  final _sessionId = StreamController<int?>.broadcast();

  @override
  Stream<PlaybackEvent> get playbackEventStream => _playbackEvent.stream;
  @override
  Stream<PlayerException> get errorStream => _error.stream;
  @override
  Stream<Duration> get positionStream => _positionCtrl.stream;
  @override
  Stream<Duration?> get durationStream => _durationCtrl.stream;
  @override
  Stream<bool> get playingStream => _playingCtrl.stream;
  @override
  Stream<ProcessingState> get processingStateStream => _procCtrl.stream;
  @override
  Stream<int?> get androidAudioSessionIdStream => _sessionId.stream;

  bool _isPlaying = false;
  ProcessingState _processingState = ProcessingState.ready;
  Duration _position = Duration.zero;
  final List<Duration> seeks = <Duration>[];
  final List<ResolvedStream> loadedStreams = <ResolvedStream>[];

  @override
  bool get playing => _isPlaying;
  @override
  ProcessingState get processingState => _processingState;
  @override
  Duration get position => _position;
  @override
  Duration get bufferedPosition => Duration.zero;
  @override
  Duration? get duration => const Duration(minutes: 3);
  @override
  double get speed => 1.0;
  @override
  int? get androidAudioSessionId => null;

  @override
  Future<Duration?> setResolvedSource(
    ResolvedStream stream, {
    required MediaItem mediaItem,
    Duration initialPosition = Duration.zero,
  }) async {
    loadedStreams.add(stream);
    _position = initialPosition;
    _processingState = ProcessingState.ready;
    _procCtrl.add(_processingState);
    _positionCtrl.add(initialPosition);
    return const Duration(minutes: 3);
  }

  void emitPosition(Duration position) {
    _position = position;
    _positionCtrl.add(position);
  }

  void emitError(PlayerException error) => _error.add(error);

  void emitCompleted() {
    _isPlaying = false;
    _processingState = ProcessingState.completed;
    _playingCtrl.add(false);
    _procCtrl.add(ProcessingState.completed);
  }

  @override
  Future<void> play() async {
    _isPlaying = true;
    _playingCtrl.add(true);
  }

  @override
  Future<void> pause() async {
    _isPlaying = false;
    _playingCtrl.add(false);
  }

  @override
  Future<void> seek(Duration position) async {
    _position = position;
    seeks.add(position);
    _positionCtrl.add(position);
  }
  @override
  Future<void> setVolume(double volume) async {}
  @override
  Future<void> setSpeed(double speed) async {}
  @override
  Future<void> stop() async {}
  @override
  Future<void> dispose() async {
    await _playbackEvent.close();
    await _error.close();
    await _positionCtrl.close();
    await _durationCtrl.close();
    await _playingCtrl.close();
    await _procCtrl.close();
    await _sessionId.close();
  }
}

class _FakeHandler extends Fake implements MeloAudioHandler {
  Track? _currentTrack;
  final BehaviorSubject<PlaybackState> _pb = BehaviorSubject.seeded(
    PlaybackState(),
  );
  final StreamController<Track?> _ct = StreamController<Track?>.broadcast();
  final StreamController<List<Track>> _q =
      StreamController<List<Track>>.broadcast();
  final StreamController<int> _idx = StreamController<int>.broadcast();
  final StreamController<Duration> _pos =
      StreamController<Duration>.broadcast();
  final StreamController<ProcessingState> _proc =
      StreamController<ProcessingState>.broadcast();
  final List<Duration> seeks = <Duration>[];
  final List<Track> loadedJamTracks = <Track>[];
  List<Track> _queue = const [];

  @override
  Track? get currentTrack => _currentTrack;
  @override
  Stream<Track?> get currentTrackStream => _ct.stream;
  @override
  BehaviorSubject<PlaybackState> get playbackState => _pb;
  @override
  List<Track> get queueTracks => _queue;
  @override
  Stream<List<Track>> get queueTracksStream => _q.stream;
  @override
  int get currentIndex => 0;
  @override
  Stream<int> get currentIndexStream => _idx.stream;
  @override
  List<bool> get autoplayFlags => List.filled(_queue.length, false);
  @override
  bool get isAutoplayEnabled => false;
  @override
  RadioSessionState? get currentRadioSession => null;
  @override
  bool get isPlayingRadio => false;
  @override
  Duration get currentPosition => Duration.zero;
  @override
  Stream<Duration> get positionStream => _pos.stream;
  @override
  ProcessingState get processingState => ProcessingState.ready;
  @override
  Stream<ProcessingState> get processingStateStream => _proc.stream;

  @override
  Future<void> enterJamMode({
    required JamModeCallbacks callbacks,
    List<Track> initialQueue = const [],
    bool keepCurrentTrack = false,
  }) async {}
  @override
  Future<void> exitJamMode({bool resumePersonalPlayback = false}) async {}
  @override
  Future<void> replaceWavelengthQueue(
    List<Track> tracks, {
    int? activeIndex,
  }) async {
    _queue = tracks;
    _q.add(tracks);
  }

  @override
  Future<void> preResolveTrack(Track track) async {}
  @override
  Future<void> restoreBasePlaybackRate() async {}
  @override
  Future<void> setTemporaryPlaybackRate(double rate) async {}
  @override
  Future<void> seek(Duration position) async => seeks.add(position);
  @override
  Future<void> play() async =>
      _pb.add(_pb.value.copyWith(playing: true));
  @override
  Future<void> pause() async =>
      _pb.add(_pb.value.copyWith(playing: false));
  @override
  Future<void> loadJamTrack(
    Track track, {
    Duration? initialPosition,
    bool autoPlay = true,
    List<Track> upcomingQueue = const [],
    Duration Function()? resolveLivePositionAfterBuffer,
  }) async {
    _currentTrack = track;
    loadedJamTracks.add(track);
    _ct.add(track);
  }

  @override
  Future<void> dispose() async {
    await _pb.close();
    await _ct.close();
    await _q.close();
    await _idx.close();
    await _pos.close();
    await _proc.close();
  }
}

class _MockHttpAdapter implements HttpClientAdapter {
  _MockHttpAdapter(this.onFetch);

  final Future<ResponseBody> Function(RequestOptions options) onFetch;

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) => onFetch(options);
}

class _FakeRecService extends Fake implements RecommendationService {
  int buildCalls = 0;

  @override
  Future<HomeFeedData> buildHomeFeed({
    bool forceRefresh = false,
    bool allowNetwork = true,
    HomeMoodFilter mood = HomeMoodFilter.all,
    CancelToken? cancelToken,
  }) async {
    buildCalls++;
    return const HomeFeedData(
      quickResume: <Track>[],
      topPicks: <Track>[],
      recentlyPlayed: <Track>[],
      artists: <ArtistSpotlight>[],
      isColdStart: false,
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  const sampleTrack = Track(
    id: 'yt:abc123',
    title: 'After Hours',
    artist: 'The Weeknd',
    durationMs: 240000,
    source: 'youtube',
    sourceId: 'abc123',
  );

  group('Phase 4B Wavelength Sync & Optimistic Host Track Select', () {
    test('MeloAudioHandler delegates playQueue taps in Wavelength mode via onLocalTrackSelect', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final dio = Dio();
      final resolver = StreamResolver(
        downloadsDao: db.downloadsDao,
        tracksDao: db.tracksDao,
        settingsDao: db.settingsDao,
        cacheLookup: DelegatingStreamCacheLookup(),
        losslessAddon: LosslessAddonProvider(dio: dio),
        vaultServer: MeloVaultServer(
          crypto: MeloVaultCrypto(),
          resolveVaultFile: (_) async => null,
        ),
      );
      final tempDir = Directory.systemTemp.createTempSync('melo_car_recovery_');
      addTearDown(() {
        try {
          if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
        } catch (_) {}
      });
      final player = _FakePlayer();
      final handler = MeloAudioHandler(
        player: player,
        streamResolver: resolver,
        cacheManager: CacheManager(
          dio: dio,
          downloadsDao: db.downloadsDao,
          tracksDao: db.tracksDao,
          settingsDao: db.settingsDao,
          lrclibService: LrclibService(dio: dio, lyricsDao: db.lyricsDao),
          vaultCrypto: MeloVaultCrypto(),
          tempDirProvider: () async => tempDir,
          docsDirProvider: () async => tempDir,
          resolveForDownload: (
            t, {
            qualityOverride,
            forceRefresh = false,
            excludedSources = const {},
            cancelToken,
          }) => resolver.resolve(t),
        ),
        tracksDao: db.tracksDao,
        libraryDao: db.libraryDao,
        sponsorBlockService: SponsorBlockService(
          dio: dio,
          settingsDao: db.settingsDao,
        ),
        audioSessionSetup: AudioSessionSetup(
          isPlaying: () => player.playing,
          onPause: () => player.pause(),
          onResume: () => player.play(),
          onVolumeChange: player.setVolume,
        ),
        audioTelemetry: AudioTelemetry(
          channel: const EventChannel('com.melo.mobile/phase4b_test_tel'),
          hasRecordAudioPermission: () async => false,
        ),
      );
      addTearDown(handler.dispose);

      Track? selected;
      await handler.enterJamMode(
        callbacks: JamModeCallbacks(
          onLocalTrackSelect: (track) async {
            selected = track;
          },
        ),
      );

      await handler.playQueue([sampleTrack], initialIndex: 0);
      expect(selected?.id, equals('yt:abc123'));
    });

    test('WavelengthService drops stale stateVersion frames and sends actionSeq + executeAtServerMs', () async {
      final ch = _TestWsChannel();
      final now = DateTime.fromMillisecondsSinceEpoch(1700000000000);
      final service = WavelengthService(
        channelFactory: (_) => ch,
        nowProvider: () => now,
      );
      addTearDown(() async {
        service.dispose();
        await ch.dispose();
      });

      await service.createRoom(hostName: 'Ved');
      await pumpEventQueue();

      var remoteCalls = 0;
      service.onRemotePlaybackState = ({
        required isPlaying,
        required positionMs,
        required updatedAtServerMs,
        int? executeAtServerMs,
        required seqId,
        int stateVersion = 0,
        track,
        trackId,
        isSeek = false,
        heartbeat = false,
        senderName,
      }) async {
        remoteCalls++;
      };

      // Server announces version 10
      service.handleServerMessageForTest(
        jsonEncode({
          'type': 'PLAYBACK_STATE',
          'senderId': 'peer_1',
          'stateVersion': 10,
          'seqId': 10,
          'isPlaying': true,
          'positionMs': 15000,
          'updatedAtServerMs': now.millisecondsSinceEpoch,
        }),
      );
      expect(service.state.stateVersion, equals(10));
      expect(remoteCalls, equals(1));

      // Stale version 9 must be discarded
      service.handleServerMessageForTest(
        jsonEncode({
          'type': 'PLAYBACK_STATE',
          'senderId': 'peer_1',
          'stateVersion': 9,
          'seqId': 9,
          'isPlaying': false,
          'positionMs': 1000,
        }),
      );
      expect(service.state.stateVersion, equals(10));
      expect(remoteCalls, equals(1));

      // Outgoing playback state includes actionSeq & executeAtServerMs
      service.sendPlaybackState(
        isPlaying: false,
        positionMs: 16000,
        trackId: 'abc123',
      );
      final outgoing = ch.decodedSent.lastWhere(
        (m) => m['type'] == 'PLAYBACK_STATE',
      );
      expect(outgoing['actionSeq'], isA<int>());
      expect(
        outgoing['executeAtServerMs'],
        equals(now.millisecondsSinceEpoch + 120),
      );
      expect(
        WavelengthService.pingIntervalDuration,
        equals(const Duration(seconds: 30)),
      );
    });

    test('WavelengthController tight tolerances (<=50ms locked, 50-200ms 1.02x/0.98x, +80ms lead, 1.0s interval)', () {
      expect(WavelengthController.lockedDriftThresholdMs, equals(50));
      expect(WavelengthController.hardSeekDriftThresholdMs, equals(200));
      expect(WavelengthController.decoderStartupLeadMs, equals(80));
      expect(
        WavelengthController.continuousDriftInterval,
        equals(const Duration(milliseconds: 1000)),
      );
      expect(
        WavelengthController.computeDriftPlaybackRate(
          localPositionMs: 1000,
          targetPositionMs: 1045,
        ),
        equals(1.0),
      );
      expect(
        WavelengthController.computeDriftPlaybackRate(
          localPositionMs: 1000,
          targetPositionMs: 1180,
        ),
        equals(1.02),
      );
      expect(
        WavelengthController.computeDriftPlaybackRate(
          localPositionMs: 1180,
          targetPositionMs: 1000,
        ),
        equals(0.98),
      );
    });

    testWidgets('QueueSheetView displays Wavelength Queue without Jam jargon', (
      tester,
    ) async {
      final handler = _FakeHandler();
      addTearDown(handler.dispose);
      final ch = _TestWsChannel();
      final service = WavelengthService(channelFactory: (_) => ch);
      final controller = WavelengthController(
        service: service,
        audioHandler: handler,
      );
      addTearDown(() async {
        service.dispose();
        await ch.dispose();
      });

      await controller.joinRoom(roomCode: 'WAVE42');
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            audioHandlerProvider.overrideWithValue(handler),
            wavelengthServiceProvider.overrideWithValue(service),
            wavelengthControllerProvider.overrideWith((ref) => controller),
            completedDownloadIdsProvider.overrideWithValue(const <String>{}),
            queueProvider.overrideWith((ref) => handler.queueTracksStream),
            currentTrackProvider.overrideWith((ref) => handler.currentTrackStream),
            currentIndexProvider.overrideWith((ref) => handler.currentIndexStream),
          ],
          child: const MaterialApp(home: Scaffold(body: QueueSheetView())),
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.byKey(const Key('queue_wavelength_banner')), findsOneWidget);
      expect(find.textContaining('Wavelength Queue'), findsOneWidget);
      expect(find.textContaining('Jam Queue'), findsNothing);
      expect(find.textContaining('Listen Together'), findsNothing);
    });
  });

  group('Phase 4B Surgical Mobile Home Freeze', () {
    test('homeFeedProvider does NOT rebuild on history or engagement taste stream updates', () async {
      final fakeService = _FakeRecService();
      final historyCtrl = StreamController<List<Track>>.broadcast();
      final tasteUpdatedCtrl = StreamController<void>.broadcast();
      addTearDown(() async {
        await historyCtrl.close();
        await tasteUpdatedCtrl.close();
      });

      final container = ProviderContainer(
        overrides: [
          recommendationServiceProvider.overrideWithValue(fakeService),
          hiddenFeedbackProvider.overrideWith(
            (ref) => Stream.value(const HiddenFeedbackSnapshot()),
          ),
          recentHistoryStreamProvider.overrideWith(
            (ref) => historyCtrl.stream,
          ),
          tasteUpdatedStreamProvider.overrideWith(
            (ref) => tasteUpdatedCtrl.stream,
          ),
          userTasteProfileProvider.overrideWith(
            (ref) async => const UserTasteProfile(),
          ),
        ],
      );
      addTearDown(container.dispose);

      await container.read(hiddenFeedbackProvider.future);
      await container.read(userTasteProfileProvider.future);

      final sub = container.listen(homeFeedProvider, (_, _) {});
      addTearDown(sub.close);
      await container.read(homeFeedProvider.future);
      expect(fakeService.buildCalls, equals(1));

      // Emitting new history or engagement taste events MUST NOT trigger Home rebuilds.
      historyCtrl.add([sampleTrack]);
      tasteUpdatedCtrl.add(null);
      await pumpEventQueue();
      expect(fakeService.buildCalls, equals(1));

      // Explicit refresh nonce increment DOES trigger rebuild cleanly.
      container.read(homeRefreshNonceProvider.notifier).state++;
      await container.read(homeFeedProvider.future);
      expect(fakeService.buildCalls, equals(2));
    });
  });

  group('Phase 4B Mobile Cloud Sync Service, Dirty Tracking & UI', () {
    test('merges LWW buckets and honors tombstones + tracks DAO mutations cleanly', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      await db.tracksDao.upsertTrack(sampleTrack);
      await db.libraryDao.toggleFavorite(sampleTrack.id);
      var meta = LocalSyncMeta.fromJsonString(
        await db.settingsDao.getSetting(cloudSyncMetaSettingKey),
      );
      expect(meta.syncDirty, isTrue);
      expect(
        meta.itemTimestamps['favorites']!.containsKey(sampleTrack.id),
        isTrue,
      );

      // Unlike records tombstone
      await db.libraryDao.toggleFavorite(sampleTrack.id);
      meta = LocalSyncMeta.fromJsonString(
        await db.settingsDao.getSetting(cloudSyncMetaSettingKey),
      );
      expect(
        meta.tombstones['favorites']!.containsKey(sampleTrack.id),
        isTrue,
      );

      // Applying remote sync suppresses local dirty flag flips
      CloudSyncDirtyTracker.instance.beginApplyingRemote();
      await db.settingsDao.setSetting(
        cloudSyncMetaSettingKey,
        jsonEncode(LocalSyncMeta().toJson()),
      );
      await db.libraryDao.upsertPlaylist(id: 'pl_r1', name: 'Remote Pl');
      CloudSyncDirtyTracker.instance.endApplyingRemote();
      final afterRemote = LocalSyncMeta.fromJsonString(
        await db.settingsDao.getSetting(cloudSyncMetaSettingKey),
      );
      expect(afterRemote.syncDirty, isFalse);

      final merged = mergeCloudBucketMaps(
        {
          't1': const CloudBucketItem(data: {'id': 't1'}, updatedAtMs: 1000),
          't2': const CloudBucketItem(updatedAtMs: 3000, deleted: true),
        },
        {
          't1': const CloudBucketItem(updatedAtMs: 2000, deleted: true),
          't2': const CloudBucketItem(data: {'id': 't2'}, updatedAtMs: 2500),
        },
      );
      expect(merged['t1']!.deleted, isTrue);
      expect(merged['t2']!.deleted, isTrue);
    });

    test('handles signup, recovery key, 15s cooldown, and 401 refresh rotation cleanly', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final tokens = InMemoryTokenStore();
      var now = DateTime.fromMillisecondsSinceEpoch(1700000000000);
      var syncGets = 0;

      final dio = Dio();
      dio.httpClientAdapter = _MockHttpAdapter((options) async {
        final path = options.uri.path;
        if (path.endsWith('/api/auth/signup')) {
          return ResponseBody.fromString(
            jsonEncode({
              'accessToken': 'jwt_initial',
              'refreshToken': 'ref_1',
              'recoveryKey': 'MELO-AAAA-BBBB-CCCC',
              'user': {'id': 'u1', 'email': 'ved@example.com'},
            }),
            201,
            headers: {
              Headers.contentTypeHeader: [Headers.jsonContentType],
            },
          );
        }
        if (path.endsWith('/api/auth/refresh')) {
          return ResponseBody.fromString(
            jsonEncode({
              'accessToken': 'jwt_rotated',
              'refreshToken': 'ref_2',
              'user': {'id': 'u1', 'email': 'ved@example.com'},
            }),
            200,
            headers: {
              Headers.contentTypeHeader: [Headers.jsonContentType],
            },
          );
        }
        if (path.endsWith('/api/sync') && options.method == 'GET') {
          syncGets++;
          final auth = options.headers['Authorization']?.toString() ?? '';
          if (syncGets == 1 && auth == 'Bearer jwt_initial') {
            return ResponseBody.fromString(
              jsonEncode({'error': 'Expired'}),
              401,
              headers: {
                Headers.contentTypeHeader: [Headers.jsonContentType],
              },
            );
          }
          return ResponseBody.fromString('', 304);
        }
        return ResponseBody.fromString(
          jsonEncode({'syncVersion': 1, 'mergedBuckets': {}}),
          200,
          headers: {
            Headers.contentTypeHeader: [Headers.jsonContentType],
          },
        );
      });

      final service = CloudSyncService(
        database: db,
        dio: dio,
        tokenStore: tokens,
        nowProvider: () => now,
      );

      final signUpRes = await service.signUp(
        email: 'ved@example.com',
        password: 'password123',
      );
      expect(signUpRes.ok, isTrue);
      expect(signUpRes.data!.recoveryKey, equals('MELO-AAAA-BBBB-CCCC'));

      // Triggers 401 -> refreshes -> retries cleanly -> gets 304
      final firstSync = await service.syncLibraryNow(firstSignIn: true);
      expect(firstSync.ok, isTrue);
      expect((await service.loadSession())!.accessToken, equals('jwt_rotated'));

      // Enforces 15s manual cooldown
      now = now.add(const Duration(seconds: 5));
      final cooled = await service.syncLibraryNow();
      expect(cooled.ok, isFalse);
      expect(cooled.statusCode, equals(429));
      expect(cooled.retryAfterSec, equals(10));

      // Auto-sync on close skips when clean
      expect(await service.flushDirtySyncOnClose(), isFalse);
    });

    testWidgets('LibraryScreen displays Cloud Sync button w/ dirty dot & CloudSyncSheet has zero technical jargon', (
      tester,
    ) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final tokens = InMemoryTokenStore();
      await db.settingsDao.setSetting(
        cloudSyncMetaSettingKey,
        jsonEncode(LocalSyncMeta(syncDirty: true).toJson()),
      );
      final service = CloudSyncService(
        database: db,
        tokenStore: tokens,
      );
      await service.saveSession(
        const CloudAuthSession(
          accessToken: 'jwt_ok',
          refreshToken: 'ref_ok',
          email: 'listener@example.com',
          userId: 'u_1',
        ),
      );
      final ctrl = CloudSyncController(service: service);
      await ctrl.hydrate();

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            cloudSyncServiceProvider.overrideWithValue(service),
            cloudSyncControllerProvider.overrideWith((ref) => ctrl),
            playlistsStreamProvider.overrideWith((ref) => Stream.value(const [])),
            favoritesStreamProvider.overrideWith((ref) => Stream.value(const [])),
            mostPlayedTracksProvider.overrideWith(
              (ref) => Stream.value(const <Track>[]),
            ),
            recentlyAddedTracksProvider.overrideWith(
              (ref) async => const <Track>[],
            ),
            localTracksStreamProvider.overrideWith((ref) => Stream.value(const [])),
            favoriteArtistsStreamProvider.overrideWith(
              (ref) => Stream.value(const <LikedArtistEntry>[]),
            ),
            completedDownloadIdsProvider.overrideWithValue(const <String>{}),
            downloadsListProvider.overrideWith(
              (ref) => Stream.value(const <DownloadItem>[]),
            ),
            downloadedOnlyModeProvider.overrideWith((ref) => false),
          ],
          child: const MaterialApp(home: LibraryScreen()),
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.byKey(const Key('library_cloud_sync_button')), findsOneWidget);
      expect(find.byKey(const Key('library_cloud_sync_dirty_dot')), findsOneWidget);
    });

    testWidgets('CloudSyncSheet renders clean consumer UI with zero technical jargon', (
      tester,
    ) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final service = CloudSyncService(
        database: db,
        tokenStore: InMemoryTokenStore(),
      );
      final ctrl = CloudSyncController(service: service);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            cloudSyncServiceProvider.overrideWithValue(service),
            cloudSyncControllerProvider.overrideWith((ref) => ctrl),
          ],
          child: const MaterialApp(home: Scaffold(body: CloudSyncSheet())),
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.text('MELØ Cloud Sync'), findsOneWidget);
      expect(find.textContaining('SQLite'), findsNothing);
      expect(find.textContaining('JWT'), findsNothing);
      expect(find.textContaining('D1'), findsNothing);
    });
  });

  group('Phase 4B Car Playback Fixes: Late Play Next & Mid-Song Skip Prevention', () {
    const trackA = Track(
      id: 'yt:trackA',
      title: 'Track A',
      artist: 'Artist A',
      durationMs: 200000,
      source: 'youtube',
      sourceId: 'trackA',
    );
    const trackB = Track(
      id: 'yt:trackB',
      title: 'Track B (Play Next)',
      artist: 'Artist B',
      durationMs: 210000,
      source: 'youtube',
      sourceId: 'trackB',
    );
    const trackRadio = Track(
      id: 'yt:trackRadio',
      title: 'Autoplay Track R',
      artist: 'Artist R',
      durationMs: 190000,
      source: 'youtube',
      sourceId: 'trackRadio',
    );

    test('playNext near end of song drops stale standby deck, sits ahead of Radio, and plays on completion', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final dio = Dio();
      final staticStreams = {
        trackA.id: const ResolvedStream(
          uri: 'https://cdn.example.com/trackA.m4a',
          source: 'jiosaavn',
          format: 'm4a',
          bitrateKbps: 320,
          isLocal: false,
        ),
        trackB.id: const ResolvedStream(
          uri: 'https://cdn.example.com/trackB.m4a',
          source: 'jiosaavn',
          format: 'm4a',
          bitrateKbps: 320,
          isLocal: false,
        ),
        trackRadio.id: const ResolvedStream(
          uri: 'https://cdn.example.com/trackRadio.m4a',
          source: 'jiosaavn',
          format: 'm4a',
          bitrateKbps: 320,
          isLocal: false,
        ),
      };
      final resolver = StreamResolver(
        downloadsDao: db.downloadsDao,
        tracksDao: db.tracksDao,
        settingsDao: db.settingsDao,
        cacheLookup: _InMemoryCacheLookup(staticStreams),
        providers: [_StaticAudioProvider(staticStreams)],
        isWifiConnection: () async => true,
        losslessAddon: LosslessAddonProvider(dio: dio),
        vaultServer: MeloVaultServer(
          crypto: MeloVaultCrypto(),
          resolveVaultFile: (_) async => null,
        ),
      );

      final primary = _FakePlayer();
      final secondary = _FakePlayer();
      final tempDir = Directory.systemTemp.createTempSync('melo_car_playnext_');
      addTearDown(() {
        try {
          if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
        } catch (_) {}
      });
      final handler = MeloAudioHandler(
        player: primary,
        secondaryPlayer: secondary,
        streamResolver: resolver,
        cacheManager: CacheManager(
          dio: dio,
          downloadsDao: db.downloadsDao,
          tracksDao: db.tracksDao,
          settingsDao: db.settingsDao,
          lrclibService: LrclibService(dio: dio, lyricsDao: db.lyricsDao),
          vaultCrypto: MeloVaultCrypto(),
          tempDirProvider: () async => tempDir,
          docsDirProvider: () async => tempDir,
          resolveForDownload: (
            t, {
            qualityOverride,
            forceRefresh = false,
            excludedSources = const {},
            cancelToken,
          }) async => ResolvedStream(
            uri: 'https://cdn.example.com/${t.sourceId}.m4a',
            source: 'jiosaavn',
            format: 'm4a',
            bitrateKbps: 320,
            isLocal: false,
          ),
        ),
        tracksDao: db.tracksDao,
        libraryDao: db.libraryDao,
        sponsorBlockService: SponsorBlockService(
          dio: dio,
          settingsDao: db.settingsDao,
        ),
        audioSessionSetup: AudioSessionSetup(
          isPlaying: () => primary.playing,
          onPause: primary.pause,
          onResume: primary.play,
          onVolumeChange: primary.setVolume,
        ),
        audioTelemetry: AudioTelemetry(
          channel: const EventChannel('com.melo.mobile/phase4b_car_playnext'),
          hasRecordAudioPermission: () async => false,
        ),
      );
      addTearDown(handler.dispose);

      // Disable Osmosis crossfade wait, play Track A cleanly.
      await handler.setTransitionPreferences(
        const TransitionPreferences(mode: TransitionMode.off),
      );
      await db.tracksDao.upsertTracks([trackA, trackB, trackRadio]);

      await handler.playQueue([trackA], initialIndex: 0);
      await pumpEventQueue();
      expect(handler.currentTrack?.id, equals(trackA.id));

      // Autoplay Radio appends trackRadio after current track
      await handler.appendAutoplayTracks([trackRadio]);
      expect(
        handler.queueTracks.map((t) => t.id).toList(),
        equals([trackA.id, trackRadio.id]),
      );

      // User taps Play Next near the end of Track A
      await handler.playNext(trackB);
      expect(
        handler.queueTracks.map((t) => t.id).toList(),
        equals([trackA.id, trackB.id, trackRadio.id]),
      );
      expect(handler.autoplayFlags, equals([false, false, true]));

      // Track A completes -> MUST play Track B cleanly (NOT Radio)
      primary.emitCompleted();
      await pumpEventQueue();
      expect(handler.currentTrack?.id, equals(trackB.id));
    });

    test('mid-song stream recovery & spurious jump clamp preserve exact stable playback position + Wavelength offline issues 0 drift seeks', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final dio = Dio();
      dio.httpClientAdapter = _MockHttpAdapter((options) async {
        return ResponseBody.fromString('FAKE_AUDIO_BYTES', 206);
      });
      final recoveryStreams = {
        trackA.id: const ResolvedStream(
          uri: 'https://cdn.example.com/trackA.m4a',
          source: 'jiosaavn',
          format: 'm4a',
          bitrateKbps: 320,
          isLocal: false,
        ),
      };
      final resolver = StreamResolver(
        downloadsDao: db.downloadsDao,
        tracksDao: db.tracksDao,
        settingsDao: db.settingsDao,
        cacheLookup: _InMemoryCacheLookup(recoveryStreams),
        providers: [_StaticAudioProvider(recoveryStreams)],
        probeDio: dio,
        isWifiConnection: () async => true,
        losslessAddon: LosslessAddonProvider(dio: dio),
        vaultServer: MeloVaultServer(
          crypto: MeloVaultCrypto(),
          resolveVaultFile: (_) async => null,
        ),
      );
      final tempDir = Directory.systemTemp.createTempSync('melo_car_recovery_');
      addTearDown(() {
        try {
          if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
        } catch (_) {}
      });
      final player = _FakePlayer();
      final handler = MeloAudioHandler(
        player: player,
        streamResolver: resolver,
        cacheManager: CacheManager(
          dio: dio,
          downloadsDao: db.downloadsDao,
          tracksDao: db.tracksDao,
          settingsDao: db.settingsDao,
          lrclibService: LrclibService(dio: dio, lyricsDao: db.lyricsDao),
          vaultCrypto: MeloVaultCrypto(),
          tempDirProvider: () async => tempDir,
          docsDirProvider: () async => tempDir,
          resolveForDownload: (
            t, {
            qualityOverride,
            forceRefresh = false,
            excludedSources = const {},
            cancelToken,
          }) async => ResolvedStream(
            uri: 'https://cdn.example.com/${t.sourceId}.m4a',
            source: 'jiosaavn',
            format: 'm4a',
            bitrateKbps: 320,
            isLocal: false,
          ),
        ),
        tracksDao: db.tracksDao,
        libraryDao: db.libraryDao,
        sponsorBlockService: SponsorBlockService(
          dio: dio,
          settingsDao: db.settingsDao,
        ),
        audioSessionSetup: AudioSessionSetup(
          isPlaying: () => player.playing,
          onPause: player.pause,
          onResume: player.play,
          onVolumeChange: player.setVolume,
        ),
        audioTelemetry: AudioTelemetry(
          channel: const EventChannel('com.melo.mobile/phase4b_car_recovery'),
          hasRecordAudioPermission: () async => false,
        ),
      );
      addTearDown(handler.dispose);

      await handler.playQueue([trackA], initialIndex: 0);
      await pumpEventQueue();

      // Advance smoothly to 45s -> 46s -> 47s
      player.emitPosition(const Duration(seconds: 2));
      player.emitPosition(const Duration(seconds: 4));
      player.emitPosition(const Duration(seconds: 6));
      await pumpEventQueue();

      // Sudden spurious 8s forward cluster jump without user seek -> clamped back to 6s!
      player.emitPosition(const Duration(seconds: 14));
      await pumpEventQueue();
      expect(player.seeks.isNotEmpty, isTrue);
      expect(player.seeks.last, equals(const Duration(seconds: 6)));

      // Stream error recovery restores from stable 6s anchor cleanly
      player.emitError(
        PlayerException(999, 'Source error: premature EOF', null),
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await pumpEventQueue();
      expect(player.loadedStreams.length, greaterThanOrEqualTo(2));
      expect(player.position, equals(const Duration(seconds: 6)));

      // Offline WavelengthController outside room issues ZERO drift seeks
      final ch = _TestWsChannel();
      final ws = WavelengthService(channelFactory: (_) => ch);
      final fakeHandler = _FakeHandler();
      final wc = WavelengthController(service: ws, audioHandler: fakeHandler);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(ws.state.roomCode, isNull);
      expect(fakeHandler.seeks, isEmpty);
      wc.dispose();
      ws.dispose();
      await ch.dispose();
      await fakeHandler.dispose();
    });

    testWidgets('Cloud Sync Settings card renders signed-out & signed-in controls and sign-out preserves local DB', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final tokenStore = InMemoryTokenStore();
      await db.tracksDao.upsertTrack(trackA);
      await db.libraryDao.toggleFavorite(trackA.id);

      final dio = Dio();
      final service = CloudSyncService(
        database: db,
        dio: dio,
        tokenStore: tokenStore,
        baseUrl: 'https://melo-jam.melo-ved.workers.dev',
      );
      final controller = CloudSyncController(service: service);
      final tempDir = Directory.systemTemp.createTempSync('melo_settings_card_');
      addTearDown(() {
        try {
          if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
        } catch (_) {}
      });
      final cacheManager = CacheManager(
        dio: dio,
        downloadsDao: db.downloadsDao,
        tracksDao: db.tracksDao,
        settingsDao: db.settingsDao,
        lrclibService: LrclibService(dio: dio, lyricsDao: db.lyricsDao),
        vaultCrypto: MeloVaultCrypto(),
        tempDirProvider: () async => tempDir,
        docsDirProvider: () async => tempDir,
        resolveForDownload: (
          t, {
          qualityOverride,
          forceRefresh = false,
          excludedSources = const {},
          cancelToken,
        }) async => null,
      );
      addTearDown(cacheManager.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            sharedDioProvider.overrideWithValue(dio),
            cacheManagerProvider.overrideWithValue(cacheManager),
            cloudSyncServiceProvider.overrideWithValue(service),
            cloudSyncControllerProvider.overrideWith((_) => controller),
            downloadsListProvider.overrideWith(
              (_) => Stream.value(const <DownloadItem>[]),
            ),
          ],
          child: const MaterialApp(home: SettingsScreen()),
        ),
      );
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 30));
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      await tester.scrollUntilVisible(
        find.byKey(const Key('settings_cloud_sync_sign_in_button')),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pump();

      expect(find.text('MELØ Cloud Sync'), findsOneWidget);
      expect(find.text('Not signed in'), findsOneWidget);
      expect(
        find.byKey(const Key('settings_cloud_sync_sign_in_button')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('settings_cloud_sync_manage_button')),
        findsOneWidget,
      );

      // Simulate active signed-in session and re-hydrate controller
      await tester.runAsync(() async {
        await service.saveSession(
          const CloudAuthSession(
            accessToken: 'jwt_1',
            refreshToken: 'rt_1',
            email: 'car@melo.app',
            userId: 'u_car',
          ),
        );
        await controller.hydrate();
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('Connected'), findsOneWidget);
      expect(find.textContaining('car@melo.app'), findsOneWidget);
      expect(
        find.byKey(const Key('settings_cloud_sync_now_button')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('settings_cloud_sync_sign_out_button')),
        findsOneWidget,
      );

      // Tapping Sign Out directly on the card clears tokens & retains local DB tracks
      await tester.ensureVisible(
        find.byKey(const Key('settings_cloud_sync_sign_out_button')),
      );
      await tester.tap(
        find.byKey(const Key('settings_cloud_sync_sign_out_button')),
      );
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 30));
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(await tester.runAsync(() => service.loadSession()), isNull);
      expect(find.text('Not signed in'), findsOneWidget);
      final localFavs = await tester.runAsync(
        () => db.libraryDao.getFavoritesList(),
      );
      expect(localFavs!.map((t) => t.id), contains(trackA.id));
    });

    test('MeloAudioHandler.pause and seek emit immediate Wavelength PLAYBACK_STATE for Host & Guest without remote-echo loops', () async {
      for (final asHost in [true, false]) {
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final dio = Dio();
        final streams = {
          trackA.id: const ResolvedStream(
            uri: 'https://cdn.example.com/trackA.m4a',
            source: 'jiosaavn',
            format: 'm4a',
            bitrateKbps: 320,
            isLocal: false,
          ),
          trackB.id: const ResolvedStream(
            uri: 'https://cdn.example.com/trackB.m4a',
            source: 'jiosaavn',
            format: 'm4a',
            bitrateKbps: 320,
            isLocal: false,
          ),
        };
        final resolver = StreamResolver(
          downloadsDao: db.downloadsDao,
          tracksDao: db.tracksDao,
          settingsDao: db.settingsDao,
          cacheLookup: _InMemoryCacheLookup(streams),
          providers: [_StaticAudioProvider(streams)],
          isWifiConnection: () async => true,
          losslessAddon: LosslessAddonProvider(dio: dio),
          vaultServer: MeloVaultServer(
            crypto: MeloVaultCrypto(),
            resolveVaultFile: (_) async => null,
          ),
        );
        final player = _FakePlayer();
        final tempDir = Directory.systemTemp.createTempSync(
          'melo_wl_transport_',
        );
        addTearDown(() {
          try {
            if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
          } catch (_) {}
        });
        final handler = MeloAudioHandler(
          player: player,
          streamResolver: resolver,
          cacheManager: CacheManager(
            dio: dio,
            downloadsDao: db.downloadsDao,
            tracksDao: db.tracksDao,
            settingsDao: db.settingsDao,
            lrclibService: LrclibService(dio: dio, lyricsDao: db.lyricsDao),
            vaultCrypto: MeloVaultCrypto(),
            tempDirProvider: () async => tempDir,
            docsDirProvider: () async => tempDir,
            resolveForDownload: (
              t, {
              qualityOverride,
              forceRefresh = false,
              excludedSources = const {},
              cancelToken,
            }) async => null,
          ),
          tracksDao: db.tracksDao,
          libraryDao: db.libraryDao,
          sponsorBlockService: SponsorBlockService(
            dio: dio,
            settingsDao: db.settingsDao,
          ),
          audioSessionSetup: AudioSessionSetup(
            isPlaying: () => player.playing,
            onPause: player.pause,
            onResume: player.play,
            onVolumeChange: player.setVolume,
          ),
          audioTelemetry: AudioTelemetry(
            channel: EventChannel(
              'com.melo.mobile/phase4b_wl_${asHost ? 'host' : 'guest'}',
            ),
            hasRecordAudioPermission: () async => false,
          ),
        );
        addTearDown(handler.dispose);

        await handler.playQueue([trackA], initialIndex: 0);
        await pumpEventQueue();

        final ch = _TestWsChannel();
        final service = WavelengthService(channelFactory: (_) => ch);
        final ctrl = WavelengthController(
          service: service,
          audioHandler: handler,
        );
        addTearDown(() async {
          ctrl.dispose();
          service.dispose();
          await ch.dispose();
        });

        if (asHost) {
          await ctrl.startRoom(hostName: 'Host');
        } else {
          await ctrl.joinRoom(roomCode: 'AB12CD', displayName: 'Guest');
          service.handleServerMessageForTest(
            jsonEncode({
              'type': 'ROOM_SNAPSHOT',
              'roomCode': 'AB12CD',
              'hostId': 'desktop_host',
              'controlMode': 'shared',
              'sharedControl': true,
              'members': [
                {'id': 'desktop_host', 'name': 'Desktop', 'isHost': true},
                {'id': service.state.userId, 'name': 'Guest', 'isHost': false},
              ],
              'queue': [],
              'track': {
                'id': 'trackA',
                'providerTrackId': 'trackA',
                'title': 'Track A',
                'artist': 'Artist A',
                'source': 'youtube',
              },
              'isPlaying': true,
              'positionMs': 5000,
              'stateVersion': 1,
            }),
          );
        }
        await pumpEventQueue();

        final baselineCount = ch.decodedSent.length;
        await handler.seek(const Duration(seconds: 42));
        await handler.pause();

        final newFrames = ch.decodedSent.sublist(baselineCount);
        final seekFrame = newFrames.firstWhere(
          (m) => m['type'] == 'PLAYBACK_STATE' && m['isSeek'] == true,
        );
        expect(seekFrame['positionMs'], equals(42000));

        final pauseFrame = newFrames.firstWhere(
          (m) => m['type'] == 'PLAYBACK_STATE' && m['isPlaying'] == false,
        );
        expect(pauseFrame['isPlaying'], isFalse);

        // Remote PLAYBACK_STATE under remote lock must NOT echo back.
        final preRemoteCount = ch.decodedSent.length;
        service.handleServerMessageForTest(
          jsonEncode({
            'type': 'PLAYBACK_STATE',
            'isPlaying': false,
            'positionMs': 15000,
            'trackId': 'trackA',
            'stateVersion': 99,
            'senderId': 'desktop_peer',
            'senderName': 'Desktop',
          }),
        );
        await pumpEventQueue();
        expect(ch.decodedSent.length, equals(preRemoteCount));

        // Incoming positionMs: 0 for a DIFFERENT trackId must never rewind trackA.
        await handler.seek(const Duration(seconds: 30));
        await pumpEventQueue();
        final beforeForeignZero = player.position.inMilliseconds;
        service.handleServerMessageForTest(
          jsonEncode({
            'type': 'PLAYBACK_STATE',
            'isPlaying': true,
            'positionMs': 0,
            'trackId': 'trackB',
            'stateVersion': 100,
            'senderId': 'desktop_peer',
            'senderName': 'Desktop',
          }),
        );
        await pumpEventQueue();
        expect(player.position.inMilliseconds, equals(beforeForeignZero));

        // Play Next + Skip Next advances to trackB rather than seeking trackA to 0:00.
        await handler.playNext(trackB);
        await handler.skipToNext();
        await pumpEventQueue();
        expect(handler.currentTrack?.id, equals(trackB.id));
      }
    });

    test('CloudSyncService uses pure-ASCII X-Device-Name header & clean error messages', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final dio = Dio();
      String? seenDeviceHeader;
      String? seenAcceptHeader;
      dio.httpClientAdapter = _MockHttpAdapter((options) async {
        seenDeviceHeader = options.headers['X-Device-Name']?.toString();
        seenAcceptHeader = options.headers['Accept']?.toString();
        throw DioException.connectionTimeout(
          timeout: const Duration(seconds: 20),
          requestOptions: options,
        );
      });
      final service = CloudSyncService(
        database: db,
        dio: dio,
        tokenStore: InMemoryTokenStore(),
      );
      final res = await service.login(
        email: 'user@example.com',
        password: 'password123',
      );
      expect(seenDeviceHeader, equals('MELO Android'));
      expect(seenDeviceHeader!.codeUnits.every((c) => c < 128), isTrue);
      expect(seenAcceptHeader, equals('application/json'));
      expect(res.ok, isFalse);
      expect(res.error, isNotNull);
      expect(res.error!.toLowerCase(), isNot(contains('dio')));
      expect(res.error!.toLowerCase(), contains('longer'));
    });
  });
}

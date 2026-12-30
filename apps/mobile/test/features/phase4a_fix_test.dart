import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:audio_service/audio_service.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart' show ProcessingState;
import 'package:material_ui/material_ui.dart';
import 'package:mobile/audio/audio_providers.dart';
import 'package:mobile/audio/melo_audio_handler.dart';
import 'package:mobile/core/color/palette_extractor.dart';
import 'package:mobile/core/jam/wavelength_controller.dart';
import 'package:mobile/core/jam/wavelength_service.dart';
import 'package:mobile/core/recommendations/radio_service.dart';
import 'package:mobile/core/recommendations/recommendation_engine.dart';
import 'package:mobile/data/db/app_database.dart';
import 'package:mobile/data/models/track.dart';
import 'package:mobile/data/providers/innertube_provider.dart';
import 'package:mobile/data/providers/jiosaavn_provider.dart';
import 'package:mobile/data/providers/stream_resolver.dart';
import 'package:mobile/data/services/discovery_language_guard.dart';
import 'package:mobile/data/services/discovery_paradise_service.dart';
import 'package:mobile/data/services/fresh_finds_service.dart';
import 'package:mobile/data/services/new_release_radar_service.dart';
import 'package:mobile/data/services/recommendation_service.dart';
import 'package:mobile/features/player/desktop_progress_bar.dart';
import 'package:mobile/features/player/now_playing_screen.dart';
import 'package:mobile/features/player/queue_sheet.dart';
import 'package:mobile/screens/home_screen.dart';
import 'package:mobile/widgets/mini_player.dart';
// ignore: depend_on_referenced_packages
import 'package:rxdart/rxdart.dart' show BehaviorSubject;
import 'package:web_socket_channel/web_socket_channel.dart';

class _FakeDiscoveryParadiseService extends Fake
    implements DiscoveryParadiseService {
  @override
  Future<List<DiscoveryTrackCandidate>> getOrRefreshWeeklyFreshCrate({
    DiscoveryLanguage language = DiscoveryLanguage.any,
    bool forceRefresh = false,
    CancelToken? cancelToken,
  }) async =>
      const <DiscoveryTrackCandidate>[];
}

class _TestSink implements WebSocketSink {
  final List<String> sent = <String>[];
  final Completer<void> _done = Completer<void>();
  bool closed = false;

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
    closed = true;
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
  int? get closeCode => _sink.closed ? 1000 : null;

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

class _MockHttpAdapter implements HttpClientAdapter {
  _MockHttpAdapter(this.handler);

  final Future<ResponseBody> Function(RequestOptions options) handler;

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) =>
      handler(options);
}

class _MockAudioHandler extends Fake implements MeloAudioHandler {
  _MockAudioHandler({
    Track? initialTrack,
    bool initialPlaying = false,
    Duration initialPosition = Duration.zero,
    List<Track> initialQueue = const [],
  }) : _currentTrack = initialTrack,
       _playbackSubject = BehaviorSubject<PlaybackState>.seeded(
         PlaybackState(
           playing: initialPlaying,
           updatePosition: initialPosition,
         ),
       ),
       _position = initialPosition,
       _queueTracks = List<Track>.from(initialQueue) {
    _currentTrackController.onListen = () =>
        _currentTrackController.add(_currentTrack);
    _positionController.onListen = () => _positionController.add(_position);
    _durationController.onListen = () => _durationController.add(
      _currentTrack != null
          ? Duration(milliseconds: _currentTrack!.durationMs)
          : const Duration(minutes: 3),
    );
    _queueController.onListen = () => _queueController.add(_queueTracks);
    _indexController.onListen = () => _indexController.add(_currentIndex);
    _processingController.onListen = () =>
        _processingController.add(_processingState);
  }

  Track? _currentTrack;
  final BehaviorSubject<PlaybackState> _playbackSubject;
  Duration _position;
  List<Track> _queueTracks;
  int _currentIndex = 0;
  ProcessingState _processingState = ProcessingState.ready;

  final StreamController<Track?> _currentTrackController =
      StreamController<Track?>.broadcast();
  final StreamController<Duration> _positionController =
      StreamController<Duration>.broadcast();
  final StreamController<Duration?> _durationController =
      StreamController<Duration?>.broadcast();
  final StreamController<List<Track>> _queueController =
      StreamController<List<Track>>.broadcast();
  final StreamController<int> _indexController =
      StreamController<int>.broadcast();
  final StreamController<ProcessingState> _processingController =
      StreamController<ProcessingState>.broadcast();

  final List<Duration> seekCalls = <Duration>[];
  final List<(Track track, bool autoPlay)> loadJamCalls = [];
  int enterJamCount = 0;
  bool lastKeepCurrentTrack = false;
  int playCalls = 0;
  int pauseCalls = 0;
  int skipNextCalls = 0;
  double? lastTempRate;

  @override
  Track? get currentTrack => _currentTrack;

  @override
  Stream<Track?> get currentTrackStream => _currentTrackController.stream;

  @override
  BehaviorSubject<PlaybackState> get playbackState => _playbackSubject;

  @override
  List<bool> get autoplayFlags =>
      List<bool>.filled(_queueTracks.length, false, growable: false);

  @override
  bool get isAutoplayEnabled => false;

  @override
  RadioSessionState? get currentRadioSession => null;

  @override
  bool get isPlayingRadio => false;

  bool get isPlaying => _playbackSubject.value.playing;

  @override
  Duration get currentPosition => _position;

  @override
  Stream<Duration> get positionStream => _positionController.stream;

  @override
  Stream<Duration?> get durationStream => _durationController.stream;

  @override
  List<Track> get queueTracks => _queueTracks;

  @override
  Stream<List<Track>> get queueTracksStream => _queueController.stream;

  @override
  int get currentIndex => _currentIndex;

  @override
  Stream<int> get currentIndexStream => _indexController.stream;

  @override
  ProcessingState get processingState => _processingState;

  @override
  Stream<ProcessingState> get processingStateStream =>
      _processingController.stream;

  void emitProcessingState(ProcessingState state) {
    _processingState = state;
    _processingController.add(state);
  }

  void updatePosition(Duration position) {
    _position = position;
    _positionController.add(position);
    _playbackSubject.add(
      _playbackSubject.value.copyWith(updatePosition: position),
    );
  }

  @override
  Future<void> seek(Duration position) async {
    seekCalls.add(position);
    updatePosition(position);
  }

  @override
  Future<void> play() async {
    playCalls++;
    _playbackSubject.add(_playbackSubject.value.copyWith(playing: true));
  }

  @override
  Future<void> pause() async {
    pauseCalls++;
    _playbackSubject.add(_playbackSubject.value.copyWith(playing: false));
  }

  @override
  Future<void> skipToNext() async {
    skipNextCalls++;
  }

  @override
  Future<void> enterJamMode({
    required JamModeCallbacks callbacks,
    List<Track> initialQueue = const [],
    bool keepCurrentTrack = false,
  }) async {
    enterJamCount++;
    lastKeepCurrentTrack = keepCurrentTrack;
    if (initialQueue.isNotEmpty) {
      _queueTracks = List<Track>.from(initialQueue);
      _queueController.add(_queueTracks);
    }
  }

  @override
  Future<void> exitJamMode({bool resumePersonalPlayback = false}) async {}

  @override
  Future<void> replaceWavelengthQueue(
    List<Track> tracks, {
    int? activeIndex,
  }) async {
    _queueTracks = List<Track>.from(tracks);
    _queueController.add(_queueTracks);
    if (activeIndex != null) {
      _currentIndex = activeIndex;
      _indexController.add(activeIndex);
    }
  }

  @override
  Future<void> preResolveTrack(Track track) async {}

  @override
  Future<void> setTemporaryPlaybackRate(double rate) async {
    lastTempRate = rate;
  }

  @override
  Future<void> restoreBasePlaybackRate() async {
    lastTempRate = 1.0;
  }

  @override
  Future<void> loadJamTrack(
    Track track, {
    Duration initialPosition = Duration.zero,
    bool autoPlay = true,
    List<Track> upcomingQueue = const [],
    Duration Function()? resolveLivePositionAfterBuffer,
  }) async {
    loadJamCalls.add((track, autoPlay));
    _currentTrack = track;
    _currentTrackController.add(track);
    if (upcomingQueue.isNotEmpty) {
      _queueTracks = List<Track>.from([track, ...upcomingQueue]);
      _queueController.add(_queueTracks);
    }
    var targetPos = initialPosition;
    if (resolveLivePositionAfterBuffer != null) {
      targetPos = resolveLivePositionAfterBuffer();
    }
    updatePosition(targetPos);
    _playbackSubject.add(_playbackSubject.value.copyWith(playing: autoPlay));
  }

  @override
  Future<void> dispose() async {
    await _playbackSubject.close();
    await _currentTrackController.close();
    await _positionController.close();
    await _durationController.close();
    await _queueController.close();
    await _indexController.close();
    await _processingController.close();
  }
}

class _CountingInnerTubeProvider extends InnerTubeProvider {
  _CountingInnerTubeProvider()
      : super(verifyStreamBytes: false, fetchVisitorData: false);

  int resolveAudioCalls = 0;

  @override
  Future<ResolvedStream?> resolveStream(
    Track track, {
    AudioQualityPreset quality = AudioQualityPreset.high,
    CancelToken? cancelToken,
  }) async {
    resolveAudioCalls++;
    return const ResolvedStream(
      uri: 'https://redirector.googlevideo.com/videoplayback?id=warm_id',
      isLocal: false,
      format: 'opus',
      bitrateKbps: 256,
      source: 'youtube',
    );
  }
}

Track _makeTrack(
  String id,
  String title,
  String artist, {
  int durationMs = 195000,
  String source = 'youtube',
}) {
  return Track(
    id: id,
    title: title,
    artist: artist,
    album: '$artist Album',
    durationMs: durationMs,
    artworkUrl: 'https://lh3.googleusercontent.com/$id=w544-h544-l90-rj',
    source: source,
    sourceId: id,
  );
}

ResponseBody _jsonResponse(Map<String, dynamic> body, {int status = 200}) {
  return ResponseBody.fromString(
    jsonEncode(body),
    status,
    headers: {
      Headers.contentTypeHeader: [Headers.jsonContentType],
    },
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Phase 4A-Fix — MiniPlayer Interactive Seeking', () {
    testWidgets(
      'horizontal drag on MiniPlayer DesktopProgressBar seeks without triggering skip or NowPlaying',
      (tester) async {
        const track = Track(
          id: 'yt:seek_test',
          title: 'Starboy',
          artist: 'The Weeknd',
          durationMs: 220000,
          artworkUrl:
              'https://lh3.googleusercontent.com/seek_test=w544-h544-l90-rj',
          source: 'youtube',
          sourceId: 'seek_test',
        );
        final handler = _MockAudioHandler(
          initialTrack: track,
          initialPlaying: true,
          initialPosition: const Duration(seconds: 30),
        );
        addTearDown(handler.dispose);

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              audioHandlerProvider.overrideWithValue(handler),
              currentTrackProvider.overrideWith((ref) => Stream.value(track)),
              playbackStateProvider.overrideWith(
                (ref) => Stream.value(
                  PlaybackState(
                    playing: true,
                    updatePosition: const Duration(seconds: 30),
                  ),
                ),
              ),
              positionStreamProvider.overrideWith(
                (ref) => Stream.value(const Duration(seconds: 30)),
              ),
              durationStreamProvider.overrideWith(
                (ref) => Stream.value(const Duration(seconds: 220)),
              ),
              queueProvider.overrideWith((ref) => Stream.value([track])),
              currentIndexProvider.overrideWith((ref) => Stream.value(0)),
              favoriteTrackIdsProvider.overrideWith((ref) => const <String>{}),
              completedDownloadIdsProvider.overrideWith((ref) => const <String>{}),
              currentExtractedPaletteProvider.overrideWith(
                (ref) async => ExtractedPalette.monochrome,
              ),
            ],
            child: const MaterialApp(
              home: Scaffold(
                body: Center(child: MiniPlayer()),
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));

        final progressFinder = find.byType(DesktopProgressBar);
        expect(progressFinder, findsOneWidget);
        final progressWidget = tester.widget<DesktopProgressBar>(progressFinder);
        expect(progressWidget.interactive, isTrue);

        final box = tester.renderObject<RenderBox>(progressFinder);
        final leftCenter = box.localToGlobal(
          Offset(box.size.width * 0.25, box.size.height / 2),
        );
        final gesture = await tester.startGesture(leftCenter);
        await gesture.moveBy(Offset(box.size.width * 0.50, 0));
        await tester.pump();
        await gesture.up();
        await tester.pump(const Duration(milliseconds: 250));

        expect(handler.seekCalls, isNotEmpty);
        expect(handler.seekCalls.last.inSeconds, greaterThan(100));
        expect(handler.skipNextCalls, equals(0));
        expect(find.byType(NowPlayingScreen), findsNothing);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 40));
      },
    );
  });

  group('Phase 4A-Fix — Wavelength 1:1 Desktop Sync, Pause & Queue Parity', () {
    test(
      'starting Wavelength while paused preserves paused state without re-buffering current track',
      () async {
        const pausedTrack = Track(
          id: 'yt:J7p4bzqLvCw',
          title: 'Blinding Lights',
          artist: 'The Weeknd',
          durationMs: 200000,
          artworkUrl: 'https://lh3.googleusercontent.com/bl=w544-h544-l90-rj',
          source: 'youtube',
          sourceId: 'J7p4bzqLvCw',
        );
        final handler = _MockAudioHandler(
          initialTrack: pausedTrack,
          initialPlaying: false,
          initialPosition: const Duration(seconds: 47),
          initialQueue: const [pausedTrack],
        );
        addTearDown(handler.dispose);

        final channel = _TestWsChannel();
        final service = WavelengthService(channelFactory: (_) => channel);
        final controller = WavelengthController(
          service: service,
          audioHandler: handler,
        );
        addTearDown(() async {
          service.dispose();
          await channel.dispose();
        });

        await controller.startRoom();
        expect(service.state.isInRoom, isTrue);
        expect(service.state.isPlaying, isFalse);
        expect(service.state.positionMs, equals(47000));
        expect(handler.enterJamCount, equals(1));
        expect(handler.lastKeepCurrentTrack, isTrue);
        expect(handler.loadJamCalls, isEmpty);
        expect(handler.playCalls, equals(0));

        // Simulate empty initial ROOM_SNAPSHOT from Cloudflare Durable Object upon JOIN.
        service.handleServerMessageForTest(
          jsonEncode({
            'type': 'ROOM_SNAPSHOT',
            'roomCode': service.state.roomCode,
            'hostId': service.state.userId,
            'seqId': 1,
            'track': null,
            'isPlaying': false,
            'positionMs': 0,
            'members': [],
            'queue': [],
          }),
          roomCode: service.state.roomCode!,
        );
        final trackMsg = channel.decodedSent.firstWhere(
          (m) => m['type'] == 'TRACK_CHANGE',
        );
        expect(trackMsg['isPlaying'], isFalse);
        expect(trackMsg['positionMs'], equals(47000));
      },
    );

    test(
      'incoming ROOM_SNAPSHOT syncs Desktop & Mobile queue to handler & keeps guest paused when paused',
      () async {
        final handler = _MockAudioHandler(initialPlaying: false);
        addTearDown(handler.dispose);

        final channel = _TestWsChannel();
        final service = WavelengthService(channelFactory: (_) => channel);
        final controller = WavelengthController(
          service: service,
          audioHandler: handler,
        );
        addTearDown(() async {
          service.dispose();
          await channel.dispose();
        });

        await controller.joinRoom(roomCode: 'MELO42');

        service.handleServerMessageForTest(
          jsonEncode({
            'type': 'ROOM_SNAPSHOT',
            'roomCode': 'MELO42',
            'hostId': 'desktop_host_1',
            'senderId': 'desktop_host_1',
            'seqId': 9,
            'controlMode': 'shared',
            'autoplayEnabled': true,
            'isPlaying': false,
            'positionMs': 24000,
            'updatedAtServerMs': DateTime.now().millisecondsSinceEpoch,
            'track': {
              'id': 'J7p4bzqLvCw',
              'videoId': 'J7p4bzqLvCw',
              'title': 'After Hours',
              'artists': [
                {'name': 'The Weeknd'},
              ],
              'thumbnail':
                  'https://lh3.googleusercontent.com/ah=w544-h544-l90-rj',
              'duration': 361,
              'provider': 'youtube',
            },
            'queue': [
              {
                'id': 'q1',
                'addedBy': 'desktop_host_1',
                'addedByName': 'Mac',
                'track': {
                  'videoId': 'next123',
                  'title': 'Less Than Zero',
                  'artist': 'The Weeknd',
                  'coverUrl':
                      'https://lh3.googleusercontent.com/ltz=w544-h544-l90-rj',
                  'durationMs': 211000,
                },
              },
            ],
          }),
          roomCode: 'MELO42',
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));

        expect(controller.state.queue.length, equals(1));
        expect(controller.state.queue.first.track.title, equals('Less Than Zero'));
        expect(handler.queueTracks.map((t) => t.title), contains('Less Than Zero'));
        expect(handler.loadJamCalls.length, equals(1));
        expect(handler.loadJamCalls.first.$2, isFalse);
        expect(handler.playCalls, equals(0));
      },
    );

    testWidgets(
      'QueueSheetView renders live Wavelength Shared Queue badge & tracks',
      (tester) async {
        final handler = _MockAudioHandler();
        addTearDown(handler.dispose);
        final channel = _TestWsChannel();
        final service = WavelengthService(channelFactory: (_) => channel);
        final controller = WavelengthController(
          service: service,
          audioHandler: handler,
        );
        addTearDown(() async {
          service.dispose();
          await channel.dispose();
        });

        await controller.joinRoom(roomCode: 'WAVE99');
        service.handleServerMessageForTest(
          jsonEncode({
            'type': 'QUEUE_UPDATE',
            'roomCode': 'WAVE99',
            'senderId': 'peer_1',
            'seqId': 3,
            'queue': [
              {
                'id': 'qi_1',
                'addedBy': 'peer_1',
                'addedByName': 'Aarav',
                'track': {
                  'id': 'yt:q_track_1',
                  'title': 'Timeless',
                  'artist': 'The Weeknd',
                  'durationMs': 256000,
                },
              },
            ],
          }),
          roomCode: 'WAVE99',
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              audioHandlerProvider.overrideWithValue(handler),
              wavelengthServiceProvider.overrideWithValue(service),
              wavelengthControllerProvider.overrideWith((ref) => controller),
              completedDownloadIdsProvider.overrideWithValue(const <String>{}),
              queueProvider.overrideWith((ref) => handler.queueTracksStream),
              currentTrackProvider.overrideWith(
                (ref) => handler.currentTrackStream,
              ),
              currentIndexProvider.overrideWith(
                (ref) => handler.currentIndexStream,
              ),
            ],
            child: const MaterialApp(
              home: Scaffold(body: QueueSheetView()),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 500));

        expect(find.byKey(const Key('queue_wavelength_banner')), findsOneWidget);
        expect(find.text('Timeless'), findsOneWidget);
        expect(find.textContaining('Added by Aarav'), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );

    test(
      '5-ping burst lowest-RTT clock offset, post-buffer catch-up snap, drift nudge & preResolve work',
      () async {
        final clockNow = DateTime.fromMillisecondsSinceEpoch(1700000000000);
        final channel = _TestWsChannel();
        final service = WavelengthService(
          channelFactory: (_) => channel,
          nowProvider: () => clockNow,
        );
        final handler = _MockAudioHandler(initialPlaying: true);
        final controller = WavelengthController(
          service: service,
          audioHandler: handler,
        );
        addTearDown(() async {
          controller.dispose();
          service.dispose();
          await channel.dispose();
          await handler.dispose();
        });

        await controller.joinRoom(roomCode: 'SYNC77');
        // Send 2 simulated PONGs: noisy 120ms RTT vs clean 16ms RTT -> lowest RTT wins.
        service.handleServerMessageForTest(
          jsonEncode({
            'type': 'PONG',
            'roomCode': 'SYNC77',
            'clientTimeMs': clockNow.millisecondsSinceEpoch - 120,
            'serverTimeMs': clockNow.millisecondsSinceEpoch + 400,
          }),
          roomCode: 'SYNC77',
        );
        service.handleServerMessageForTest(
          jsonEncode({
            'type': 'PONG',
            'roomCode': 'SYNC77',
            'clientTimeMs': clockNow.millisecondsSinceEpoch - 16,
            'serverTimeMs': clockNow.millisecondsSinceEpoch + 92,
          }),
          roomCode: 'SYNC77',
        );
        expect(service.state.latencyMs, equals(8));
        expect(service.state.clockOffsetMs, closeTo(100.0, 0.1));

        expect(
          WavelengthController.computeDriftPlaybackRate(
            localPositionMs: 1000,
            targetPositionMs: 1040,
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

        // Post-buffer ProcessingState.ready catch-up snaps if track loads via TRACK_CHANGE then finishes buffering.
        handler.emitProcessingState(ProcessingState.buffering);
        handler.updatePosition(const Duration(seconds: 5));
        service.handleServerMessageForTest(
          jsonEncode({
            'type': 'TRACK_CHANGE',
            'roomCode': 'SYNC77',
            'senderId': 'peer_host',
            'seqId': 12,
            'isPlaying': true,
            'positionMs': 25000,
            'updatedAtServerMs':
                DateTime.now().millisecondsSinceEpoch + 100,
            'track': {
              'id': 'yt:post_ready_track',
              'videoId': 'post_ready_track',
              'title': 'Post Buffer Song',
              'artist': 'The Weeknd',
              'durationMs': 210000,
            },
          }),
          roomCode: 'SYNC77',
        );
        await Future<void>.delayed(const Duration(milliseconds: 30));
        // Now simulate server advancing + decoder becoming ready -> post-ready catch-up snaps!
        handler.updatePosition(const Duration(seconds: 10));
        handler.emitProcessingState(ProcessingState.ready);
        await Future<void>.delayed(const Duration(milliseconds: 40));
        expect(handler.seekCalls.last.inMilliseconds, greaterThan(20000));

        // StreamResolver.preResolve warms memory URL cache without duplicate HTTP calls.
        final resolverDb = AppDatabase(NativeDatabase.memory());
        addTearDown(resolverDb.close);
        final yt = _CountingInnerTubeProvider();
        final resolver = StreamResolver(
          downloadsDao: resolverDb.downloadsDao,
          tracksDao: resolverDb.tracksDao,
          settingsDao: resolverDb.settingsDao,
          providers: [yt],
        );
        final track = _makeTrack('yt:warm_id', 'Warm Song', 'The Weeknd');
        await resolver.preResolve(track);
        final firstResolved = await resolver.resolve(track);
        expect(firstResolved, isNotNull);
        expect(firstResolved?.resolvedFromTier, equals('memory_cache'));
        expect(yt.resolveAudioCalls, equals(1));
      },
    );
  });

  group('Phase 4A-Fix — Home Live Fetching, Daily & Mood Mixes, Mood Chips', () {
    test(
      'InnerTubeProvider searchStudioAudio falls back automatically to unfiltered query when Songs filter returns < 3 items',
      () async {
        final seenParams = <String?>[];
        final dio = Dio()
          ..httpClientAdapter = _MockHttpAdapter((options) async {
            final map = options.data as Map<String, dynamic>;
            final params = map['params'] as String?;
            seenParams.add(params);
            if (params != null) {
              return _jsonResponse({
                'contents': {
                  'tabbedSearchResultsRenderer': {
                    'tabs': [
                      {
                        'tabRenderer': {
                          'content': {
                            'sectionListRenderer': {
                              'contents': [
                                {
                                  'musicShelfRenderer': {
                                    'contents': [
                                      {
                                        'musicResponsiveListItemRenderer': {
                                          'playlistItemData': {
                                            'videoId': 'v1_only',
                                          },
                                          'flexColumns': [
                                            {
                                              'musicResponsiveListItemFlexColumnRenderer': {
                                                'text': {
                                                  'runs': [
                                                    {'text': 'Glock In My Lap'},
                                                  ],
                                                },
                                              },
                                            },
                                            {
                                              'musicResponsiveListItemFlexColumnRenderer': {
                                                'text': {
                                                  'runs': [
                                                    {'text': '21 Savage'},
                                                  ],
                                                },
                                              },
                                            },
                                          ],
                                        },
                                      },
                                    ],
                                  },
                                },
                              ],
                            },
                          },
                        },
                      },
                    ],
                  },
                },
              });
            }
            return _jsonResponse({
              'contents': {
                'sectionListRenderer': {
                  'contents': [
                    {
                      'musicShelfRenderer': {
                        'contents': [
                          for (final id in ['v1_only', 'v2_ext', 'v3_ext', 'v4_ext'])
                            {
                              'musicResponsiveListItemRenderer': {
                                'playlistItemData': {'videoId': id},
                                'flexColumns': [
                                  {
                                    'musicResponsiveListItemFlexColumnRenderer': {
                                      'text': {
                                        'runs': [
                                          {'text': 'Savage Track $id'},
                                        ],
                                      },
                                    },
                                  },
                                  {
                                    'musicResponsiveListItemFlexColumnRenderer': {
                                      'text': {
                                        'runs': [
                                          {'text': '21 Savage'},
                                        ],
                                      },
                                    },
                                  },
                                ],
                              },
                            },
                        ],
                      },
                    },
                  ],
                },
              },
            });
          });

        final yt = InnerTubeProvider(
          dio: dio,
          verifyStreamBytes: false,
          fetchVisitorData: false,
        );
        final results = await yt.searchStudioAudio('21 Savage songs', limit: 8);
        expect(
          seenParams,
          equals(['Eg-KAQwIARAAGAAgACgAMABqChAEEAMQCRAFEAo=', null]),
        );
        expect(results.length, equals(4));
        expect(results.first.sourceId, equals('v1_only'));
      },
    );

    test(
      'RecommendationService delivers 12-16 Quick Picks, 3-4 Daily Mixes (15-20), 4 Mood Mixes (15-20), Unheard & Real Artists with zero starter leakage',
      () async {
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final engine = RecommendationEngine(db: db, libraryDao: db.libraryDao);
        await engine.saveTasteProfile(
          languages: const ['English', 'Hindi'],
          seedArtists: const [
            '21 Savage',
            'Metro Boomin',
            'Arijit Singh',
            'The Weeknd',
          ],
        );

        final multiSourceDio = Dio()
          ..httpClientAdapter = _MockHttpAdapter((options) async {
            final uri = options.uri.toString();
            if (uri.contains('api.deezer.com/search/artist')) {
              return _jsonResponse({
                'data': [
                  {'id': 42, 'name': options.queryParameters['q']},
                ],
              });
            }
            if (uri.contains('api.deezer.com/artist/42/top')) {
              return _jsonResponse({
                'data': [
                  for (var i = 1; i <= 10; i++)
                    {
                      'id': 'dz_$i',
                      'title_short': 'Studio Cut $i',
                      'duration': 185 + i,
                      'artist': {'name': 'Metro Boomin'},
                      'album': {
                        'title': 'Heroes',
                        'cover_xl':
                            'https://e-cdns-images.dzcdn.net/images/cover/dz$i/1000x1000.jpg',
                      },
                    },
                ],
              });
            }
            if (uri.contains('itunes.apple.com/search')) {
              final term = options.queryParameters['term'] as String? ?? 'Artist';
              return _jsonResponse({
                'results': [
                  for (var i = 1; i <= 10; i++)
                    {
                      'trackId': 'it_${term.hashCode}_$i',
                      'trackName': 'Midnight Anthem $i',
                      'artistName': term.split(' ').take(2).join(' '),
                      'collectionName': 'Album $i',
                      'trackTimeMillis': 202000,
                      'artworkUrl100':
                          'https://is1-ssl.mzstatic.com/image/thumb/art_$i/100x100bb.jpg',
                    },
                ],
              });
            }
            return _jsonResponse({});
          });

        final dioYtBroken = Dio()
          ..httpClientAdapter = _MockHttpAdapter(
            (_) async => _jsonResponse({}, status: 500),
          );
        final brokenYt = InnerTubeProvider(
          dio: dioYtBroken,
          verifyStreamBytes: false,
          fetchVisitorData: false,
        );
        final jio = JioSaavnProvider(
          dio: Dio()
            ..httpClientAdapter = _MockHttpAdapter((options) async {
              return _jsonResponse({
                'results': [
                  for (var i = 1; i <= 8; i++)
                    {
                      'id': 'js_$i',
                      'song': 'Hindi Melody $i',
                      'primary_artists': 'Arijit Singh',
                      'album': 'Soul',
                      'duration': '210',
                      'image':
                          'https://c.saavncdn.com/test/js_${i}_500x500.jpg',
                    },
                ],
              });
            }),
        );
        final resolver = StreamResolver(
          downloadsDao: db.downloadsDao,
          tracksDao: db.tracksDao,
          settingsDao: db.settingsDao,
          providers: [brokenYt, jio],
        );

        final recService = RecommendationService(
          libraryDao: db.libraryDao,
          streamResolver: resolver,
          engine: engine,
          dio: multiSourceDio,
        );

        final feed = await recService.buildHomeFeed(forceRefresh: true);
        expect(feed.quickPicks.length, inInclusiveRange(12, 16));
        expect(feed.dailyMixes.length, inInclusiveRange(3, 4));
        for (final mix in feed.dailyMixes) {
          expect(mix.tracks.length, inInclusiveRange(15, 20));
        }
        expect(feed.moodMixes.length, equals(4));
        for (final mix in feed.moodMixes) {
          expect(mix.tracks.length, inInclusiveRange(15, 20));
        }
        expect(feed.unheardFromTaste, isNotEmpty);
        expect(feed.artists.any((a) => a.isStarter), isFalse);
        expect(
          feed.artists.map((a) => a.name.toLowerCase()),
          containsAll(['21 savage', 'metro boomin', 'arijit singh']),
        );
        final allTitles = [
          ...feed.quickPicks,
          ...feed.topPicks,
          ...feed.unheardFromTaste,
        ].map((t) => t.title.toLowerCase());
        expect(allTitles, isNot(contains('kesariya')));
        expect(allTitles, isNot(contains('lover')));
      },
    );

    testWidgets(
      'HomeScreen renders Mood Filter Chips, Your Daily Mixes, Mood Mixes & opens Mix Detail Sheet',
      (tester) async {
        final handler = _MockAudioHandler();
        addTearDown(handler.dispose);
        final ws = WavelengthService(channelFactory: (_) => _TestWsChannel());
        final wc = WavelengthController(service: ws);
        addTearDown(ws.dispose);

        final pool = [
          for (var i = 1; i <= 18; i++)
            _makeTrack('t_$i', 'Track $i', i.isEven ? '21 Savage' : 'The Weeknd'),
        ];
        final fakeFeed = HomeFeedData(
          quickResume: const [],
          topPicks: pool.take(4).toList(),
          recentlyPlayed: const [],
          artists: const [
            ArtistSpotlight(name: '21 Savage'),
            ArtistSpotlight(name: 'The Weeknd'),
          ],
          isColdStart: false,
          quickPicks: pool.take(12).toList(),
          unheardFromTaste: pool.skip(10).take(6).toList(),
          dailyMixes: [
            HomeMix(
              id: 'daily_mix_1',
              title: 'Daily Mix 1',
              subtitle: '21 Savage & The Weeknd',
              tracks: pool,
            ),
            HomeMix(
              id: 'daily_mix_2',
              title: 'Daily Mix 2',
              subtitle: 'Metro Boomin & The Weeknd',
              tracks: pool.reversed.toList(),
            ),
            HomeMix(
              id: 'daily_mix_3',
              title: 'Daily Mix 3',
              subtitle: '21 Savage & Metro Boomin',
              tracks: pool,
            ),
          ],
          moodMixes: [
            HomeMix(
              id: 'mood_mix_chill',
              title: 'Chill Mix',
              subtitle: 'Laid-back cuts · The Weeknd',
              tracks: pool,
            ),
          ],
        );

        HomeMoodFilter? lastRequestedMood;
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              audioHandlerProvider.overrideWithValue(handler),
              completedDownloadIdsProvider.overrideWithValue(<String>{}),
              favoritesStreamProvider.overrideWith((ref) => Stream.value(const [])),
              wavelengthControllerProvider.overrideWith((ref) => wc),
              freshFindsProvider.overrideWith(
                (ref) async => const FreshFindsStateResult(
                  tracks: [],
                  onboardingLanguages: ['English'],
                  languagePills: ['English'],
                  activeLanguage: 'English',
                  availableGenres: [FreshFindsGenre.mix],
                  activeGenre: FreshFindsGenre.mix,
                ),
              ),
              newReleaseRadarProvider.overrideWith(
                (ref) async => const <NewReleaseEntry>[],
              ),
              usernameProvider.overrideWith((ref) async => ''),
              discoveryParadiseServiceProvider.overrideWithValue(
                _FakeDiscoveryParadiseService(),
              ),
              homeFeedProvider.overrideWith((ref) async {
                lastRequestedMood = ref.watch(homeMoodFilterProvider);
                return fakeFeed;
              }),
            ],
            child: const MaterialApp(
              home: HomeScreen(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('home_mood_chips_bar')), findsOneWidget);
        expect(find.text('All'), findsOneWidget);
        expect(find.text('Energize'), findsOneWidget);
        expect(find.text('Chill'), findsOneWidget);
        expect(lastRequestedMood, equals(HomeMoodFilter.all));

        await tester.tap(find.byKey(const Key('home_mood_chip_chill')));
        await tester.pumpAndSettle();
        expect(lastRequestedMood, equals(HomeMoodFilter.chill));

        await tester.scrollUntilVisible(
          find.byKey(const Key('home_daily_mixes_section')),
          300,
          scrollable: find.byType(Scrollable).first,
        );
        expect(find.text('Your Daily Mixes'), findsOneWidget);
        await tester.ensureVisible(
          find.byKey(const Key('home_mix_card_daily_mix_1')),
        );
        await tester.tap(find.byKey(const Key('home_mix_card_daily_mix_1')));
        await tester.pumpAndSettle();

        expect(find.text('Play All'), findsOneWidget);
        expect(find.text('Shuffle'), findsOneWidget);
        expect(find.text('18 songs'), findsWidgets);

        // Dismiss sheet and verify Mood Mixes section right below Daily Mixes.
        Navigator.of(tester.element(find.text('Play All'))).pop();
        await tester.pumpAndSettle();

        await tester.scrollUntilVisible(
          find.byKey(const Key('home_mood_mixes_section')),
          300,
          scrollable: find.byType(Scrollable).first,
        );
        expect(find.byKey(const Key('home_mood_mixes_section')), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );
  });
}

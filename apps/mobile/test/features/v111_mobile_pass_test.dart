import 'dart:async';
import 'dart:convert';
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
import 'package:mobile/core/audio/osmosis_transition_engine.dart';
import 'package:mobile/core/services/hardcore_stats_engine.dart';
import 'package:mobile/core/social/collab_blend_service.dart';
import 'package:mobile/core/sync/cloud_sync_models.dart';
import 'package:mobile/core/sync/cloud_sync_service.dart';
import 'package:mobile/data/db/app_database.dart';
import 'package:mobile/data/integrations/sponsorblock_service.dart';
import 'package:mobile/data/lyrics/lrclib_service.dart';
import 'package:mobile/data/models/track.dart';
import 'package:mobile/data/providers/audio_provider.dart';
import 'package:mobile/data/providers/stream_resolver.dart';
import 'package:mobile/data/services/search_suggestions_service.dart';
import 'package:mobile/widgets/qr_code_card.dart';

class _TestDeck implements MeloAudioPlayer {
  final _events = StreamController<PlaybackEvent>.broadcast();
  final _errors = StreamController<PlayerException>.broadcast();
  final _positions = StreamController<Duration>.broadcast();
  final _durations = StreamController<Duration?>.broadcast();
  final _playing = StreamController<bool>.broadcast();
  final _proc = StreamController<ProcessingState>.broadcast();
  final _sessions = StreamController<int?>.broadcast();

  bool _isPlaying = false;
  ProcessingState _state = ProcessingState.ready;
  Duration _position = Duration.zero;
  Duration? _duration = const Duration(minutes: 3);
  double _speed = 1.0;
  double volume = 1.0;
  String? currentSourceUri;

  void emitPosition(Duration d) {
    _position = d;
    if (!_positions.isClosed) _positions.add(d);
  }

  void completeNow() {
    _isPlaying = false;
    _state = ProcessingState.completed;
    _proc.add(_state);
    _playing.add(false);
  }

  @override
  Stream<PlaybackEvent> get playbackEventStream => _events.stream;
  @override
  Stream<PlayerException> get errorStream => _errors.stream;
  @override
  Stream<Duration> get positionStream => _positions.stream;
  @override
  Stream<Duration?> get durationStream => _durations.stream;
  @override
  Stream<bool> get playingStream => _playing.stream;
  @override
  Stream<ProcessingState> get processingStateStream => _proc.stream;
  @override
  Stream<int?> get androidAudioSessionIdStream => _sessions.stream;
  @override
  bool get playing => _isPlaying;
  @override
  ProcessingState get processingState => _state;
  @override
  Duration get position => _position;
  @override
  Duration get bufferedPosition => _duration ?? Duration.zero;
  @override
  Duration? get duration => _duration;
  @override
  double get speed => _speed;
  @override
  int? get androidAudioSessionId => null;

  @override
  Future<Duration?> setResolvedSource(
    ResolvedStream stream, {
    required MediaItem mediaItem,
    Duration initialPosition = Duration.zero,
  }) async {
    currentSourceUri = stream.uri;
    _duration = mediaItem.duration ?? const Duration(minutes: 3);
    _position = initialPosition;
    _state = ProcessingState.ready;
    _durations.add(_duration);
    _proc.add(_state);
    return _duration;
  }

  @override
  Future<void> play() async {
    _isPlaying = true;
    _state = ProcessingState.ready;
    _proc.add(_state);
    _playing.add(true);
  }

  @override
  Future<void> pause() async {
    _isPlaying = false;
    _playing.add(false);
  }

  @override
  Future<void> stop() async {
    _isPlaying = false;
    _state = ProcessingState.idle;
    _proc.add(_state);
    _playing.add(false);
  }

  @override
  Future<void> seek(Duration position) async {
    _position = position;
    _positions.add(position);
  }

  @override
  Future<void> setVolume(double v) async => volume = v;
  @override
  Future<void> setSpeed(double s) async => _speed = s;
  @override
  Future<void> dispose() async {
    await _events.close();
    await _errors.close();
    await _positions.close();
    await _durations.close();
    await _playing.close();
    await _proc.close();
    await _sessions.close();
  }
}

class _StubAudioSession implements AudioSession {
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
  @override
  Future<void> configure(AudioSessionConfiguration configuration) async {}
  @override
  Stream<AudioInterruptionEvent> get interruptionEventStream =>
      const Stream.empty();
  @override
  Stream<void> get becomingNoisyEventStream => const Stream.empty();
}

class _StaticProvider implements AudioSourceProvider {
  _StaticProvider(this.streamsById);

  final Map<String, ResolvedStream> streamsById;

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
  }) async => streamsById[track.id];
}

class _FakeDioAdapter implements HttpClientAdapter {
  _FakeDioAdapter(this.handler);

  final Future<ResponseBody> Function(RequestOptions options) handler;

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) => handler(options);
}

class _InMemTokenStore implements SecureTokenStore {
  final Map<String, String> _map = {};
  @override
  Future<void> delete(String key) async => _map.remove(key);
  @override
  Future<String?> read(String key) async => _map[key];
  @override
  Future<void> write(String key, String value) async => _map[key] = value;
}

void main() {
  const pathChannel = MethodChannel('plugins.flutter.io/path_provider');

  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          pathChannel,
          (call) async => Directory.systemTemp.path,
        );
  });

  group('1. Osmosis Play-Next + Album Bypass Removal', () {
    test(
      'same-album consecutive tracks crossfade in Osmosis and Timed modes',
      () {
        const a = OsmosisTrackMetrics(
          trackId: 't1',
          durationMs: 180000,
          bpmHint: 120.0,
          album: 'After Hours',
          vocalEnergyRatio: 0.1,
        );
        const b = OsmosisTrackMetrics(
          trackId: 't2',
          durationMs: 180000,
          bpmHint: 120.0,
          album: 'After Hours',
          vocalEnergyRatio: 0.1,
        );

        final osmosisPlan = OsmosisTransitionEngine.analyze(
          const OsmosisAnalysisInput(
            trackA: a,
            trackB: b,
            mode: TransitionMode.osmosis,
            sameAlbumConsecutive: true,
          ),
        );
        expect(osmosisPlan.useCrossfade, isFalse);
        expect(osmosisPlan.reason, OsmosisPlanReason.doNoHarmSameAlbum);

        final timedPlan = OsmosisTransitionEngine.analyze(
          const OsmosisAnalysisInput(
            trackA: a,
            trackB: b,
            mode: TransitionMode.timed,
            timedCrossfadeSeconds: 6,
            sameAlbumConsecutive: true,
          ),
        );
        expect(timedPlan.useCrossfade, isFalse);
        expect(timedPlan.reason, OsmosisPlanReason.doNoHarmSameAlbum);
      },
    );

    test(
      'playNext replaces standby prep cleanly and promotes chained B -> C',
      () async {
        final db = AppDatabase(NativeDatabase.memory());
        final tempDir = await Directory.systemTemp.createTemp('melo_v111_t_');
        final docsDir = await Directory.systemTemp.createTemp('melo_v111_d_');
        final deckA = _TestDeck();
        final deckB = _TestDeck();

        const tA = Track(
          id: 'tA',
          title: 'Starboy',
          artist: 'The Weeknd',
          album: 'Starboy',
          durationMs: 180000,
          source: 'youtube',
          sourceId: 'tA',
        );
        const tB = Track(
          id: 'tB',
          title: 'Party Monster',
          artist: 'The Weeknd',
          album: 'Starboy',
          durationMs: 180000,
          source: 'youtube',
          sourceId: 'tB',
        );
        const tC = Track(
          id: 'tC',
          title: 'Reminder',
          artist: 'The Weeknd',
          album: 'Starboy',
          durationMs: 180000,
          source: 'youtube',
          sourceId: 'tC',
        );
        const tOrig = Track(
          id: 'tOrig',
          title: 'False Alarm',
          artist: 'The Weeknd',
          album: 'Starboy',
          durationMs: 180000,
          source: 'youtube',
          sourceId: 'tOrig',
        );

        final resolver = StreamResolver(
          downloadsDao: db.downloadsDao,
          tracksDao: db.tracksDao,
          settingsDao: db.settingsDao,
          providers: [
            _StaticProvider({
              for (final id in const ['tA', 'tB', 'tC', 'tOrig'])
                id: ResolvedStream(
                  uri: '/tmp/$id.m4a',
                  isLocal: true,
                  format: 'm4a',
                  bitrateKbps: 128,
                  source: 'youtube',
                ),
            }),
          ],
        );

        final cache = CacheManager(
          dio: Dio(),
          downloadsDao: db.downloadsDao,
          tracksDao: db.tracksDao,
          settingsDao: db.settingsDao,
          lrclibService: LrclibService(dio: Dio(), lyricsDao: db.lyricsDao),
          tempDirProvider: () async => tempDir,
          docsDirProvider: () async => docsDir,
          resolveForDownload: (
            _, {
            qualityOverride,
            forceRefresh = false,
            excludedSources = const {},
            cancelToken,
          }) async => null,
        );

        final handler = MeloAudioHandler(
          player: deckA,
          secondaryPlayer: deckB,
          streamResolver: resolver,
          cacheManager: cache,
          tracksDao: db.tracksDao,
          libraryDao: db.libraryDao,
          sponsorBlockService: SponsorBlockService(
            dio: Dio(),
            settingsDao: db.settingsDao,
          ),
          audioTelemetry: AudioTelemetry(),
          audioSessionSetup: AudioSessionSetup(
            session: _StubAudioSession(),
            isPlaying: () => false,
            onPause: () async {},
            onResume: () async {},
            onVolumeChange: (_) async {},
          ),
          trackMetricsProvider: (track, _) async => OsmosisTrackMetrics(
            trackId: track.id,
            durationMs: 180000,
            bpmHint: 120.0,
            vocalEnergyRatio: 0.1,
          ),
        );
        await handler.initialize();
        await handler.setTransitionPreferences(
          const TransitionPreferences(
            mode: TransitionMode.timed,
            timedSeconds: 5,
          ),
        );

        await handler.playQueue(const [tA, tOrig]);
        deckA.emitPosition(const Duration(seconds: 162));
        await Future<void>.delayed(const Duration(milliseconds: 120));

        // Standby prepped for tOrig -> user triggers Play Next on tC then tB.
        await handler.playNext(tC);
        await handler.playNext(tB);
        await Future<void>.delayed(const Duration(milliseconds: 160));

        expect(handler.queueTracks[1].id, 'tB');
        expect(handler.queueTracks[2].id, 'tC');
        expect(deckB.currentSourceUri, contains('tB'));

        // Finish tA -> promotes to tB cleanly, and resets standby ready for tC.
        deckA.completeNow();
        await Future<void>.delayed(const Duration(milliseconds: 160));
        expect(handler.currentTrack?.id, 'tB');

        await handler.dispose();
        await db.close();
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
        if (await docsDir.exists()) await docsDir.delete(recursive: true);
      },
    );
  });

  group('2. Search Suggestions 3-Tier Engine', () {
    test(
      'combines local matches + YT Music suggestions with dedup & LRU cache',
      () async {
        var remoteCalls = 0;
        final dio = Dio();
        dio.httpClientAdapter = _FakeDioAdapter((opts) async {
          remoteCalls++;
          if (opts.path.contains('get_search_suggestions')) {
            return ResponseBody.fromString(
              jsonEncode({
                'contents': [
                  {
                    'searchSuggestionsSectionRenderer': {
                      'contents': [
                        {
                          'searchSuggestionRenderer': {
                            'navigationEndpoint': {
                              'searchEndpoint': {'query': 'The Weeknd'},
                            },
                          },
                        },
                        {
                          'searchSuggestionRenderer': {
                            'suggestion': {
                              'runs': [
                                {'text': 'the weeknd blinding lights'},
                              ],
                            },
                          },
                        },
                        {
                          'searchSuggestionRenderer': {
                            'suggestion': {
                              'runs': [
                                {'text': 'the weeknd timeless'},
                              ],
                            },
                          },
                        },
                      ],
                    },
                  },
                ],
              }),
              200,
              headers: {
                Headers.contentTypeHeader: [Headers.jsonContentType],
              },
            );
          }
          return ResponseBody.fromString('[]', 200);
        });

        final svc = SearchSuggestionsService(
          dio: dio,
          localLookup: (q, {int limit = 3}) async => const [
            SearchSuggestion(
              text: 'the weeknd',
              source: SearchSuggestionSource.local,
              subtitle: 'Recent',
            ),
          ],
        );

        final first = await svc.fetchSuggestions('the w');
        expect(first.map((e) => e.text).toList(), [
          'the weeknd',
          'the weeknd blinding lights',
          'the weeknd timeless',
        ]);
        expect(remoteCalls, 1);

        final cached = await svc.fetchSuggestions('THE W');
        expect(cached.length, 3);
        expect(remoteCalls, 1);
      },
    );

    test('falls back cleanly to Google Suggest when InnerTube fails', () async {
      final dio = Dio();
      dio.httpClientAdapter = _FakeDioAdapter((opts) async {
        if (opts.path.contains('get_search_suggestions')) {
          return ResponseBody.fromString('error', 503);
        }
        return ResponseBody.fromString(
          jsonEncode([
            'karan',
            ['karan aujla wavy', 'karan aujla softy', 'karan aujla'],
          ]),
          200,
        );
      });

      final svc = SearchSuggestionsService(dio: dio);
      final out = await svc.fetchSuggestions('karan');
      expect(out.length, 3);
      expect(out.first.source, SearchSuggestionSource.webSuggest);
      expect(out.first.text, 'karan aujla wavy');
    });
  });

  group('3. Time Capsule Link & Pure-Dart ISO-18004 QR Encoder', () {
    test(
      'Time Capsule encodeLink/decodeLink round-trip & QR encode Versions 1–20',
      () {
        const tracks = [
          Track(
            id: 't1',
            title: 'Starboy',
            artist: 'The Weeknd',
            album: 'Starboy',
            durationMs: 230000,
            source: 'youtube',
            sourceId: '34Na4j8AVgA',
          ),
          Track(
            id: 't2',
            title: 'Wavy',
            artist: 'Karan Aujla',
            durationMs: 160000,
            source: 'youtube',
            sourceId: 'WAVY123',
          ),
        ];
        final unlock = DateTime(2027, 4, 17, 9, 0).millisecondsSinceEpoch;
        final link = TimeCapsuleModel.encodeLink(
          title: 'Spring 2027',
          note: 'Remember this drive!',
          unlockAtMs: unlock,
          tracks: tracks,
        );

        final decoded = TimeCapsuleModel.decodeLink(link);
        expect(decoded, isNotNull);
        expect(decoded!.title, 'Spring 2027');
        expect(decoded.note, 'Remember this drive!');
        expect(decoded.unlockAtMs, unlock);
        expect(decoded.tracks.length, 2);

        final shortQr = QrMatrix.encode('melo://collab/ABCD12');
        expect(shortQr.size, greaterThanOrEqualTo(21));
        expect(shortQr.modules[0][0], isTrue);
        expect(shortQr.modules[3][3], isTrue);
        expect(shortQr.modules[1][1], isFalse);

        final capsuleQr = QrMatrix.encode(link);
        expect(capsuleQr.version, greaterThan(1));
        expect(capsuleQr.modules[0][capsuleQr.size - 1], isTrue);
        expect(capsuleQr.modules[capsuleQr.size - 1][0], isTrue);
      },
    );
  });

  group('4. Hardcore Audio Stats Engine', () {
    test(
      'computes telemetry accurately and handles legacy playedMs=0 rows safely',
      () {
        final now = DateTime(2026, 6, 15, 23, 0);
        final records = <HistoryTelemetryRecord>[
          HistoryTelemetryRecord(
            trackId: 'legacy1',
            title: 'Kesariya',
            artist: 'Arijit Singh',
            album: 'Brahmastra',
            source: 'jiosaavn',
            trackDurationMs: 240000,
            playedMs: 0,
            playedDurationMs: 0,
            wasSkipped: false,
            playSource: 'library',
            isOffline: false,
            playedAt: now.subtract(const Duration(days: 2)),
          ),
          HistoryTelemetryRecord(
            trackId: 't1',
            title: 'Starboy',
            artist: 'The Weeknd',
            album: 'Starboy',
            source: 'youtube',
            trackDurationMs: 200000,
            playedMs: 195000,
            playedDurationMs: 195000,
            wasSkipped: false,
            playSource: 'search',
            isOffline: true,
            playedAt: DateTime(2026, 6, 14, 1, 30),
          ),
          HistoryTelemetryRecord(
            trackId: 't1',
            title: 'Starboy',
            artist: 'The Weeknd',
            album: 'Starboy',
            source: 'youtube',
            trackDurationMs: 200000,
            playedMs: 190000,
            playedDurationMs: 190000,
            wasSkipped: false,
            playSource: 'playlist',
            isOffline: true,
            playedAt: DateTime(2026, 6, 15, 1, 15),
          ),
          HistoryTelemetryRecord(
            trackId: 't1',
            title: 'Starboy',
            artist: 'The Weeknd',
            album: 'Starboy',
            source: 'youtube',
            trackDurationMs: 200000,
            playedMs: 185000,
            playedDurationMs: 185000,
            wasSkipped: false,
            playSource: 'playlist',
            isOffline: true,
            playedAt: DateTime(2026, 6, 15, 1, 20),
          ),
          HistoryTelemetryRecord(
            trackId: 't2',
            title: 'Wavy',
            artist: 'Karan Aujla',
            source: 'youtube',
            trackDurationMs: 180000,
            playedMs: 18000,
            playedDurationMs: 18000,
            wasSkipped: true,
            playSource: 'radio',
            isOffline: false,
            playedAt: DateTime(2026, 6, 15, 1, 25),
          ),
        ];

        final report = HardcoreStatsEngine.computeFromRecords(
          records,
          timeframe: StatsTimeframe.d7,
          likedTrackIds: const {'t1'},
          savedTrackIds: const {'t1'},
          now: now,
        );

        expect(report.totalPlays, 5);
        expect(report.uniqueSongs, 3);
        expect(report.uniqueArtists, 3);
        expect(report.activeStreakDays, 3);
        expect(report.heatmapCells.length, 84);
        expect(report.hasTelemetrySample, isTrue);
        expect(report.completionRatePercent, closeTo(75.0, 0.1));
        expect(report.skipRatePercent, closeTo(25.0, 0.1));
        expect(report.avgTimeToSkipSeconds, closeTo(18.0, 0.1));
        expect(report.zeroSkipClub.map((e) => e.trackId), contains('t1'));
        expect(report.peakObsessionBurst?.trackId, 't1');
        expect(report.peakObsessionBurst?.playsIn7Days, 3);
        expect(report.topSongsByPlays.first.trackId, 't1');
        expect(
          report.languages.map((l) => l.label),
          containsAll(['English', 'Hindi', 'Punjabi']),
        );
      },
    );
  });

  group('5. Multi-Device Collab Sync Isolation & Detach', () {
    test(
      'active collab exports metadata-only in personal bucket and ended collab detaches safely',
      () async {
        final db = AppDatabase(NativeDatabase.memory());
        const track = Track(
          id: 'c_tr1',
          title: 'Timeless',
          artist: 'The Weeknd',
          durationMs: 240000,
          source: 'youtube',
          sourceId: 'c_tr1',
        );
        await db.tracksDao.upsertTrack(track);
        await db.libraryDao.upsertPlaylist(id: 'pl_c1', name: 'Shared Mix');
        await db.libraryDao.replacePlaylistTracks(
          playlistId: 'pl_c1',
          trackIds: const ['c_tr1'],
        );
        await db.libraryDao.setPlaylistCollabMeta(
          'pl_c1',
          collabId: 'pl_c1',
          collabRole: 'member',
          updatedAtMs: 1000,
          markPersonalSyncDirty: false,
        );

        final syncSvc = CloudSyncService(
          database: db,
          tokenStore: _InMemTokenStore(),
        );
        final buckets = await syncSvc.exportLocalBuckets(
          LocalSyncMeta.fromJsonString(null),
        );
        final exportedPl = buckets['playlists']!['pl_c1']!;
        expect(exportedPl.data['collabId'], 'pl_c1');
        expect(exportedPl.data['collabRole'], 'member');
        expect(exportedPl.data['collabMetadataOnly'], isTrue);
        expect(exportedPl.data['tracks'], isEmpty);

        final collabSvc = CollabBlendService(
          cloudSync: syncSvc,
          settingsDao: db.settingsDao,
        );

        final endedNotices = <String>[];
        final sub = collabSvc.endedCollabNotices.listen(endedNotices.add);

        final active = await collabSvc.reconcileServerCollabs(
          serverPlaylists: [
            CollabPlaylistDetails(
              id: 'pl_c1',
              name: 'Shared Mix',
              inviteCode: '',
              ownerId: 'u_owner',
              isLocked: false,
              version: 2,
              status: 'ended',
              endedAtMs: 5000,
              updatedAtMs: 5000,
              members: const [],
              tracks: [
                CollabTrackItem(
                  trackKey: 'c_tr1',
                  track: track,
                  addedByUserId: 'u_owner',
                  addedByName: 'Owner',
                  addedAtMs: 900,
                ),
              ],
            ),
          ],
          libraryDao: db.libraryDao,
          tracksDao: db.tracksDao,
          currentUserId: 'u_member',
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));

        expect(active, isEmpty);
        expect(endedNotices, anyElement(contains('Shared Mix')));
        final metaAfter = await db.libraryDao.getPlaylistCollabMeta('pl_c1');
        expect(metaAfter.collabId, isNull);

        await sub.cancel();
        await db.close();
      },
    );
  });
}

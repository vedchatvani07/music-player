import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/audio/solstice_dsp.dart';
import 'package:mobile/audio/solstice_engine.dart';
import 'package:mobile/audio/solstice_planner.dart';
import 'package:mobile/data/db/app_database.dart';
import 'package:mobile/data/models/track.dart';

class _PulseBeatBackend implements SolsticeInferenceBackend {
  int beatCalls = 0;

  @override
  String? get lastErrorCode => null;

  @override
  Future<({List<double> beatLogits, List<double> downbeatLogits})?>
      runBeatTracker(Float32List melFlat, int frames, int mels) async {
    beatCalls++;
    final beats = List<double>.filled(frames, -4.0);
    final downbeats = List<double>.filled(frames, -4.0);
    // 120 BPM at 50 fps -> beat every 25 frames, downbeat every 100 frames.
    for (var i = 0; i < frames; i += 25) {
      beats[i] = 4.0;
      if (i % 100 == 0) downbeats[i] = 4.0;
    }
    return (beatLogits: beats, downbeatLogits: downbeats);
  }

  @override
  Future<List<double>?> runVocalTracker(
    Float32List stftFlat,
    int channels,
    int bins,
    int frames,
    int usableFrames,
  ) async => null;

  @override
  Future<void> releaseSessions() async {}
}

Float32List _syntheticTonePcm({int seconds = 34, int sampleRate = 22050}) {
  final n = seconds * sampleRate;
  final out = Float32List(n);
  for (var i = 0; i < n; i++) {
    final t = i / sampleRate;
    final pulse = (i % (sampleRate ~/ 2) < 1200) ? 0.5 : 0.08;
    out[i] = (math.sin(2 * math.pi * 220 * t) * pulse).toDouble();
  }
  return out;
}

Track _track(String id, String title, String artist, {int durationMs = 180000}) {
  return Track(
    id: id,
    title: title,
    artist: artist,
    durationMs: durationMs,
    source: 'local',
    sourceId: id,
    localPath: '/tmp/$id.m4a',
  );
}

ResolvedStream _localStream(Track t) => ResolvedStream(
  uri: '/tmp/${t.id}.m4a',
  isLocal: true,
  format: 'm4a',
  bitrateKbps: 256,
  source: 'local',
);

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('melo_v118_test_');
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test(
    'SQLite solstice_profiles round-trips isPartial and fresh engine reuses via canonical key with 0 decodes',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      final trackOriginal = _track('yt:orig_1', 'Midnight City', 'M83');
      final trackAltId = _track('js:alt_99', 'Midnight City', 'M83');
      final canonicalKey = SolsticeEngine.canonicalProfileKey(trackOriginal);

      final storedProfile = SolsticeTrackProfile(
        trackId: trackOriginal.id,
        durationMs: 180000,
        bpm: 120.0,
        beatConfidence: 0.91,
        tailBeatsMs: const [150000, 150500, 151000],
        tailDownbeatsMs: const [150000, 152000],
        tailVocalMask: const [0.1, 0.1, 0.2],
        headBeatsMs: const [0, 500, 1000],
        headDownbeatsMs: const [0, 2000],
        headVocalMask: const [0.1, 0.15, 0.1],
        analyzedAtMs: 1700000000000,
        tailWindowStartMs: 146000,
        camelotCode: '8A',
        keyConfidence: 0.85,
        modelVersion: SolsticeSharedDsp.modelVersion,
        isPartial: true,
      );

      await db.upsertSolsticeProfile(
        trackKey: canonicalKey,
        bpm: storedProfile.bpm,
        camelotCode: storedProfile.camelotCode,
        profileJson: jsonEncode(storedProfile.toJson()),
      );

      final loadedJson = await db.getSolsticeProfileJson(canonicalKey);
      expect(loadedJson, isNotNull);
      final parsed = SolsticeTrackProfile.fromJson(
        jsonDecode(loadedJson!) as Map<String, dynamic>,
      );
      expect(parsed.isPartial, isTrue);
      expect(parsed.bpm, 120.0);
      expect(parsed.camelotCode, '8A');
      expect(parsed.tailBeatsMs, storedProfile.tailBeatsMs);

      // Fresh engine backed ONLY by SQLite cache must resolve alternate trackId with 0 decodes.
      var decodeCalls = 0;
      final backend = _PulseBeatBackend();
      final engine = SolsticeEngine(
        backend: backend,
        cache: SolsticeProfileCache(
          dirProvider: () async => tempDir,
          dbLoader: db.getSolsticeProfileJson,
          dbSaver: ({
            required trackKey,
            required bpm,
            camelotCode,
            required profileJson,
          }) => db.upsertSolsticeProfile(
            trackKey: trackKey,
            bpm: bpm,
            camelotCode: camelotCode,
            profileJson: profileJson,
          ),
        ),
        pcmDecoder: (
          filePath, {
          required startMs,
          required durationMs,
          required targetSampleRate,
        }) async {
          decodeCalls++;
          return null;
        },
      );
      addTearDown(engine.dispose);

      final reused = await engine.getOrAnalyzeTrack(
        track: trackAltId,
        stream: _localStream(trackAltId),
        durationMs: 180000,
      );
      expect(reused, isNotNull);
      expect(reused!.bpm, 120.0);
      expect(reused.trackId, trackOriginal.id);
      expect(decodeCalls, 0);
      expect(backend.beatCalls, 0);
    },
  );

  test(
    'Track A failure short-circuits Track B immediately without decoding or running ONNX on B',
    () async {
      final trackA = _track('yt:a_fail', 'Song Alpha', 'Artist A');
      final trackB = _track('yt:b_skip', 'Song Beta', 'Artist B');
      final decodedPaths = <String>[];
      final backend = _PulseBeatBackend();

      final engine = SolsticeEngine(
        backend: backend,
        cache: SolsticeProfileCache(dirProvider: () async => tempDir),
        pcmDecoder: (
          filePath, {
          required startMs,
          required durationMs,
          required targetSampleRate,
        }) async {
          decodedPaths.add(filePath);
          return null; // Track A fails to decode
        },
      );
      addTearDown(engine.dispose);

      final outcome = await engine.planTransition(
        trackA: trackA,
        streamA: _localStream(trackA),
        trackB: trackB,
        streamB: _localStream(trackB),
        durationAMs: 180000,
        durationBMs: 180000,
        remainingSec: 90,
        diagnosticGen: 7,
      );

      expect(outcome.usedSolsticeAi, isFalse);
      expect(decodedPaths, hasLength(1));
      expect(decodedPaths.single, contains(trackA.id));
      expect(backend.beatCalls, 0);
      expect(engine.currentStatus.state, SolsticeStatusState.fallback);
      expect(engine.lastDiagnosticSummary, contains('skipped(A_failed)'));
      expect(engine.lastDiagnosticSummary, contains('stage=DONE'));
    },
  );

  test(
    'planTransition serializes A tailOnly -> B headOnly without overlap and skips when remainingSec < 10',
    () async {
      final trackA = _track('yt:seq_a', 'Seq One', 'Artist One');
      final trackB = _track('yt:seq_b', 'Seq Two', 'Artist Two');
      final events = <String>[];
      var activeDecodes = 0;
      var maxConcurrentDecodes = 0;
      final backend = _PulseBeatBackend();
      final pcm = _syntheticTonePcm(seconds: 34);

      final engine = SolsticeEngine(
        backend: backend,
        cache: SolsticeProfileCache(dirProvider: () async => tempDir),
        pcmDecoder: (
          filePath, {
          required startMs,
          required durationMs,
          required targetSampleRate,
        }) async {
          activeDecodes++;
          if (activeDecodes > maxConcurrentDecodes) {
            maxConcurrentDecodes = activeDecodes;
          }
          final tag = filePath.contains(trackA.id) ? 'A' : 'B';
          events.add('$tag:start:$startMs:$durationMs');
          await Future<void>.delayed(const Duration(milliseconds: 15));
          events.add('$tag:end');
          activeDecodes--;
          return pcm;
        },
      );
      addTearDown(engine.dispose);

      // Battery guard: remainingSec < 10 skips both A & B entirely.
      final guarded = await engine.planTransition(
        trackA: trackA,
        streamA: _localStream(trackA),
        trackB: trackB,
        streamB: _localStream(trackB),
        durationAMs: 180000,
        durationBMs: 180000,
        remainingSec: 8,
        diagnosticGen: 1,
      );
      expect(guarded.usedSolsticeAi, isFalse);
      expect(events, isEmpty);
      expect(backend.beatCalls, 0);
      expect(engine.currentStatus.reasonCode, 'LOW_TIME_BUDGET');

      // Normal run: strictly serialized A (tailOnly: 146000..180000) -> B (headOnly: 0..34000).
      await engine.planTransition(
        trackA: trackA,
        streamA: _localStream(trackA),
        trackB: trackB,
        streamB: _localStream(trackB),
        durationAMs: 180000,
        durationBMs: 180000,
        remainingSec: 120,
        diagnosticGen: 2,
      );

      expect(maxConcurrentDecodes, 1);
      expect(events, [
        'A:start:146000:34000',
        'A:end',
        'B:start:0:34000',
        'B:end',
      ]);
      expect(backend.beatCalls, 2);
    },
  );

  test(
    'SolsticeProfileCache.snapshotMap and containsTrack resolve by trackId when stored under canonical key',
    () async {
      final cache = SolsticeProfileCache(dirProvider: () async => tempDir);
      addTearDown(cache.dispose);

      final profile = SolsticeTrackProfile(
        trackId: 'yt:abc123',
        durationMs: 180000,
        bpm: 124.0,
        beatConfidence: 0.88,
        tailBeatsMs: const [150000, 150500],
        tailDownbeatsMs: const [150000],
        tailVocalMask: const [0.1],
        headBeatsMs: const [0, 500],
        headDownbeatsMs: const [0],
        headVocalMask: const [0.1],
        analyzedAtMs: 1700000000000,
        modelVersion: SolsticeSharedDsp.modelVersion,
      );

      await cache.putWithKey('song|artist', profile);

      expect(cache.containsTrack('song|artist'), isTrue);
      expect(cache.containsTrack('yt:abc123'), isTrue);
      expect(cache.containsTrack('yt:missing'), isFalse);

      final snap = cache.snapshotMap();
      expect(snap['song|artist']?.bpm, 124.0);
      expect(snap['yt:abc123']?.bpm, 124.0);
    },
  );
}

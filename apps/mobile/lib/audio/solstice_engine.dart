import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_onnxruntime/flutter_onnxruntime.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../core/audio/osmosis_transition_engine.dart';
import '../core/utils/track_normalization.dart';
import '../data/models/track.dart';
import 'cache_manager.dart';
import 'solstice_dsp.dart';
import 'solstice_planner.dart';

typedef SolsticeProfileDbLoader = Future<String?> Function(String trackKey);

typedef SolsticeProfileDbSaver = Future<void> Function({
  required String trackKey,
  required double bpm,
  String? camelotCode,
  required String profileJson,
});

typedef SolsticePcmDecoder = Future<Float32List?> Function(
  String filePath, {
  required int startMs,
  required int durationMs,
  required int targetSampleRate,
});

typedef SolsticeCacheDirProvider = Future<Directory> Function();

typedef SolsticeLocalAudioResolver = Future<SolsticeResolvedAudio?> Function(
  Track track,
  ResolvedStream? stream, {
  required bool headOnly,
});

typedef SolsticeCancellableAudioResolver = Future<SolsticeResolvedAudio?> Function(
  Track track,
  ResolvedStream? stream, {
  required bool headOnly,
  CancelToken? cancelToken,
});

typedef SolsticeRichAudioResolver = Future<SolsticeResolvedAudio?> Function(
  Track track,
  ResolvedStream? stream, {
  required bool headOnly,
  Duration wallClockDeadline,
  void Function(SolsticeFetchTelemetry telemetry)? onFetchTelemetry,
  CancelToken? cancelToken,
});

typedef SolsticeScratchpadSweeper = Future<void> Function();

enum SolsticeStatusState { analyzing, beatLock, phaseMix, ready, fallback }

enum SolsticeDiagnosticStage {
  init('INIT'),
  waitDuration('WAIT_DURATION'),
  waitLead('WAIT_LEAD'),
  resolveA('RESOLVE_A'),
  resolveB('RESOLVE_B'),
  dlA('DL_A'),
  dlB('DL_B'),
  decA('DEC_A'),
  onnxA('ONNX_A'),
  decB('DEC_B'),
  onnxB('ONNX_B'),
  plan('PLAN'),
  done('DONE');

  const SolsticeDiagnosticStage(this.label);
  final String label;
}

class SolsticeDiagnosticTrace {
  SolsticeDiagnosticTrace({
    required this.gen,
    required this.startedAt,
    this.stage = SolsticeDiagnosticStage.init,
    this.trackASummary = 'pending',
    this.trackBSummary = 'pending',
    this.remainingSec,
    this.result = 'ANALYZING',
  });

  final int gen;
  final DateTime startedAt;
  SolsticeDiagnosticStage stage;
  String trackASummary;
  String trackBSummary;
  int? remainingSec;
  String result;

  int elapsedMs(DateTime now) {
    final diff = now.difference(startedAt).inMilliseconds;
    return diff < 0 ? 0 : diff;
  }

  String format({DateTime? now}) {
    final remLabel = remainingSec != null ? '${remainingSec}s' : '?';
    final elapsed = elapsedMs(now ?? DateTime.now());
    return 'gen=$gen | stage=${stage.label} | rem=$remLabel | t=${elapsed}ms | A=$trackASummary | B=$trackBSummary | result=$result';
  }
}

/// Monochrome consumer status emitted for active Solstice transitions.
/// User-facing `displayLabel` stays 100% consumer-friendly with zero raw error codes.
@immutable
class SolsticeTransitionStatus {
  const SolsticeTransitionStatus({
    required this.state,
    required this.displayLabel,
    this.reasonCode,
  });

  const SolsticeTransitionStatus.analyzing()
      : state = SolsticeStatusState.analyzing,
        displayLabel = 'SOLSTICE · ANALYZING NEXT MIX',
        reasonCode = null;

  const SolsticeTransitionStatus.ready()
      : state = SolsticeStatusState.ready,
        displayLabel = 'SOLSTICE · READY',
        reasonCode = null;

  factory SolsticeTransitionStatus.fallback(String code) {
    final clean = code.trim().isEmpty ? 'NO_CACHE' : code.trim().toUpperCase();
    return SolsticeTransitionStatus(
      state: SolsticeStatusState.fallback,
      displayLabel: 'SOLSTICE · SMOOTH FADE',
      reasonCode: clean,
    );
  }

  factory SolsticeTransitionStatus.fromOutcome(
    SolsticePlanOutcome outcome, {
    String? fallbackReasonOverride,
  }) {
    final plan = outcome.plan;
    if (outcome.usedSolsticeAi &&
        plan.reason == OsmosisPlanReason.solsticeBeatVocalAligned &&
        plan.bpmA != null &&
        plan.bpmB != null) {
      return SolsticeTransitionStatus(
        state: SolsticeStatusState.beatLock,
        displayLabel:
            'SOLSTICE · BEAT LOCK · ${plan.bpmA!.round()} → ${plan.bpmB!.round()} BPM',
      );
    }
    if (outcome.usedSolsticeAi &&
        plan.reason == OsmosisPlanReason.solsticeVocalPhaseMix &&
        plan.bpmA != null &&
        plan.bpmB != null) {
      return SolsticeTransitionStatus(
        state: SolsticeStatusState.phaseMix,
        displayLabel:
            'SOLSTICE · PHASE MIX · ${plan.bpmA!.round()} → ${plan.bpmB!.round()} BPM',
      );
    }
    final code = fallbackReasonOverride ?? outcome.fallbackCode ?? 'LOW_CONF';
    return SolsticeTransitionStatus.fallback(code);
  }

  final SolsticeStatusState state;
  final String displayLabel;
  final String? reasonCode;

  /// Non-UI internal diagnostic representation for unit tests and logs.
  String get diagnosticLabel =>
      state == SolsticeStatusState.fallback && reasonCode != null
          ? 'SOLSTICE · FALLBACK ($reasonCode)'
          : displayLabel;
}

/// Lightweight telemetry describing a locked Solstice transition plan for
/// subtle monochrome progress-bar notch and queue-bridge indicators.
@immutable
class SolsticeMixTelemetry {
  const SolsticeMixTelemetry({
    required this.trackAId,
    required this.trackBId,
    required this.generation,
    required this.triggerPositionMs,
    required this.overlapDurationSec,
    required this.compactBadgeLabel,
  });

  final String trackAId;
  final String trackBId;
  final int generation;
  final int triggerPositionMs;
  final int overlapDurationSec;
  final String compactBadgeLabel;

  static SolsticeMixTelemetry? fromOutcome(
    SolsticePlanOutcome outcome, {
    required int generation,
    required String trackAId,
    required String trackBId,
    required int trackADurationMs,
  }) {
    final plan = outcome.plan;
    if (!outcome.usedSolsticeAi ||
        !plan.useCrossfade ||
        trackADurationMs <= 0) {
      return null;
    }
    final isBeatLock =
        plan.reason == OsmosisPlanReason.solsticeBeatVocalAligned;
    final isPhaseMix = plan.reason == OsmosisPlanReason.solsticeVocalPhaseMix;
    if (!isBeatLock && !isPhaseMix) return null;

    final overlapSec = (plan.overlapMs / 1000.0).round().clamp(1, 30);
    final triggerPosMs = math.max(
      0,
      trackADurationMs - plan.startOffsetBeforeEndMs,
    );
    final badge =
        (isBeatLock && plan.bpmA != null && plan.bpmB != null)
            ? '${plan.bpmA!.round()} → ${plan.bpmB!.round()} BPM · ${overlapSec}s'
            : 'Phase Mix · ${overlapSec}s';
    return SolsticeMixTelemetry(
      trackAId: trackAId,
      trackBId: trackBId,
      generation: generation,
      triggerPositionMs: triggerPosMs,
      overlapDurationSec: overlapSec,
      compactBadgeLabel: badge,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SolsticeMixTelemetry &&
          other.trackAId == trackAId &&
          other.trackBId == trackBId &&
          other.generation == generation &&
          other.triggerPositionMs == triggerPositionMs &&
          other.overlapDurationSec == overlapDurationSec &&
          other.compactBadgeLabel == compactBadgeLabel;

  @override
  int get hashCode => Object.hash(
    trackAId,
    trackBId,
    generation,
    triggerPositionMs,
    overlapDurationSec,
    compactBadgeLabel,
  );
}

/// Abstract ONNX inference boundary enabling pure-Dart test injection without
/// loading native ONNX Runtime shared libraries.
abstract class SolsticeInferenceBackend {
  String? get lastErrorCode => null;

  Future<({List<double> beatLogits, List<double> downbeatLogits})?>
  runBeatTracker(Float32List melFlat, int frames, int mels);

  Future<List<double>?> runVocalTracker(
    Float32List stftFlat,
    int channels,
    int bins,
    int frames,
    int usableFrames,
  );

  Future<void> releaseSessions();
}

/// Production `flutter_onnxruntime` backend loading MELO's bundled MIT ONNX
/// model (`beat_this_final0_q8.onnx`) lazily from `assets/models/`.
class FlutterOnnxRuntimeBackend implements SolsticeInferenceBackend {
  FlutterOnnxRuntimeBackend({OnnxRuntime? runtime})
    : _runtime = runtime ?? OnnxRuntime();

  static const String beatModelAsset = 'assets/models/beat_this_final0_q8.onnx';
  static const int _beatChunkFrames = 1500;
  static const int _beatBorderFrames = 6;

  final OnnxRuntime _runtime;
  OrtSession? _beatSession;
  Future<OrtSession?>? _loadingBeat;
  bool _disposed = false;
  String? _lastErrorCode;

  @override
  String? get lastErrorCode => _lastErrorCode;

  Future<OrtSession?> _getBeatSession() {
    if (_disposed) return Future<OrtSession?>.value(null);
    if (_beatSession != null) return Future<OrtSession?>.value(_beatSession);
    return _loadingBeat ??= _openAssetSession(beatModelAsset).then((s) {
      if (_disposed) {
        unawaited(s?.close());
        return null;
      }
      _beatSession = s;
      _loadingBeat = null;
      return s;
    });
  }

  Future<OrtSession?> _openAssetSession(String assetKey) async {
    final sessionOptions = OrtSessionOptions(
      useArena: false,
      intraOpNumThreads: 2,
      interOpNumThreads: 1,
    );
    try {
      return await _runtime.createSessionFromAsset(
        assetKey,
        options: sessionOptions,
      );
    } catch (_) {
      // Fallback for release installs / cleared temp caches: copy asset into
      // persistent application support storage (`files/` / noBackupFiles) once.
      try {
        final supportDir = await getApplicationSupportDirectory();
        final modelsDir = Directory(p.join(supportDir.path, 'solstice_models'));
        if (!await modelsDir.exists()) {
          await modelsDir.create(recursive: true);
        }
        final modelFile = File(p.join(modelsDir.path, assetKey.split('/').last));
        if (!await modelFile.exists() || await modelFile.length() == 0) {
          final byteData = await rootBundle.load(assetKey);
          final tmpPart = File('${modelFile.path}.part');
          await tmpPart.writeAsBytes(
            byteData.buffer.asUint8List(
              byteData.offsetInBytes,
              byteData.lengthInBytes,
            ),
            flush: true,
          );
          if (await modelFile.exists()) {
            await modelFile.delete();
          }
          await tmpPart.rename(modelFile.path);
        }
        return await _runtime.createSession(
          modelFile.path,
          options: sessionOptions,
        );
      } catch (_) {
        _lastErrorCode = 'ONNX_SESSION';
        return null;
      }
    }
  }

  @override
  Future<({List<double> beatLogits, List<double> downbeatLogits})?>
  runBeatTracker(Float32List melFlat, int frames, int mels) async {
    if (frames <= 0 || mels <= 0 || melFlat.length < frames * mels) {
      return null;
    }
    final session = await _getBeatSession();
    if (session == null || _disposed) {
      _lastErrorCode ??= 'ONNX_SESSION';
      return null;
    }

    final beatOut = List<double>.filled(frames, -10.0);
    final downbeatOut = List<double>.filled(frames, -10.0);
    final inputName = session.inputNames.isNotEmpty
        ? session.inputNames.first
        : 'input_spectrogram';
    const stride = _beatChunkFrames - 2 * _beatBorderFrames;

    var start = 0;
    while (start < frames && !_disposed) {
      final len = math.min(_beatChunkFrames, frames - start);
      if (len <= 2 * _beatBorderFrames && start > 0) break;

      final slice = Float32List.fromList(
        Float32List.sublistView(
          melFlat,
          start * mels,
          (start + len) * mels,
        ),
      );
      OrtValue? inputVal;
      Map<String, OrtValue>? outputs;
      try {
        inputVal = await OrtValue.fromList(slice, [1, len, mels]);
        outputs = await session
            .run({inputName: inputVal})
            .timeout(const Duration(seconds: 12));
        final beatTensor = outputs['beat'] ??
            (session.outputNames.isNotEmpty
                ? outputs[session.outputNames.first]
                : outputs.values.firstOrNull);
        final downTensor = outputs['downbeat'] ??
            (session.outputNames.length >= 2
                ? outputs[session.outputNames[1]]
                : outputs.values.skip(1).firstOrNull);
        if (beatTensor == null || downTensor == null) {
          _lastErrorCode = 'TENSOR_ERR';
          return null;
        }
        final flatBeat = await beatTensor.asFlattenedList();
        final flatDown = await downTensor.asFlattenedList();

        final keepFrom = start == 0 ? 0 : _beatBorderFrames;
        final keepTo = (start + len >= frames) ? len : len - _beatBorderFrames;
        for (var idx = keepFrom; idx < keepTo; idx++) {
          final dst = start + idx;
          if (dst >= frames) break;
          if (idx < flatBeat.length) {
            beatOut[dst] = (flatBeat[idx] as num).toDouble();
          }
          if (idx < flatDown.length) {
            downbeatOut[dst] = (flatDown[idx] as num).toDouble();
          }
        }
      } catch (_) {
        _lastErrorCode = 'TENSOR_ERR';
        return null;
      } finally {
        await inputVal?.dispose();
        if (outputs != null) {
          for (final v in outputs.values) {
            await v.dispose();
          }
        }
      }

      if (start + len >= frames) break;
      start += stride;
    }

    _lastErrorCode = null;
    return (beatLogits: beatOut, downbeatLogits: downbeatOut);
  }

  @override
  Future<List<double>?> runVocalTracker(
    Float32List stftFlat,
    int channels,
    int bins,
    int frames,
    int usableFrames,
  ) async {
    // Removed `open-unmix` in v2: vocal activity is derived directly from the
    // single-pass shared 128-band log-mel spectrogram in `SolsticeSharedDsp`.
    return null;
  }

  @override
  Future<void> releaseSessions() async {
    _disposed = false;
    final beat = _beatSession;
    _beatSession = null;
    _loadingBeat = null;
    try {
      await beat?.close();
    } catch (_) {}
  }
}

/// Bounded local LRU cache (max 500 tracks) backed by optional SQLite
/// `solstice_profiles` storage plus local JSON fallback (zero Cloudflare D1 writes).
class SolsticeProfileCache {
  SolsticeProfileCache({
    this.dirProvider,
    this.dbLoader,
    this.dbSaver,
    this.maxEntries = defaultMaxEntries,
  });

  static const int defaultMaxEntries = 500;
  static const String _fileName = 'solstice_profiles_v2.json';
  static const MethodChannel _systemChannel = MethodChannel(
    'com.melo.mobile/system',
  );

  final SolsticeCacheDirProvider? dirProvider;
  final SolsticeProfileDbLoader? dbLoader;
  final SolsticeProfileDbSaver? dbSaver;
  final int maxEntries;
  final LinkedHashMap<String, SolsticeTrackProfile> _entries =
      LinkedHashMap<String, SolsticeTrackProfile>();
  bool _loaded = false;
  Future<void>? _loading;
  Timer? _flushTimer;

  @visibleForTesting
  int get cachedCount => _entries.length;

  bool containsTrack(String trackId) =>
      _entries.containsKey(trackId) ||
      _entries.values.any((p) => p.trackId == trackId);

  /// Snapshot of cached local Solstice profiles indexed by BOTH canonical key
  /// and `profile.trackId` for zero-network BPM/Key lookups.
  Map<String, SolsticeTrackProfile> snapshotMap() {
    final map = <String, SolsticeTrackProfile>{};
    for (final entry in _entries.entries) {
      map[entry.key] = entry.value;
      if (entry.value.trackId.isNotEmpty) {
        map[entry.value.trackId] = entry.value;
      }
    }
    return Map<String, SolsticeTrackProfile>.unmodifiable(map);
  }

  Future<Directory> _resolveDir() async {
    if (dirProvider != null) return dirProvider!();
    if (!kIsWeb && Platform.isAndroid) {
      try {
        final raw = await _systemChannel.invokeMethod<String>(
          'getNoBackupFilesDir',
        );
        if (raw != null && raw.trim().isNotEmpty) {
          final dir = Directory(p.join(raw.trim(), 'solstice_cache'));
          if (!await dir.exists()) await dir.create(recursive: true);
          return dir;
        }
      } catch (_) {}
    }
    final appSupport = await getApplicationSupportDirectory();
    final dir = Directory(p.join(appSupport.path, 'solstice_cache'));
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  Future<void> ensureLoaded() async {
    if (_loaded) return;
    return _loading ??= _loadInternal();
  }

  Future<void> _loadInternal() async {
    try {
      final dir = await _resolveDir();
      final file = File(p.join(dir.path, _fileName));
      if (await file.exists()) {
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is List) {
          for (final item in decoded) {
            if (item is Map<String, dynamic>) {
              final profile = SolsticeTrackProfile.fromJson(item);
              if (profile.trackId.isNotEmpty &&
                  profile.modelVersion == SolsticeSharedDsp.modelVersion) {
                _entries[profile.trackId] = profile;
              }
            }
          }
          _enforceCap();
        }
      }
    } catch (_) {
    } finally {
      _loaded = true;
      _loading = null;
    }
  }

  Future<SolsticeTrackProfile?> getByKey(String key) async {
    final cleanKey = key.trim();
    if (cleanKey.isEmpty) return null;
    await ensureLoaded();
    final existing = _entries.remove(cleanKey);
    if (existing != null) {
      _entries[cleanKey] = existing;
      return existing;
    }
    if (dbLoader != null) {
      try {
        final rawJson = await dbLoader!(cleanKey);
        if (rawJson != null && rawJson.isNotEmpty) {
          final decoded = jsonDecode(rawJson);
          if (decoded is Map<String, dynamic>) {
            final loaded = SolsticeTrackProfile.fromJson(decoded);
            if (loaded.modelVersion == SolsticeSharedDsp.modelVersion) {
              _entries[cleanKey] = loaded;
              _enforceCap();
              return loaded;
            }
          }
        }
      } catch (_) {}
    }
    return null;
  }

  Future<SolsticeTrackProfile?> get(String trackId) => getByKey(trackId);

  Future<void> putWithKey(String key, SolsticeTrackProfile profile) async {
    final cleanKey = key.trim();
    if (cleanKey.isEmpty) return;
    await ensureLoaded();
    _entries.remove(cleanKey);
    _entries[cleanKey] = profile;
    _enforceCap();
    _scheduleFlush();
    if (dbSaver != null) {
      unawaited(() async {
        try {
          await dbSaver!(
            trackKey: cleanKey,
            bpm: profile.bpm,
            camelotCode: profile.camelotCode,
            profileJson: jsonEncode(profile.toJson()),
          );
        } catch (_) {}
      }());
    }
  }

  Future<void> put(SolsticeTrackProfile profile) =>
      putWithKey(profile.trackId, profile);

  void _enforceCap() {
    while (_entries.length > maxEntries) {
      _entries.remove(_entries.keys.first);
    }
  }

  void _scheduleFlush() {
    _flushTimer?.cancel();
    _flushTimer = Timer(const Duration(milliseconds: 600), () {
      unawaited(flush());
    });
  }

  Future<void> flush() async {
    _flushTimer?.cancel();
    _flushTimer = null;
    try {
      final dir = await _resolveDir();
      final file = File(p.join(dir.path, _fileName));
      final tmp = File('${file.path}.tmp');
      final payload = _entries.values
          .map((e) => e.toJson())
          .toList(growable: false);
      await tmp.writeAsString(jsonEncode(payload), flush: true);
      if (await file.exists()) {
        await file.delete();
      }
      await tmp.rename(file.path);
    } catch (_) {}
  }

  Future<void> dispose() async {
    _flushTimer?.cancel();
    _flushTimer = null;
  }
}

/// Clean-room Solstice offline beat & vocal ONNX analysis engine with lazy
/// session loading, local LRU caching, spoken-word/short-track guards, and
/// automatic 60-second idle session release.
class SolsticeEngine {
  SolsticeEngine({
    SolsticeInferenceBackend? backend,
    SolsticeProfileCache? cache,
    SolsticePcmDecoder? pcmDecoder,
    SolsticeLocalAudioResolver? localAudioResolver,
    SolsticeCancellableAudioResolver? cancellableAudioResolver,
    SolsticeRichAudioResolver? richAudioResolver,
    SolsticeScratchpadSweeper? scratchpadSweeper,
    this.idleReleaseDuration = const Duration(seconds: 60),
    this.singleTrackOnnxTimeout = const Duration(seconds: 20),
    DateTime Function()? nowProvider,
  }) : _backend = backend ?? FlutterOnnxRuntimeBackend(),
       _cache = cache ?? SolsticeProfileCache(),
       _pcmDecoder = pcmDecoder ?? _defaultPlatformPcmDecoder,
       // ignore: prefer_initializing_formals
       _localAudioResolver = localAudioResolver,
       // ignore: prefer_initializing_formals
       _cancellableAudioResolver = cancellableAudioResolver,
       // ignore: prefer_initializing_formals
       _richAudioResolver = richAudioResolver,
       // ignore: prefer_initializing_formals
       _scratchpadSweeper = scratchpadSweeper,
       _nowProvider = nowProvider ?? DateTime.now;

  static const MethodChannel _decoderChannel = MethodChannel(
    'com.melo/audio_decoder',
  );
  static const int analysisWindowMs = 34000;
  static const int vocalWindowMs = 22290;

  static String canonicalProfileKey(Track track) {
    final normalized = canonicalTrackLookupKey(track.title, track.artist);
    return normalized.isNotEmpty ? normalized : track.id;
  }
  static final RegExp _spokenWordRegex = RegExp(
    r'\b(podcast|audiobook|spoken\s+word|interview|monologue|lecture|radio\s+show|episode\s+\d+)\b',
    caseSensitive: false,
  );

  final SolsticeInferenceBackend _backend;
  final SolsticeProfileCache _cache;
  final SolsticePcmDecoder _pcmDecoder;
  final SolsticeLocalAudioResolver? _localAudioResolver;
  final SolsticeCancellableAudioResolver? _cancellableAudioResolver;
  final SolsticeRichAudioResolver? _richAudioResolver;
  final SolsticeScratchpadSweeper? _scratchpadSweeper;
  final Duration idleReleaseDuration;
  final Duration singleTrackOnnxTimeout;
  final DateTime Function() _nowProvider;

  final Map<String, Future<SolsticeTrackProfile?>> _inFlight = {};
  final LinkedHashMap<String, SolsticeTrackProfile> _partialHeadCache =
      LinkedHashMap<String, SolsticeTrackProfile>();
  final LinkedHashMap<String, SolsticeTrackProfile> _partialTailCache =
      LinkedHashMap<String, SolsticeTrackProfile>();
  final Map<String, String> _lastTrackDiag = <String, String>{};
  final StreamController<SolsticeTransitionStatus> _statusController =
      StreamController<SolsticeTransitionStatus>.broadcast();
  Future<void> _onnxQueue = Future<void>.value();
  SolsticeTransitionStatus _currentStatus =
      const SolsticeTransitionStatus.analyzing();
  String? _lastFailureReasonCode;
  SolsticeDiagnosticTrace? _activeTrace;
  String _lastDiagnosticSummary = 'gen=0 | stage=INIT | rem=? | t=0ms | A=none | B=none | result=IDLE';
  Timer? _idleReleaseTimer;
  bool _sessionsPotentiallyWarm = false;
  bool _sweptOrphansAtStartup = false;
  bool _disposed = false;

  Stream<SolsticeTransitionStatus> get statusStream => _statusController.stream;
  SolsticeTransitionStatus get currentStatus => _currentStatus;
  String get lastDiagnosticStatus => _currentStatus.diagnosticLabel;
  SolsticeDiagnosticTrace? get activeTrace => _activeTrace;
  String get lastDiagnosticSummary =>
      _activeTrace?.format(now: _nowProvider()) ?? _lastDiagnosticSummary;

  SolsticeDiagnosticTrace beginTrace(
    int gen, {
    int? remainingSec,
    SolsticeDiagnosticStage stage = SolsticeDiagnosticStage.init,
    String? trackASummary,
    String? trackBSummary,
    String result = 'ANALYZING',
  }) {
    final existing = _activeTrace;
    if (existing != null && existing.gen == gen) {
      existing.stage = stage;
      if (remainingSec != null) existing.remainingSec = remainingSec;
      if (trackASummary != null) existing.trackASummary = trackASummary;
      if (trackBSummary != null) existing.trackBSummary = trackBSummary;
      existing.result = result;
      _lastDiagnosticSummary = existing.format(now: _nowProvider());
      return existing;
    }
    final trace = SolsticeDiagnosticTrace(
      gen: gen,
      startedAt: _nowProvider(),
      stage: stage,
      trackASummary: trackASummary ?? 'pending',
      trackBSummary: trackBSummary ?? 'pending',
      remainingSec: remainingSec,
      result: result,
    );
    _activeTrace = trace;
    _lastDiagnosticSummary = trace.format(now: _nowProvider());
    return trace;
  }

  void updateTrace({
    required int gen,
    SolsticeDiagnosticStage? stage,
    int? remainingSec,
    String? trackASummary,
    String? trackBSummary,
    String? result,
  }) {
    final trace = (_activeTrace != null && _activeTrace!.gen == gen)
        ? _activeTrace!
        : beginTrace(gen, remainingSec: remainingSec);
    if (stage != null) trace.stage = stage;
    if (remainingSec != null) trace.remainingSec = remainingSec;
    if (trackASummary != null) trace.trackASummary = trackASummary;
    if (trackBSummary != null) trace.trackBSummary = trackBSummary;
    if (result != null) trace.result = result;
    _lastDiagnosticSummary = trace.format(now: _nowProvider());
  }

  bool hasCachedProfile(String trackId) =>
      _cache.containsTrack(trackId) ||
      _partialHeadCache.containsKey(trackId) ||
      _partialTailCache.containsKey(trackId);

  /// Snapshot of cached local Solstice profiles (zero D1 / network cost).
  Map<String, SolsticeTrackProfile> cachedProfilesSnapshot() =>
      _cache.snapshotMap();

  /// Immediately releases the `Beat This!` ONNX session (e.g. on Power Saver).
  Future<void> releaseResources() => _backend.releaseSessions();

  Future<T> _runSerializedOnnx<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _onnxQueue = _onnxQueue.then((_) async {
      try {
        completer.complete(await action());
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });
    return completer.future;
  }

  Future<void> _ensureStartupScratchpadSwept() async {
    if (_sweptOrphansAtStartup) return;
    _sweptOrphansAtStartup = true;
    try {
      await _scratchpadSweeper?.call();
    } catch (_) {}
  }

  void _emitStatus(SolsticeTransitionStatus status) {
    _currentStatus = status;
    if (!_disposed && !_statusController.isClosed) {
      _statusController.add(status);
    }
  }

  void markAnalyzing({
    int? diagnosticGen,
    int? remainingSec,
    SolsticeDiagnosticStage stage = SolsticeDiagnosticStage.init,
  }) {
    _emitStatus(const SolsticeTransitionStatus.analyzing());
    if (diagnosticGen != null) {
      beginTrace(
        diagnosticGen,
        remainingSec: remainingSec,
        stage: stage,
        result: 'ANALYZING',
      );
    }
  }

  void markReady({int? diagnosticGen, int? remainingSec}) {
    _emitStatus(const SolsticeTransitionStatus.ready());
    if (diagnosticGen != null) {
      updateTrace(
        gen: diagnosticGen,
        stage: SolsticeDiagnosticStage.done,
        remainingSec: remainingSec,
        result: 'READY',
      );
    }
  }

  void setSmoothFade({
    required String reason,
    String? detail,
    int? diagnosticGen,
    int? remainingSec,
  }) {
    _lastFailureReasonCode = reason;
    _emitStatus(SolsticeTransitionStatus.fallback(reason));
    if (diagnosticGen != null) {
      final trace = _activeTrace;
      if (trace != null && trace.gen == diagnosticGen) {
        if (remainingSec != null) trace.remainingSec = remainingSec;
        trace.result = 'SMOOTH_FADE($reason)';
        _lastDiagnosticSummary = trace.format(now: _nowProvider());
        return;
      }
      final created = beginTrace(
        diagnosticGen,
        remainingSec: remainingSec,
        result: 'SMOOTH_FADE($reason)',
      );
      _lastDiagnosticSummary = created.format(now: _nowProvider());
      return;
    }
    final detailPart = (detail != null && detail.isNotEmpty) ? '$detail | ' : '';
    _lastDiagnosticSummary = 'gen=0 | ${detailPart}result=SMOOTH_FADE($reason)';
  }

  void setDiagnosticSummary(String summary) {
    _lastDiagnosticSummary = summary;
  }

  static Future<Float32List?> _defaultPlatformPcmDecoder(
    String filePath, {
    required int startMs,
    required int durationMs,
    required int targetSampleRate,
  }) async {
    if (kIsWeb || !Platform.isAndroid) return null;
    try {
      final raw = await _decoderChannel
          .invokeMapMethod<String, dynamic>('decodeWindow', <String, dynamic>{
            'filePath': filePath,
            'startMs': startMs,
            'durationMs': durationMs,
            'targetSampleRate': targetSampleRate,
          })
          .timeout(const Duration(seconds: 14));
      if (raw == null) return null;
      final bytes = raw['bytes'];
      if (bytes is! Uint8List || bytes.length < 4) return null;
      final aligned = bytes.offsetInBytes % 4 == 0
          ? bytes
          : Uint8List.fromList(bytes);
      return Float32List.view(
        aligned.buffer,
        aligned.offsetInBytes,
        aligned.lengthInBytes ~/ 4,
      );
    } catch (_) {
      return null;
    }
  }

  /// Excludes short tracks (`< 45s`) and spoken-word/podcast entries.
  static bool isTrackEligible(Track track, {int? durationMs}) {
    final effectiveDur = durationMs ?? track.durationMs;
    if (effectiveDur > 0 &&
        effectiveDur < SolsticePlanner.minTrackDurationMs) {
      return false;
    }
    if (effectiveDur <= 0) return false;
    final haystack = '${track.title} ${track.album ?? ''} ${track.artist}';
    if (_spokenWordRegex.hasMatch(haystack)) {
      return false;
    }
    return true;
  }

  Future<SolsticeResolvedAudio?> _resolveDecodableLocalAudio(
    Track track,
    ResolvedStream stream, {
    required bool allowHeadOnlyFallback,
    Duration wallClockDeadline = const Duration(seconds: 12),
    void Function(SolsticeFetchTelemetry telemetry)? onFetchTelemetry,
    CancelToken? cancelToken,
  }) async {
    if (_richAudioResolver != null) {
      final resolved = await _richAudioResolver(
        track,
        stream,
        headOnly: allowHeadOnlyFallback,
        wallClockDeadline: wallClockDeadline,
        onFetchTelemetry: onFetchTelemetry,
        cancelToken: cancelToken,
      );
      if (resolved != null) return resolved;
    }
    if (_cancellableAudioResolver != null) {
      final resolved = await _cancellableAudioResolver(
        track,
        stream,
        headOnly: allowHeadOnlyFallback,
        cancelToken: cancelToken,
      );
      if (resolved != null) return resolved;
    }
    if (_localAudioResolver != null) {
      final resolved = await _localAudioResolver(
        track,
        stream,
        headOnly: allowHeadOnlyFallback,
      );
      if (resolved != null) return resolved;
    }

    // Legacy fallback when no CacheManager resolver is wired (e.g. unit tests).
    final rawUri = stream.uri.trim();
    if (rawUri.toLowerCase().endsWith('.melo')) {
      return null;
    }
    final isSafeLocalUri =
        stream.isLocal ||
        rawUri.startsWith('file://') ||
        rawUri.startsWith('http://127.0.0.1') ||
        rawUri.startsWith('http://localhost');
    if (!isSafeLocalUri) return null;
    return SolsticeResolvedAudio(filePath: rawUri);
  }

  /// Pre-warms and caches [track]'s ONNX profile quietly ahead of transition time.
  Future<void> preAnalyzeTrack({
    required Track track,
    ResolvedStream? stream,
    int? durationMs,
    bool headOnly = false,
    Duration wallClockDeadline = const Duration(seconds: 12),
    CancelToken? cancelToken,
  }) async {
    if (_disposed || (cancelToken?.isCancelled ?? false)) return;
    final effectiveStream = stream ??
        ResolvedStream(
          uri: track.localPath ?? '',
          isLocal: track.localPath != null && track.localPath!.isNotEmpty,
          format: 'm4a',
          bitrateKbps: 160,
          source: track.source,
        );
    final prof = await getOrAnalyzeTrack(
      track: track,
      stream: effectiveStream,
      durationMs: durationMs,
      allowHeadOnlyFallback: headOnly,
      wallClockDeadline: wallClockDeadline,
      cancelToken: cancelToken,
    );
    if (prof != null &&
        !(cancelToken?.isCancelled ?? false) &&
        headOnly &&
        _currentStatus.state == SolsticeStatusState.analyzing) {
      _emitStatus(const SolsticeTransitionStatus.ready());
    }
  }

  void _reportTrackDiag({
    required String trackId,
    required String diag,
    int? diagnosticGen,
    bool isTrackB = false,
    SolsticeDiagnosticStage? stage,
  }) {
    _lastTrackDiag[trackId] = diag;
    if (diagnosticGen != null) {
      updateTrace(
        gen: diagnosticGen,
        stage: stage,
        trackASummary: isTrackB ? null : diag,
        trackBSummary: isTrackB ? diag : null,
      );
    }
  }

  /// Analyzes only the required window of local or scratchpad-resolved [track]:
  /// - [tailOnly] = true (Track A): decodes/runs ONNX on the last ~34s only.
  /// - [headOnly] = true (Track B): decodes/runs ONNX on the first ~34s only.
  /// Reuses persisted SQLite `solstice_profiles` entries when available.
  Future<SolsticeTrackProfile?> getOrAnalyzeTrack({
    required Track track,
    required ResolvedStream stream,
    int? durationMs,
    bool allowHeadOnlyFallback = false,
    bool headOnly = false,
    bool tailOnly = false,
    Duration wallClockDeadline = const Duration(seconds: 22),
    CancelToken? cancelToken,
    int? diagnosticGen,
    bool isTrackB = false,
  }) async {
    if (_disposed || (cancelToken?.isCancelled ?? false)) return null;
    await _ensureStartupScratchpadSwept();
    if (_disposed || (cancelToken?.isCancelled ?? false)) return null;

    final durMs = durationMs ?? track.durationMs;
    if (!isTrackEligible(track, durationMs: durMs)) {
      _lastFailureReasonCode = 'SHORT_TRACK';
      _reportTrackDiag(
        trackId: track.id,
        diag: 'ineligible(SHORT_TRACK)',
        diagnosticGen: diagnosticGen,
        isTrackB: isTrackB,
      );
      return null;
    }

    final profileKey = canonicalProfileKey(track);
    var cached = await _cache.getByKey(profileKey);
    if (cached == null && profileKey != track.id) {
      cached = await _cache.getByKey(track.id);
    }

    final needHead = headOnly || (!tailOnly);
    final needTail = tailOnly || (!headOnly && !allowHeadOnlyFallback);

    SolsticeTrackProfile? existingPartialHead =
        _partialHeadCache[profileKey] ?? _partialHeadCache[track.id];
    SolsticeTrackProfile? existingPartialTail =
        _partialTailCache[profileKey] ?? _partialTailCache[track.id];

    if (cached != null) {
      final hasHead = cached.headBeatsMs.isNotEmpty;
      final hasTail = cached.tailBeatsMs.isNotEmpty;
      final satisfiesNeed = (!needHead || hasHead) && (!needTail || hasTail);
      if (satisfiesNeed) {
        _reportTrackDiag(
          trackId: track.id,
          diag: 'cached(${cached.bpm.round()}bpm)',
          diagnosticGen: diagnosticGen,
          isTrackB: isTrackB,
        );
        return cached;
      }
      if (hasHead && !hasTail) {
        existingPartialHead ??= cached;
      } else if (hasTail && !hasHead) {
        existingPartialTail ??= cached;
      }
    }

    if ((headOnly || allowHeadOnlyFallback) &&
        !tailOnly &&
        existingPartialHead != null) {
      _reportTrackDiag(
        trackId: track.id,
        diag: 'cached_head(${existingPartialHead.bpm.round()}bpm)',
        diagnosticGen: diagnosticGen,
        isTrackB: isTrackB,
      );
      return existingPartialHead;
    }
    if (tailOnly && !headOnly && existingPartialTail != null) {
      _reportTrackDiag(
        trackId: track.id,
        diag: 'cached_tail(${existingPartialTail.bpm.round()}bpm)',
        diagnosticGen: diagnosticGen,
        isTrackB: isTrackB,
      );
      return existingPartialTail;
    }

    final inFlightKey = '$profileKey:${tailOnly ? 'T' : (headOnly ? 'H' : 'F')}';
    final existing = _inFlight[inFlightKey];
    if (existing != null) return existing;

    final task = _analyzeWithCleanup(
      track: track,
      profileKey: profileKey,
      stream: stream,
      durationMs: durMs,
      allowHeadOnlyFallback: allowHeadOnlyFallback,
      headOnly: headOnly,
      tailOnly: tailOnly,
      existingPartialHead: existingPartialHead,
      existingPartialTail: existingPartialTail,
      wallClockDeadline: wallClockDeadline,
      cancelToken: cancelToken,
      diagnosticGen: diagnosticGen,
      isTrackB: isTrackB,
    ).whenComplete(() {
      _inFlight.remove(inFlightKey);
    });
    _inFlight[inFlightKey] = task;
    return task;
  }

  Future<SolsticeTrackProfile?> _analyzeWithCleanup({
    required Track track,
    required String profileKey,
    required ResolvedStream stream,
    required int durationMs,
    required bool allowHeadOnlyFallback,
    required bool headOnly,
    required bool tailOnly,
    SolsticeTrackProfile? existingPartialHead,
    SolsticeTrackProfile? existingPartialTail,
    required Duration wallClockDeadline,
    CancelToken? cancelToken,
    int? diagnosticGen,
    bool isTrackB = false,
  }) async {
    if (cancelToken?.isCancelled ?? false) return null;
    final dlStage =
        isTrackB ? SolsticeDiagnosticStage.dlB : SolsticeDiagnosticStage.dlA;
    final decStage =
        isTrackB ? SolsticeDiagnosticStage.decB : SolsticeDiagnosticStage.decA;
    final onnxStage =
        isTrackB ? SolsticeDiagnosticStage.onnxB : SolsticeDiagnosticStage.onnxA;

    if (diagnosticGen != null) {
      updateTrace(
        gen: diagnosticGen,
        stage: dlStage,
        trackASummary: isTrackB ? null : 'fetching',
        trackBSummary: isTrackB ? 'fetching' : null,
      );
    }

    SolsticeFetchTelemetry? fetchTelemetry;
    final localAudio = await _resolveDecodableLocalAudio(
      track,
      stream,
      allowHeadOnlyFallback: headOnly || allowHeadOnlyFallback,
      wallClockDeadline: wallClockDeadline,
      onFetchTelemetry: (t) {
        fetchTelemetry = t;
        _reportTrackDiag(
          trackId: track.id,
          diag: t.formatCompact(),
          diagnosticGen: diagnosticGen,
          isTrackB: isTrackB,
          stage: dlStage,
        );
      },
      cancelToken: cancelToken,
    );
    if (cancelToken?.isCancelled ?? false) {
      if (localAudio != null && localAudio.deleteAfterDecode) {
        try {
          final tmp = File(localAudio.filePath);
          if (await tmp.exists()) await tmp.delete();
        } catch (_) {}
      }
      return null;
    }
    if (localAudio == null || _disposed) {
      final rawReason = fetchTelemetry?.failureReason;
      final isSuccessTag =
          rawReason == 'DOWNLOAD_200' || rawReason == 'DOWNLOAD_206';
      final failCode =
          (rawReason != null && rawReason.isNotEmpty && !isSuccessTag)
          ? rawReason
          : 'NO_CACHE';
      if (_lastFailureReasonCode == null ||
          _lastFailureReasonCode == 'NO_CACHE') {
        _lastFailureReasonCode = failCode;
      }
      _reportTrackDiag(
        trackId: track.id,
        diag: fetchTelemetry?.formatCompact() ?? 'unavailable($failCode)',
        diagnosticGen: diagnosticGen,
        isTrackB: isTrackB,
      );
      return null;
    }

    final resolvedTelemetry =
        fetchTelemetry ??
        localAudio.telemetry ??
        SolsticeFetchTelemetry(
          origin: stream.isLocal ? 'offline' : 'online',
          hostTag: stream.source,
        );
    final fetchSummary = resolvedTelemetry.formatCompact();
    _reportTrackDiag(
      trackId: track.id,
      diag: '$fetchSummary,decoding',
      diagnosticGen: diagnosticGen,
      isTrackB: isTrackB,
      stage: decStage,
    );

    final tailStart = math.max(0, durationMs - analysisWindowMs);
    final tailLen = math.min(analysisWindowMs, durationMs - tailStart);
    final headLen = math.min(analysisWindowMs, durationMs);
    final effectiveHeadOnly = headOnly || localAudio.isHeadOnly;
    final effectiveTailOnly = tailOnly && !localAudio.isHeadOnly;
    final decodeHead =
        !effectiveTailOnly &&
        (existingPartialTail == null ||
            existingPartialTail.headBeatsMs.isEmpty);
    final decodeTail =
        !effectiveHeadOnly &&
        (existingPartialHead == null ||
            existingPartialHead.tailBeatsMs.isEmpty);
    final mergeTailOnly =
        existingPartialHead != null &&
        !decodeHead &&
        decodeTail &&
        existingPartialHead.headBeatsMs.isNotEmpty;

    final decSw = Stopwatch()..start();
    Float32List? headPcm;
    Float32List? tailPcm;
    try {
      if (decodeHead) {
        headPcm = await _pcmDecoder(
          localAudio.filePath,
          startMs: 0,
          durationMs: headLen,
          targetSampleRate: SolsticeAudioDsp.beatSampleRate,
        );
        if (_disposed || (cancelToken?.isCancelled ?? false)) return null;
      }
      if (decodeTail) {
        tailPcm = await _pcmDecoder(
          localAudio.filePath,
          startMs: tailStart,
          durationMs: tailLen,
          targetSampleRate: SolsticeAudioDsp.beatSampleRate,
        );
      }
    } finally {
      decSw.stop();
      // Delete scratchpad audio immediately after PCM decode (before FFT/ONNX).
      if (localAudio.deleteAfterDecode) {
        try {
          final tmp = File(localAudio.filePath);
          if (await tmp.exists()) {
            await tmp.delete();
          }
        } catch (_) {}
      }
    }

    if (_disposed || (cancelToken?.isCancelled ?? false)) return null;

    if (mergeTailOnly) {
      if (tailPcm == null || tailPcm.isEmpty) {
        _lastFailureReasonCode = 'OFFLINE_DECODE';
        _reportTrackDiag(
          trackId: track.id,
          diag: '$fetchSummary,dec=${decSw.elapsedMilliseconds}ms,err=OFFLINE_DECODE',
          diagnosticGen: diagnosticGen,
          isTrackB: isTrackB,
        );
        return null;
      }
      _reportTrackDiag(
        trackId: track.id,
        diag: '$fetchSummary,dec=${decSw.elapsedMilliseconds}ms,onnx_running',
        diagnosticGen: diagnosticGen,
        isTrackB: isTrackB,
        stage: onnxStage,
      );
      return _completePartialProfileWithTail(
        track: track,
        profileKey: profileKey,
        existingHead: existingPartialHead,
        tailPcm: tailPcm,
        durationMs: durationMs,
        tailStart: tailStart,
        fetchSummary: fetchSummary,
        decMs: decSw.elapsedMilliseconds,
        cancelToken: cancelToken,
        diagnosticGen: diagnosticGen,
        isTrackB: isTrackB,
      );
    }

    final missingHead = decodeHead && (headPcm == null || headPcm.isEmpty);
    final missingTail = decodeTail && (tailPcm == null || tailPcm.isEmpty);
    if (missingHead || missingTail || (headPcm == null && tailPcm == null)) {
      _lastFailureReasonCode = 'OFFLINE_DECODE';
      _reportTrackDiag(
        trackId: track.id,
        diag: '$fetchSummary,dec=${decSw.elapsedMilliseconds}ms,err=OFFLINE_DECODE',
        diagnosticGen: diagnosticGen,
        isTrackB: isTrackB,
      );
      return null;
    }

    _reportTrackDiag(
      trackId: track.id,
      diag: '$fetchSummary,dec=${decSw.elapsedMilliseconds}ms,onnx_running',
      diagnosticGen: diagnosticGen,
      isTrackB: isTrackB,
      stage: onnxStage,
    );
    return _analyzeDecodedWindows(
      track: track,
      profileKey: profileKey,
      headPcm: headPcm,
      tailPcm: tailPcm,
      existingPartialTail: existingPartialTail,
      durationMs: durationMs,
      tailStart: tailStart,
      isHeadOnlySource: effectiveHeadOnly,
      isTailOnlySource: effectiveTailOnly,
      fetchSummary: fetchSummary,
      decMs: decSw.elapsedMilliseconds,
      cancelToken: cancelToken,
      diagnosticGen: diagnosticGen,
      isTrackB: isTrackB,
    );
  }

  Future<SolsticeTrackProfile?> _completePartialProfileWithTail({
    required Track track,
    required String profileKey,
    required SolsticeTrackProfile existingHead,
    required Float32List tailPcm,
    required int durationMs,
    required int tailStart,
    required String fetchSummary,
    required int decMs,
    CancelToken? cancelToken,
    int? diagnosticGen,
    bool isTrackB = false,
  }) async {
    _idleReleaseTimer?.cancel();
    _sessionsPotentiallyWarm = true;

    final sharedTail = await SolsticeSharedDsp.computeAsync(tailPcm);
    if (_disposed || (cancelToken?.isCancelled ?? false)) return null;
    if (sharedTail.frames <= 0) {
      _lastFailureReasonCode = 'OFFLINE_DECODE';
      return null;
    }

    final onnxSw = Stopwatch()..start();
    try {
      final tailBeatRaw = await _runSerializedOnnx(() async {
        if (_disposed || (cancelToken?.isCancelled ?? false)) return null;
        return _backend.runBeatTracker(
          sharedTail.melFlat,
          sharedTail.frames,
          sharedTail.mels,
        );
      }).timeout(singleTrackOnnxTimeout);
      if (_disposed || (cancelToken?.isCancelled ?? false)) return null;
      if (tailBeatRaw == null) {
        _lastFailureReasonCode = _backend.lastErrorCode ?? 'TENSOR_ERR';
        _reportTrackDiag(
          trackId: track.id,
          diag: '$fetchSummary,dec=${decMs}ms,err=$_lastFailureReasonCode',
          diagnosticGen: diagnosticGen,
          isTrackB: isTrackB,
        );
        return null;
      }

      final tailGrid = SolsticeAudioDsp.extractGridFromLogits(
        beatLogits: tailBeatRaw.beatLogits,
        downbeatLogits: tailBeatRaw.downbeatLogits,
        windowOffsetMs: tailStart,
      );
      onnxSw.stop();

      final mergedBpm = existingHead.bpm > 0 ? existingHead.bpm : tailGrid.bpm;
      final mergedConf =
          (existingHead.beatConfidence > 0 && tailGrid.confidence > 0)
              ? math.min(existingHead.beatConfidence, tailGrid.confidence)
              : math.max(existingHead.beatConfidence, tailGrid.confidence);
      final chosenKey =
          sharedTail.keyEstimate.confidence >= existingHead.keyConfidence
          ? sharedTail.keyEstimate
          : null;

      final merged = SolsticeTrackProfile(
        trackId: track.id,
        durationMs: durationMs,
        bpm: mergedBpm,
        beatConfidence: mergedConf,
        tailBeatsMs: tailGrid.beatsMs,
        tailDownbeatsMs: tailGrid.downbeatsMs,
        tailVocalMask: sharedTail.vocalActivityCurve,
        headBeatsMs: existingHead.headBeatsMs,
        headDownbeatsMs: existingHead.headDownbeatsMs,
        headVocalMask: existingHead.headVocalMask,
        analyzedAtMs: _nowProvider().millisecondsSinceEpoch,
        tailWindowStartMs: tailStart,
        tailVocalStartMs: tailStart,
        headSilenceEndMs: existingHead.headSilenceEndMs,
        tailFrameRateHz: sharedTail.frameRateHz,
        headFrameRateHz: existingHead.headFrameRateHz,
        camelotCode: chosenKey?.camelotCode ?? existingHead.camelotCode,
        keyConfidence: chosenKey?.confidence ?? existingHead.keyConfidence,
        modelVersion: SolsticeSharedDsp.modelVersion,
        isPartial: false,
      );
      _partialHeadCache.remove(profileKey);
      _partialHeadCache.remove(track.id);
      _partialTailCache.remove(profileKey);
      _partialTailCache.remove(track.id);
      await _cache.putWithKey(profileKey, merged);
      _reportTrackDiag(
        trackId: track.id,
        diag: '$fetchSummary,dec=${decMs}ms,onnx_tail=${onnxSw.elapsedMilliseconds}ms',
        diagnosticGen: diagnosticGen,
        isTrackB: isTrackB,
      );
      return merged;
    } on TimeoutException {
      _lastFailureReasonCode = 'ONNX_TIMEOUT';
      _reportTrackDiag(
        trackId: track.id,
        diag: '$fetchSummary,dec=${decMs}ms,err=ONNX_TIMEOUT',
        diagnosticGen: diagnosticGen,
        isTrackB: isTrackB,
      );
      return null;
    }
  }

  Future<SolsticeTrackProfile?> _analyzeDecodedWindows({
    required Track track,
    required String profileKey,
    required Float32List? headPcm,
    required Float32List? tailPcm,
    SolsticeTrackProfile? existingPartialTail,
    required int durationMs,
    required int tailStart,
    required bool isHeadOnlySource,
    required bool isTailOnlySource,
    required String fetchSummary,
    required int decMs,
    CancelToken? cancelToken,
    int? diagnosticGen,
    bool isTrackB = false,
  }) async {
    if (_disposed || (cancelToken?.isCancelled ?? false)) return null;
    _idleReleaseTimer?.cancel();
    _sessionsPotentiallyWarm = true;

    final headSilenceEndMs = headPcm != null
        ? SolsticeAudioDsp.detectIntroSilenceEndMs(headPcm)
        : 0;
    final sharedHeadFuture = headPcm != null
        ? SolsticeSharedDsp.computeAsync(headPcm)
        : null;
    final sharedTailFuture = (tailPcm != null && tailPcm.isNotEmpty)
        ? SolsticeSharedDsp.computeAsync(tailPcm)
        : null;

    final sharedHead =
        sharedHeadFuture != null ? await sharedHeadFuture : null;
    final sharedTail =
        sharedTailFuture != null ? await sharedTailFuture : null;
    if (_disposed || (cancelToken?.isCancelled ?? false)) return null;
    if ((headPcm != null && (sharedHead == null || sharedHead.frames <= 0)) ||
        (tailPcm != null && (sharedTail == null || sharedTail.frames <= 0))) {
      _lastFailureReasonCode = 'OFFLINE_DECODE';
      _reportTrackDiag(
        trackId: track.id,
        diag: '$fetchSummary,dec=${decMs}ms,err=OFFLINE_DECODE',
        diagnosticGen: diagnosticGen,
        isTrackB: isTrackB,
      );
      return null;
    }

    final onnxSw = Stopwatch()..start();
    try {
      final beatResults = await _runSerializedOnnx(() async {
        if (_disposed || (cancelToken?.isCancelled ?? false)) return null;
        final hb = sharedHead != null
            ? await _backend.runBeatTracker(
                sharedHead.melFlat,
                sharedHead.frames,
                sharedHead.mels,
              )
            : null;
        if (sharedHead != null && hb == null) return null;
        if (_disposed || (cancelToken?.isCancelled ?? false)) return null;
        final tb = sharedTail != null
            ? await _backend.runBeatTracker(
                sharedTail.melFlat,
                sharedTail.frames,
                sharedTail.mels,
              )
            : null;
        if (sharedTail != null && tb == null) return null;
        return (head: hb, tail: tb);
      }).timeout(singleTrackOnnxTimeout);
      if (_disposed || (cancelToken?.isCancelled ?? false)) return null;
      if (beatResults == null) {
        _lastFailureReasonCode = _backend.lastErrorCode ?? 'TENSOR_ERR';
        _reportTrackDiag(
          trackId: track.id,
          diag: '$fetchSummary,dec=${decMs}ms,err=$_lastFailureReasonCode',
          diagnosticGen: diagnosticGen,
          isTrackB: isTrackB,
        );
        return null;
      }

      final headGrid = beatResults.head != null
          ? SolsticeAudioDsp.extractGridFromLogits(
              beatLogits: beatResults.head!.beatLogits,
              downbeatLogits: beatResults.head!.downbeatLogits,
              windowOffsetMs: 0,
            )
          : null;
      final tailGrid = beatResults.tail != null
          ? SolsticeAudioDsp.extractGridFromLogits(
              beatLogits: beatResults.tail!.beatLogits,
              downbeatLogits: beatResults.tail!.downbeatLogits,
              windowOffsetMs: tailStart,
            )
          : null;
      onnxSw.stop();

      final useTailBeats = tailGrid?.beatsMs ??
          existingPartialTail?.tailBeatsMs ??
          const <int>[];
      final useTailDownbeats = tailGrid?.downbeatsMs ??
          existingPartialTail?.tailDownbeatsMs ??
          const <int>[];
      final useTailVocalMask = sharedTail?.vocalActivityCurve ??
          existingPartialTail?.tailVocalMask ??
          const <double>[];
      final useTailStart = tailGrid != null
          ? tailStart
          : (existingPartialTail?.tailWindowStartMs ?? tailStart);
      final useTailFps = sharedTail?.frameRateHz ??
          existingPartialTail?.tailFrameRateHz ??
          SolsticeSharedDsp.frameRateHz;

      final headBpm = headGrid?.bpm ?? 0.0;
      final tailBpm = tailGrid?.bpm ?? existingPartialTail?.bpm ?? 0.0;
      final effectiveBpm = headBpm > 0 ? headBpm : tailBpm;
      final headConf = headGrid?.confidence ?? 0.0;
      final tailConf =
          tailGrid?.confidence ?? existingPartialTail?.beatConfidence ?? 0.0;
      final effectiveConfidence = (headConf > 0 && tailConf > 0)
          ? math.min(headConf, tailConf)
          : math.max(headConf, tailConf);

      String? chosenCamelot;
      var chosenKeyConf = 0.0;
      if (sharedHead != null) {
        chosenCamelot = sharedHead.keyEstimate.camelotCode;
        chosenKeyConf = sharedHead.keyEstimate.confidence;
      }
      if (sharedTail != null &&
          sharedTail.keyEstimate.confidence > chosenKeyConf) {
        chosenCamelot = sharedTail.keyEstimate.camelotCode;
        chosenKeyConf = sharedTail.keyEstimate.confidence;
      } else if (existingPartialTail != null &&
          existingPartialTail.keyConfidence > chosenKeyConf) {
        chosenCamelot = existingPartialTail.camelotCode;
        chosenKeyConf = existingPartialTail.keyConfidence;
      }

      final hasCompleteHead = (headGrid?.beatsMs ?? const <int>[]).isNotEmpty;
      final hasCompleteTail = useTailBeats.isNotEmpty;
      final isPartialProfile = !(hasCompleteHead && hasCompleteTail);

      final profile = SolsticeTrackProfile(
        trackId: track.id,
        durationMs: durationMs,
        bpm: effectiveBpm,
        beatConfidence: effectiveConfidence,
        tailBeatsMs: useTailBeats,
        tailDownbeatsMs: useTailDownbeats,
        tailVocalMask: useTailVocalMask,
        headBeatsMs: headGrid?.beatsMs ?? const <int>[],
        headDownbeatsMs: headGrid?.downbeatsMs ?? const <int>[],
        headVocalMask: sharedHead?.vocalActivityCurve ?? const <double>[],
        analyzedAtMs: _nowProvider().millisecondsSinceEpoch,
        tailWindowStartMs: useTailStart,
        tailVocalStartMs: useTailStart,
        headSilenceEndMs: headSilenceEndMs,
        tailFrameRateHz: useTailFps,
        headFrameRateHz:
            sharedHead?.frameRateHz ?? SolsticeSharedDsp.frameRateHz,
        camelotCode: chosenCamelot,
        keyConfidence: chosenKeyConf,
        modelVersion: SolsticeSharedDsp.modelVersion,
        isPartial: isPartialProfile,
      );

      if (!isPartialProfile) {
        _partialHeadCache.remove(profileKey);
        _partialHeadCache.remove(track.id);
        _partialTailCache.remove(profileKey);
        _partialTailCache.remove(track.id);
        await _cache.putWithKey(profileKey, profile);
      } else if (isHeadOnlySource || (hasCompleteHead && !hasCompleteTail)) {
        if (_partialHeadCache.length >= 24) {
          _partialHeadCache.remove(_partialHeadCache.keys.first);
        }
        _partialHeadCache[profileKey] = profile;
        await _cache.putWithKey(profileKey, profile);
      } else if (isTailOnlySource || (hasCompleteTail && !hasCompleteHead)) {
        if (_partialTailCache.length >= 24) {
          _partialTailCache.remove(_partialTailCache.keys.first);
        }
        _partialTailCache[profileKey] = profile;
        await _cache.putWithKey(profileKey, profile);
      }
      _reportTrackDiag(
        trackId: track.id,
        diag: '$fetchSummary,dec=${decMs}ms,onnx=${onnxSw.elapsedMilliseconds}ms',
        diagnosticGen: diagnosticGen,
        isTrackB: isTrackB,
      );
      return profile;
    } on TimeoutException {
      _lastFailureReasonCode = 'ONNX_TIMEOUT';
      _reportTrackDiag(
        trackId: track.id,
        diag: '$fetchSummary,dec=${decMs}ms,err=ONNX_TIMEOUT',
        diagnosticGen: diagnosticGen,
        isTrackB: isTrackB,
      );
      return null;
    }
  }

  /// Plans a Solstice transition between [trackA] and [trackB] cleanly using
  /// **strictly serialized A → B** windowed analysis (Track A tail ~34s only,
  /// brief 25ms yield, then Track B head ~34s only) for zero core contention
  /// and minimal battery draw.
  Future<SolsticePlanOutcome> planTransition({
    required Track trackA,
    required ResolvedStream streamA,
    required Track trackB,
    required ResolvedStream streamB,
    required int durationAMs,
    required int durationBMs,
    OsmosisTransitionPlan? fallbackPlan,
    Duration wallClockDeadline = const Duration(seconds: 22),
    CancelToken? cancelToken,
    int? diagnosticGen,
    int? remainingSec,
    bool Function()? isGenerationActive,
  }) async {
    bool isStillActive() =>
        !_disposed &&
        !(cancelToken?.isCancelled ?? false) &&
        (isGenerationActive?.call() ?? true);

    final traceGen = diagnosticGen ?? 0;
    _lastFailureReasonCode = null;

    // Battery guard: skip decode/ONNX straight to smooth fade if < 10s remain.
    if (remainingSec != null && remainingSec < 10) {
      setSmoothFade(
        reason: 'LOW_TIME_BUDGET',
        diagnosticGen: traceGen,
        remainingSec: remainingSec,
      );
      return SolsticePlanner.plan(
        profileA: null,
        profileB: null,
        trackA: trackA,
        trackB: trackB,
        durationAMs: durationAMs,
        durationBMs: durationBMs,
        fallbackPlan: fallbackPlan,
      );
    }

    if (isStillActive()) {
      markAnalyzing(
        diagnosticGen: traceGen,
        remainingSec: remainingSec,
        stage: SolsticeDiagnosticStage.dlA,
      );
    }

    var settled = false;
    try {
      // Strictly serialize Track A (tail ~34s only) -> 25ms yield -> Track B (head ~34s only).
      final profA = await getOrAnalyzeTrack(
        track: trackA,
        stream: streamA,
        durationMs: durationAMs,
        allowHeadOnlyFallback: false,
        tailOnly: true,
        wallClockDeadline: wallClockDeadline,
        cancelToken: cancelToken,
        diagnosticGen: traceGen,
        isTrackB: false,
      ).catchError((_) => null);

      if (!isStillActive()) {
        settled = true;
        return SolsticePlanner.plan(
          profileA: null,
          profileB: null,
          trackA: trackA,
          trackB: trackB,
          durationAMs: durationAMs,
          durationBMs: durationBMs,
          fallbackPlan: fallbackPlan,
        );
      }

      // Short-circuit Track B immediately when Track A fails so we never burn
      // battery downloading/decoding/running ONNX on Track B for a doomed plan.
      if (profA == null) {
        final aDesc = _lastTrackDiag[trackA.id] ?? 'none';
        const bDesc = 'skipped(A_failed)';
        final failCode = _lastFailureReasonCode ?? 'NO_CACHE';
        final normalizedFailCode = failCode.trim().isEmpty
            ? 'NO_CACHE'
            : failCode.trim().toUpperCase();
        setSmoothFade(
          reason: normalizedFailCode,
          diagnosticGen: traceGen,
          remainingSec: remainingSec,
        );
        updateTrace(
          gen: traceGen,
          stage: SolsticeDiagnosticStage.done,
          remainingSec: remainingSec,
          trackASummary: aDesc,
          trackBSummary: bDesc,
          result: 'SMOOTH_FADE($normalizedFailCode)',
        );
        settled = true;
        return SolsticePlanner.plan(
          profileA: null,
          profileB: null,
          trackA: trackA,
          trackB: trackB,
          durationAMs: durationAMs,
          durationBMs: durationBMs,
          fallbackPlan: fallbackPlan,
        );
      }

      // Brief yield so UI/audio threads breathe between Track A and Track B decode/ONNX.
      await Future<void>.delayed(const Duration(milliseconds: 25));
      if (!isStillActive()) {
        settled = true;
        return SolsticePlanner.plan(
          profileA: null,
          profileB: null,
          trackA: trackA,
          trackB: trackB,
          durationAMs: durationAMs,
          durationBMs: durationBMs,
          fallbackPlan: fallbackPlan,
        );
      }

      final profB = await getOrAnalyzeTrack(
        track: trackB,
        stream: streamB,
        durationMs: durationBMs,
        allowHeadOnlyFallback: true,
        headOnly: true,
        wallClockDeadline: wallClockDeadline,
        cancelToken: cancelToken,
        diagnosticGen: traceGen,
        isTrackB: true,
      ).catchError((_) => null);
      if (!isStillActive()) {
        settled = true;
        return SolsticePlanner.plan(
          profileA: null,
          profileB: null,
          trackA: trackA,
          trackB: trackB,
          durationAMs: durationAMs,
          durationBMs: durationBMs,
          fallbackPlan: fallbackPlan,
        );
      }

      updateTrace(
        gen: traceGen,
        stage: SolsticeDiagnosticStage.plan,
        remainingSec: remainingSec,
      );

      final outcome = SolsticePlanner.plan(
        profileA: profA,
        profileB: profB,
        trackA: trackA,
        trackB: trackB,
        durationAMs: durationAMs,
        durationBMs: durationBMs,
        fallbackPlan: fallbackPlan,
      );

      final failCode = _lastFailureReasonCode ?? outcome.fallbackCode;
      final status = SolsticeTransitionStatus.fromOutcome(
        outcome,
        fallbackReasonOverride: !outcome.usedSolsticeAi ? failCode : null,
      );
      _emitStatus(status);
      settled = true;

      final aDesc = _lastTrackDiag[trackA.id] ?? 'none';
      final bDesc = _lastTrackDiag[trackB.id] ?? 'none';
      final resultTag = switch (status.state) {
        SolsticeStatusState.beatLock =>
          'BEAT_LOCK(${outcome.plan.bpmA?.round()}->${outcome.plan.bpmB?.round()})',
        SolsticeStatusState.phaseMix =>
          'PHASE_MIX(${outcome.plan.bpmA?.round()}->${outcome.plan.bpmB?.round()})',
        SolsticeStatusState.ready => 'READY',
        SolsticeStatusState.fallback =>
          'SMOOTH_FADE(${status.reasonCode ?? 'FALLBACK'})',
        SolsticeStatusState.analyzing => 'SMOOTH_FADE(SETTLE)',
      };
      updateTrace(
        gen: traceGen,
        stage: SolsticeDiagnosticStage.done,
        remainingSec: remainingSec,
        trackASummary: aDesc,
        trackBSummary: bDesc,
        result: resultTag,
      );
      return outcome;
    } catch (_) {
      if (isStillActive()) {
        final aDesc = _lastTrackDiag[trackA.id] ?? 'none';
        final bDesc = _lastTrackDiag[trackB.id] ?? 'none';
        updateTrace(
          gen: traceGen,
          remainingSec: remainingSec,
          trackASummary: aDesc,
          trackBSummary: bDesc,
        );
        setSmoothFade(
          reason: _lastFailureReasonCode ?? 'SOLSTICE_ERR',
          diagnosticGen: traceGen,
          remainingSec: remainingSec,
        );
        settled = true;
      }
      return SolsticePlanner.plan(
        profileA: null,
        profileB: null,
        trackA: trackA,
        trackB: trackB,
        durationAMs: durationAMs,
        durationBMs: durationBMs,
        fallbackPlan: fallbackPlan,
      );
    } finally {
      if (!settled &&
          isStillActive() &&
          _currentStatus.state == SolsticeStatusState.analyzing) {
        setSmoothFade(
          reason: _lastFailureReasonCode ?? 'NO_RESULT',
          diagnosticGen: traceGen,
          remainingSec: remainingSec,
        );
      }
    }
  }

  void onPlaybackPaused() {
    if (_disposed || !_sessionsPotentiallyWarm) return;
    _idleReleaseTimer?.cancel();
    _idleReleaseTimer = Timer(idleReleaseDuration, () {
      unawaited(releaseIdleSessions());
    });
  }

  void onPlaybackResumed() {
    _idleReleaseTimer?.cancel();
    _idleReleaseTimer = null;
  }

  Future<void> onModeDisabled() async {
    await releaseIdleSessions();
    try {
      await _scratchpadSweeper?.call();
    } catch (_) {}
  }

  Future<void> releaseIdleSessions() async {
    _idleReleaseTimer?.cancel();
    _idleReleaseTimer = null;
    if (!_sessionsPotentiallyWarm) return;
    _sessionsPotentiallyWarm = false;
    await _backend.releaseSessions();
  }

  Future<void> dispose() async {
    _disposed = true;
    _idleReleaseTimer?.cancel();
    _idleReleaseTimer = null;
    await _cache.dispose();
    await _statusController.close();
    await _backend.releaseSessions();
    try {
      await _scratchpadSweeper?.call();
    } catch (_) {}
  }
}

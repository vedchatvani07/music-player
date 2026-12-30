import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:audio_service/audio_service.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';

import '../core/audio/audio_effects_controller.dart';
import '../core/audio/audio_source_preference.dart';
import '../core/audio/osmosis_transition_engine.dart';
import '../core/constants/app_constants.dart';
import '../core/recommendations/radio_service.dart';
import '../core/recommendations/recommendation_engine.dart';
import '../core/recommendations/vibe_steerer.dart';
import '../core/system/device_health_monitor.dart';
import '../core/system/offline_mode_controller.dart';
import '../core/utils/private_session_state.dart';
import '../core/utils/track_normalization.dart';
import '../data/db/daos/library_dao.dart';
import '../data/db/daos/tracks_dao.dart';
import '../data/integrations/sponsorblock_service.dart';
import '../data/models/track.dart';
import '../data/providers/audio_provider.dart';
import '../data/providers/innertube_provider.dart';
import '../data/providers/stream_resolver.dart';
import '../features/player/sleep_timer_controller.dart';
import 'audio_session_setup.dart';
import 'audio_telemetry.dart';
import 'bounded_queue_planner.dart';
import 'cache_manager.dart';
import 'playback_session_store.dart';
import 'solstice_engine.dart';
import 'solstice_planner.dart';

/// Callbacks wired by Phase 4's Listen Together / Jam controller without forcing
/// `MeloAudioHandler` to depend on networking or WebSocket packages in Phase 1.
class JamModeCallbacks {
  const JamModeCallbacks({
    this.onTrackEnded,
    this.onLocalControlBlocked,
    this.onLocalTransportEvent,
    this.onJamSkipNext,
    this.onLocalTrackSelect,
    this.onLocalPlayNext,
    this.onLocalEnqueue,
  });

  final Future<void> Function(Track finishedTrack)? onTrackEnded;
  final void Function(String action)? onLocalControlBlocked;
  final void Function(String action, {Duration? position, Track? track})?
      onLocalTransportEvent;
  final Future<void> Function()? onJamSkipNext;
  final Future<void> Function(Track track)? onLocalTrackSelect;
  final Future<void> Function(Track track)? onLocalPlayNext;
  final Future<void> Function(Track track)? onLocalEnqueue;
}

/// Thin player abstraction over `just_audio`'s `AudioPlayer` enabling
/// deterministic unit testing of recovery, rapid skip, SponsorBlock, and Jam hooks.
abstract class MeloAudioPlayer {
  Stream<PlaybackEvent> get playbackEventStream;
  Stream<PlayerException> get errorStream;
  Stream<Duration> get positionStream;
  Stream<Duration?> get durationStream;
  Stream<bool> get playingStream;
  Stream<ProcessingState> get processingStateStream;
  Stream<int?> get androidAudioSessionIdStream;

  bool get playing;
  ProcessingState get processingState;
  Duration get position;
  Duration get bufferedPosition;
  Duration? get duration;
  double get speed;
  int? get androidAudioSessionId;

  Future<Duration?> setResolvedSource(
    ResolvedStream stream, {
    required MediaItem mediaItem,
    Duration initialPosition = Duration.zero,
  });
  Future<void> play();
  Future<void> pause();
  Future<void> stop();
  Future<void> seek(Duration position);
  Future<void> setVolume(double volume);
  Future<void> setSpeed(double speed);
  Future<void> dispose();
}

/// Optional native Android audio effects capability for [MeloAudioPlayer]
/// adapters backed by `just_audio`'s `AudioPipeline`.
abstract class MeloAudioEffectsPlayer {
  Future<void> configureEqualizer({
    required bool enabled,
    required List<double> bandGainsDb,
  });

  Future<void> configureLoudnessEnhancer({
    required bool enabled,
    double targetGainDb = 4.0,
  });

  Future<List<double>> getEqualizerCenterFreqsHz();
}

/// Tightened Android ExoPlayer buffer configuration to stay safely below device
/// LowMemoryKiller ceilings during long local/downloaded playlist sessions.
@visibleForTesting
const AndroidLoadControl defaultMeloAndroidLoadControl = AndroidLoadControl(
  minBufferDuration: Duration(seconds: 30),
  maxBufferDuration: Duration(seconds: 60),
  bufferForPlaybackDuration: Duration(milliseconds: 1500),
  bufferForPlaybackAfterRebufferDuration: Duration(milliseconds: 3000),
  prioritizeTimeOverSizeThresholds: true,
);

/// Production `just_audio 0.10.6` implementation using `AudioSource.uri`/`file`
/// and Android native Equalizer + Loudness Enhancer effects pipeline.
class JustAudioPlayerAdapter
    implements MeloAudioPlayer, MeloAudioEffectsPlayer {
  JustAudioPlayerAdapter._internal({
    required this._player,
    this._equalizer,
    this._loudnessEnhancer,
  });

  factory JustAudioPlayerAdapter([AudioPlayer? player]) {
    if (player != null) {
      return JustAudioPlayerAdapter._internal(player: player);
    }
    if (!kIsWeb && Platform.isAndroid) {
      final eq = AndroidEqualizer();
      final loudness = AndroidLoudnessEnhancer();
      return JustAudioPlayerAdapter._internal(
        player: AudioPlayer(
          handleInterruptions: false,
          androidApplyAudioAttributes: false,
          androidAudioOffloadPreferences: const AndroidAudioOffloadPreferences(
            audioOffloadMode: AndroidAudioOffloadMode.disabled,
          ),
          audioLoadConfiguration: const AudioLoadConfiguration(
            androidLoadControl: defaultMeloAndroidLoadControl,
          ),
          audioPipeline: AudioPipeline(androidAudioEffects: [eq, loudness]),
        ),
        equalizer: eq,
        loudnessEnhancer: loudness,
      );
    }
    return JustAudioPlayerAdapter._internal(
      player: AudioPlayer(
        handleInterruptions: false,
        androidApplyAudioAttributes: false,
        androidAudioOffloadPreferences: const AndroidAudioOffloadPreferences(
          audioOffloadMode: AndroidAudioOffloadMode.disabled,
        ),
        audioLoadConfiguration: const AudioLoadConfiguration(
          androidLoadControl: defaultMeloAndroidLoadControl,
        ),
      ),
    );
  }

  final AudioPlayer _player;
  final AndroidEqualizer? _equalizer;
  final AndroidLoudnessEnhancer? _loudnessEnhancer;

  @override
  Future<void> configureEqualizer({
    required bool enabled,
    required List<double> bandGainsDb,
  }) async {
    final eq = _equalizer;
    if (eq == null) return;
    try {
      await eq.setEnabled(enabled);
      final params = await eq.parameters.timeout(
        const Duration(milliseconds: 350),
      );
      final count = math.min(params.bands.length, bandGainsDb.length);
      for (var i = 0; i < count; i++) {
        final target = bandGainsDb[i].clamp(
          params.minDecibels,
          params.maxDecibels,
        );
        await params.bands[i].setGain(target);
      }
    } catch (_) {}
  }

  @override
  Future<void> configureLoudnessEnhancer({
    required bool enabled,
    double targetGainDb = 4.0,
  }) async {
    final loudness = _loudnessEnhancer;
    if (loudness == null) return;
    try {
      await loudness.setEnabled(enabled);
      await loudness.setTargetGain(enabled ? targetGainDb : 0.0);
    } catch (_) {}
  }

  @override
  Future<List<double>> getEqualizerCenterFreqsHz() async {
    final eq = _equalizer;
    if (eq == null) return const [];
    try {
      final params = await eq.parameters.timeout(
        const Duration(milliseconds: 500),
      );
      return params.bands
          .map((b) => b.centerFrequency)
          .toList(growable: false);
    } catch (_) {
      return const [];
    }
  }

  @override
  Stream<PlaybackEvent> get playbackEventStream => _player.playbackEventStream;

  @override
  Stream<PlayerException> get errorStream => _player.errorStream;

  @override
  Stream<Duration> get positionStream => _player.positionStream;

  @override
  Stream<Duration?> get durationStream => _player.durationStream;

  @override
  Stream<bool> get playingStream => _player.playingStream;

  @override
  Stream<ProcessingState> get processingStateStream =>
      _player.processingStateStream;

  @override
  Stream<int?> get androidAudioSessionIdStream =>
      _player.androidAudioSessionIdStream;

  @override
  bool get playing => _player.playing;

  @override
  ProcessingState get processingState => _player.processingState;

  @override
  Duration get position => _player.position;

  @override
  Duration get bufferedPosition => _player.bufferedPosition;

  @override
  Duration? get duration => _player.duration;

  @override
  double get speed => _player.speed;

  @override
  int? get androidAudioSessionId => _player.androidAudioSessionId;

  @override
  Future<Duration?> setResolvedSource(
    ResolvedStream stream, {
    required MediaItem mediaItem,
    Duration initialPosition = Duration.zero,
  }) {
    final isHttpUri =
        stream.uri.startsWith('http://') || stream.uri.startsWith('https://');
    final source = (stream.isLocal && !isHttpUri)
        ? AudioSource.file(stream.uri, tag: mediaItem)
        : AudioSource.uri(
            Uri.parse(stream.uri),
            headers: stream.headers.isEmpty ? null : stream.headers,
            tag: mediaItem,
          );
    return _player.setAudioSource(
      source,
      initialPosition: initialPosition,
      preload: true,
    );
  }

  @override
  Future<void> play() => _player.play();

  @override
  Future<void> pause() => _player.pause();

  @override
  Future<void> stop() => _player.stop();

  @override
  Future<void> seek(Duration position) => _player.seek(position);

  @override
  Future<void> setVolume(double volume) => _player.setVolume(volume);

  @override
  Future<void> setSpeed(double speed) => _player.setSpeed(speed);

  @override
  Future<void> dispose() => _player.dispose();
}

class _ValueStream<T> {
  _ValueStream(this._value);

  T _value;
  final StreamController<T> _controller = StreamController<T>.broadcast();

  T get value => _value;

  Stream<T> get stream async* {
    yield _value;
    yield* _controller.stream;
  }

  void add(T next) {
    _value = next;
    if (!_controller.isClosed) {
      _controller.add(next);
    }
  }

  Future<void> close() => _controller.close();
}

enum MeloRepeatMode { off, all, one }

typedef TrackMetricsProvider = Future<OsmosisTrackMetrics> Function(
  Track track,
  ResolvedStream stream,
);

class _PreparedStandbyDeck {
  const _PreparedStandbyDeck({
    required this.sourceGeneration,
    required this.nextIndex,
    required this.nextTrack,
    required this.resolved,
    required this.mediaItem,
    required this.plan,
  });

  final int sourceGeneration;
  final int nextIndex;
  final Track nextTrack;
  final ResolvedStream resolved;
  final MediaItem mediaItem;
  final OsmosisTransitionPlan plan;
}

/// Core background-capable audio controller unifying `just_audio`,
/// `audio_service`, Tier 1/2 cache, 403/410 stream recovery, SponsorBlock,
/// telemetry, sleep timer / autoplay hooks, dual-deck Osmosis transitions,
/// Android EQ + loudness enhancer, and Jam Mode queue isolation.
class MeloAudioHandler extends BaseAudioHandler with QueueHandler, SeekHandler {
  MeloAudioHandler({
    MeloAudioPlayer? player,
    MeloAudioPlayer? secondaryPlayer,
    required this._streamResolver,
    required this._cacheManager,
    required this._tracksDao,
    required this._libraryDao,
    required this._sponsorBlockService,
    required this._audioTelemetry,
    AudioSessionSetup? audioSessionSetup,
    TrackMetricsProvider? trackMetricsProvider,
    DateTime Function()? nowProvider,
    Duration radioOperationTimeout = const Duration(seconds: 12),
    PlaybackSessionStore? playbackSessionStore,
    Duration persistDebounce = const Duration(milliseconds: 300),
    Duration activeCheckpointInterval = const Duration(seconds: 15),
    Duration pauseCleanupDuration = const Duration(seconds: 25),
    Duration initialLoadStallTimeout = initialLoadStallThreshold,
    Duration midTrackStallTimeout = midSongStallThreshold,
    SolsticeEngine? solsticeEngine,
    Duration? solsticeOverallWatchdogTimeout,
    Duration solsticeWarmupLeadPosition = const Duration(seconds: 6),
    Duration solsticeResolveTimeout = const Duration(seconds: 10),
    Duration solsticeDurationWaitTimeout = const Duration(seconds: 12),
    SolsticeGuardrailEnvironment? guardrailEnvironment,
    SolsticeOnlineDataPolicy initialSolsticeOnlineDataPolicy =
        SolsticeOnlineDataPolicy.always,
    bool Function()? isOfflineMode,
  }) : _primaryDeck = player ?? JustAudioPlayerAdapter(),
       _secondaryDeck =
           secondaryPlayer ?? (player == null ? JustAudioPlayerAdapter() : null),
       // ignore: prefer_initializing_formals
       _trackMetricsProvider = trackMetricsProvider,
       _nowProvider = nowProvider ?? DateTime.now,
       // ignore: prefer_initializing_formals
       _radioOperationTimeout = radioOperationTimeout,
       _playbackSessionStore =
           playbackSessionStore ?? const SharedPrefsPlaybackSessionStore(),
       // ignore: prefer_initializing_formals
       _persistDebounce = persistDebounce,
       // ignore: prefer_initializing_formals
       _activeCheckpointInterval = activeCheckpointInterval,
       // ignore: prefer_initializing_formals
       _pauseCleanupDuration = pauseCleanupDuration,
       // ignore: prefer_initializing_formals
       _initialStallThreshold = initialLoadStallTimeout,
       // ignore: prefer_initializing_formals
       _midStallThreshold = midTrackStallTimeout,
       _solsticeWatchdogTimeout = solsticeOverallWatchdogTimeout,
       _solsticeWarmupLead = solsticeWarmupLeadPosition,
       // ignore: prefer_initializing_formals
       _solsticeResolveTimeout = solsticeResolveTimeout,
       // ignore: prefer_initializing_formals
       _solsticeDurationWaitTimeout = solsticeDurationWaitTimeout,
       _guardrailEnvironment =
           guardrailEnvironment ?? const AndroidDeviceHealthMonitor(),
       _solsticeOnlineDataPolicy = initialSolsticeOnlineDataPolicy,
       _isOfflineMode = isOfflineMode ?? (() => OfflineGuard.isActive) {
    _solsticeEngine =
        solsticeEngine ??
        SolsticeEngine(
          cache: SolsticeProfileCache(
            dbLoader: (trackKey) =>
                _tracksDao.attachedDatabase.getSolsticeProfileJson(trackKey),
            dbSaver: ({
              required trackKey,
              required bpm,
              camelotCode,
              required profileJson,
            }) => _tracksDao.attachedDatabase.upsertSolsticeProfile(
              trackKey: trackKey,
              bpm: bpm,
              camelotCode: camelotCode,
              profileJson: profileJson,
            ),
          ),
          scratchpadSweeper: _cacheManager.sweepSolsticeScratchpad,
          localAudioResolver: (track, stream, {required headOnly}) =>
              _cacheManager.resolveAudioForSolstice(
                track,
                stream: stream,
                role: headOnly ? 'next' : 'cur',
                allowScratchpadDownload: true,
              ),
          cancellableAudioResolver:
              (track, stream, {required headOnly, cancelToken}) =>
                  _cacheManager.resolveAudioForSolstice(
                    track,
                    stream: stream,
                    role: headOnly ? 'next' : 'cur',
                    allowScratchpadDownload: true,
                    cancelToken: cancelToken,
                  ),
          richAudioResolver:
              (
                track,
                stream, {
                required headOnly,
                wallClockDeadline = const Duration(seconds: 12),
                onFetchTelemetry,
                cancelToken,
              }) => _cacheManager.resolveAudioForSolstice(
                track,
                stream: stream,
                role: headOnly ? 'next' : 'cur',
                allowScratchpadDownload: true,
                wallClockDeadline: wallClockDeadline,
                onFetchTelemetry: onFetchTelemetry,
                cancelToken: cancelToken,
              ),
        );
    _audioSessionSetup =
        audioSessionSetup ??
        AudioSessionSetup(
          isPlaying: () => _player.playing,
          onPause: _handleAudioFocusPause,
          onResume: _handleAudioFocusResume,
          onVolumeChange: setVolume,
          currentVolume: () => _volume,
        );
    _attachDeckListeners(_primaryDeck);
    if (_secondaryDeck != null) {
      _attachDeckListeners(_secondaryDeck);
    }
  }

  final MeloAudioPlayer _primaryDeck;
  final MeloAudioPlayer? _secondaryDeck;
  bool _activeIsPrimary = true;
  MeloAudioPlayer get _player =>
      _activeIsPrimary ? _primaryDeck : (_secondaryDeck ?? _primaryDeck);

  /// Active Android ExoPlayer audio session ID (hook for Pass 2 audio profiles).
  int? get activeAudioSessionId => _player.androidAudioSessionId;

  /// Snapshot of cached local Solstice profiles for BPM/Key Autoplay affinity.
  Map<String, SolsticeTrackProfile> cachedSolsticeProfilesSnapshot() =>
      _solsticeEngine.cachedProfilesSnapshot();

  static const MethodChannel _solsticePcmChannel = MethodChannel(
    'com.melo.mobile/solstice_pcm_track',
  );

  Future<void> _stopSolsticePcmTrackSafe() async {
    if (kIsWeb || !Platform.isAndroid) return;
    try {
      await _solsticePcmChannel.invokeMethod('stopAndRelease');
    } catch (_) {}
  }

  Future<void> _pauseSolsticePcmTrackSafe() async {
    if (kIsWeb || !Platform.isAndroid) return;
    try {
      await _solsticePcmChannel.invokeMethod('pause');
    } catch (_) {}
  }

  /// Releases idle ONNX resources immediately when Power Saver turns on.
  void handlePowerSaverChanged(bool isPowerSaveMode) {
    if (isPowerSaveMode) {
      unawaited(_solsticeEngine.releaseResources());
      unawaited(_stopSolsticePcmTrackSafe());
    }
  }
  MeloAudioPlayer? get _standbyPlayer => _secondaryDeck == null
      ? null
      : (_activeIsPrimary ? _secondaryDeck : _primaryDeck);

  final StreamResolver _streamResolver;
  final CacheManager _cacheManager;
  final TracksDao _tracksDao;
  final LibraryDao _libraryDao;
  final SponsorBlockService _sponsorBlockService;
  final AudioTelemetry _audioTelemetry;
  final TrackMetricsProvider? _trackMetricsProvider;
  final DateTime Function() _nowProvider;
  final Duration _radioOperationTimeout;
  final PlaybackSessionStore _playbackSessionStore;
  final Duration _persistDebounce;
  final Duration _activeCheckpointInterval;
  final Duration _pauseCleanupDuration;
  final Duration _initialStallThreshold;
  final Duration _midStallThreshold;
  final SolsticeGuardrailEnvironment _guardrailEnvironment;
  SolsticeOnlineDataPolicy _solsticeOnlineDataPolicy;
  final bool Function() _isOfflineMode;
  late final SolsticeEngine _solsticeEngine;
  late final AudioSessionSetup _audioSessionSetup;

  final _ValueStream<Track?> _currentTrackSubject = _ValueStream<Track?>(null);
  final _ValueStream<List<Track>> _queueTracksSubject =
      _ValueStream<List<Track>>(const []);
  final _ValueStream<List<bool>> _autoplayFlagsSubject =
      _ValueStream<List<bool>>(const []);
  final _ValueStream<int> _currentIndexSubject = _ValueStream<int>(-1);
  final _ValueStream<MeloRepeatMode> _repeatModeSubject =
      _ValueStream<MeloRepeatMode>(MeloRepeatMode.off);
  final _ValueStream<bool> _shuffleSubject = _ValueStream<bool>(false);
  final _ValueStream<bool> _autoplayEnabledSubject = _ValueStream<bool>(true);
  final _ValueStream<TransitionPreferences> _transitionPrefsSubject =
      _ValueStream<TransitionPreferences>(const TransitionPreferences());
  final _ValueStream<OsmosisTransitionPlan?> _activeTransitionPlanSubject =
      _ValueStream<OsmosisTransitionPlan?>(null);
  final _ValueStream<SolsticeMixTelemetry?> _solsticeMixTelemetrySubject =
      _ValueStream<SolsticeMixTelemetry?>(null);
  final _ValueStream<ResolvedStream?> _currentResolvedStreamSubject =
      _ValueStream<ResolvedStream?>(null);
  final _ValueStream<bool> _currentLikedSubject = _ValueStream<bool>(false);
  final _ValueStream<SleepTimerState> _sleepTimerSubject =
      _ValueStream<SleepTimerState>(const SleepTimerState());
  final _ValueStream<RadioSessionState?> _radioSessionSubject =
      _ValueStream<RadioSessionState?>(null);
  final _ValueStream<bool> _radioLoadingSubject = _ValueStream<bool>(false);
  final StreamController<Duration> _positionController =
      StreamController<Duration>.broadcast();
  final StreamController<Duration?> _durationController =
      StreamController<Duration?>.broadcast();
  final StreamController<String> _noticeController =
      StreamController<String>.broadcast();
  final StreamController<SponsorSkipDecision> _sponsorSkipController =
      StreamController<SponsorSkipDecision>.broadcast();

  final List<StreamSubscription<dynamic>> _subs = [];

  static const int _maxCascadingFallbackAttempts = 2;
  static const int _standbyPrebufferLeadMs = 20000;
  static const int _maxStallRecoveryAttempts = 2;
  @visibleForTesting
  static const Duration midSongStallThreshold = Duration(seconds: 5);
  static const Duration initialLoadStallThreshold = Duration(seconds: 9);
  static const Duration _stallBufferGrowthFloor = Duration(milliseconds: 500);
  static const Duration _stallRecoveryWindow = Duration(seconds: 30);
  static const int _stallHealthyResetMs = 60000;
  static const int _circuitBreakerFailureThreshold = 2;

  List<Track> _queueTracks = const [];
  List<bool> _autoplayFlags = const [];
  List<Track>? _preShuffleUpcomingTracks;
  int _userQueueCount = 0;
  int _syncedMediaWindowStart = -1;
  int _syncedMediaWindowEnd = -1;
  int _currentIndex = -1;
  int _loadGeneration = 0;
  int _radioRequestId = 0;
  CancelToken? _activeLoadCancelToken;
  CancelToken? _radioPopulateCancelToken;
  ResolvedStream? _currentResolvedStream;
  final Set<String> _excludedSourcesForTrack = <String>{};
  int _recoveryAttempt = 0;
  int _consecutivePlaybackFailures = 0;
  int _stallRecoveryAttempts = 0;
  int _stallRecoveryGen = -1;
  DateTime? _bufferingSince;
  Duration _lastPlaybackPosition = Duration.zero;
  DateTime? _lastStallRecoveryWindowStart;
  bool _stallRecovering = false;
  int _lastAudioTickPosMs = 0;
  int _continuousAudioPlayedMs = 0;
  int _healthyTrackPlaybackMs = 0;
  bool _retriedSameSource = false;
  bool _recovering = false;
  bool _intendedPlaying = false;
  bool _prefetchedNextForGen = false;
  bool _solsticePreanalyzedForGen = false;
  bool _completionHandledForGen = false;
  bool _historyRecordedForGen = false;
  bool _disposed = false;
  bool _privateSession = false;
  double _volume = 1.0;

  bool get isPrivateSession => _privateSession;
  int get userQueueCount => _userQueueCount;

  void setPrivateSession(bool enabled) {
    _privateSession = enabled;
    PrivateSessionGuard.setActive(enabled);
  }

  // Dual-deck Osmosis crossfade + early-handoff fade + audio effects state
  bool _standbyPreparingForGen = false;
  int _standbySkippedGen = -1;
  int _standbyPlanSerial = 0;
  int _prepGeneration = 0;
  CancelToken? _prepCancelToken;
  _PreparedStandbyDeck? _preparedStandby;
  MeloAudioPlayer? _fadingOutDeck;
  Timer? _fadeOutTimer;
  int _fadeOutElapsedMs = 0;
  int _fadeOutDurationMs = 0;
  bool _fadeOutActive = false;
  Timer? _crossfadeTimer;
  Timer? _speedGlideTimer;
  bool _crossfadeActive = false;
  bool _promotingStandby = false;
  double _basePlaybackSpeed = 1.0;
  AudioEffectsState _effectsState = const AudioEffectsState();
  bool _isCurrentLiked = false;

  @visibleForTesting
  bool get isFadeOutActive => _fadeOutActive;

  @visibleForTesting
  MeloAudioPlayer? get fadingOutDeckForTesting => _fadingOutDeck;

  @visibleForTesting
  int get prepGenerationForTesting => _prepGeneration;

  @visibleForTesting
  double get userPlaybackSpeedForTesting => _basePlaybackSpeed;

  // Foreground-service wall-clock sleep timer state
  Timer? _sleepWatchTimer;
  Timer? _solsticeAnalyzingWatchdog;
  final Duration? _solsticeWatchdogTimeout;
  final Duration _solsticeWarmupLead;
  final Duration _solsticeResolveTimeout;
  final Duration _solsticeDurationWaitTimeout;
  int? _activeWarmupPrepGen;
  ({int prepGen, String trackAId, String trackBId, OsmosisTransitionPlan plan})?
      _cachedEarlySolsticePlan;

  @visibleForTesting
  Duration computeSolsticeDynamicDeadlineForTesting(int remainingMs) =>
      _computeSolsticeDynamicDeadline(totalMs: 200000, remainingMs: remainingMs);
  Timer? _midSongStallTimer;
  Timer? _standbyPauseInvalidateTimer;
  Timer? _sessionSaveDebounce;
  bool _pendingLazyRestore = false;
  Duration _pendingRestorePosition = Duration.zero;
  DateTime? _lastActiveCheckpointAt;
  bool _lastFailureWasNetwork = false;
  DateTime? _sleepTargetTime;
  int _sleepFadeOutSeconds = 25;
  double _sleepOriginalVolume = 1.0;
  double _sleepFadeMultiplier = 1.0;
  bool _sleepExecutingExpiry = false;

  @visibleForTesting
  double get sleepFadeMultiplierForTesting => _sleepFadeMultiplier;

  Future<bool> Function()? _onBeforeTrackAdvance;
  Future<List<Track>> Function(Track seedTrack, Set<String> excludeIds)?
  _autoplayFetcher;
  Future<void> Function(bool enabled)? _onAutoplayChanged;
  RadioService? _radioService;
  RecommendationEngine? _recommendationEngine;
  bool _fetchingAutoplay = false;
  bool _initializingRadio = false;
  Track? _activeEngagedTrack;
  int _activeEngagedDurationMs = 0;
  int _maxObservedPosMs = 0;
  String _currentPlaySource = 'library';
  String? _flushedTelemetryGenKey;
  int _lastStablePositionMs = 0;
  int _lastPublishedPlaybackPosMs = 0;
  int _explicitSeekGraceUntilEpochMs = 0;
  int _lastClampedJumpEpochMs = 0;
  int? _interruptionPausePosMs;

  // Jam Mode isolation state (Phase 4 hooks).
  bool _jamModeActive = false;
  JamModeCallbacks _jamCallbacks = const JamModeCallbacks();
  List<Track> _savedPersonalQueue = const [];
  List<bool> _savedPersonalAutoplayFlags = const [];
  int _savedPersonalIndex = -1;

  Stream<Track?> get currentTrackStream => _currentTrackSubject.stream;
  Stream<List<Track>> get queueTracksStream => _queueTracksSubject.stream;
  Stream<List<bool>> get autoplayFlagsStream => _autoplayFlagsSubject.stream;
  Stream<int> get currentIndexStream => _currentIndexSubject.stream;
  Stream<MeloRepeatMode> get repeatModeStream => _repeatModeSubject.stream;
  Stream<bool> get shuffleStream => _shuffleSubject.stream;
  Stream<bool> get autoplayEnabledStream => _autoplayEnabledSubject.stream;
  Stream<TransitionPreferences> get transitionPreferencesStream =>
      _transitionPrefsSubject.stream;
  Stream<OsmosisTransitionPlan?> get activeTransitionPlanStream =>
      _activeTransitionPlanSubject.stream;
  Stream<SolsticeMixTelemetry?> get solsticeMixTelemetryStream =>
      _solsticeMixTelemetrySubject.stream;
  SolsticeMixTelemetry? get currentSolsticeMixTelemetry =>
      _solsticeMixTelemetrySubject.value;
  Stream<SolsticeTransitionStatus> get solsticeStatusStream =>
      _solsticeEngine.statusStream;
  SolsticeTransitionStatus get currentSolsticeStatus =>
      _solsticeEngine.currentStatus;
  String get solsticeDiagnosticSummary => _solsticeEngine.lastDiagnosticSummary;
  Stream<ResolvedStream?> get currentResolvedStreamStream =>
      _currentResolvedStreamSubject.stream;
  Stream<SleepTimerState> get sleepTimerStream => _sleepTimerSubject.stream;
  Stream<RadioSessionState?> get radioSessionStream =>
      _radioSessionSubject.stream;
  RadioSessionState? get currentRadioSession => _radioSessionSubject.value;
  Stream<bool> get radioLoadingStream => _radioLoadingSubject.stream;
  bool get isRadioLoading => _radioLoadingSubject.value;
  @visibleForTesting
  bool get isInitializingRadio => _initializingRadio;
  bool get isPlayingRadio => _radioSessionSubject.value != null;
  Stream<String> get noticeStream => _noticeController.stream;
  Stream<SponsorSkipDecision> get sponsorSkipStream =>
      _sponsorSkipController.stream;
  Stream<Duration> get positionStream async* {
    yield _player.position;
    yield* _positionController.stream;
  }
  Stream<Duration?> get durationStream async* {
    yield _player.duration;
    yield* _durationController.stream;
  }

  Track? get currentTrack => _currentTrackSubject.value;
  Duration get currentPosition => _player.position;
  ProcessingState get processingState => _player.processingState;
  Stream<ProcessingState> get processingStateStream =>
      _player.processingStateStream;
  List<Track> get queueTracks => List<Track>.unmodifiable(_queueTracks);
  List<bool> get autoplayFlags => List<bool>.unmodifiable(_autoplayFlags);
  bool isAutoplayTrackAt(int index) =>
      index >= 0 && index < _autoplayFlags.length ? _autoplayFlags[index] : false;
  int get currentIndex => _currentIndex;
  MeloRepeatMode get repeatMode => _repeatModeSubject.value;
  TransitionPreferences get transitionPreferences => _transitionPrefsSubject.value;
  OsmosisTransitionPlan? get lastTransitionPlan =>
      _activeTransitionPlanSubject.value;
  ResolvedStream? get currentResolvedStream => _currentResolvedStreamSubject.value;
  SleepTimerState get sleepTimerState => _sleepTimerSubject.value;
  bool get isCrossfading => _crossfadeActive;
  bool get hasPreparedStandby => _preparedStandby != null;
  bool get isShuffleEnabled => _shuffleSubject.value;
  bool get isAutoplayEnabled => _autoplayEnabledSubject.value;
  double get volume => _volume;
  double get playbackSpeed => _basePlaybackSpeed;
  bool get isJamModeActive => _jamModeActive;
  bool get hasNext =>
      _queueTracks.isNotEmpty && _currentIndex + 1 < _queueTracks.length;
  bool get hasPrevious => _queueTracks.isNotEmpty && _currentIndex > 0;

  void configureSleepAndAutoplayHooks({
    Future<bool> Function()? onBeforeTrackAdvance,
    Future<List<Track>> Function(Track seedTrack, Set<String> excludeIds)?
    autoplayFetcher,
  }) {
    if (onBeforeTrackAdvance != null) {
      _onBeforeTrackAdvance = onBeforeTrackAdvance;
    }
    if (autoplayFetcher != null) {
      _autoplayFetcher = autoplayFetcher;
    }
  }

  /// Registers Radio, Recommendation engagement tracking, and Autoplay persistence hooks.
  void configureRecommendationHooks({
    RadioService? radioService,
    RecommendationEngine? recommendationEngine,
    Future<void> Function(bool enabled)? onAutoplayChanged,
  }) {
    if (radioService != null) {
      _radioService = radioService;
    }
    if (recommendationEngine != null) {
      _recommendationEngine = recommendationEngine;
    }
    if (onAutoplayChanged != null) {
      _onAutoplayChanged = onAutoplayChanged;
    }
  }

  void setSolsticeOnlineDataPolicy(SolsticeOnlineDataPolicy policy) {
    _solsticeOnlineDataPolicy = policy;
  }

  bool get _isEndOfTrackSleepActive {
    final s = _sleepTimerSubject.value;
    return s.isActive && s.mode == SleepTimerMode.endOfTrack;
  }

  void _clearSolsticeMixTelemetry() {
    if (_solsticeMixTelemetrySubject.value != null) {
      _solsticeMixTelemetrySubject.add(null);
    }
  }

  void _publishLockedSolsticeTelemetry({
    required SolsticePlanOutcome outcome,
    required Track trackA,
    required Track trackB,
    required int durationAMs,
    required int prepGen,
  }) {
    if (_isEndOfTrackSleepActive ||
        _transitionPrefsSubject.value.mode != TransitionMode.solstice) {
      _clearSolsticeMixTelemetry();
      return;
    }
    final telemetry = SolsticeMixTelemetry.fromOutcome(
      outcome,
      generation: prepGen,
      trackAId: trackA.id,
      trackBId: trackB.id,
      trackADurationMs: durationAMs,
    );
    _solsticeMixTelemetrySubject.add(telemetry);
  }

  /// Returns true when [track] can play locally without any remote network call.
  Future<bool> isTrackPlayableOffline(Track track) async {
    if (LocalAudioIndex.hasLocal(track)) return true;
    if (track.source == 'local' &&
        track.localPath != null &&
        track.localPath!.trim().isNotEmpty &&
        await File(track.localPath!.trim()).exists()) {
      return true;
    }
    return _cacheManager.hasLocalSolsticeAudio(track);
  }

  Future<String?> _evaluateSolsticeGuardrail({
    required Track trackA,
    required Track trackB,
    ResolvedStream? streamA,
    ResolvedStream? streamB,
  }) async {
    final health = await _guardrailEnvironment.readHealth();
    final lowBattery =
        !health.isCharging && health.batteryLevel > 0 && health.batteryLevel < 15;
    final thermalSevere =
        health.thermalStatus >= SolsticeDeviceHealth.thermalStatusSevere;
    final meteredCheck =
        _solsticeOnlineDataPolicy == SolsticeOnlineDataPolicy.wifiOnly &&
        health.isMeteredNetwork;
    final offlineCheck = _isOfflineMode();
    if (!lowBattery &&
        !health.isPowerSaveMode &&
        !thermalSevere &&
        !meteredCheck &&
        !offlineCheck) {
      return null;
    }

    final hasCachedA = _solsticeEngine.hasCachedProfile(trackA.id);
    final hasCachedB = _solsticeEngine.hasCachedProfile(trackB.id);
    final localA =
        hasCachedA ||
        await _cacheManager.hasLocalSolsticeAudio(trackA, stream: streamA);
    final localB =
        hasCachedB ||
        await _cacheManager.hasLocalSolsticeAudio(trackB, stream: streamB);
    final zeroData = localA && localB;

    final guardrailReason = evaluateSolsticeGuardrail(
      health: health,
      dataPolicy: _solsticeOnlineDataPolicy,
      bothTracksZeroData: zeroData,
    );
    if (guardrailReason != null) {
      return guardrailReason;
    }
    if (offlineCheck && !zeroData) {
      return 'OFFLINE_MODE';
    }
    return null;
  }

  /// Anchors the foreground-service sleep timer on a real wall-clock deadline
  /// so countdown & 25s fade-out survive vendor screen-off timer throttling.
  void startSleepTimerMinutes(int minutes, {int fadeOutSeconds = 25}) {
    final total = minutes.clamp(1, 180) * 60;
    startSleepTimerSeconds(total, fadeOutSeconds: fadeOutSeconds);
  }

  void startSleepTimerSeconds(int seconds, {int fadeOutSeconds = 25}) {
    final total = math.max(1, seconds);
    _sleepWatchTimer?.cancel();
    _sleepExecutingExpiry = false;
    _sleepFadeOutSeconds = fadeOutSeconds.clamp(0, 60);
    _sleepOriginalVolume = _volume > 0.05 ? _volume : 1.0;
    _sleepFadeMultiplier = 1.0;
    _sleepTargetTime = _nowProvider().add(Duration(seconds: total));
    _sleepTimerSubject.add(
      SleepTimerState(
        isActive: true,
        mode: SleepTimerMode.duration,
        totalSeconds: total,
        remainingSeconds: total,
        isFadingOut: total <= _sleepFadeOutSeconds,
      ),
    );
    _sleepWatchTimer = Timer.periodic(
      const Duration(milliseconds: 500),
      (_) => unawaited(evaluateSleepTimerNow()),
    );
  }

  void startSleepEndOfTrack({required int remainingTrackSeconds}) {
    final total = math.max(1, remainingTrackSeconds);
    _sleepWatchTimer?.cancel();
    _sleepExecutingExpiry = false;
    _sleepFadeOutSeconds = 25;
    _sleepOriginalVolume = _volume > 0.05 ? _volume : 1.0;
    _sleepFadeMultiplier = 1.0;
    _sleepTargetTime = _nowProvider().add(Duration(seconds: total));
    _sleepTimerSubject.add(
      SleepTimerState(
        isActive: true,
        mode: SleepTimerMode.endOfTrack,
        totalSeconds: total,
        remainingSeconds: total,
        isFadingOut: false,
      ),
    );
    _clearSolsticeMixTelemetry();
    _cancelSolsticeAnalyzingWatchdog();
    if (_transitionPrefsSubject.value.mode == TransitionMode.solstice) {
      _solsticeEngine.markReady(diagnosticGen: _prepGeneration);
    }
    // Anti-wake rule: if not already mid-overlap, clear Deck B & any transition prep.
    // If an overlap IS already active, advance prepGeneration cleanly so Track A finishes
    // its fade into Track B and NO B -> C transition preloads afterward.
    if (!_fadeOutActive && !_crossfadeActive) {
      unawaited(_cancelUpcomingPrepOnly(reason: 'End of Track sleep timer'));
    } else {
      _prepGeneration++;
      _standbyPlanSerial++;
      _prepCancelToken?.cancel('End of Track sleep timer');
      _prepCancelToken = null;
      _activeWarmupPrepGen = null;
      _cachedEarlySolsticePlan = null;
      _preparedStandby = null;
    }
    _sleepWatchTimer = Timer.periodic(
      const Duration(milliseconds: 500),
      (_) => unawaited(evaluateSleepTimerNow()),
    );
  }

  Future<void> _restoreSleepFadeMultiplier({
    bool cancelActiveIfFading = false,
  }) async {
    final wasFading = _sleepTimerSubject.value.isFadingOut;
    final multiplierChanged = (_sleepFadeMultiplier - 1.0).abs() > 0.001;
    _sleepFadeMultiplier = 1.0;
    if (multiplierChanged || wasFading) {
      _volume = _sleepOriginalVolume > 0.05 ? _sleepOriginalVolume : _volume;
      if (!_fadeOutActive) {
        try {
          await _player.setVolume(_volume);
        } catch (_) {}
      } else {
        final t = (_fadeOutElapsedMs / math.max(1, _fadeOutDurationMs))
            .clamp(0.0, 1.0);
        try {
          await _player.setVolume(
            OsmosisTransitionPlan.equalPowerInGain(t) * _volume,
          );
          await _fadingOutDeck?.setVolume(
            OsmosisTransitionPlan.equalPowerOutGain(t) * _volume,
          );
        } catch (_) {}
      }
    }
    if (cancelActiveIfFading && wasFading) {
      _sleepWatchTimer?.cancel();
      _sleepWatchTimer = null;
      _sleepTargetTime = null;
      _sleepExecutingExpiry = false;
      _sleepTimerSubject.add(const SleepTimerState());
    }
  }

  void addSleepTimerMinutes(int minutes) {
    final current = _sleepTimerSubject.value;
    if (!current.isActive) {
      startSleepTimerMinutes(minutes);
      return;
    }
    final extraSec = minutes * 60;
    _sleepTargetTime = (_sleepTargetTime ?? _nowProvider()).add(
      Duration(seconds: extraSec),
    );
    final nextRem = current.remainingSeconds + extraSec;
    final nextTotal = current.totalSeconds + extraSec;
    final stillFading =
        current.mode == SleepTimerMode.duration &&
        nextRem <= _sleepFadeOutSeconds;
    if (!stillFading && (current.isFadingOut || _sleepFadeMultiplier < 0.999)) {
      unawaited(_restoreSleepFadeMultiplier());
    }
    _sleepTimerSubject.add(
      current.copyWith(
        totalSeconds: nextTotal,
        remainingSeconds: nextRem,
        isFadingOut: stillFading,
      ),
    );
  }

  Future<void> cancelSleepTimer() async {
    final prevMode = _sleepTimerSubject.value.mode;
    _sleepWatchTimer?.cancel();
    _sleepWatchTimer = null;
    _sleepTargetTime = null;
    _sleepExecutingExpiry = false;
    _sleepTimerSubject.add(const SleepTimerState());
    await _restoreSleepFadeMultiplier();
    if (prevMode == SleepTimerMode.endOfTrack &&
        _transitionPrefsSubject.value.mode != TransitionMode.off) {
      await _reconcileUpcomingAfterQueueMutation(prevNextId: null);
    }
  }

  Future<void> _completeEndOfTrackSleepTimer() async {
    _sleepWatchTimer?.cancel();
    _sleepWatchTimer = null;
    _sleepTargetTime = null;
    _sleepExecutingExpiry = false;
    _sleepFadeMultiplier = 1.0;
    _sleepTimerSubject.add(const SleepTimerState());
    _intendedPlaying = false;
    try {
      await _player.pause();
    } catch (_) {}
    final fading = _fadingOutDeck;
    if (fading != null) {
      try {
        await fading.pause();
      } catch (_) {}
    }
    await _stopFadingOutDeck();
    await _cancelUpcomingPrepOnly(reason: 'End of Track sleep completed');
    try {
      await _player.setVolume(_sleepOriginalVolume);
    } catch (_) {}
  }

  /// Evaluates the wall-clock deadline (`DateTime.now()` vs `_sleepTargetTime`).
  Future<void> evaluateSleepTimerNow() async {
    final current = _sleepTimerSubject.value;
    final target = _sleepTargetTime;
    if (!current.isActive || target == null || _sleepExecutingExpiry) return;

    final remainingMs = target.difference(_nowProvider()).inMilliseconds;
    final remainingSec = remainingMs <= 0
        ? 0
        : (remainingMs / 1000.0).ceil().clamp(1, 1 << 30);

    if (current.mode == SleepTimerMode.endOfTrack) {
      if (remainingSec != current.remainingSeconds) {
        _sleepTimerSubject.add(current.copyWith(remainingSeconds: remainingSec));
      }
      return;
    }

    if (remainingMs <= 0) {
      _sleepExecutingExpiry = true;
      _sleepWatchTimer?.cancel();
      _sleepWatchTimer = null;
      _sleepTargetTime = null;
      _sleepFadeMultiplier = 0.0;
      _intendedPlaying = false;
      try {
        await _player.setVolume(0.0);
        await _fadingOutDeck?.setVolume(0.0);
      } catch (_) {}
      try {
        await _player.pause();
      } catch (_) {}
      if (_fadingOutDeck != null) {
        try {
          await _fadingOutDeck!.pause();
        } catch (_) {}
      }
      await _stopFadingOutDeck();
      _sleepFadeMultiplier = 1.0;
      _volume = _sleepOriginalVolume > 0.05 ? _sleepOriginalVolume : _volume;
      try {
        await _player.setVolume(_volume);
      } catch (_) {}
      _sleepTimerSubject.add(const SleepTimerState());
      _sleepExecutingExpiry = false;
      return;
    }

    final fadeWindowMs = _sleepFadeOutSeconds * 1000;
    if (fadeWindowMs > 0 && remainingMs <= fadeWindowMs) {
      final ratio = (remainingMs / fadeWindowMs).clamp(0.0, 1.0);
      _sleepFadeMultiplier = ratio;
      if (!_fadeOutActive) {
        await _player.setVolume(
          (_sleepOriginalVolume * _sleepFadeMultiplier).clamp(0.0, 1.0),
        );
      } else {
        final t = (_fadeOutElapsedMs / math.max(1, _fadeOutDurationMs))
            .clamp(0.0, 1.0);
        await _player.setVolume(
          (OsmosisTransitionPlan.equalPowerInGain(t) *
                  _sleepOriginalVolume *
                  _sleepFadeMultiplier)
              .clamp(0.0, 1.0),
        );
        await _fadingOutDeck?.setVolume(
          (OsmosisTransitionPlan.equalPowerOutGain(t) *
                  _sleepOriginalVolume *
                  _sleepFadeMultiplier)
              .clamp(0.0, 1.0),
        );
      }
      _sleepTimerSubject.add(
        current.copyWith(remainingSeconds: remainingSec, isFadingOut: true),
      );
    } else if (remainingSec != current.remainingSeconds || current.isFadingOut) {
      if (_sleepFadeMultiplier < 0.999) {
        _sleepFadeMultiplier = 1.0;
      }
      _sleepTimerSubject.add(
        current.copyWith(remainingSeconds: remainingSec, isFadingOut: false),
      );
    }
  }

  Duration _computeSolsticeDynamicDeadline({
    required int totalMs,
    required int remainingMs,
  }) {
    final override = _solsticeWatchdogTimeout;
    if (override != null) {
      return override;
    }
    if (totalMs <= 0) {
      return _solsticeDurationWaitTimeout;
    }
    final budgetMs = (remainingMs - 14000).clamp(15000, 65000);
    return Duration(milliseconds: budgetMs);
  }

  void _armSolsticeAnalyzingWatchdog(
    int generation,
    int prepGen, {
    required int totalMs,
    required int remainingMs,
    SolsticeDiagnosticStage stage = SolsticeDiagnosticStage.init,
  }) {
    _solsticeAnalyzingWatchdog?.cancel();
    final remSec = totalMs > 0 ? (remainingMs / 1000).round() : null;
    _solsticeEngine.markAnalyzing(
      diagnosticGen: prepGen,
      remainingSec: remSec,
      stage: stage,
    );
    final deadline = _computeSolsticeDynamicDeadline(
      totalMs: totalMs,
      remainingMs: remainingMs,
    );
    _solsticeAnalyzingWatchdog = Timer(deadline, () {
      _solsticeAnalyzingWatchdog = null;
      if (_disposed ||
          _loadGeneration != generation ||
          _prepGeneration != prepGen ||
          _transitionPrefsSubject.value.mode != TransitionMode.solstice) {
        return;
      }
      if (_solsticeEngine.currentStatus.state ==
          SolsticeStatusState.analyzing) {
        _prepCancelToken?.cancel('Solstice deadline elapsed');
        _prepCancelToken = null;
        final liveDurMs =
            _player.duration?.inMilliseconds ?? (currentTrack?.durationMs ?? 0);
        final liveRemMs = liveDurMs > 0
            ? math.max(0, liveDurMs - _player.position.inMilliseconds)
            : 0;
        final liveRemSec = liveDurMs > 0 ? (liveRemMs / 1000).round() : null;
        _solsticeEngine.setSmoothFade(
          reason: liveDurMs <= 0 ? 'NO_DURATION' : 'TIME_BUDGET',
          diagnosticGen: prepGen,
          remainingSec: liveRemSec,
        );
      }
    });
  }

  void _cancelSolsticeAnalyzingWatchdog() {
    _solsticeAnalyzingWatchdog?.cancel();
    _solsticeAnalyzingWatchdog = null;
  }

  void _beginSolsticeAnalyzingState({Track? pendingCurrentTrack}) {
    if (_transitionPrefsSubject.value.mode != TransitionMode.solstice) return;
    if (_isEndOfTrackSleepActive) {
      _cancelSolsticeAnalyzingWatchdog();
      _clearSolsticeMixTelemetry();
      _solsticeEngine.markReady(diagnosticGen: _prepGeneration);
      return;
    }
    final next = _effectiveNextTrack();
    if (next == null) {
      _cancelSolsticeAnalyzingWatchdog();
      _solsticeEngine.markReady(diagnosticGen: _prepGeneration);
      return;
    }
    final cached = _cachedEarlySolsticePlan;
    final trackA = pendingCurrentTrack ?? currentTrack;
    if (trackA != null &&
        cached != null &&
        cached.prepGen == _prepGeneration &&
        cached.trackAId == trackA.id &&
        cached.trackBId == next.id &&
        _solsticeEngine.currentStatus.state != SolsticeStatusState.analyzing) {
      _cancelSolsticeAnalyzingWatchdog();
      return;
    }
    final aDur = pendingCurrentTrack != null
        ? pendingCurrentTrack.durationMs
        : (_player.duration?.inMilliseconds ?? (currentTrack?.durationMs ?? 0));
    final posMs = pendingCurrentTrack != null ? 0 : _player.position.inMilliseconds;
    final remMs = aDur > 0 ? math.max(0, aDur - posMs) : 0;
    if (aDur > 0 && aDur < SolsticePlanner.minTrackDurationMs) {
      _cancelSolsticeAnalyzingWatchdog();
      _solsticeEngine.setSmoothFade(
        reason: 'SHORT_TRACK',
        diagnosticGen: _prepGeneration,
        remainingSec: (remMs / 1000).round(),
      );
      return;
    }
    final initialStage = aDur <= 0
        ? SolsticeDiagnosticStage.waitDuration
        : (posMs < _solsticeWarmupLead.inMilliseconds && remMs > 45000
              ? SolsticeDiagnosticStage.waitLead
              : SolsticeDiagnosticStage.init);
    _armSolsticeAnalyzingWatchdog(
      _loadGeneration,
      _prepGeneration,
      totalMs: aDur,
      remainingMs: remMs,
      stage: initialStage,
    );
  }

  /// Updates the active 4-mode Transition / Osmosis / Solstice preferences cleanly.
  Future<void> setTransitionPreferences(TransitionPreferences prefs) async {
    _transitionPrefsSubject.add(prefs);
    if (prefs.mode != TransitionMode.solstice) {
      _cancelSolsticeAnalyzingWatchdog();
      _clearSolsticeMixTelemetry();
      unawaited(_solsticeEngine.onModeDisabled());
    } else {
      _solsticePreanalyzedForGen = false;
      _beginSolsticeAnalyzingState();
    }
    if (prefs.mode == TransitionMode.off) {
      await _cancelUpcomingPrepOnly(reason: 'Transition mode set to Off');
      if (_fadeOutActive) {
        await _stopFadingOutDeck();
      }
      await _player.setSpeed(_basePlaybackSpeed);
      return;
    }
    if (_preparedStandby != null &&
        _preparedStandby!.sourceGeneration == _loadGeneration &&
        !_fadeOutActive &&
        !_crossfadeActive) {
      // Re-plan standby deck if user switched modes mid-track before fade.
      await _replanPreparedStandby();
    } else if (!_fadeOutActive && !_crossfadeActive) {
      await _reconcileUpcomingAfterQueueMutation(prevNextId: null);
    }
  }

  /// Applies Android hardware Equalizer + Loudness Enhancer + Speed to decks.
  Future<void> applyAudioEffects(AudioEffectsState effects) async {
    _effectsState = effects;
    final nextSpeed = effects.playbackSpeed.clamp(0.5, 2.0);
    if ((nextSpeed - _basePlaybackSpeed).abs() > 0.001) {
      _speedGlideTimer?.cancel();
      _speedGlideTimer = null;
    }
    _basePlaybackSpeed = nextSpeed;
    await _applyEffectsToDeck(_player, applySpeed: true);
    final standby = _standbyPlayer;
    if (standby != null && !_fadeOutActive && !_crossfadeActive) {
      await _applyEffectsToDeck(standby, applySpeed: false);
      if ((_basePlaybackSpeed - 1.0).abs() > 0.005) {
        await standby.setSpeed(_basePlaybackSpeed);
      }
    }
    _publishPlaybackState();
  }

  Future<List<double>> getEqualizerCenterFreqsHz() async {
    final deck = _player;
    if (deck is MeloAudioEffectsPlayer) {
      return (deck as MeloAudioEffectsPlayer).getEqualizerCenterFreqsHz();
    }
    return const [];
  }

  Future<void> _applyEffectsToDeck(
    MeloAudioPlayer deck, {
    required bool applySpeed,
  }) async {
    if (deck is MeloAudioEffectsPlayer) {
      final fx = deck as MeloAudioEffectsPlayer;
      await fx.configureEqualizer(
        enabled: _effectsState.eqEnabled,
        bandGainsDb: _effectsState.bandGainsDb,
      );
      await fx.configureLoudnessEnhancer(
        enabled: _effectsState.loudnessEnabled,
        targetGainDb: _effectsState.loudnessTargetGainDb,
      );
    }
    if (applySpeed) {
      await deck.setSpeed(_basePlaybackSpeed);
    }
  }

  @visibleForTesting
  bool get isPendingLazyRestore => _pendingLazyRestore;

  @visibleForTesting
  Duration get pendingRestorePosition => _pendingRestorePosition;

  @visibleForTesting
  Duration get effectiveInitialLoadStallThreshold => _initialStallThreshold;

  @visibleForTesting
  Duration get effectiveMidTrackStallThreshold => _midStallThreshold;

  @visibleForTesting
  Duration get effectivePauseCleanupDuration => _pauseCleanupDuration;

  /// Must be called once after handler construction to wire audio focus hooks
  /// and hydrate the last local playback session without any network calls.
  Future<void> initialize() async {
    unawaited(_cacheManager.sweepSolsticeScratchpad());
    await _audioSessionSetup.initialize();
    await _hydrateSavedPlaybackSession();
    _publishPlaybackState();
  }

  Future<void> _hydrateSavedPlaybackSession() async {
    if (_jamModeActive || _queueTracks.isNotEmpty) return;
    PlaybackSessionSnapshot? snapshot;
    try {
      snapshot = await _playbackSessionStore.load();
    } catch (_) {
      snapshot = null;
    }
    if (snapshot == null || !snapshot.isValid) return;
    if (_jamModeActive || _queueTracks.isNotEmpty) return;

    _queueTracks = snapshot.queue;
    _autoplayFlags = snapshot.autoplayFlags.length == snapshot.queue.length
        ? snapshot.autoplayFlags
        : List<bool>.unmodifiable(
            List<bool>.filled(snapshot.queue.length, false),
          );
    _currentIndex = snapshot.currentIndex;
    _pendingLazyRestore = true;
    _pendingRestorePosition = Duration(milliseconds: snapshot.positionMs);
    _shuffleSubject.add(snapshot.shuffleEnabled);
    _repeatModeSubject.add(switch (snapshot.repeatModeName) {
      'all' => MeloRepeatMode.all,
      'one' => MeloRepeatMode.one,
      _ => MeloRepeatMode.off,
    });
    _currentPlaySource =
        snapshot.queueSourceLabel.trim().isEmpty
            ? 'library'
            : snapshot.queueSourceLabel.trim();
    final track = snapshot.queue[snapshot.currentIndex];
    _currentTrackSubject.add(track);
    _autoplayFlagsSubject.add(_autoplayFlags);
    _queueTracksSubject.add(_queueTracks);
    _currentIndexSubject.add(_currentIndex);
    _activeEngagedTrack = track;
    _activeEngagedDurationMs = track.durationMs;
    _maxObservedPosMs = snapshot.positionMs;
    _lastStablePositionMs = snapshot.positionMs;
    await _syncMediaQueue(_queueTracks);
    mediaItem.add(await _toMediaItem(track));
    _publishPlaybackState(
      processingStateOverride: AudioProcessingState.ready,
    );
  }

  String _repeatModeStorageName(MeloRepeatMode mode) => switch (mode) {
    MeloRepeatMode.off => 'off',
    MeloRepeatMode.all => 'all',
    MeloRepeatMode.one => 'one',
  };

  void _schedulePersistPlaybackSession() {
    if (_jamModeActive) return;
    _sessionSaveDebounce?.cancel();
    _sessionSaveDebounce = Timer(_persistDebounce, () {
      _sessionSaveDebounce = null;
      unawaited(persistPlaybackSessionNow());
    });
  }

  /// Persists the current personal queue, track, and timestamp to local storage.
  /// Never overwrites the saved snapshot while in a Jam / Wavelength room.
  Future<void> persistPlaybackSessionNow() async {
    _sessionSaveDebounce?.cancel();
    _sessionSaveDebounce = null;
    if (_jamModeActive) return;
    if (_queueTracks.isEmpty ||
        _currentIndex < 0 ||
        _currentIndex >= _queueTracks.length) {
      try {
        await _playbackSessionStore.clear();
      } catch (_) {}
      return;
    }
    final track = _queueTracks[_currentIndex];
    final liveDurationMs =
        _player.duration?.inMilliseconds ?? track.durationMs;
    final positionMs = _pendingLazyRestore
        ? _pendingRestorePosition.inMilliseconds
        : _player.position.inMilliseconds;
    final snapshot = PlaybackSessionSnapshot.build(
      queue: _queueTracks,
      autoplayFlags: _autoplayFlags,
      currentIndex: _currentIndex,
      positionMs: positionMs,
      trackDurationMs: liveDurationMs,
      shuffleEnabled: _shuffleSubject.value,
      repeatModeName: _repeatModeStorageName(_repeatModeSubject.value),
      queueSourceLabel: _currentPlaySource,
      savedAtMs: _nowProvider().millisecondsSinceEpoch,
    );
    try {
      await _playbackSessionStore.save(snapshot);
    } catch (_) {}
  }

  void _attachDeckListeners(MeloAudioPlayer deck) {
    _subs.add(
      deck.playbackEventStream.listen((_) {
        try {
          if (!identical(deck, _player)) return;
          _publishPlaybackState();
        } catch (_) {}
      }),
    );

    _subs.add(
      deck.playingStream.listen((isPlaying) {
        try {
          if (!identical(deck, _player)) return;
          if (!isPlaying && !_intendedPlaying) {
            _clearMidSongStallTimer();
          }
          _publishPlaybackState();
          unawaited(
            _audioTelemetry.updatePlaybackState(
              isPlaying: isPlaying,
              positionMs: deck.position.inMilliseconds,
            ),
          );
        } catch (_) {}
      }),
    );

    _subs.add(
      deck.processingStateStream.listen((state) {
        try {
          if (!identical(deck, _player)) return;
          _publishPlaybackState();
          if ((state == ProcessingState.buffering ||
                  state == ProcessingState.loading) &&
              _intendedPlaying &&
              !_isOfflineMode() &&
              !_isCurrentPlaybackLocal()) {
            _bufferingSince ??= _nowProvider();
            _lastPlaybackPosition = deck.position;
            final isInitialLoad =
                state == ProcessingState.loading ||
                deck.position < const Duration(milliseconds: 250);
            _scheduleMidSongStallWatchdog(deck, isInitialLoad: isInitialLoad);
          } else if (state == ProcessingState.ready ||
              state == ProcessingState.completed ||
              state == ProcessingState.idle) {
            _bufferingSince = null;
            _clearMidSongStallTimer();
          }
          if (state == ProcessingState.completed) {
            unawaited(_handleTrackCompleted());
          }
        } catch (_) {}
      }),
    );

    _subs.add(
      deck.positionStream.listen((position) {
        try {
          if (!identical(deck, _player)) return;
          if (!_positionController.isClosed) {
            _positionController.add(position);
          }
          _handlePositionTick(position);
          if ((position.inMilliseconds - _lastPublishedPlaybackPosMs).abs() >=
              1000) {
            _publishPlaybackState();
          }
        } catch (_) {}
      }),
    );

    _subs.add(
      deck.durationStream.listen((duration) {
        try {
          if (!identical(deck, _player)) return;
          if (!_durationController.isClosed) {
            _durationController.add(duration);
          }
          if (duration != null && duration > Duration.zero) {
            final track = currentTrack;
            if (track != null) {
              _updateCurrentTrackDuration(track, duration);
              final currentItem = mediaItem.valueOrNull;
              if (currentItem != null &&
                  currentItem.id == track.id &&
                  (currentItem.duration == null ||
                      currentItem.duration! <= Duration.zero ||
                      (currentItem.duration! - duration).abs() >
                          const Duration(milliseconds: 500))) {
                mediaItem.add(currentItem.copyWith(duration: duration));
              }
            }
            _publishPlaybackState();
            // Deferred Solstice warm-up when online duration finishes resolving late (`duration == 0` -> valid).
            if (_transitionPrefsSubject.value.mode == TransitionMode.solstice &&
                !_jamModeActive &&
                !_fadeOutActive &&
                !_crossfadeActive) {
              if (duration.inMilliseconds <
                  SolsticePlanner.minTrackDurationMs) {
                _solsticePreanalyzedForGen = true;
                _cancelSolsticeAnalyzingWatchdog();
                _solsticeEngine.setSmoothFade(
                  reason: 'SHORT_TRACK',
                  diagnosticGen: _prepGeneration,
                  remainingSec: (math.max(
                            0,
                            duration.inMilliseconds -
                                _player.position.inMilliseconds,
                          ) /
                          1000)
                      .round(),
                );
              } else if (_effectiveNextTrack() != null) {
                final pos = _player.position;
                final remMs = math.max(
                  0,
                  duration.inMilliseconds - pos.inMilliseconds,
                );
                // Re-arm watchdog from waitDuration to real remaining-time deadline if waiting on duration.
                final trace = _solsticeEngine.activeTrace;
                if (_solsticeEngine.currentStatus.state ==
                        SolsticeStatusState.analyzing &&
                    trace != null &&
                    trace.gen == _prepGeneration &&
                    trace.stage == SolsticeDiagnosticStage.waitDuration) {
                  _armSolsticeAnalyzingWatchdog(
                    _loadGeneration,
                    _prepGeneration,
                    totalMs: duration.inMilliseconds,
                    remainingMs: remMs,
                    stage: (pos < _solsticeWarmupLead && remMs > 45000)
                        ? SolsticeDiagnosticStage.waitLead
                        : SolsticeDiagnosticStage.init,
                  );
                }
                _maybeStartEarlySolsticeWarmup();
              }
            }
          }
        } catch (_) {}
      }),
    );

    _subs.add(
      deck.errorStream.listen((error) {
        try {
          if (!identical(deck, _player)) return;
          unawaited(_handlePlaybackFailure(error));
        } catch (_) {}
      }),
    );
  }

  /// Replaces the playback queue and starts playing `initialIndex`.
  Future<void> playQueue(List<Track> tracks, {int initialIndex = 0}) {
    return _playQueueInternal(
      tracks,
      initialIndex: initialIndex,
      keepRadioSession: false,
    );
  }

  /// Replaces the queue while recording an explicit queue origin telemetry label.
  Future<void> playQueueFromSource(
    List<Track> tracks, {
    int initialIndex = 0,
    String playSource = 'library',
  }) {
    _currentPlaySource = playSource.trim().isEmpty
        ? 'library'
        : playSource.trim();
    return playQueue(tracks, initialIndex: initialIndex);
  }

  Future<void> _playQueueInternal(
    List<Track> tracks, {
    int initialIndex = 0,
    bool keepRadioSession = false,
  }) async {
    // Explicit user selection: clear per-provider cooldowns and circuit-breaker
    // state while honoring an active upstream addon outage cooldown.
    _streamResolver.clearAllCooldowns(preserveAddonCooldown: true);
    _consecutivePlaybackFailures = 0;
    if (_jamModeActive) {
      if (_jamCallbacks.onLocalTrackSelect != null &&
          tracks.isNotEmpty &&
          initialIndex >= 0 &&
          initialIndex < tracks.length) {
        await _jamCallbacks.onLocalTrackSelect!(tracks[initialIndex]);
        return;
      }
      _jamCallbacks.onLocalControlBlocked?.call('playQueue');
      return;
    }
    if (tracks.isEmpty) return;
    final clamped = initialIndex.clamp(0, tracks.length - 1);
    if (!keepRadioSession) {
      _radioRequestId++;
      _radioPopulateCancelToken?.cancel('Queue replaced');
      _initializingRadio = false;
      _radioLoadingSubject.add(false);
      _radioSessionSubject.add(null);
    }
    _preShuffleUpcomingTracks = null;
    _userQueueCount = 0;
    _shuffleSubject.add(false);
    _pendingLazyRestore = false;
    _pendingRestorePosition = Duration.zero;
    _queueTracks = List<Track>.unmodifiable(tracks);
    _autoplayFlags = List<bool>.unmodifiable(
      List<bool>.filled(tracks.length, false),
    );
    _autoplayFlagsSubject.add(_autoplayFlags);
    _queueTracksSubject.add(_queueTracks);
    _currentIndex = 0;
    _currentIndexSubject.add(0);
    await _syncMediaQueue(_queueTracks);
    await _loadAndPlayAtIndex(clamped, autoPlay: true);
    _schedulePersistPlaybackSession();
  }

  /// Convenience shortcut to play a single track immediately (silently
  /// populating matching Song Radio behind it when Autoplay Radio is enabled).
  Future<void> playTrack(
    Track track, {
    bool enableAutoplayRadio = true,
  }) async {
    final shouldAutoRadio =
        enableAutoplayRadio &&
        isAutoplayEnabled &&
        _radioService != null &&
        !_jamModeActive &&
        !_isOfflineMode();
    _initializingRadio = shouldAutoRadio;
    try {
      await playQueue([track], initialIndex: 0);
      if (shouldAutoRadio && _radioService != null && !_jamModeActive) {
        final requestId = ++_radioRequestId;
        _radioPopulateCancelToken?.cancel('Superseded by new playTrack');
        _radioPopulateCancelToken = CancelToken();
        unawaited(
          _populateSongRadioForSeed(
            track,
            expectedRequestId: requestId,
            cancelToken: _radioPopulateCancelToken,
          ),
        );
      } else {
        _initializingRadio = false;
      }
    } catch (_) {
      _initializingRadio = false;
      rethrow;
    }
  }

  void _setRadioLoading(bool loading) {
    if (_radioLoadingSubject.value == loading) return;
    _radioLoadingSubject.add(loading);
  }

  /// Starts an immediate YT Music–style clean Song Radio mix seeded from [seedTrack],
  /// strictly replacing the active queue with `[seedTrack, ...radioTracks]`.
  Future<void> startRadio(Track seedTrack) async {
    if (_jamModeActive) {
      _jamCallbacks.onLocalControlBlocked?.call('startRadio');
      return;
    }
    if (_isOfflineMode()) {
      await playQueue([seedTrack], initialIndex: 0);
      if (!_noticeController.isClosed) {
        _noticeController.add('Offline · Showing Downloads');
      }
      return;
    }
    final requestId = ++_radioRequestId;
    _radioPopulateCancelToken?.cancel('Superseded by startRadio');
    final radioCancel = CancelToken();
    _radioPopulateCancelToken = radioCancel;
    _initializingRadio = true;
    _setRadioLoading(true);

    try {
      // Yield immediately to the event loop so tap/dismiss UI animations never block.
      await Future<void>.delayed(Duration.zero);
      if (requestId != _radioRequestId || _jamModeActive) return;

      await _cancelStandbyAndCrossfade();
      if (requestId != _radioRequestId || _jamModeActive) return;

      _pendingLazyRestore = false;
      _pendingRestorePosition = Duration.zero;
      _radioSessionSubject.add(RadioSessionState(seedTrack: seedTrack));
      _currentPlaySource = 'radio';
      _preShuffleUpcomingTracks = null;
      _userQueueCount = 0;
      _shuffleSubject.add(false);
      _queueTracks = List<Track>.unmodifiable([seedTrack]);
      _autoplayFlags = List<bool>.unmodifiable(const [false]);
      _autoplayFlagsSubject.add(_autoplayFlags);
      _queueTracksSubject.add(_queueTracks);
      _currentIndex = 0;
      _currentIndexSubject.add(0);

      // Run seed audio playback AND Radio fetching concurrently so
      // Round 1 / fallback tracks appear immediately without stalling.
      await Future.wait<void>([
        _syncMediaQueue(
          _queueTracks,
        ).then((_) => _loadAndPlayAtIndex(0, autoPlay: true)),
        _populateSongRadioForSeed(
          seedTrack,
          expectedRequestId: requestId,
          explicitStartRadio: true,
          cancelToken: radioCancel,
        ),
      ]);
    } finally {
      _initializingRadio = false;
      if (requestId == _radioRequestId) {
        _setRadioLoading(false);
      }
    }
  }

  void _applyRadioTracksPreservingHead(
    Track seedTrack,
    List<Track> candidateTracks, {
    required bool replaceUpcomingAutoplay,
  }) {
    final safeIdx =
        _currentIndex >= 0 && _currentIndex < _queueTracks.length
            ? _currentIndex
            : 0;
    final headCount =
        _queueTracks.isEmpty ? 0 : math.min(safeIdx + 1, _queueTracks.length);
    final headTracks = _queueTracks.sublist(0, headCount);
    final headFlags = _autoplayFlags.sublist(
      0,
      math.min(headCount, _autoplayFlags.length),
    );

    final preservedExplicitUpcoming = <Track>[];
    final existingAutoplayUpcoming = <Track>[];
    if (!replaceUpcomingAutoplay) {
      for (var i = headCount; i < _queueTracks.length; i++) {
        final isAuto = i < _autoplayFlags.length && _autoplayFlags[i];
        if (isAuto) {
          existingAutoplayUpcoming.add(_queueTracks[i]);
        } else {
          preservedExplicitUpcoming.add(_queueTracks[i]);
        }
      }
    } else {
      for (var i = headCount; i < _queueTracks.length; i++) {
        final isAuto = i < _autoplayFlags.length && _autoplayFlags[i];
        if (!isAuto) {
          preservedExplicitUpcoming.add(_queueTracks[i]);
        }
      }
    }

    final seenIds = <String>{
      seedTrack.id,
      for (final t in headTracks) t.id,
      for (final t in preservedExplicitUpcoming) t.id,
      for (final t in existingAutoplayUpcoming) t.id,
    };
    final seedKey = normalizedTrackKey(seedTrack);
    final seenKeys = <String>{
      if (seedKey.isNotEmpty) seedKey,
      for (final t in headTracks)
        if (normalizedTrackKey(t).isNotEmpty) normalizedTrackKey(t),
      for (final t in preservedExplicitUpcoming)
        if (normalizedTrackKey(t).isNotEmpty) normalizedTrackKey(t),
      for (final t in existingAutoplayUpcoming)
        if (normalizedTrackKey(t).isNotEmpty) normalizedTrackKey(t),
    };

    final cleanNew = <Track>[];
    for (final t in candidateTracks) {
      final k = normalizedTrackKey(t);
      if (seenIds.add(t.id) && (k.isEmpty || seenKeys.add(k))) {
        cleanNew.add(t);
      }
    }

    final nextQueue = <Track>[
      ...headTracks,
      ...preservedExplicitUpcoming,
      ...existingAutoplayUpcoming,
      ...cleanNew,
    ];
    final nextFlags = <bool>[
      ...headFlags,
      ...List<bool>.filled(preservedExplicitUpcoming.length, false),
      ...List<bool>.filled(existingAutoplayUpcoming.length + cleanNew.length, true),
    ];

    _queueTracks = List<Track>.unmodifiable(nextQueue);
    _autoplayFlags = List<bool>.unmodifiable(nextFlags);
    _autoplayFlagsSubject.add(_autoplayFlags);
    _queueTracksSubject.add(_queueTracks);
    if (_queueTracks.isNotEmpty) {
      if (_currentIndex < 0) {
        _currentIndex = 0;
        _currentIndexSubject.add(0);
      } else if (_currentIndex >= _queueTracks.length) {
        _currentIndex = _queueTracks.length - 1;
        _currentIndexSubject.add(_currentIndex);
      }
    }
  }

  /// Convenience shortcut to play a single track while recording origin telemetry.
  Future<void> playTrackFromSource(
    Track track, {
    bool enableAutoplayRadio = true,
    String playSource = 'library',
  }) {
    _currentPlaySource = playSource.trim().isEmpty
        ? 'library'
        : playSource.trim();
    return playTrack(track, enableAutoplayRadio: enableAutoplayRadio);
  }

  Future<void> _populateSongRadioForSeed(
    Track seedTrack, {
    required int expectedRequestId,
    bool explicitStartRadio = false,
    CancelToken? cancelToken,
  }) async {
    final service = _radioService;
    if (service == null || _jamModeActive) {
      if (expectedRequestId == _radioRequestId) {
        _initializingRadio = false;
        _setRadioLoading(false);
      }
      return;
    }
    if (!explicitStartRadio && !isAutoplayEnabled) {
      if (expectedRequestId == _radioRequestId) {
        _initializingRadio = false;
        _setRadioLoading(false);
      }
      return;
    }
    _fetchingAutoplay = true;
    var emittedAnyPreliminary = false;
    try {
      final res = await service
          .startRadioMix(
            seedTrack,
            cancelToken: cancelToken,
            onPreliminaryResults: (preliminaryTracks, partialSession) {
              if (expectedRequestId != _radioRequestId ||
                  _jamModeActive ||
                  (cancelToken?.isCancelled ?? false)) {
                return;
              }
              _radioSessionSubject.add(partialSession);
              _applyRadioTracksPreservingHead(
                seedTrack,
                preliminaryTracks,
                replaceUpcomingAutoplay: explicitStartRadio,
              );
              if (preliminaryTracks.isNotEmpty &&
                  expectedRequestId == _radioRequestId) {
                emittedAnyPreliminary = true;
                _setRadioLoading(false);
              }
              unawaited(_syncMediaQueue(_queueTracks));
              _updateProtectedCacheTracks();
              _warmUpcomingNextTrack();
            },
          )
          .timeout(_radioOperationTimeout);
      if (expectedRequestId != _radioRequestId ||
          _jamModeActive ||
          (cancelToken?.isCancelled ?? false)) {
        return;
      }
      _radioSessionSubject.add(res.session);
      if (explicitStartRadio) {
        _applyRadioTracksPreservingHead(
          seedTrack,
          res.tracks,
          replaceUpcomingAutoplay: true,
        );
        await _syncMediaQueue(_queueTracks);
        _updateProtectedCacheTracks();
        _warmUpcomingNextTrack();
      } else if (res.tracks.isNotEmpty) {
        await appendAutoplayTracks(res.tracks);
        _warmUpcomingNextTrack();
      }
    } catch (_) {
      if (emittedAnyPreliminary &&
          expectedRequestId == _radioRequestId &&
          !_jamModeActive) {
        try {
          await _syncMediaQueue(_queueTracks);
        } catch (_) {}
      }
    } finally {
      _fetchingAutoplay = false;
      _initializingRadio = false;
      if (expectedRequestId == _radioRequestId) {
        _setRadioLoading(false);
      }
    }
  }

  /// Steers the active Radio upcoming queue using natural-language [prompt]
  /// (keeping the currently playing track uninterrupted).
  /// Never waits on [_initializingRadio]; uses [_radioRequestId] to immediately
  /// supersede any prior in-flight Radio fetch.
  Future<bool> steerActiveRadio(String prompt) async {
    final service = _radioService;
    final active = currentTrack;
    if (service == null || active == null || _jamModeActive) return false;

    final directive = VibeSteerer.parse(prompt);
    if (directive.isEmpty) return false;

    final gen = _loadGeneration;
    final requestId = ++_radioRequestId;
    _initializingRadio = false;
    _radioPopulateCancelToken?.cancel('Superseded by vibe steer');
    final steerCancel = CancelToken();
    _radioPopulateCancelToken = steerCancel;
    _fetchingAutoplay = true;
    _setRadioLoading(true);
    try {
      final existingSession = _radioSessionSubject.value;
      final seed = existingSession?.seedTrack ?? active;
      final curKeys = _queueTracks
          .take((_currentIndex + 1).clamp(0, _queueTracks.length))
          .map(normalizedTrackKey)
          .where((k) => k.isNotEmpty)
          .toSet();
      final res = await service
          .steerRadioMix(
            seed,
            directive: directive,
            extraExcludedKeys: curKeys,
            limit: 26,
            cancelToken: steerCancel,
            onPreliminaryResults: (preliminaryTracks, partialSession) {
              if (gen != _loadGeneration ||
                  requestId != _radioRequestId ||
                  _jamModeActive) {
                return;
              }
              _radioSessionSubject.add(partialSession);
              _applyRadioTracksPreservingHead(
                seed,
                preliminaryTracks,
                replaceUpcomingAutoplay: true,
              );
              if (preliminaryTracks.isNotEmpty) {
                _setRadioLoading(false);
              }
              unawaited(_syncMediaQueue(_queueTracks));
              _updateProtectedCacheTracks();
              _warmUpcomingNextTrack();
            },
          )
          .timeout(_radioOperationTimeout);
      if (gen != _loadGeneration ||
          requestId != _radioRequestId ||
          _jamModeActive) {
        return false;
      }
      _radioSessionSubject.add(res.session);

      await _cancelStandbyAndCrossfade();
      _prefetchedNextForGen = false;
      _applyRadioTracksPreservingHead(
        seed,
        res.tracks,
        replaceUpcomingAutoplay: true,
      );
      await _syncMediaQueue(_queueTracks);
      _updateProtectedCacheTracks();
      _warmUpcomingNextTrack();
      return res.tracks.isNotEmpty;
    } catch (_) {
      return false;
    } finally {
      _initializingRadio = false;
      _fetchingAutoplay = false;
      if (requestId == _radioRequestId) {
        _setRadioLoading(false);
      }
    }
  }

  /// Clears active Vibe Steering and restores normal seed-coherent Radio tracks.
  Future<void> clearVibeSteering() async {
    final service = _radioService;
    final active = currentTrack;
    if (service == null || active == null || _jamModeActive) return;

    final gen = _loadGeneration;
    final requestId = ++_radioRequestId;
    _initializingRadio = false;
    _radioPopulateCancelToken?.cancel('Superseded by clearVibeSteering');
    final clearCancel = CancelToken();
    _radioPopulateCancelToken = clearCancel;
    _fetchingAutoplay = true;
    _setRadioLoading(true);
    try {
      final seed = _radioSessionSubject.value?.seedTrack ?? active;
      final curKeys = _queueTracks
          .take((_currentIndex + 1).clamp(0, _queueTracks.length))
          .map(normalizedTrackKey)
          .where((k) => k.isNotEmpty)
          .toSet();
      final res = await service
          .startRadioMix(
            seed,
            extraExcludedKeys: curKeys,
            limit: 26,
            cancelToken: clearCancel,
            onPreliminaryResults: (preliminaryTracks, partialSession) {
              if (gen != _loadGeneration ||
                  requestId != _radioRequestId ||
                  _jamModeActive) {
                return;
              }
              _radioSessionSubject.add(
                partialSession.copyWith(clearVibeDirective: true),
              );
              _applyRadioTracksPreservingHead(
                seed,
                preliminaryTracks,
                replaceUpcomingAutoplay: true,
              );
              if (preliminaryTracks.isNotEmpty) {
                _setRadioLoading(false);
              }
              unawaited(_syncMediaQueue(_queueTracks));
              _updateProtectedCacheTracks();
              _warmUpcomingNextTrack();
            },
          )
          .timeout(_radioOperationTimeout);
      if (gen != _loadGeneration ||
          requestId != _radioRequestId ||
          _jamModeActive) {
        return;
      }
      _radioSessionSubject.add(res.session.copyWith(clearVibeDirective: true));

      await _cancelStandbyAndCrossfade();
      _prefetchedNextForGen = false;
      _applyRadioTracksPreservingHead(
        seed,
        res.tracks,
        replaceUpcomingAutoplay: true,
      );
      await _syncMediaQueue(_queueTracks);
      _updateProtectedCacheTracks();
      _warmUpcomingNextTrack();
    } catch (_) {
    } finally {
      _initializingRadio = false;
      _fetchingAutoplay = false;
      if (requestId == _radioRequestId) {
        _setRadioLoading(false);
      }
    }
  }

  void _markExpectedSeek([int? targetPosMs]) {
    if (targetPosMs != null) {
      _lastStablePositionMs = math.max(0, targetPosMs);
    }
    _explicitSeekGraceUntilEpochMs =
        _nowProvider().millisecondsSinceEpoch + 2500;
  }

  Future<void> _handleAudioFocusPause() async {
    _interruptionPausePosMs = _lastStablePositionMs > 0
        ? _lastStablePositionMs
        : _player.position.inMilliseconds;
    // Pause BOTH decks immediately and disarm any pending transition timers so
    // a standby deck can never fire during a cellular/VoIP call or focus loss.
    _fadeOutTimer?.cancel();
    _fadeOutTimer = null;
    _crossfadeTimer?.cancel();
    _crossfadeTimer = null;
    _speedGlideTimer?.cancel();
    _speedGlideTimer = null;
    await _pauseInternal(userInitiated: false);
    unawaited(_pauseSolsticePcmTrackSafe());
    unawaited(_stopSolsticePcmTrackSafe());
    if (_secondaryDeck != null) {
      try {
        await _secondaryDeck.pause();
      } catch (_) {}
    }
    try {
      await _primaryDeck.pause();
    } catch (_) {}
  }

  Future<void> _handleAudioFocusResume() async {
    if (_audioSessionSetup.isCallOrCommunicationActive) {
      return;
    }
    final anchorMs = _interruptionPausePosMs;
    _interruptionPausePosMs = null;
    if (anchorMs != null &&
        (_player.position.inMilliseconds - anchorMs).abs() > 600) {
      _markExpectedSeek(anchorMs);
      await _player.seek(Duration(milliseconds: anchorMs));
    }
    await play();
  }

  /// Appends a track to the active manual queue (always ahead of trailing Autoplay).
  Future<void> enqueueTrack(Track track) async {
    if (_jamModeActive) {
      if (_jamCallbacks.onLocalEnqueue != null) {
        await _jamCallbacks.onLocalEnqueue!(track);
        return;
      }
      _jamCallbacks.onLocalControlBlocked?.call('enqueueTrack');
      return;
    }
    if (_queueTracks.isEmpty || _currentIndex < 0) {
      await playTrack(track);
      return;
    }
    final prevNextId = _effectiveNextTrack()?.id;
    // Find end of manually queued tracks (right before trailing Autoplay tracks).
    var insertAt = _currentIndex + 1;
    while (insertAt < _queueTracks.length && !_autoplayFlags[insertAt]) {
      insertAt++;
    }
    final updatedTracks = List<Track>.from(_queueTracks)
      ..insert(insertAt, track);
    final updatedFlags = List<bool>.from(_autoplayFlags)
      ..insert(insertAt, false);
    _queueTracks = List<Track>.unmodifiable(updatedTracks);
    _autoplayFlags = List<bool>.unmodifiable(updatedFlags);
    if (insertAt <= _currentIndex + 1 + _userQueueCount) {
      _userQueueCount++;
    }
    _preShuffleUpcomingTracks = null;
    _autoplayFlagsSubject.add(_autoplayFlags);
    _queueTracksSubject.add(_queueTracks);
    if (_currentIndex < 0) {
      _currentIndex = 0;
      _currentIndexSubject.add(0);
    }
    await _syncMediaQueue(_queueTracks);
    _updateProtectedCacheTracks();
    _schedulePersistPlaybackSession();
    await _reconcileUpcomingAfterQueueMutation(prevNextId: prevNextId);
  }

  /// Inserts [track] immediately after the currently playing item in the queue.
  Future<void> playNext(Track track) async {
    if (_jamModeActive) {
      if (_jamCallbacks.onLocalPlayNext != null) {
        await _jamCallbacks.onLocalPlayNext!(track);
        return;
      }
      _jamCallbacks.onLocalControlBlocked?.call('playNext');
      return;
    }
    if (_queueTracks.isEmpty || _currentIndex < 0) {
      await playTrack(track);
      return;
    }

    final prevNextId = _effectiveNextTrack()?.id;
    // Cancel any stale Deck B / Solstice preparation for the old next track
    // without disrupting an active Track A -> Track B fade-out.
    await _cancelUpcomingPrepOnly(reason: 'Play Next overridden');

    final updated = List<Track>.from(_queueTracks);
    final updatedFlags = List<bool>.from(_autoplayFlags);
    final targetNormKey = normalizedTrackKey(track);
    for (var i = updated.length - 1; i > _currentIndex; i--) {
      final candidate = updated[i];
      if (candidate.id == track.id ||
          (targetNormKey.isNotEmpty &&
              normalizedTrackKey(candidate) == targetNormKey)) {
        if (i <= _currentIndex + _userQueueCount) {
          _userQueueCount = math.max(0, _userQueueCount - 1);
        }
        updated.removeAt(i);
        updatedFlags.removeAt(i);
      }
    }

    final insertAt = (_currentIndex + 1).clamp(0, updated.length);
    updated.insert(insertAt, track);
    updatedFlags.insert(insertAt, false);
    _userQueueCount++;
    _queueTracks = List<Track>.unmodifiable(updated);
    _autoplayFlags = List<bool>.unmodifiable(updatedFlags);
    _preShuffleUpcomingTracks = null;
    _autoplayFlagsSubject.add(_autoplayFlags);
    _queueTracksSubject.add(_queueTracks);
    if (_currentIndex < 0) {
      _currentIndex = 0;
      _currentIndexSubject.add(0);
    }
    await _syncMediaQueue(_queueTracks);
    _updateProtectedCacheTracks();

    // Start resolving and priming the newly inserted next track respecting time budget.
    await _reconcileUpcomingAfterQueueMutation(prevNextId: prevNextId);

    // If the active song finished right around the tap, launch immediately.
    if (_completionHandledForGen ||
        _player.processingState == ProcessingState.completed) {
      await _loadAndPlayAtIndex(insertAt, autoPlay: true);
    }
    _schedulePersistPlaybackSession();
  }

  /// Reorders an upcoming item (indices are relative to `_currentIndex + 1`).
  Future<void> reorderUpcomingQueue(
    int oldUpcomingIndex,
    int newUpcomingIndex, {
    bool adjustNewIndex = true,
  }) async {
    if (_jamModeActive) {
      _jamCallbacks.onLocalControlBlocked?.call('reorderUpcomingQueue');
      return;
    }
    final base = _currentIndex + 1;
    if (base >= _queueTracks.length) return;
    final upcomingCount = _queueTracks.length - base;
    if (oldUpcomingIndex < 0 || oldUpcomingIndex >= upcomingCount) return;

    var target = newUpcomingIndex;
    if (adjustNewIndex && oldUpcomingIndex < target) target -= 1;
    target = target.clamp(0, upcomingCount - 1);
    if (target == oldUpcomingIndex) return;

    final prevNextId = _effectiveNextTrack()?.id;
    final updatedTracks = List<Track>.from(_queueTracks);
    final updatedFlags = List<bool>.from(_autoplayFlags);
    final movedTrack = updatedTracks.removeAt(base + oldUpcomingIndex);
    final movedFlag = updatedFlags.removeAt(base + oldUpcomingIndex);
    updatedTracks.insert(base + target, movedTrack);
    updatedFlags.insert(base + target, movedFlag);
    if (oldUpcomingIndex < _userQueueCount && target >= _userQueueCount) {
      _userQueueCount = math.max(0, _userQueueCount - 1);
    } else if (oldUpcomingIndex >= _userQueueCount && target < _userQueueCount) {
      _userQueueCount++;
    }

    _queueTracks = List<Track>.unmodifiable(updatedTracks);
    _autoplayFlags = List<bool>.unmodifiable(updatedFlags);
    _preShuffleUpcomingTracks = null;
    _autoplayFlagsSubject.add(_autoplayFlags);
    _queueTracksSubject.add(_queueTracks);
    if (_currentIndex < 0) {
      _currentIndex = 0;
      _currentIndexSubject.add(0);
    }
    await _syncMediaQueue(_queueTracks);
    _updateProtectedCacheTracks();
    _schedulePersistPlaybackSession();
    await _reconcileUpcomingAfterQueueMutation(prevNextId: prevNextId);
  }

  /// Removes an item from the queue by absolute queue index.
  Future<void> removeFromQueueAt(int queueIndex) async {
    if (_jamModeActive) {
      _jamCallbacks.onLocalControlBlocked?.call('removeFromQueueAt');
      return;
    }
    if (queueIndex < 0 || queueIndex >= _queueTracks.length) return;

    final prevNextId = _effectiveNextTrack()?.id;
    final updatedTracks = List<Track>.from(_queueTracks)..removeAt(queueIndex);
    final updatedFlags = List<bool>.from(_autoplayFlags)..removeAt(queueIndex);

    final removedActive = queueIndex == _currentIndex;
    if (removedActive) {
      _userQueueCount = math.max(0, _userQueueCount - 1);
    } else if (queueIndex > _currentIndex &&
        queueIndex <= _currentIndex + _userQueueCount) {
      _userQueueCount = math.max(0, _userQueueCount - 1);
    }
    if (queueIndex < _currentIndex) {
      _currentIndex = (_currentIndex - 1).clamp(-1, updatedTracks.length - 1);
    } else if (_currentIndex >= updatedTracks.length) {
      _currentIndex = updatedTracks.isEmpty ? -1 : updatedTracks.length - 1;
    }

    _queueTracks = List<Track>.unmodifiable(updatedTracks);
    _autoplayFlags = List<bool>.unmodifiable(updatedFlags);
    _preShuffleUpcomingTracks = null;
    _currentIndexSubject.add(_currentIndex);
    _autoplayFlagsSubject.add(_autoplayFlags);
    _queueTracksSubject.add(_queueTracks);
    if (_currentIndex < 0) {
      _currentIndex = 0;
      _currentIndexSubject.add(0);
    }
    await _syncMediaQueue(_queueTracks);
    _updateProtectedCacheTracks();

    if (removedActive) {
      if (_currentIndex >= 0 && _currentIndex < _queueTracks.length) {
        await _loadAndPlayAtIndex(_currentIndex, autoPlay: _intendedPlaying);
      } else {
        _currentTrackSubject.add(null);
        mediaItem.add(null);
        await stop();
      }
    } else {
      await _reconcileUpcomingAfterQueueMutation(prevNextId: prevNextId);
    }
    _schedulePersistPlaybackSession();
  }

  /// Removes all tracks queued after the currently playing item.
  Future<void> clearUpcomingQueue() async {
    if (_jamModeActive) {
      _jamCallbacks.onLocalControlBlocked?.call('clearUpcomingQueue');
      return;
    }
    if (_currentIndex < 0 || _currentIndex + 1 >= _queueTracks.length) return;
    final prevNextId = _effectiveNextTrack()?.id;
    _queueTracks = List<Track>.unmodifiable(
      _queueTracks.sublist(0, _currentIndex + 1),
    );
    _autoplayFlags = List<bool>.unmodifiable(
      _autoplayFlags.sublist(0, _currentIndex + 1),
    );
    _userQueueCount = 0;
    _preShuffleUpcomingTracks = null;
    _autoplayFlagsSubject.add(_autoplayFlags);
    _queueTracksSubject.add(_queueTracks);
    if (_currentIndex < 0) {
      _currentIndex = 0;
      _currentIndexSubject.add(0);
    }
    await _syncMediaQueue(_queueTracks);
    _updateProtectedCacheTracks();
    await _reconcileUpcomingAfterQueueMutation(prevNextId: prevNextId);
    _schedulePersistPlaybackSession();
  }

  /// Appends recommendation-powered tracks to the end under `Autoplay`.
  Future<void> appendAutoplayTracks(List<Track> tracks) async {
    if (_jamModeActive || tracks.isEmpty) return;
    final prevNextId = _effectiveNextTrack()?.id;
    final existingIds = _queueTracks.map((t) => t.id).toSet();
    final fresh = tracks
        .where((t) => existingIds.add(t.id))
        .toList(growable: false);
    if (fresh.isEmpty) return;

    _queueTracks = List<Track>.unmodifiable([..._queueTracks, ...fresh]);
    _autoplayFlags = List<bool>.unmodifiable([
      ..._autoplayFlags,
      ...List<bool>.filled(fresh.length, true),
    ]);
    _autoplayFlagsSubject.add(_autoplayFlags);
    _queueTracksSubject.add(_queueTracks);
    if (_currentIndex < 0) {
      _currentIndex = 0;
      _currentIndexSubject.add(0);
    }
    await _syncMediaQueue(_queueTracks);
    _updateProtectedCacheTracks();
    await _reconcileUpcomingAfterQueueMutation(prevNextId: prevNextId);
    _schedulePersistPlaybackSession();
  }

  void cycleRepeatMode() {
    final prevNextId = _effectiveNextTrack()?.id;
    final next = switch (_repeatModeSubject.value) {
      MeloRepeatMode.off => MeloRepeatMode.all,
      MeloRepeatMode.all => MeloRepeatMode.one,
      MeloRepeatMode.one => MeloRepeatMode.off,
    };
    _repeatModeSubject.add(next);
    _schedulePersistPlaybackSession();
    unawaited(_reconcileUpcomingAfterQueueMutation(prevNextId: prevNextId));
  }

  @override
  Future<void> setRepeatMode(AudioServiceRepeatMode repeatMode) async {
    final prevNextId = _effectiveNextTrack()?.id;
    final next = switch (repeatMode) {
      AudioServiceRepeatMode.one => MeloRepeatMode.one,
      AudioServiceRepeatMode.all || AudioServiceRepeatMode.group => MeloRepeatMode.all,
      AudioServiceRepeatMode.none => MeloRepeatMode.off,
    };
    if (next == _repeatModeSubject.value) return;
    _repeatModeSubject.add(next);
    _schedulePersistPlaybackSession();
    await _reconcileUpcomingAfterQueueMutation(prevNextId: prevNextId);
  }

  Future<void> toggleShuffle() async {
    if (_jamModeActive) {
      _jamCallbacks.onLocalControlBlocked?.call('toggleShuffle');
      return;
    }
    final prevNextId = _effectiveNextTrack()?.id;
    final nextShuffle = !_shuffleSubject.value;
    _shuffleSubject.add(nextShuffle);
    _schedulePersistPlaybackSession();

    final base = _currentIndex + 1;
    if (base < 0 || base >= _queueTracks.length) {
      await _reconcileUpcomingAfterQueueMutation(prevNextId: prevNextId);
      return;
    }

    if (nextShuffle) {
      final pinnedEnd = (base + math.max(0, _userQueueCount))
          .clamp(base, _queueTracks.length)
          .toInt();
      _preShuffleUpcomingTracks = _queueTracks.sublist(pinnedEnd);
      final shuffled = BoundedQueuePlanner.shuffleUpcomingPreservingUserQueue(
        tracks: _queueTracks,
        autoplayFlags: _autoplayFlags,
        currentIndex: _currentIndex,
        userQueueCount: _userQueueCount,
      );
      _queueTracks = shuffled.tracks;
      _autoplayFlags = shuffled.autoplayFlags;
    } else if (_preShuffleUpcomingTracks != null) {
      final pinnedEnd = (base + math.max(0, _userQueueCount))
          .clamp(base, _queueTracks.length)
          .toInt();
      final remainingById = {
        for (var i = pinnedEnd; i < _queueTracks.length; i++)
          _queueTracks[i].id: (
            track: _queueTracks[i],
            isAuto: _autoplayFlags[i],
          ),
      };
      final restoredTracks = <Track>[];
      final restoredFlags = <bool>[];
      for (final orig in _preShuffleUpcomingTracks!) {
        final kept = remainingById.remove(orig.id);
        if (kept != null) {
          restoredTracks.add(kept.track);
          restoredFlags.add(kept.isAuto);
        }
      }
      for (final extra in remainingById.values) {
        restoredTracks.add(extra.track);
        restoredFlags.add(extra.isAuto);
      }
      _preShuffleUpcomingTracks = null;
      _queueTracks = List<Track>.unmodifiable([
        ..._queueTracks.sublist(0, pinnedEnd),
        ...restoredTracks,
      ]);
      _autoplayFlags = List<bool>.unmodifiable([
        ..._autoplayFlags.sublist(0, pinnedEnd),
        ...restoredFlags,
      ]);
    }

    _autoplayFlagsSubject.add(_autoplayFlags);
    _queueTracksSubject.add(_queueTracks);
    if (_currentIndex < 0) {
      _currentIndex = 0;
      _currentIndexSubject.add(0);
    }
    await _syncMediaQueue(_queueTracks);
    _updateProtectedCacheTracks();
    await _reconcileUpcomingAfterQueueMutation(prevNextId: prevNextId);
  }

  @override
  Future<void> setShuffleMode(AudioServiceShuffleMode shuffleMode) async {
    final wantEnabled = shuffleMode != AudioServiceShuffleMode.none;
    if (wantEnabled != _shuffleSubject.value) {
      await toggleShuffle();
    }
  }

  Future<void> setAutoplayEnabled(bool enabled) async {
    final prevNextId = _effectiveNextTrack()?.id;
    _autoplayEnabledSubject.add(enabled);
    if (_onAutoplayChanged != null) {
      unawaited(_onAutoplayChanged!(enabled));
    }
    if (!enabled) {
      _radioSessionSubject.add(null);
    }
    if (!enabled && _queueTracks.isNotEmpty && _currentIndex >= 0) {
      final keptTracks = <Track>[];
      final keptFlags = <bool>[];
      for (var i = 0; i < _queueTracks.length; i++) {
        if (i <= _currentIndex || !_autoplayFlags[i]) {
          keptTracks.add(_queueTracks[i]);
          keptFlags.add(_autoplayFlags[i]);
        }
      }
      _queueTracks = List<Track>.unmodifiable(keptTracks);
      _autoplayFlags = List<bool>.unmodifiable(keptFlags);
      _autoplayFlagsSubject.add(_autoplayFlags);
      _queueTracksSubject.add(_queueTracks);
      await _syncMediaQueue(_queueTracks);
      _updateProtectedCacheTracks();
      await _reconcileUpcomingAfterQueueMutation(prevNextId: prevNextId);
    } else if (enabled && !hasNext && currentTrack != null) {
      await maybePopulateAutoplay();
    }
  }

  Future<void> maybePopulateAutoplay({Track? seedTrack}) async {
    if (_jamModeActive ||
        !isAutoplayEnabled ||
        _fetchingAutoplay ||
        _initializingRadio ||
        _isOfflineMode()) {
      return;
    }
    final radio = _radioSessionSubject.value;
    final service = _radioService;
    if (radio != null && service != null) {
      _fetchingAutoplay = true;
      try {
        final queueKeys = _queueTracks
            .map(normalizedTrackKey)
            .where((k) => k.isNotEmpty)
            .toSet();
        final res = await service.fetchNextBatch(
          radio,
          currentQueueKeys: queueKeys,
        );
        _radioSessionSubject.add(res.session);
        if (res.tracks.isNotEmpty) {
          await appendAutoplayTracks(res.tracks);
        }
        return; // Strictly seed-driven when Radio is active: never fall through to global favorites.
      } catch (_) {
        return;
      } finally {
        _fetchingAutoplay = false;
      }
    }

    final fetcher = _autoplayFetcher;
    final seed =
        seedTrack ?? (_queueTracks.isNotEmpty ? _queueTracks.last : currentTrack);
    if (fetcher == null || seed == null) return;
    _fetchingAutoplay = true;
    try {
      final excludeIds = _queueTracks.map((t) => t.id).toSet();
      final recommended = await fetcher(seed, excludeIds);
      if (recommended.isNotEmpty) {
        await appendAutoplayTracks(recommended);
      }
    } catch (_) {
    } finally {
      _fetchingAutoplay = false;
    }
  }

  Future<void> setVolume(double volume) async {
    _volume = volume.clamp(0.0, 1.0);
    await _player.setVolume((_volume * _sleepFadeMultiplier).clamp(0.0, 1.0));
  }

  /// Advances to the next track or stops playback if [trackId] is currently active.
  Future<void> skipOrStopTrack(String trackId) async {
    if (currentTrack?.id != trackId) return;
    if (hasNext) {
      await skipToNext();
    } else {
      await stop();
    }
  }

  /// Activates Jam Mode: preserves personal queue cleanly and isolates track completion.
  Future<void> enterJamMode({
    required JamModeCallbacks callbacks,
    List<Track> initialQueue = const [],
    bool keepCurrentTrack = false,
  }) async {
    if (!_jamModeActive) {
      _savedPersonalQueue = _queueTracks;
      _savedPersonalAutoplayFlags = _autoplayFlags;
      _savedPersonalIndex = _currentIndex;
    }
    _pendingLazyRestore = false;
    _pendingRestorePosition = Duration.zero;
    _sessionSaveDebounce?.cancel();
    _sessionSaveDebounce = null;
    _jamModeActive = true;
    _jamCallbacks = callbacks;

    final activeTrack = currentTrack;
    if (keepCurrentTrack && activeTrack != null) {
      final mergedQueue = <Track>[
        activeTrack,
        ...initialQueue.where((t) => t.id != activeTrack.id),
      ];
      _queueTracks = List<Track>.unmodifiable(mergedQueue);
      _autoplayFlags = List<bool>.unmodifiable(
        List<bool>.filled(mergedQueue.length, false),
      );
      _autoplayFlagsSubject.add(_autoplayFlags);
      _queueTracksSubject.add(_queueTracks);
      _currentIndex = 0;
      _currentIndexSubject.add(0);
      await _syncMediaQueue(_queueTracks);
      return;
    }

    _queueTracks = List<Track>.unmodifiable(initialQueue);
    _autoplayFlags = List<bool>.unmodifiable(
      List<bool>.filled(initialQueue.length, false),
    );
    _autoplayFlagsSubject.add(_autoplayFlags);
    _queueTracksSubject.add(_queueTracks);
    _currentIndex = initialQueue.isEmpty ? -1 : 0;
    _currentIndexSubject.add(_currentIndex);
    await _syncMediaQueue(_queueTracks);
    if (initialQueue.isNotEmpty) {
      await _loadAndPlayAtIndex(0, autoPlay: false);
    } else {
      await stop();
    }
  }

  /// Replaces upcoming Jam / Wavelength queue items without interrupting the
  /// currently playing audio deck.
  Future<void> replaceWavelengthQueue(List<Track> upcomingTracks) async {
    if (!_jamModeActive) return;
    final active = currentTrack;
    final nextQueue = active != null
        ? <Track>[active, ...upcomingTracks]
        : List<Track>.from(upcomingTracks);
    _queueTracks = List<Track>.unmodifiable(nextQueue);
    _autoplayFlags = List<bool>.unmodifiable(
      List<bool>.filled(nextQueue.length, false),
    );
    _userQueueCount = 0;
    _currentIndex = active != null ? 0 : -1;
    _autoplayFlagsSubject.add(_autoplayFlags);
    _queueTracksSubject.add(_queueTracks);
    _currentIndexSubject.add(_currentIndex);
    await _syncMediaQueue(_queueTracks);
    _updateProtectedCacheTracks();
  }

  /// Pre-resolves the next Wavelength track silently so skips start fast.
  Future<void> preResolveTrack(Track track) => _streamResolver.preResolve(track);

  /// Applies a gentle temporary playback rate (`0.96x`..`1.04x`) for continuous
  /// Wavelength sync without overwriting user effects speed.
  Future<void> setTemporaryPlaybackRate(double rate) async {
    await _player.setSpeed(rate.clamp(0.5, 2.0));
  }

  /// Restores user's configured playback speed after Wavelength drift settles.
  Future<void> restoreBasePlaybackRate() async {
    await _player.setSpeed(_basePlaybackSpeed);
  }

  /// Exits Jam Mode and restores the user's preserved personal queue.
  Future<void> exitJamMode({bool resumePersonalPlayback = false}) async {
    if (!_jamModeActive) return;
    _jamModeActive = false;
    _jamCallbacks = const JamModeCallbacks();

    _queueTracks = _savedPersonalQueue;
    _autoplayFlags = _savedPersonalAutoplayFlags.length == _queueTracks.length
        ? _savedPersonalAutoplayFlags
        : List<bool>.unmodifiable(
            List<bool>.filled(_queueTracks.length, false),
          );
    _autoplayFlagsSubject.add(_autoplayFlags);
    _queueTracksSubject.add(_queueTracks);
    final restoreIdx = _savedPersonalIndex;
    _savedPersonalQueue = const [];
    _savedPersonalAutoplayFlags = const [];
    _savedPersonalIndex = -1;

    await _syncMediaQueue(_queueTracks);
    _schedulePersistPlaybackSession();
    if (_queueTracks.isNotEmpty &&
        restoreIdx >= 0 &&
        restoreIdx < _queueTracks.length) {
      await _loadAndPlayAtIndex(restoreIdx, autoPlay: resumePersonalPlayback);
    } else {
      _currentIndex = -1;
      _currentIndexSubject.add(-1);
      _currentTrackSubject.add(null);
      mediaItem.add(null);
      await stop();
    }
  }

  /// Loads a specific Jam-synchronized track inside an active Jam session.
  Future<void> loadJamTrack(
    Track track, {
    Duration initialPosition = Duration.zero,
    bool autoPlay = true,
    List<Track> upcomingQueue = const [],
    Duration Function()? resolveLivePositionAfterBuffer,
  }) async {
    if (!_jamModeActive) return;
    _queueTracks = List<Track>.unmodifiable([track, ...upcomingQueue]);
    _autoplayFlags = List<bool>.unmodifiable(
      List<bool>.filled(_queueTracks.length, false),
    );
    _userQueueCount = 0;
    _currentIndex = 0;
    _currentIndexSubject.add(0);
    _currentTrackSubject.add(track);
    _autoplayFlagsSubject.add(_autoplayFlags);
    _queueTracksSubject.add(_queueTracks);
    await _syncMediaQueue(_queueTracks);
    await _loadAndPlayAtIndex(
      0,
      autoPlay: autoPlay,
      initialPosition: initialPosition,
      resolveLivePositionAfterBuffer: resolveLivePositionAfterBuffer,
    );
  }

  Future<void> _loadAndPlayAtIndex(
    int index, {
    required bool autoPlay,
    Duration initialPosition = Duration.zero,
    Duration Function()? resolveLivePositionAfterBuffer,
  }) async {
    if (index < 0 || index >= _queueTracks.length) return;

    final prevEngaged = _activeEngagedTrack;
    if (prevEngaged != null &&
        !_privateSession &&
        !PrivateSessionGuard.isActive) {
      final durMs = _activeEngagedDurationMs > 0
          ? _activeEngagedDurationMs
          : prevEngaged.durationMs;
      _flushActiveTrackTelemetry(completedNaturally: _completionHandledForGen);
      if (_recommendationEngine != null) {
        unawaited(
          _recommendationEngine!.recordPlaybackEngagement(
            prevEngaged,
            playedMs: _maxObservedPosMs,
            durationMs: durMs,
          ),
        );
      }
    }

    final gen = ++_loadGeneration;
    _activeLoadCancelToken?.cancel('Skipped to newer track');
    final cancelToken = CancelToken();
    _activeLoadCancelToken = cancelToken;

    // Immediately silence Deck A, stop Solstice PCM track, and disarm standby
    // BEFORE awaiting stream resolution so old audio never bleeds under new metadata
    // and stop() always finishes before any 0 ms local file sets a new source.
    unawaited(_stopSolsticePcmTrackSafe());
    try {
      await _player.stop().timeout(const Duration(milliseconds: 350));
    } catch (_) {}
    await _cancelStandbyAndCrossfade();
    if (gen != _loadGeneration || cancelToken.isCancelled) return;

    _pendingLazyRestore = false;
    _pendingRestorePosition = Duration.zero;
    _recoveryAttempt = 0;
    _retriedSameSource = false;
    _recovering = false;
    _stallRecovering = false;
    _lastAudioTickPosMs = 0;
    _continuousAudioPlayedMs = 0;
    _healthyTrackPlaybackMs = 0;
    _bufferingSince = null;
    _lastPlaybackPosition = initialPosition;
    _lastStallRecoveryWindowStart = null;
    _cancelStandbyPauseInvalidate();
    _currentResolvedStream = null;
    _excludedSourcesForTrack.clear();
    _prefetchedNextForGen = false;
    _solsticePreanalyzedForGen = false;
    _activeWarmupPrepGen = null;
    _cachedEarlySolsticePlan = null;
    _clearSolsticeMixTelemetry();
    _completionHandledForGen = false;
    _cancelSolsticeAnalyzingWatchdog();
    _historyRecordedForGen = false;
    _clearMidSongStallTimer();
    _intendedPlaying = autoPlay;

    if (_currentIndex >= 0 && index > _currentIndex) {
      _userQueueCount = math.max(0, _userQueueCount - (index - _currentIndex));
    } else if (index < _currentIndex) {
      _userQueueCount = 0;
    }

    final trimmed = BoundedQueuePlanner.trimPlayedHistory(
      tracks: _queueTracks,
      autoplayFlags: _autoplayFlags,
      currentIndex: index,
    );
    if (trimmed.trimmedCount > 0) {
      _queueTracks = trimmed.tracks;
      _autoplayFlags = trimmed.autoplayFlags;
      index = trimmed.currentIndex;
      _autoplayFlagsSubject.add(_autoplayFlags);
      _queueTracksSubject.add(_queueTracks);
    }

    _currentIndex = index;
    _currentIndexSubject.add(_currentIndex);
    final track = _queueTracks[index];
    _beginSolsticeAnalyzingState(pendingCurrentTrack: track);
    _activeEngagedTrack = track;
    _activeEngagedDurationMs = track.durationMs;
    _maxObservedPosMs = initialPosition.inMilliseconds;
    _lastStablePositionMs = initialPosition.inMilliseconds;
    _interruptionPausePosMs = null;
    if (initialPosition > Duration.zero) {
      _markExpectedSeek(initialPosition.inMilliseconds);
    } else {
      _explicitSeekGraceUntilEpochMs = 0;
    }
    if (!_privateSession && !PrivateSessionGuard.isActive) {
      _recommendationEngine?.recordTrackStarted(track);
    }
    _currentTrackSubject.add(track);
    _updateProtectedCacheTracks();
    _schedulePersistPlaybackSession();
    unawaited(_syncCurrentTrackLiked(track));

    if (trimmed.trimmedCount > 0 ||
        _syncedMediaWindowEnd < 0 ||
        index < _syncedMediaWindowStart ||
        (_syncedMediaWindowEnd < _queueTracks.length &&
            (_syncedMediaWindowEnd - 1 - index) <
                BoundedQueuePlanner.lowWater)) {
      unawaited(_syncMediaQueue(_queueTracks));
    }

    if (BoundedQueuePlanner.needsRefill(_queueTracks.length, index) &&
        isAutoplayEnabled &&
        !_jamModeActive &&
        !_initializingRadio &&
        _radioSessionSubject.value != null &&
        _radioService != null) {
      unawaited(maybePopulateAutoplay());
    }

    // Update lock-screen metadata immediately while stream resolves.
    _publishPlaybackState(
      processingStateOverride: AudioProcessingState.loading,
      updatePositionOverride: initialPosition,
    );
    final initialItem = await _toMediaItem(track);
    if (gen != _loadGeneration || cancelToken.isCancelled) return;
    mediaItem.add(initialItem);
    _publishPlaybackState(
      processingStateOverride: AudioProcessingState.loading,
      updatePositionOverride: initialPosition,
    );

    ResolvedStream? resolved;
    var timedOut = false;
    try {
      resolved = await _streamResolver
          .resolve(track, cancelToken: cancelToken)
          .timeout(const Duration(milliseconds: 7500));
    } on TimeoutException {
      timedOut = true;
      if (!cancelToken.isCancelled) {
        cancelToken.cancel('resolve_timeout');
      }
    }
    if (gen != _loadGeneration) return;
    if (!timedOut && cancelToken.isCancelled) return;

    if (resolved == null) {
      final isNetworkFailure =
          timedOut || _streamResolver.lastResolutionWasNetworkFailure;
      _lastFailureWasNetwork = isNetworkFailure;
      await _emitUnavailableAndAdvance(
        gen,
        isNetworkFailure: isNetworkFailure,
      );
      return;
    }

    _lastFailureWasNetwork = false;
    await _startResolvedPlayback(
      track: track,
      resolved: resolved,
      generation: gen,
      initialPosition: initialPosition,
      autoPlay: autoPlay,
      cancelToken: cancelToken,
      resolveLivePositionAfterBuffer: resolveLivePositionAfterBuffer,
    );
  }

  Future<void> _startResolvedPlayback({
    required Track track,
    required ResolvedStream resolved,
    required int generation,
    required Duration initialPosition,
    required bool autoPlay,
    required CancelToken cancelToken,
    Duration Function()? resolveLivePositionAfterBuffer,
  }) async {
    try {
      _currentResolvedStream = resolved;
      _currentResolvedStreamSubject.add(resolved);
      if (kDebugMode) {
        debugPrint(
          '[MeloAudioHandler] Loading trackId=${track.id} source=${resolved.source} format=${resolved.format} isLocal=${resolved.isLocal}',
        );
      }
      final item = await _toMediaItem(track);
      if (generation != _loadGeneration || cancelToken.isCancelled) return;
      mediaItem.add(item);

      await _player.setResolvedSource(
        resolved,
        mediaItem: item,
        initialPosition: initialPosition,
      );
      if (generation != _loadGeneration || cancelToken.isCancelled) return;
      if (resolveLivePositionAfterBuffer != null) {
        final refreshed = resolveLivePositionAfterBuffer();
        if ((refreshed - _player.position).abs() >
            const Duration(milliseconds: 120)) {
          await _player.seek(refreshed);
          if (generation != _loadGeneration || cancelToken.isCancelled) return;
        }
      }
      await _player.setVolume(_volume);
      await _applyEffectsToDeck(_player, applySpeed: true);

      if (autoPlay) {
        await _player.play();
      }
      if (generation != _loadGeneration || cancelToken.isCancelled) return;

      final liveDur = _player.duration;
      if (liveDur != null && liveDur > Duration.zero) {
        _updateCurrentTrackDuration(track, liveDur);
        final latestItem = mediaItem.valueOrNull ?? item;
        if (latestItem.duration == null || latestItem.duration! <= Duration.zero) {
          mediaItem.add(latestItem.copyWith(duration: liveDur));
        }
      }
      if (autoPlay) {
        _publishPlaybackState(
          processingStateOverride: AudioProcessingState.ready,
        );
      } else {
        _publishPlaybackState();
      }

      await _recordPlayHistorySafe(track, onlyIfAutoPlay: autoPlay);
      _maybeStartEarlySolsticeWarmup();

      if (!resolved.isLocal) {
        unawaited(_cacheManager.cacheStreamInBackground(track, resolved));
      }

      unawaited(_setupSponsorBlockForTrack(track, resolved, generation, cancelToken));
    } catch (error) {
      if (generation != _loadGeneration || cancelToken.isCancelled) return;
      await _handlePlaybackFailure(error, generationOverride: generation);
    }
  }

  Future<void> _setupSponsorBlockForTrack(
    Track track,
    ResolvedStream resolved,
    int generation,
    CancelToken cancelToken,
  ) async {
    final youtubeId = track.source == 'youtube'
        ? track.sourceId
        : (resolved.source == 'youtube' ? track.sourceId : '');
    if (youtubeId.isEmpty) {
      _sponsorBlockService.resetSession(trackId: track.id, segments: const []);
      return;
    }

    final segments = await _sponsorBlockService.fetchSegments(
      youtubeId,
      cancelToken: cancelToken,
    );
    if (generation != _loadGeneration || cancelToken.isCancelled) return;
    _sponsorBlockService.resetSession(trackId: track.id, segments: segments);
  }

  Future<void> _handlePlaybackFailure(
    Object error, {
    int? generationOverride,
  }) async {
    final gen = generationOverride ?? _loadGeneration;
    if (gen != _loadGeneration || _recovering) return;
    final track = currentTrack;
    if (track == null) return;
    if (_isNetworkPlaybackError(error)) {
      _lastFailureWasNetwork = true;
    }

    if (_isRecoverableSourceError(error)) {
      final text = error.toString().toLowerCase();
      if (text.contains('403') ||
          text.contains('410') ||
          text.contains('source error')) {
        _streamResolver.evictTrack(track.id);
        await _streamResolver.resetNetworkTransport();
      }
    }

    if (!_isRecoverableSourceError(error)) {
      await _emitUnavailableAndAdvance(
        gen,
        isNetworkFailure: _lastFailureWasNetwork,
      );
      return;
    }

    if (_recoveryAttempt >= _maxCascadingFallbackAttempts) {
      await _emitUnavailableAndAdvance(
        gen,
        isNetworkFailure: _lastFailureWasNetwork,
      );
      return;
    }

    _recovering = true;
    var activeError = error;
    try {
      while (_recoveryAttempt < _maxCascadingFallbackAttempts) {
        if (gen != _loadGeneration) return;
        _recoveryAttempt++;

        final failingSource = _currentResolvedStream?.source;
        final isAddonFailure =
            failingSource == 'addon' || failingSource == 'lossless_addon';
        final shouldExcludeImmediately =
            isAddonFailure ||
            _isAuthOrNotFoundError(activeError) ||
            _retriedSameSource;
        if (failingSource != null &&
            failingSource.isNotEmpty &&
            shouldExcludeImmediately) {
          _addExcludedSource(failingSource);
          if (isAddonFailure) {
            _streamResolver.markAddonTemporarilyUnavailable();
          }
        } else if (failingSource != null && failingSource.isNotEmpty) {
          _retriedSameSource = true;
        }

        if (kDebugMode) {
          debugPrint(
            '[MeloAudioHandler] Playback failure attempt=$_recoveryAttempt/$_maxCascadingFallbackAttempts trackId=${track.id} failingSource=$failingSource excluded=$_excludedSourcesForTrack error=$activeError',
          );
        }

        final safeResumeMs = _lastStablePositionMs > 0
            ? _lastStablePositionMs
            : _player.position.inMilliseconds;
        final lastPosition = Duration(milliseconds: safeResumeMs);
        _markExpectedSeek(safeResumeMs);
        final wasPlaying = _player.playing || _intendedPlaying;
        final token = _activeLoadCancelToken ?? CancelToken();

        ResolvedStream? refreshed;
        try {
          refreshed = await _streamResolver
              .resolve(
                track,
                forceRefresh: true,
                excludedSources: Set<String>.unmodifiable(
                  _excludedSourcesForTrack,
                ),
                cancelToken: token,
              )
              .timeout(const Duration(milliseconds: 7500));
        } on TimeoutException {
          _lastFailureWasNetwork = true;
          if (!token.isCancelled) {
            token.cancel('recovery_resolve_timeout');
          }
          break;
        }
        if (gen != _loadGeneration || token.isCancelled) return;

        if (refreshed == null) {
          break;
        }

        try {
          _currentResolvedStream = refreshed;
          _currentResolvedStreamSubject.add(refreshed);
          if (kDebugMode) {
            debugPrint(
              '[MeloAudioHandler] Fallback resolved trackId=${track.id} source=${refreshed.source} format=${refreshed.format} isLocal=${refreshed.isLocal}',
            );
          }
          final item = await _toMediaItem(track);
          if (gen != _loadGeneration) return;
          await _player.setResolvedSource(
            refreshed,
            mediaItem: item,
            initialPosition: lastPosition,
          );
          if (gen != _loadGeneration) return;
          if (wasPlaying) {
            await _player.play();
          }
          await _recordPlayHistorySafe(track, onlyIfAutoPlay: wasPlaying);
          if (!refreshed.isLocal) {
            unawaited(_cacheManager.cacheStreamInBackground(track, refreshed));
          }
          return;
        } catch (retryError) {
          activeError = retryError;
          if (_isNetworkPlaybackError(retryError)) {
            _lastFailureWasNetwork = true;
          }
          if (!_isRecoverableSourceError(retryError)) {
            break;
          }
        }
      }

      if (gen == _loadGeneration) {
        await _emitUnavailableAndAdvance(
          gen,
          isNetworkFailure: _lastFailureWasNetwork,
        );
      }
    } finally {
      _recovering = false;
    }
  }

  Future<void> _recordPlayHistorySafe(
    Track track, {
    required bool onlyIfAutoPlay,
  }) async {
    if (_privateSession || PrivateSessionGuard.isActive) return;
    try {
      // Guarantee parent Tracks row exists before History FK insert.
      await _tracksDao.upsertTrack(track);
      if (!_historyRecordedForGen && onlyIfAutoPlay) {
        _historyRecordedForGen = true;
        final durMs = _activeEngagedDurationMs > 0
            ? _activeEngagedDurationMs
            : track.durationMs;
        final isOffline =
            _currentResolvedStream?.isLocal ?? _isLikelyLocalTrack(track);
        await _libraryDao.recordHistory(
          trackId: track.id,
          trackDurationMs: durMs,
          wasSkipped: false,
          playSource: _effectivePlaySource,
          isOffline: isOffline,
          sourceContext: normalizeSourceContext(_effectivePlaySource),
          releaseYear: track.releaseYear,
        );
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint(
          '[MeloAudioHandler] Ignored history write error for trackId=${track.id}: $e',
        );
      }
    }
  }

  String get _effectivePlaySource =>
      _radioSessionSubject.value != null ? 'radio' : _currentPlaySource;

  void _flushActiveTrackTelemetry({required bool completedNaturally}) {
    final prev = _activeEngagedTrack;
    if (prev == null || _privateSession || PrivateSessionGuard.isActive) return;
    final key = '${_loadGeneration}_${prev.id}';
    if (_flushedTelemetryGenKey == key) return;
    _flushedTelemetryGenKey = key;

    final durMs = _activeEngagedDurationMs > 0
        ? _activeEngagedDurationMs
        : prev.durationMs;
    var playedMs = _maxObservedPosMs
        .clamp(0, durMs > 0 ? durMs : math.max(0, _maxObservedPosMs))
        .toInt();
    if (completedNaturally && durMs > 0 && playedMs < (durMs * 0.50).round()) {
      playedMs = durMs;
    }
    final wasSkipped = !completedNaturally &&
        (durMs > 0 ? playedMs < (durMs * 0.80).round() : playedMs < 30000);
    final isOffline =
        _currentResolvedStream?.isLocal ?? _isLikelyLocalTrack(prev);
    unawaited(
      _libraryDao.updateLatestHistoryTelemetry(
        trackId: prev.id,
        playedMs: playedMs,
        trackDurationMs: durMs,
        wasSkipped: wasSkipped,
        playSource: _effectivePlaySource,
        isOffline: isOffline,
        skipPositionMs: wasSkipped ? playedMs : null,
        sourceContext: normalizeSourceContext(_effectivePlaySource),
        releaseYear: prev.releaseYear,
      ),
    );
  }

  void _addExcludedSource(String source) {
    _excludedSourcesForTrack.add(source);
    if (source == 'addon') {
      _excludedSourcesForTrack.add('lossless_addon');
    } else if (source == 'lossless_addon') {
      _excludedSourcesForTrack.add('addon');
    }
  }

  bool _isAuthOrNotFoundError(Object error) {
    final text = error.toString().toLowerCase();
    return text.contains('401') ||
        text.contains('404') ||
        text.contains('unauthorized') ||
        text.contains('session_required');
  }

  bool _isNetworkPlaybackError(Object error) {
    if (error is TimeoutException || error is SocketException) return true;
    if (error is DioException) {
      switch (error.type) {
        case DioExceptionType.connectionTimeout:
        case DioExceptionType.sendTimeout:
        case DioExceptionType.receiveTimeout:
        case DioExceptionType.connectionError:
          return true;
        default:
          break;
      }
    }
    final text = error.toString().toLowerCase();
    return text.contains('timeout') ||
        text.contains('socketexception') ||
        text.contains('connection reset') ||
        text.contains('connection refused') ||
        text.contains('failed host lookup') ||
        text.contains('network is unreachable');
  }

  bool _isRecoverableSourceError(Object error) {
    if (error is PlayerInterruptedException) return false;
    final text = error.toString().toLowerCase();
    return text.contains('401') ||
        text.contains('403') ||
        text.contains('404') ||
        text.contains('410') ||
        text.contains('unauthorized') ||
        text.contains('session_required') ||
        text.contains('forbidden') ||
        text.contains('expired') ||
        text.contains('source error') ||
        text.contains('timeout') ||
        text.contains('socketexception') ||
        text.contains('connection') ||
        text.contains('premature') ||
        text.contains('eof') ||
        text.contains('ioexception') ||
        text.contains('datasource') ||
        error is PlayerException;
  }

  Future<void> _emitUnavailableAndAdvance(
    int generation, {
    bool countFailure = true,
    bool? isNetworkFailure,
  }) async {
    if (generation != _loadGeneration) return;
    if (countFailure) {
      _consecutivePlaybackFailures++;
    }
    final networkFailure = isNetworkFailure ?? _lastFailureWasNetwork;

    if (_consecutivePlaybackFailures >= _circuitBreakerFailureThreshold) {
      // Circuit breaker: stop the skip storm, pause cleanly, and offer Retry.
      _intendedPlaying = false;
      _clearMidSongStallTimer();
      _activeLoadCancelToken?.cancel('Circuit breaker tripped');
      await _cancelStandbyAndCrossfade();
      try {
        await _player.stop();
      } catch (_) {}
      _publishPlaybackState(
        processingStateOverride: AudioProcessingState.buffering,
      );
      if (!_noticeController.isClosed) {
        _noticeController.add(
          networkFailure
              ? AppConstants.copyWeakConnection
              : AppConstants.copyPlaybackInterrupted,
        );
      }
      return;
    }

    if (!_noticeController.isClosed) {
      _noticeController.add(
        networkFailure
            ? AppConstants.copyWeakConnection
            : AppConstants.copyPlaybackUnavailable,
      );
    }
    if (_jamModeActive) {
      await pause();
      return;
    }
    if (hasNext) {
      await _loadAndPlayAtIndex(_currentIndex + 1, autoPlay: true);
    } else {
      _intendedPlaying = false;
      await _player.pause();
      _publishPlaybackState(
        processingStateOverride: AudioProcessingState.idle,
      );
    }
  }

  void _handlePositionTick(Duration position) {
    final track = currentTrack;
    if (track == null) return;
    final posMs = position.inMilliseconds;
    final nowEpoch = _nowProvider().millisecondsSinceEpoch;

    // Reset the consecutive-failure circuit breaker once audio plays >= 2s,
    // and reset mid-song stall recovery attempts after 60s of healthy playback.
    if (_player.playing && !_recovering) {
      final delta = posMs - _lastAudioTickPosMs;
      if (delta > 0 && delta <= 2000) {
        _continuousAudioPlayedMs += delta;
        _healthyTrackPlaybackMs += delta;
      }
      if (_continuousAudioPlayedMs >= 2000 &&
          _consecutivePlaybackFailures != 0) {
        _consecutivePlaybackFailures = 0;
        _stallRecoveryAttempts = 0;
      }
      if (_healthyTrackPlaybackMs >= _stallHealthyResetMs &&
          _stallRecoveryAttempts != 0) {
        _stallRecoveryAttempts = 0;
        _lastStallRecoveryWindowStart = null;
        _healthyTrackPlaybackMs = 0;
      }
    }
    _lastAudioTickPosMs = posMs;

    // Battery-safe active-play checkpoint: at most once every 15 seconds while
    // audio is actually playing (never spawns an idle periodic timer).
    if (_player.playing && !_jamModeActive) {
      final now = _nowProvider();
      final last = _lastActiveCheckpointAt;
      if (last == null ||
          now.difference(last) >= _activeCheckpointInterval) {
        _lastActiveCheckpointAt = now;
        _sessionSaveDebounce?.cancel();
        _sessionSaveDebounce = null;
        unawaited(persistPlaybackSessionNow());
      }
    }

    // Guard against unprompted mid-stream 5-10s cluster/keyframe forward jumps.
    if (_player.playing && !_recovering && !_promotingStandby && !_jamModeActive) {
      if (nowEpoch <= _explicitSeekGraceUntilEpochMs) {
        _lastStablePositionMs = posMs;
      } else if (posMs >= _lastStablePositionMs) {
        final deltaMs = posMs - _lastStablePositionMs;
        if (deltaMs <= 3000) {
          _lastStablePositionMs = posMs;
        } else if (deltaMs > 4500 &&
            _lastStablePositionMs > 0 &&
            nowEpoch - _lastClampedJumpEpochMs >= 2000) {
          _lastClampedJumpEpochMs = nowEpoch;
          final restoreMs = _lastStablePositionMs;
          _markExpectedSeek(restoreMs);
          unawaited(_player.seek(Duration(milliseconds: restoreMs)));
          return;
        }
      } else if (_lastStablePositionMs - posMs > 3000) {
        _lastStablePositionMs = posMs;
      }
    }

    if (_activeEngagedTrack?.id == track.id) {
      if (posMs > _maxObservedPosMs &&
          (posMs - _lastStablePositionMs).abs() <= 3000) {
        _maxObservedPosMs = posMs;
      }
      final dur = _player.duration;
      if (dur != null && dur.inMilliseconds > 0) {
        _activeEngagedDurationMs = dur.inMilliseconds;
      }
    }

    if (_crossfadeActive) {
      // keep existing tick
    }
    if (_sleepTargetTime != null ||
        _sleepTimerSubject.value.isActive) {
      unawaited(evaluateSleepTimerNow());
    }

    // 1. SponsorBlock 250ms-throttled skip check.
    final decision = _sponsorBlockService.evaluatePositionThrottled(posMs);
    if (decision != null) {
      _markExpectedSeek(decision.targetPositionMs);
      unawaited(
        _player.seek(Duration(milliseconds: decision.targetPositionMs)),
      );
      if (!_sponsorSkipController.isClosed) {
        _sponsorSkipController.add(decision);
      }
    }

    final playerDurMs = _player.duration?.inMilliseconds ?? 0;
    final totalMs =
        playerDurMs > 0 ? playerDurMs : (track.durationMs > 0 ? track.durationMs : 0);

    // 2. Smart Next-Track Prefetch & Pre-Resolve at >= 60% OR <= 35s remaining.
    if (hasNext && !_isEndOfTrackSleepActive) {
      final progressRatio = totalMs > 0 ? (position.inMilliseconds / totalMs) : 0.0;
      final remainingMs = totalMs > 0 ? (totalMs - position.inMilliseconds) : 999999;
      final inPreloadWindow =
          progressRatio >= 0.60 || remainingMs <= _standbyPrebufferLeadMs;
      if (!_isOfflineMode()) {
        if (_jamModeActive && inPreloadWindow && !_prefetchedNextForGen) {
          _prefetchedNextForGen = true;
          final nextTrack = _queueTracks[_currentIndex + 1];
          unawaited(_streamResolver.preResolve(nextTrack));
        } else if (!_jamModeActive && !_prefetchedNextForGen) {
          final reachedElapsed = position >= AppConstants.prefetchElapsedThreshold;
          final reachedRatio =
              progressRatio >= AppConstants.prefetchProgressThreshold;
          final isSolsticeMode =
              _transitionPrefsSubject.value.mode == TransitionMode.solstice;
          final reachedSolsticeWarmup =
              isSolsticeMode && (progressRatio >= 0.40 || remainingMs <= 45000);
          if (inPreloadWindow ||
              reachedElapsed ||
              reachedRatio ||
              reachedSolsticeWarmup) {
            _prefetchedNextForGen = true;
            final nextTrack = _queueTracks[_currentIndex + 1];
            if (!_isLikelyLocalTrack(nextTrack)) {
              unawaited(_streamResolver.preResolve(nextTrack));
              unawaited(_cacheManager.prefetchTrack(nextTrack));
            }
          }
        }
      }
      if (!_jamModeActive &&
          !_fadeOutActive &&
          !_crossfadeActive &&
          !_solsticePreanalyzedForGen &&
          _transitionPrefsSubject.value.mode == TransitionMode.solstice &&
          totalMs > 0 &&
          _player.playing &&
          _player.processingState != ProcessingState.buffering &&
          _player.processingState != ProcessingState.loading &&
          (position >= _solsticeWarmupLead || remainingMs <= 45000)) {
        _maybeStartEarlySolsticeWarmup();
      }
    }

    // 3. Dual-Deck Pre-Buffering inside a tight lookahead window only.
    // When TransitionMode.off (or End-of-Track sleep timer), keep Deck B stopped
    // so Track B never fades in and wakes the user.
    final standby = _standbyPlayer;
    if (standby != null &&
        _transitionPrefsSubject.value.mode != TransitionMode.off &&
        !_isEndOfTrackSleepActive &&
        hasNext &&
        totalMs > 0 &&
        !_jamModeActive &&
        !_fadeOutActive &&
        _repeatModeSubject.value != MeloRepeatMode.one) {
      final remainingMs = totalMs - position.inMilliseconds;
      final window = _standbyWindows(_transitionPrefsSubject.value);
      final prepared = _preparedStandby;
      final nextTrack = _queueTracks[_currentIndex + 1];
      final nextIsLocal = _isLikelyLocalTrack(nextTrack);
      final isSolstice =
          _transitionPrefsSubject.value.mode == TransitionMode.solstice;
      final shouldPrepareLocal =
          nextIsLocal &&
          window.localXfadeWindowMs > 0 &&
          remainingMs <= window.localXfadeWindowMs &&
          remainingMs >= 4000;
      final shouldPrepareRemote =
          !nextIsLocal &&
          remainingMs <= window.remoteWindowMs &&
          remainingMs >= 4000;

      if (prepared == null &&
          !_standbyPreparingForGen &&
          _standbySkippedGen != _loadGeneration &&
          !_crossfadeActive &&
          (shouldPrepareLocal || shouldPrepareRemote)) {
        final nextCached = !isSolstice ||
            _solsticeEngine.hasCachedProfile(nextTrack.id);
        final skipOnnx = isSolstice && remainingMs < 12000 && !nextCached;
        unawaited(
          _prepareStandbyForNextTrack(
            _loadGeneration,
            allowLocalCrossfade:
                isSolstice ||
                shouldPrepareLocal ||
                (remainingMs <= window.localXfadeWindowMs &&
                    remainingMs >= 4000),
            skipSolsticeOnnx: skipOnnx,
            maxOverlapBudgetMs: skipOnnx
                ? math.max(1500, remainingMs - 1000)
                : null,
          ),
        );
      } else if (prepared != null &&
          prepared.sourceGeneration == _loadGeneration &&
          !_crossfadeActive &&
          _player.playing &&
          _transitionPrefsSubject.value.mode != TransitionMode.off &&
          prepared.plan.useCrossfade &&
          prepared.plan.startOffsetBeforeEndMs > 0 &&
          remainingMs <= prepared.plan.startOffsetBeforeEndMs) {
        final standbyReady =
            standby.processingState == ProcessingState.ready ||
            standby.bufferedPosition >= const Duration(seconds: 2);
        if (!standbyReady) {
          // Skip crossfading this single transition instead of hanging in silence.
          _standbySkippedGen = _loadGeneration;
          _standbyPlanSerial++;
          _preparedStandby = null;
          unawaited(_stopStandbyDeck());
        } else {
          _startCrossfadeToStandby(prepared);
        }
      }
    }
  }

  ({int remoteWindowMs, int localXfadeWindowMs}) _standbyWindows(
    TransitionPreferences prefs,
  ) {
    if (prefs.mode == TransitionMode.off) {
      return (remoteWindowMs: _standbyPrebufferLeadMs, localXfadeWindowMs: 0);
    }
    final xfadeMs = switch (prefs.mode) {
      TransitionMode.off => 0,
      TransitionMode.timed => prefs.clampedTimedSeconds * 1000,
      TransitionMode.osmosis => 9000,
      TransitionMode.solstice => 11000,
    };
    return (
      remoteWindowMs: math.max(_standbyPrebufferLeadMs, xfadeMs + 12000),
      localXfadeWindowMs: prefs.mode == TransitionMode.solstice
          ? math.max(_standbyPrebufferLeadMs, xfadeMs + 12000)
          : math.max(_standbyPrebufferLeadMs, xfadeMs + 2000),
    );
  }

  CancelToken _resetPrepCancelToken() {
    _prepCancelToken?.cancel('Superseded by newer queue state');
    final token = CancelToken();
    _prepCancelToken = token;
    return token;
  }

  void _maybeStartEarlySolsticeWarmup() {
    if (_disposed ||
        _jamModeActive ||
        _fadeOutActive ||
        _crossfadeActive ||
        _isEndOfTrackSleepActive ||
        _transitionPrefsSubject.value.mode != TransitionMode.solstice) {
      return;
    }
    final trackA = currentTrack;
    final trackB = _effectiveNextTrack();
    if (trackA == null) return;
    if (trackB == null) {
      _cancelSolsticeAnalyzingWatchdog();
      _solsticeEngine.markReady(diagnosticGen: _prepGeneration);
      return;
    }
    if (_cachedEarlySolsticePlan != null &&
        _cachedEarlySolsticePlan!.prepGen == _prepGeneration &&
        _cachedEarlySolsticePlan!.trackAId == trackA.id &&
        _cachedEarlySolsticePlan!.trackBId == trackB.id) {
      return;
    }
    final playerDurMs = _player.duration?.inMilliseconds ?? 0;
    final totalMs = playerDurMs > 0 ? playerDurMs : trackA.durationMs;
    if (totalMs <= 0) {
      // Never fire TIME_BUDGET before online duration is resolved.
      return;
    }
    final pos = _player.position;
    final remainingMs = math.max(0, totalMs - pos.inMilliseconds);
    final remSec = (remainingMs / 1000).round();
    if (totalMs < SolsticePlanner.minTrackDurationMs) {
      _solsticePreanalyzedForGen = true;
      _cancelSolsticeAnalyzingWatchdog();
      _solsticeEngine.setSmoothFade(
        reason: 'SHORT_TRACK',
        diagnosticGen: _prepGeneration,
        remainingSec: remSec,
      );
      return;
    }
    if (remainingMs < 4000) {
      _solsticePreanalyzedForGen = true;
      if (_solsticeEngine.currentStatus.state ==
          SolsticeStatusState.analyzing) {
        _cancelSolsticeAnalyzingWatchdog();
        _solsticeEngine.setSmoothFade(
          reason: 'TIME_BUDGET',
          diagnosticGen: _prepGeneration,
          remainingSec: remSec,
        );
      }
      return;
    }
    if (_solsticePreanalyzedForGen || _activeWarmupPrepGen == _prepGeneration) {
      return;
    }
    if (_player.processingState == ProcessingState.buffering ||
        _player.processingState == ProcessingState.loading) {
      return;
    }
    if (pos < const Duration(seconds: 4) && remainingMs > 45000) {
      return;
    }
    if (pos < _solsticeWarmupLead && remainingMs > 45000) {
      return;
    }
    if (OsmosisTransitionEngine.isSequentialAlbumTransition(
      trackA,
      trackB,
      isShuffled: _shuffleSubject.value,
    )) {
      _solsticePreanalyzedForGen = true;
      _cancelSolsticeAnalyzingWatchdog();
      _solsticeEngine.markReady(diagnosticGen: _prepGeneration);
      return;
    }
    // Wait until Track A has an active resolved stream (unless local) so we reuse its URL cleanly.
    final isLocalA =
        trackA.localPath != null && trackA.localPath!.trim().isNotEmpty;
    if (_currentResolvedStream == null && !isLocalA) {
      return;
    }
    _solsticePreanalyzedForGen = true;
    unawaited(_warmSolsticeProfilesAhead(_loadGeneration, _prepGeneration));
  }

  Future<void> _warmSolsticeProfilesAhead(int generation, int prepGen) async {
    bool isStillActive() =>
        !_disposed &&
        generation == _loadGeneration &&
        prepGen == _prepGeneration &&
        _transitionPrefsSubject.value.mode == TransitionMode.solstice;

    if (!isStillActive() ||
        _jamModeActive ||
        _fadeOutActive ||
        _isEndOfTrackSleepActive ||
        _activeWarmupPrepGen == prepGen) {
      return;
    }

    final trackA = currentTrack;
    final trackB = _effectiveNextTrack();
    if (trackB == null) {
      _cancelSolsticeAnalyzingWatchdog();
      _solsticeEngine.markReady(diagnosticGen: prepGen);
      return;
    }
    if (trackA == null) {
      _cancelSolsticeAnalyzingWatchdog();
      _solsticeEngine.setSmoothFade(
        reason: 'NO_TRACK_A',
        diagnosticGen: prepGen,
      );
      return;
    }
    if (_cachedEarlySolsticePlan != null &&
        _cachedEarlySolsticePlan!.prepGen == prepGen &&
        _cachedEarlySolsticePlan!.trackAId == trackA.id &&
        _cachedEarlySolsticePlan!.trackBId == trackB.id) {
      _cancelSolsticeAnalyzingWatchdog();
      return;
    }

    final playerDurMs = _player.duration?.inMilliseconds ?? 0;
    final durA = playerDurMs > 0 ? playerDurMs : trackA.durationMs;
    final remainingMs =
        durA > 0 ? math.max(0, durA - _player.position.inMilliseconds) : 0;
    final remSec = durA > 0 ? (remainingMs / 1000).round() : null;

    _activeWarmupPrepGen = prepGen;
    _solsticeEngine.beginTrace(
      prepGen,
      remainingSec: remSec,
      stage: SolsticeDiagnosticStage.resolveA,
      trackASummary: _currentResolvedStream != null ? 'stream_ready' : 'pending',
    );
    // Ensure a progress-aware watchdog is always armed if not already active.
    if (_solsticeAnalyzingWatchdog == null) {
      _armSolsticeAnalyzingWatchdog(
        generation,
        prepGen,
        totalMs: durA,
        remainingMs: remainingMs,
        stage: SolsticeDiagnosticStage.resolveA,
      );
    }

    final cancelToken = _prepCancelToken ??= CancelToken();
    try {
      // Reuse active Track A ResolvedStream directly without re-resolving its URL.
      var streamA = _currentResolvedStream;
      if (streamA == null &&
          trackA.localPath != null &&
          trackA.localPath!.trim().isNotEmpty) {
        streamA = ResolvedStream(
          uri: trackA.localPath!.trim(),
          isLocal: true,
          format: 'm4a',
          bitrateKbps: 160,
          source: trackA.source,
        );
      }
      if (streamA != null &&
          !streamA.isLocal &&
          streamA.expiresAt != null &&
          streamA.expiresAt!.isBefore(_nowProvider())) {
        streamA = null;
      }
      streamA ??= await _streamResolver
          .resolve(trackA, cancelToken: cancelToken)
          .timeout(_solsticeResolveTimeout);
      if (!isStillActive() || cancelToken.isCancelled) return;
      if (streamA == null) {
        _solsticeEngine.updateTrace(
          gen: prepGen,
          trackASummary: 'resolve_err=NO_STREAM',
          remainingSec: remSec,
        );
        _solsticeEngine.setSmoothFade(
          reason: 'NO_STREAM_A',
          diagnosticGen: prepGen,
          remainingSec: remSec,
        );
        return;
      }

      // Check Solstice Battery / Thermal / Metered-Data / Offline guardrails cleanly before
      // any remote Track B resolve (when battery/thermal trips) or scratchpad download!
      final preGuardrail = await _evaluateSolsticeGuardrail(
        trackA: trackA,
        trackB: trackB,
        streamA: streamA,
      );
      if (!isStillActive() || cancelToken.isCancelled) return;
      if (preGuardrail != null) {
        _clearSolsticeMixTelemetry();
        _solsticeEngine.updateTrace(
          gen: prepGen,
          stage: SolsticeDiagnosticStage.done,
          remainingSec: remSec,
          trackBSummary: 'skipped($preGuardrail)',
        );
        _solsticeEngine.setSmoothFade(
          reason: preGuardrail,
          diagnosticGen: prepGen,
          remainingSec: remSec,
        );
        final fallbackPlan = await _buildOsmosisOnlyFallbackPlan(
          trackA: trackA,
          streamA: streamA,
          trackB: trackB,
          durA: durA,
          durB: trackB.durationMs,
        );
        if (isStillActive() && !cancelToken.isCancelled) {
          _cachedEarlySolsticePlan = (
            prepGen: prepGen,
            trackAId: trackA.id,
            trackBId: trackB.id,
            plan: fallbackPlan,
          );
          _activeTransitionPlanSubject.add(fallbackPlan);
        }
        return;
      }

      _solsticeEngine.updateTrace(
        gen: prepGen,
        stage: SolsticeDiagnosticStage.resolveB,
        remainingSec: remSec,
        trackBSummary: 'resolving',
      );
      final resSw = Stopwatch()..start();
      ResolvedStream? resolvedB;
      try {
        resolvedB = await _streamResolver
            .resolve(trackB, cancelToken: cancelToken)
            .timeout(_solsticeResolveTimeout);
      } on TimeoutException {
        if (!isStillActive() || cancelToken.isCancelled) return;
        _solsticeEngine.updateTrace(
          gen: prepGen,
          trackBSummary: 'resolve_err=TIMEOUT(${resSw.elapsedMilliseconds}ms)',
          remainingSec: remSec,
        );
        _solsticeEngine.setSmoothFade(
          reason: 'RESOLVE_B_TIMEOUT',
          diagnosticGen: prepGen,
          remainingSec: remSec,
        );
        return;
      }
      resSw.stop();
      if (!isStillActive() || cancelToken.isCancelled) return;
      if (resolvedB == null) {
        _solsticeEngine.updateTrace(
          gen: prepGen,
          trackBSummary: 'resolve_err=NO_STREAM(${resSw.elapsedMilliseconds}ms)',
          remainingSec: remSec,
        );
        _solsticeEngine.setSmoothFade(
          reason: 'NO_STREAM_B',
          diagnosticGen: prepGen,
          remainingSec: remSec,
        );
        return;
      }
      _solsticeEngine.updateTrace(
        gen: prepGen,
        trackBSummary: 'resolve=${resSw.elapsedMilliseconds}ms',
        remainingSec: remSec,
      );

      // Battery guard: skip decode/ONNX straight to smooth fade when < 10s remain.
      if (durA > 0 && remainingMs < 10000) {
        _clearSolsticeMixTelemetry();
        _solsticeEngine.setSmoothFade(
          reason: 'LOW_TIME_BUDGET',
          diagnosticGen: prepGen,
          remainingSec: remSec,
        );
        return;
      }

      final dlBudgetMs = durA > 0
          ? math.min(22000, math.max(4000, remainingMs - 14000))
          : 22000;

      final outcome = await _solsticeEngine.planTransition(
        trackA: trackA,
        streamA: streamA,
        trackB: trackB,
        streamB: resolvedB,
        durationAMs: durA,
        durationBMs: trackB.durationMs,
        wallClockDeadline: Duration(milliseconds: dlBudgetMs),
        cancelToken: cancelToken,
        diagnosticGen: prepGen,
        remainingSec: remSec,
        isGenerationActive: isStillActive,
      );
      if (isStillActive() && !cancelToken.isCancelled) {
        _cachedEarlySolsticePlan = (
          prepGen: prepGen,
          trackAId: trackA.id,
          trackBId: trackB.id,
          plan: outcome.plan,
        );
        _activeTransitionPlanSubject.add(outcome.plan);
        _publishLockedSolsticeTelemetry(
          outcome: outcome,
          trackA: trackA,
          trackB: trackB,
          durationAMs: durA,
          prepGen: prepGen,
        );
      }
    } catch (_) {
      if (isStillActive() && !cancelToken.isCancelled) {
        _solsticeEngine.setSmoothFade(
          reason: 'PREP_ERR',
          diagnosticGen: prepGen,
          remainingSec: remSec,
        );
      }
    } finally {
      if (_activeWarmupPrepGen == prepGen) {
        _activeWarmupPrepGen = null;
      }
      if (isStillActive()) {
        _cancelSolsticeAnalyzingWatchdog();
        if (!cancelToken.isCancelled &&
            _solsticeEngine.currentStatus.state ==
                SolsticeStatusState.analyzing) {
          if (_effectiveNextTrack() == null) {
            _solsticeEngine.markReady(diagnosticGen: prepGen);
          } else {
            _solsticeEngine.setSmoothFade(
              reason: 'SETTLED_FALLBACK',
              diagnosticGen: prepGen,
              remainingSec: remSec,
            );
          }
        }
      }
    }
  }

  Future<OsmosisTransitionPlan> _buildOsmosisOnlyFallbackPlan({
    required Track trackA,
    required ResolvedStream streamA,
    required Track trackB,
    required int durA,
    required int durB,
  }) async {
    final prefs = _transitionPrefsSubject.value;
    final metricsA = _trackMetricsProvider != null
        ? await _trackMetricsProvider(trackA, streamA)
        : OsmosisTrackMetrics(
            trackId: trackA.id,
            durationMs: durA,
            album: trackA.album,
          );
    final metricsB = OsmosisTrackMetrics(
      trackId: trackB.id,
      durationMs: durB,
      album: trackB.album,
    );
    final isSameAlbumSeq = OsmosisTransitionEngine.isSequentialAlbumTransition(
      trackA,
      trackB,
      isShuffled: _shuffleSubject.value,
    );
    final osmosisFallback = await OsmosisTransitionEngine.analyzeAsync(
      OsmosisAnalysisInput(
        trackA: metricsA,
        trackB: metricsB,
        mode: TransitionMode.osmosis,
        timedCrossfadeSeconds: prefs.clampedTimedSeconds,
        sameAlbumConsecutive: isSameAlbumSeq,
      ),
    );
    if (osmosisFallback.useCrossfade ||
        osmosisFallback.reason == OsmosisPlanReason.doNoHarmTrackTooShort ||
        osmosisFallback.reason == OsmosisPlanReason.doNoHarmEarlySilence ||
        osmosisFallback.reason == OsmosisPlanReason.doNoHarmVocalCollision) {
      return osmosisFallback;
    }
    return OsmosisTransitionEngine.analyze(
      OsmosisAnalysisInput(
        trackA: metricsA,
        trackB: metricsB,
        mode: TransitionMode.timed,
        timedCrossfadeSeconds: prefs.clampedTimedSeconds,
      ),
    );
  }

  Future<void> _prepareStandbyForNextTrack(
    int generation, {
    bool allowLocalCrossfade = false,
    bool skipSolsticeOnnx = false,
    int? maxOverlapBudgetMs,
  }) async {
    final standby = _standbyPlayer;
    if (standby == null ||
        _transitionPrefsSubject.value.mode == TransitionMode.off ||
        _isEndOfTrackSleepActive ||
        _standbyPreparingForGen ||
        _fadeOutActive ||
        _crossfadeActive ||
        !hasNext ||
        generation != _loadGeneration) {
      return;
    }

    final initialRemaining = _effectiveRemainingMs();
    if (initialRemaining < 4000) {
      _standbySkippedGen = generation;
      return;
    }

    final nextIndex = _currentIndex + 1;
    final trackA = currentTrack;
    final streamA = _currentResolvedStream;
    if (trackA == null || streamA == null || nextIndex >= _queueTracks.length) {
      return;
    }

    final trackB = _queueTracks[nextIndex];
    final planSerial = ++_standbyPlanSerial;
    final prepGen = _prepGeneration;
    final cancelToken = _prepCancelToken ??= CancelToken();
    _standbyPreparingForGen = true;
    _cancelStandbyPauseInvalidate();
    try {
      final activeMode = _transitionPrefsSubject.value.mode;
      final effectiveAllowLocal =
          allowLocalCrossfade || activeMode == TransitionMode.solstice;
      final isLocalB = await _isTrackLocalOrDownloaded(trackB);
      if (planSerial != _standbyPlanSerial ||
          prepGen != _prepGeneration ||
          cancelToken.isCancelled ||
          generation != _loadGeneration ||
          !hasNext ||
          _queueTracks[_currentIndex + 1].id != trackB.id) {
        return;
      }
      final xfadeEnabled = activeMode != TransitionMode.off;
      if (isLocalB && xfadeEnabled && !effectiveAllowLocal) {
        await _stopStandbyDeck();
        return;
      }

      final resolvedB = await _streamResolver.resolve(
        trackB,
        cancelToken: cancelToken,
      );
      if (planSerial != _standbyPlanSerial ||
          prepGen != _prepGeneration ||
          cancelToken.isCancelled ||
          generation != _loadGeneration ||
          !hasNext ||
          _queueTracks[_currentIndex + 1].id != trackB.id) {
        return;
      }
      if (resolvedB == null) {
        _standbySkippedGen = generation;
        return;
      }
      if (_isResolvedStreamLocalFile(trackB, resolvedB) &&
          xfadeEnabled &&
          !effectiveAllowLocal) {
        await _stopStandbyDeck();
        return;
      }

      final liveRemaining = _effectiveRemainingMs();
      if (liveRemaining < 4000) {
        _standbySkippedGen = generation;
        return;
      }
      final effectiveSkipOnnx =
          skipSolsticeOnnx ||
          (activeMode == TransitionMode.solstice &&
              liveRemaining < 12000 &&
              !_solsticeEngine.hasCachedProfile(trackB.id));
      final effectiveBudgetMs = maxOverlapBudgetMs ??
          (effectiveSkipOnnx ? math.max(1500, liveRemaining - 1000) : null);

      var plan = await _buildTransitionPlan(
        trackA: trackA,
        streamA: streamA,
        trackB: trackB,
        streamB: resolvedB,
        skipSolsticeOnnx: effectiveSkipOnnx,
        cancelToken: cancelToken,
      );
      if (effectiveBudgetMs != null &&
          plan.useCrossfade &&
          plan.overlapMs > effectiveBudgetMs) {
        final clampedOverlap = math.max(1000, effectiveBudgetMs);
        plan = OsmosisTransitionPlan(
          useCrossfade: true,
          reason: plan.reason,
          overlapMs: clampedOverlap,
          startOffsetBeforeEndMs: math.min(
            plan.startOffsetBeforeEndMs,
            clampedOverlap,
          ),
          trackBEntryOffsetMs: plan.trackBEntryOffsetMs,
          trackBRateNudge: plan.trackBRateNudge,
          bpmA: plan.bpmA,
          bpmB: plan.bpmB,
          harmonicRatio: plan.harmonicRatio,
          outroVocalRatio: plan.outroVocalRatio,
          introVocalRatio: plan.introVocalRatio,
        );
      }

      if (planSerial != _standbyPlanSerial ||
          prepGen != _prepGeneration ||
          cancelToken.isCancelled ||
          generation != _loadGeneration ||
          !hasNext ||
          _queueTracks[_currentIndex + 1].id != trackB.id) {
        return;
      }

      final nextItem = await _toMediaItem(trackB);
      if (planSerial != _standbyPlanSerial ||
          prepGen != _prepGeneration ||
          cancelToken.isCancelled ||
          generation != _loadGeneration ||
          !hasNext ||
          _queueTracks[_currentIndex + 1].id != trackB.id) {
        return;
      }

      await standby.setVolume(0.0);
      await standby.setResolvedSource(
        resolvedB,
        mediaItem: nextItem,
        initialPosition: Duration(milliseconds: plan.trackBEntryOffsetMs),
      );
      if (planSerial != _standbyPlanSerial ||
          prepGen != _prepGeneration ||
          cancelToken.isCancelled ||
          generation != _loadGeneration ||
          !hasNext ||
          _queueTracks[_currentIndex + 1].id != trackB.id) {
        await standby.stop();
        return;
      }
      await _applyEffectsToDeck(standby, applySpeed: false);
      final allowStretch = (_basePlaybackSpeed - 1.0).abs() <= 0.005;
      final nudgeSpeed = allowStretch
          ? (_basePlaybackSpeed * plan.trackBRateNudge).clamp(0.5, 2.0)
          : _basePlaybackSpeed;
      await standby.setSpeed(nudgeSpeed);

      _preparedStandby = _PreparedStandbyDeck(
        sourceGeneration: generation,
        nextIndex: _currentIndex + 1,
        nextTrack: trackB,
        resolved: resolvedB,
        mediaItem: nextItem,
        plan: plan,
      );
      _activeTransitionPlanSubject.add(plan);
    } catch (_) {
      // Leave standby clear so Track B falls back cleanly to standard load.
    } finally {
      if (planSerial == _standbyPlanSerial) {
        _standbyPreparingForGen = false;
      }
    }
  }

  Future<void> _replanPreparedStandby() async {
    final prepared = _preparedStandby;
    final trackA = currentTrack;
    final streamA = _currentResolvedStream;
    final standby = _standbyPlayer;
    if (prepared == null ||
        trackA == null ||
        streamA == null ||
        standby == null) {
      return;
    }
    final prepGen = _prepGeneration;
    final cancelToken = _resetPrepCancelToken();
    final plan = await _buildTransitionPlan(
      trackA: trackA,
      streamA: streamA,
      trackB: prepared.nextTrack,
      streamB: prepared.resolved,
      cancelToken: cancelToken,
    );
    if (prepared.sourceGeneration != _loadGeneration ||
        prepGen != _prepGeneration ||
        cancelToken.isCancelled) {
      return;
    }
    final allowStretch = (_basePlaybackSpeed - 1.0).abs() <= 0.005;
    await standby.setSpeed(
      allowStretch
          ? (_basePlaybackSpeed * plan.trackBRateNudge).clamp(0.5, 2.0)
          : _basePlaybackSpeed,
    );
    _preparedStandby = _PreparedStandbyDeck(
      sourceGeneration: prepared.sourceGeneration,
      nextIndex: prepared.nextIndex,
      nextTrack: prepared.nextTrack,
      resolved: prepared.resolved,
      mediaItem: prepared.mediaItem,
      plan: plan,
    );
    _activeTransitionPlanSubject.add(plan);
  }

  Future<OsmosisTransitionPlan> _buildTransitionPlan({
    required Track trackA,
    required ResolvedStream streamA,
    required Track trackB,
    required ResolvedStream streamB,
    bool skipSolsticeOnnx = false,
    CancelToken? cancelToken,
  }) async {
    final prefs = _transitionPrefsSubject.value;

    final durA = _player.duration?.inMilliseconds ?? trackA.durationMs;
    final durB = trackB.durationMs;

    final metricsA = _trackMetricsProvider != null
        ? await _trackMetricsProvider(trackA, streamA)
        : OsmosisTrackMetrics(
            trackId: trackA.id,
            durationMs: durA,
            album: trackA.album,
          );
    final metricsB = _trackMetricsProvider != null
        ? await _trackMetricsProvider(trackB, streamB)
        : OsmosisTrackMetrics(
            trackId: trackB.id,
            durationMs: durB,
            album: trackB.album,
          );

    final isSameAlbumSeq = OsmosisTransitionEngine.isSequentialAlbumTransition(
      trackA,
      trackB,
      isShuffled: _shuffleSubject.value,
    );
    final input = OsmosisAnalysisInput(
      trackA: metricsA,
      trackB: metricsB,
      mode: (prefs.mode == TransitionMode.solstice && skipSolsticeOnnx)
          ? TransitionMode.osmosis
          : prefs.mode,
      timedCrossfadeSeconds: prefs.clampedTimedSeconds,
      sameAlbumConsecutive: isSameAlbumSeq,
    );
    if (prefs.mode == TransitionMode.off || isSameAlbumSeq) {
      return OsmosisTransitionEngine.analyze(input);
    }
    if (prefs.mode == TransitionMode.solstice && !skipSolsticeOnnx) {
      final cachedPlan = _cachedEarlySolsticePlan;
      if (cachedPlan != null &&
          cachedPlan.prepGen == _prepGeneration &&
          cachedPlan.trackAId == trackA.id &&
          cachedPlan.trackBId == trackB.id) {
        return cachedPlan.plan;
      }
      final osmosisFallback = await OsmosisTransitionEngine.analyzeAsync(
        OsmosisAnalysisInput(
          trackA: metricsA,
          trackB: metricsB,
          mode: TransitionMode.osmosis,
          timedCrossfadeSeconds: prefs.clampedTimedSeconds,
          sameAlbumConsecutive: isSameAlbumSeq,
        ),
      );
      final equalPowerFallback = osmosisFallback.useCrossfade
          ? osmosisFallback
          : (osmosisFallback.reason == OsmosisPlanReason.doNoHarmTrackTooShort ||
                    osmosisFallback.reason ==
                        OsmosisPlanReason.doNoHarmEarlySilence ||
                    osmosisFallback.reason ==
                        OsmosisPlanReason.doNoHarmVocalCollision
                ? osmosisFallback
                : OsmosisTransitionEngine.analyze(
                    OsmosisAnalysisInput(
                      trackA: metricsA,
                      trackB: metricsB,
                      mode: TransitionMode.timed,
                      timedCrossfadeSeconds: prefs.clampedTimedSeconds,
                    ),
                  ));
      final activeGen = _loadGeneration;
      final activePrep = _prepGeneration;
      final remMs = durA > 0 ? math.max(0, durA - _player.position.inMilliseconds) : 0;
      final remSec = durA > 0 ? (remMs / 1000).round() : null;
      final guardrail = await _evaluateSolsticeGuardrail(
        trackA: trackA,
        trackB: trackB,
        streamA: streamA,
        streamB: streamB,
      );
      if (guardrail != null) {
        _clearSolsticeMixTelemetry();
        _solsticeEngine.updateTrace(
          gen: activePrep,
          stage: SolsticeDiagnosticStage.done,
          remainingSec: remSec,
        );
        _solsticeEngine.setSmoothFade(
          reason: guardrail,
          diagnosticGen: activePrep,
          remainingSec: remSec,
        );
        return equalPowerFallback;
      }
      final remainingBudget = durA > 0
          ? math.min(22000, math.max(4000, remMs - 3000))
          : 22000;
      final outcome = await _solsticeEngine.planTransition(
        trackA: trackA,
        streamA: streamA,
        trackB: trackB,
        streamB: streamB,
        durationAMs: durA,
        durationBMs: durB,
        fallbackPlan: equalPowerFallback,
        wallClockDeadline: Duration(milliseconds: remainingBudget),
        cancelToken: cancelToken,
        diagnosticGen: activePrep,
        remainingSec: remSec,
        isGenerationActive: () =>
            !_disposed &&
            activeGen == _loadGeneration &&
            activePrep == _prepGeneration,
      );
      if (activeGen == _loadGeneration && activePrep == _prepGeneration) {
        _cachedEarlySolsticePlan = (
          prepGen: activePrep,
          trackAId: trackA.id,
          trackBId: trackB.id,
          plan: outcome.plan,
        );
        _publishLockedSolsticeTelemetry(
          outcome: outcome,
          trackA: trackA,
          trackB: trackB,
          durationAMs: durA,
          prepGen: activePrep,
        );
      }
      return outcome.plan;
    }
    return OsmosisTransitionEngine.analyzeAsync(input);
  }

  void _startCrossfadeToStandby(_PreparedStandbyDeck prepared) {
    final standby = _standbyPlayer;
    if (standby == null || _crossfadeActive || _promotingStandby) return;
    if (prepared.sourceGeneration != _loadGeneration) return;
    if (_audioSessionSetup.isCallOrCommunicationActive || !_intendedPlaying) {
      return;
    }

    // Back-to-back overlap guard: ensure any prior fading deck is dead first.
    final priorFading = _fadingOutDeck;
    _fadeOutTimer?.cancel();
    _fadeOutTimer = null;
    _crossfadeTimer?.cancel();
    _crossfadeTimer = null;
    _fadingOutDeck = null;
    _fadeOutActive = false;
    if (priorFading != null && !identical(priorFading, standby)) {
      unawaited(() async {
        try {
          await priorFading.stop();
          await priorFading.setVolume(_volume);
          await priorFading.setSpeed(_basePlaybackSpeed);
        } catch (_) {}
      }());
    }

    final overlapMs = math.max(500, prepared.plan.overlapMs);
    const stepMs = 50;

    // EARLY HANDOFF: immediately flush Track A telemetry, flip primary/standby roles
    // so Track B is the active `_player`, and promote UI/media/queue state ONCE.
    _promotingStandby = true;
    _cancelStandbyPauseInvalidate();
    _flushActiveTrackTelemetry(completedNaturally: true);
    _speedGlideTimer?.cancel();
    _speedGlideTimer = null;

    final outgoingDeck = _player;
    _activeIsPrimary = !_activeIsPrimary;
    _fadingOutDeck = outgoingDeck;
    _fadeOutActive = true;
    _crossfadeActive = true;
    _fadeOutElapsedMs = 0;
    _fadeOutDurationMs = overlapMs;
    _intendedPlaying = true;

    _preparedStandby = null;
    _standbyPreparingForGen = false;
    _standbySkippedGen = -1;
    _standbyPlanSerial++;
    _prepGeneration++;
    _prepCancelToken?.cancel('Promoted on overlap start');
    _prepCancelToken = null;

    final handoffGen = ++_loadGeneration;
    _activeLoadCancelToken?.cancel('Promoted on overlap start');
    final loadCancelToken = CancelToken();
    _activeLoadCancelToken = loadCancelToken;

    _recoveryAttempt = 0;
    _stallRecoveryAttempts = 0;
    _retriedSameSource = false;
    _recovering = false;
    _stallRecovering = false;
    _prefetchedNextForGen = false;
    _solsticePreanalyzedForGen = false;
    _activeWarmupPrepGen = null;
    _cachedEarlySolsticePlan = null;
    _clearSolsticeMixTelemetry();
    _completionHandledForGen = false;
    _historyRecordedForGen = false;
    _excludedSourcesForTrack.clear();

    if (_currentIndex >= 0 && prepared.nextIndex > _currentIndex) {
      _userQueueCount = math.max(
        0,
        _userQueueCount - (prepared.nextIndex - _currentIndex),
      );
    }

    _currentResolvedStream = prepared.resolved;
    _currentResolvedStreamSubject.add(prepared.resolved);
    _currentIndex = prepared.nextIndex;
    _activeEngagedTrack = prepared.nextTrack;
    _activeEngagedDurationMs = prepared.nextTrack.durationMs;
    _maxObservedPosMs = prepared.plan.trackBEntryOffsetMs;
    _lastStablePositionMs = prepared.plan.trackBEntryOffsetMs;
    if (prepared.plan.trackBEntryOffsetMs > 0) {
      _markExpectedSeek(_lastStablePositionMs);
    } else {
      _explicitSeekGraceUntilEpochMs = 0;
    }

    _currentIndexSubject.add(_currentIndex);
    _currentTrackSubject.add(prepared.nextTrack);
    _schedulePersistPlaybackSession();

    final promotedDuration =
        _player.duration ??
        (prepared.nextTrack.durationMs > 0
            ? Duration(milliseconds: prepared.nextTrack.durationMs)
            : null);
    final promotedItem =
        (promotedDuration != null &&
            promotedDuration > Duration.zero &&
            (prepared.mediaItem.duration == null ||
                prepared.mediaItem.duration! <= Duration.zero))
        ? prepared.mediaItem.copyWith(duration: promotedDuration)
        : prepared.mediaItem;
    mediaItem.add(promotedItem);
    _updateProtectedCacheTracks();
    unawaited(_syncCurrentTrackLiked(prepared.nextTrack));

    if (!_positionController.isClosed) {
      _positionController.add(_player.position);
    }
    if (!_durationController.isClosed) {
      _durationController.add(promotedDuration);
    }

    // Start Track B cleanly at initial fade-in gain + appropriate speed.
    final allowStretch = (_basePlaybackSpeed - 1.0).abs() <= 0.005;
    final isSolsticeTempoGlide =
        allowStretch &&
        (prepared.plan.reason == OsmosisPlanReason.solsticeBeatVocalAligned ||
            prepared.plan.reason == OsmosisPlanReason.solsticeVocalPhaseMix) &&
        (prepared.plan.trackBRateNudge - 1.0).abs() > 0.005;

    unawaited(_player.setVolume(0.0));
    if (!allowStretch) {
      unawaited(_player.setSpeed(_basePlaybackSpeed));
    }
    unawaited(_player.play());

    _publishPlaybackState(processingStateOverride: AudioProcessingState.ready);
    _promotingStandby = false;

    unawaited(
      _recordPlayHistorySafe(
        prepared.nextTrack,
        onlyIfAutoPlay: true,
      ),
    );
    if (!prepared.resolved.isLocal) {
      unawaited(
        _cacheManager.cacheStreamInBackground(
          prepared.nextTrack,
          prepared.resolved,
        ),
      );
    }
    unawaited(
      _setupSponsorBlockForTrack(
        prepared.nextTrack,
        prepared.resolved,
        handoffGen,
        loadCancelToken,
      ),
    );

    var lastGainA = -1.0;
    var lastGainB = -1.0;
    _fadeOutTimer = Timer.periodic(
      const Duration(milliseconds: stepMs),
      (timer) {
        final fading = _fadingOutDeck;
        if (!_fadeOutActive ||
            fading == null ||
            handoffGen != _loadGeneration) {
          timer.cancel();
          _fadeOutTimer = null;
          return;
        }
        // Pause / Play / AudioFocus freezes fade progress in place (no wall-clock drift).
        if (!_intendedPlaying || !_player.playing) {
          return;
        }
        _fadeOutElapsedMs += stepMs;
        final t = (_fadeOutElapsedMs / math.max(1, _fadeOutDurationMs))
            .clamp(0.0, 1.0);
        if (t >= 1.0) {
          timer.cancel();
          _fadeOutTimer = null;
          unawaited(_finishEarlyHandoffFade(
            expectedGen: handoffGen,
            isSolsticeTempoGlide: isSolsticeTempoGlide,
            startRateNudge: prepared.plan.trackBRateNudge,
          ));
          return;
        }
        final gainA =
            OsmosisTransitionPlan.equalPowerOutGain(t) *
            _volume *
            _sleepFadeMultiplier;
        final gainB =
            OsmosisTransitionPlan.equalPowerInGain(t) *
            _volume *
            _sleepFadeMultiplier;
        if (lastGainA < 0 || (gainA - lastGainA).abs() >= 0.01) {
          lastGainA = gainA;
          unawaited(fading.setVolume(gainA));
        }
        if (lastGainB < 0 || (gainB - lastGainB).abs() >= 0.01) {
          lastGainB = gainB;
          unawaited(_player.setVolume(gainB));
        }
      },
    );
  }

  Future<void> _finishEarlyHandoffFade({
    required int expectedGen,
    required bool isSolsticeTempoGlide,
    required double startRateNudge,
  }) async {
    await _stopFadingOutDeck();
    if (expectedGen != _loadGeneration) return;
    if (isSolsticeTempoGlide && (_basePlaybackSpeed - 1.0).abs() <= 0.005) {
      _scheduleSpeedGlideToBase(
        expectedGeneration: expectedGen,
        startRateNudge: startRateNudge,
      );
    } else {
      await _player.setSpeed(_basePlaybackSpeed);
      if (_transitionPrefsSubject.value.mode == TransitionMode.solstice) {
        _beginSolsticeAnalyzingState();
      }
    }
    if (hasNext &&
        !_jamModeActive &&
        _repeatModeSubject.value != MeloRepeatMode.one) {
      _warmUpcomingNextTrack();
    }
  }

  Future<void> _stopFadingOutDeck() async {
    _fadeOutTimer?.cancel();
    _fadeOutTimer = null;
    _crossfadeTimer?.cancel();
    _crossfadeTimer = null;
    _fadeOutActive = false;
    _crossfadeActive = false;
    _fadeOutElapsedMs = 0;
    _fadeOutDurationMs = 0;
    final fading = _fadingOutDeck;
    _fadingOutDeck = null;
    if (fading != null) {
      try {
        await fading.stop();
        await fading.setVolume(_volume);
        await fading.setSpeed(_basePlaybackSpeed);
      } catch (_) {}
    }
    try {
      await _player.setVolume((_volume * _sleepFadeMultiplier).clamp(0.0, 1.0));
    } catch (_) {}
  }

  Future<void> _promoteStandbyDeck() async {
    final prepared = _preparedStandby;
    if (prepared == null || _standbyPlayer == null || _promotingStandby) return;
    if (prepared.sourceGeneration != _loadGeneration) return;
    _startCrossfadeToStandby(prepared);
    await _stopFadingOutDeck();
  }

  Future<void> _stopStandbyDeck() async {
    if (_fadeOutActive) {
      await _stopFadingOutDeck();
      return;
    }
    final standby = _standbyPlayer;
    if (standby == null) return;
    try {
      await standby.stop();
      await standby.setVolume(_volume);
      await standby.setSpeed(_basePlaybackSpeed);
    } catch (_) {}
  }

  Future<void> _cancelUpcomingPrepOnly({String reason = 'Queue changed'}) async {
    _prepGeneration++;
    _standbyPlanSerial++;
    _prepCancelToken?.cancel(reason);
    _prepCancelToken = null;
    _standbyPreparingForGen = false;
    _prefetchedNextForGen = false;
    _solsticePreanalyzedForGen = false;
    _activeWarmupPrepGen = null;
    _cachedEarlySolsticePlan = null;
    _clearSolsticeMixTelemetry();
    _standbySkippedGen = -1;
    final hadPrepared = _preparedStandby != null;
    _preparedStandby = null;
    if (!_fadeOutActive && !_crossfadeActive && hadPrepared) {
      await _stopStandbyDeck();
    } else if (!_fadeOutActive && !_crossfadeActive) {
      final standby = _standbyPlayer;
      if (standby != null) {
        try {
          await standby.stop();
          await standby.setVolume(_volume);
          await standby.setSpeed(_basePlaybackSpeed);
        } catch (_) {}
      }
    }
  }

  Future<void> _cancelStandbyAndCrossfade() async {
    await _stopFadingOutDeck();
    await _cancelUpcomingPrepOnly(reason: 'Crossfade & standby cancelled');
    try {
      await _player.setVolume(_volume);
      await _player.setSpeed(_basePlaybackSpeed);
    } catch (_) {}
  }

  void _cancelStandbyPauseInvalidate() {
    _standbyPauseInvalidateTimer?.cancel();
    _standbyPauseInvalidateTimer = null;
  }

  Future<void> _handleTrackCompleted() async {
    if (_intendedPlaying) {
      _cancelStandbyPauseInvalidate();
    }
    if (_crossfadeActive &&
        _preparedStandby != null &&
        _preparedStandby!.sourceGeneration == _loadGeneration &&
        hasNext &&
        _preparedStandby!.nextIndex == _currentIndex + 1 &&
        _preparedStandby!.nextTrack.id == _queueTracks[_currentIndex + 1].id) {
      await _promoteStandbyDeck();
      return;
    }
    if (_completionHandledForGen) return;
    _completionHandledForGen = true;
    final finished = currentTrack;
    if (finished == null) return;

    if (_jamModeActive) {
      await _jamCallbacks.onTrackEnded?.call(finished);
      return;
    }

    if (_repeatModeSubject.value == MeloRepeatMode.one) {
      _completionHandledForGen = false;
      _intendedPlaying = true;
      await _cancelStandbyAndCrossfade();
      _markExpectedSeek(0);
      await _player.seek(Duration.zero);
      await _player.play();
      return;
    }

    if (_sleepTimerSubject.value.isActive &&
        _sleepTimerSubject.value.mode == SleepTimerMode.endOfTrack) {
      await _completeEndOfTrackSleepTimer();
      return;
    }

    if (_onBeforeTrackAdvance != null && await _onBeforeTrackAdvance!()) {
      return;
    }

    // Gapless instant promotion ONLY if standby still matches the LIVE queue[next].
    final prepared = _preparedStandby;
    if (hasNext &&
        prepared != null &&
        prepared.sourceGeneration == _loadGeneration &&
        _standbyPlayer != null &&
        prepared.nextIndex == _currentIndex + 1 &&
        prepared.nextTrack.id == _queueTracks[_currentIndex + 1].id) {
      _intendedPlaying = true;
      await _promoteStandbyDeck();
      return;
    } else if (prepared != null) {
      await _cancelStandbyAndCrossfade();
    }

    if (hasNext) {
      await skipToNext();
    } else if (_repeatModeSubject.value == MeloRepeatMode.all &&
        _queueTracks.isNotEmpty) {
      await _loadAndPlayAtIndex(0, autoPlay: true);
    } else if (isAutoplayEnabled &&
        _autoplayFetcher != null &&
        !_isOfflineMode()) {
      await maybePopulateAutoplay(seedTrack: finished);
      if (hasNext) {
        await skipToNext();
      } else {
        _flushActiveTrackTelemetry(completedNaturally: true);
        _intendedPlaying = false;
        _publishPlaybackState(
          processingStateOverride: AudioProcessingState.completed,
        );
      }
    } else {
      _flushActiveTrackTelemetry(completedNaturally: true);
      _intendedPlaying = false;
      _publishPlaybackState(
        processingStateOverride: AudioProcessingState.completed,
      );
    }
  }

  /// Reverts a SponsorBlock skip and seeks back to the segment start.
  Future<void> undoSponsorSkip(String uuid) async {
    final startMs = _sponsorBlockService.undoSkip(uuid);
    if (startMs != null) {
      await seek(Duration(milliseconds: startMs));
    }
  }

  void _updateCurrentTrackDuration(Track track, Duration liveDuration) {
    if (liveDuration <= Duration.zero || track.durationMs > 0) return;
    if (_currentIndex >= 0 &&
        _currentIndex < _queueTracks.length &&
        _queueTracks[_currentIndex].id == track.id) {
      final updatedTrack = track.copyWith(
        durationMs: liveDuration.inMilliseconds,
      );
      final mutableQueue = List<Track>.from(_queueTracks);
      mutableQueue[_currentIndex] = updatedTrack;
      _queueTracks = List<Track>.unmodifiable(mutableQueue);
      _queueTracksSubject.add(_queueTracks);
      _currentTrackSubject.add(updatedTrack);
      _activeEngagedDurationMs = updatedTrack.durationMs;
      unawaited(_tracksDao.upsertTrack(updatedTrack).catchError((_) {}));
    }
  }

  void _updateProtectedCacheTracks() {
    final activeId = currentTrack?.id;
    final nextId = hasNext ? _queueTracks[_currentIndex + 1].id : null;
    _cacheManager.setProtectedTracks(
      activeTrackId: activeId,
      nextTrackId: nextId,
    );
  }

  Future<MediaItem> _toMediaItem(Track track) async {
    Uri? artUri;
    final offlineCoverPath = _cacheManager.lookupLocalCoverPath(track.id);
    if (offlineCoverPath != null && offlineCoverPath.isNotEmpty) {
      artUri = Uri.file(offlineCoverPath);
    } else {
      final cachedPath = await _cacheManager.getCachedArtworkPath(track.id);
      if (cachedPath != null) {
        artUri = Uri.file(cachedPath);
      } else if (track.artworkUrl != null &&
          track.artworkUrl!.trim().isNotEmpty) {
        artUri = Uri.tryParse(track.artworkUrl!.trim());
      } else {
        final fallback = fallbackYouTubeArtworkUrl(track);
        if (fallback != null) {
          artUri = Uri.tryParse(fallback);
        }
      }
    }

    return MediaItem(
      id: track.id,
      title: track.title,
      artist: track.artist,
      album: track.album,
      duration: track.durationMs > 0
          ? Duration(milliseconds: track.durationMs)
          : null,
      artUri: artUri,
      extras: <String, dynamic>{
        'source': track.source,
        'sourceId': track.sourceId,
      },
    );
  }

  Future<void> _syncMediaQueue(List<Track> tracks) async {
    final window = BoundedQueuePlanner.buildMediaSessionSlice(
      tracks,
      _currentIndex,
    );
    _syncedMediaWindowStart = window.startIndex;
    _syncedMediaWindowEnd = window.endExclusive;
    final items = <MediaItem>[];
    for (final track in window.tracks) {
      items.add(await _toMediaItem(track));
    }
    queue.add(items);
  }

  void _publishPlaybackState({
    AudioProcessingState? processingStateOverride,
    Duration? updatePositionOverride,
  }) {
    final physicalPlaying = _player.playing;
    // Keep the foreground service alive while a track is loading, switching,
    // or recovering from a stall. `androidStopForegroundOnPause: true` would
    // otherwise demote the service and Android could not re-promote it in the
    // background.
    final isPlaying = physicalPlaying || _intendedPlaying;
    if (isPlaying) {
      _cancelStandbyPauseInvalidate();
    }
    final isLocal = _isCurrentPlaybackLocal();
    final rawProcessing =
        processingStateOverride ??
        switch (_player.processingState) {
          ProcessingState.idle => AudioProcessingState.idle,
          ProcessingState.buffering => AudioProcessingState.buffering,
          ProcessingState.ready => AudioProcessingState.ready,
          ProcessingState.completed => AudioProcessingState.completed,
          ProcessingState.loading => AudioProcessingState.loading,
        };
    final effectiveRawProcessing = (_pendingLazyRestore && !physicalPlaying)
        ? AudioProcessingState.ready
        : rawProcessing;
    var mappedProcessing =
        (isLocal && isPlaying && effectiveRawProcessing == AudioProcessingState.loading)
        ? AudioProcessingState.ready
        : effectiveRawProcessing;
    if (_intendedPlaying &&
        (_recovering ||
            _stallRecovering ||
            _crossfadeActive ||
            _promotingStandby ||
            mappedProcessing == AudioProcessingState.idle) &&
        mappedProcessing != AudioProcessingState.ready &&
        mappedProcessing != AudioProcessingState.completed) {
      mappedProcessing = AudioProcessingState.buffering;
    }

    final liveDuration =
        _player.duration ??
        (currentTrack != null && currentTrack!.durationMs > 0
            ? Duration(milliseconds: currentTrack!.durationMs)
            : null);
    final effectiveSpeed = isPlaying
        ? (_player.speed > 0 ? _player.speed : _basePlaybackSpeed)
        : 0.0;
    final pos =
        updatePositionOverride ??
        (_pendingLazyRestore ? _pendingRestorePosition : _player.position);
    _lastPublishedPlaybackPosMs = pos.inMilliseconds;
    final effectiveBuffered = isLocal
        ? (liveDuration ?? pos)
        : _player.bufferedPosition;

    playbackState.add(
      PlaybackState(
        controls: [
          MediaControl(
            androidIcon: _isCurrentLiked
                ? 'drawable/ic_heart_filled'
                : 'drawable/ic_heart_outline',
            label: _isCurrentLiked ? 'Liked' : 'Like',
            action: MediaAction.custom,
            customAction: const CustomMediaAction(name: 'toggle_like'),
          ),
          MediaControl.skipToPrevious,
          if (isPlaying) MediaControl.pause else MediaControl.play,
          MediaControl.skipToNext,
        ],
        systemActions: const {
          MediaAction.seek,
          MediaAction.seekForward,
          MediaAction.seekBackward,
        },
        androidCompactActionIndices: const [1, 2, 3],
        processingState: mappedProcessing,
        playing: isPlaying,
        updatePosition: pos,
        bufferedPosition: effectiveBuffered,
        speed: effectiveSpeed,
        queueIndex: _currentIndex >= 0 ? _currentIndex : null,
      ),
    );
  }

  Stream<bool> get currentLikedStream => _currentLikedSubject.stream;
  bool get isCurrentLiked => _isCurrentLiked;

  void setCurrentTrackLiked(bool liked) {
    if (_isCurrentLiked == liked) return;
    _isCurrentLiked = liked;
    _currentLikedSubject.add(liked);
    _publishPlaybackState();
  }

  Future<void> _syncCurrentTrackLiked(Track? track) async {
    if (track == null) {
      setCurrentTrackLiked(false);
      return;
    }
    try {
      final liked = await _libraryDao.isFavorite(track.id);
      if (currentTrack?.id == track.id) {
        setCurrentTrackLiked(liked);
      }
    } catch (_) {}
  }

  Future<bool> toggleCurrentFavorite() async {
    final track = currentTrack;
    if (track == null) return false;
    final nextLiked = await _libraryDao.ensureTrackAndToggleFavorite(track);
    if (nextLiked && _recommendationEngine != null) {
      unawaited(
        _recommendationEngine!.recordPositiveSignal(track, eventType: 'liked'),
      );
    }
    if (currentTrack?.id == track.id) {
      setCurrentTrackLiked(nextLiked);
    }
    return nextLiked;
  }

  @override
  Future<dynamic> customAction(
    String name, [
    Map<String, dynamic>? extras,
  ]) async {
    if (name == 'toggle_like') {
      return toggleCurrentFavorite();
    }
    return super.customAction(name, extras);
  }

  /// Resolves [source] while keeping the current track playing smoothly, then
  /// swaps the stream seamlessly at the exact active timestamp.
  Future<bool> switchAudioSource(AudioSourcePreference source) async {
    final track = currentTrack;
    if (track == null) return false;
    final gen = _loadGeneration;
    final cancelToken = CancelToken();

    try {
      final resolved = await _streamResolver.resolveForSource(
        track,
        source,
        cancelToken: cancelToken,
      );
      if (gen != _loadGeneration || currentTrack?.id != track.id) {
        return false;
      }
      if (resolved == null) {
        if (!_noticeController.isClosed) {
          _noticeController.add(
            "Couldn't switch source for this track — staying on current stream",
          );
        }
        return false;
      }

      final wasPlaying = _player.playing || _intendedPlaying;
      final currentPos = _player.position;
      final currentDur = _player.duration;
      final clampedPos = (currentDur != null &&
              currentDur > Duration.zero &&
              currentPos > currentDur)
          ? currentDur
          : currentPos;

      await _cancelStandbyAndCrossfade();
      if (gen != _loadGeneration) return false;

      _currentResolvedStream = resolved;
      _currentResolvedStreamSubject.add(resolved);
      final item = await _toMediaItem(track);
      if (gen != _loadGeneration) return false;
      mediaItem.add(item);

      final loadedDuration = await _player.setResolvedSource(
        resolved,
        mediaItem: item,
        initialPosition: clampedPos,
      );
      if (gen != _loadGeneration) return false;

      if (loadedDuration != null &&
          loadedDuration > Duration.zero &&
          clampedPos > loadedDuration) {
        await _player.seek(loadedDuration);
      }
      await _player.setVolume(_volume);
      await _applyEffectsToDeck(_player, applySpeed: true);
      if (wasPlaying) {
        _intendedPlaying = true;
        await _player.play();
      }
      _publishPlaybackState();
      return true;
    } catch (_) {
      if (!_noticeController.isClosed) {
        _noticeController.add(
          "Couldn't switch source for this track — staying on current stream",
        );
      }
      return false;
    }
  }

  @override
  Future<void> play() async {
    _audioSessionSetup.markUserPlayed();
    final canPlay = await _audioSessionSetup.ensureCanStartPlayback();
    if (!canPlay) {
      _intendedPlaying = false;
      _publishPlaybackState();
      return;
    }
    _intendedPlaying = true;
    await _restoreSleepFadeMultiplier(cancelActiveIfFading: true);
    _solsticeEngine.onPlaybackResumed();
    _cancelStandbyPauseInvalidate();
    if (_jamModeActive) {
      _jamCallbacks.onLocalTransportEvent?.call(
        'PLAY',
        position: _player.position,
        track: currentTrack,
      );
    }

    if (_pendingLazyRestore &&
        _queueTracks.isNotEmpty &&
        _currentIndex >= 0 &&
        _currentIndex < _queueTracks.length) {
      final resumePosition = _pendingRestorePosition;
      final index = _currentIndex;
      _pendingLazyRestore = false;
      _pendingRestorePosition = Duration.zero;
      _loadGeneration++;
      await _loadAndPlayAtIndex(
        index,
        autoPlay: true,
        initialPosition: resumePosition,
      );
      return;
    }

    await _player.play();
    final fading = _fadingOutDeck;
    if (_fadeOutActive && fading != null) {
      await fading.play();
    }
    final track = currentTrack;
    if (track != null && !_historyRecordedForGen) {
      unawaited(_recordPlayHistorySafe(track, onlyIfAutoPlay: true));
    }
  }

  @override
  Future<void> pause() => _pauseInternal(userInitiated: true);

  Future<void> _pauseInternal({required bool userInitiated}) async {
    if (userInitiated) {
      _audioSessionSetup.markUserPaused();
    }
    _intendedPlaying = false;
    _solsticeEngine.onPlaybackPaused();
    _bufferingSince = null;
    _clearMidSongStallTimer();
    final currentPos = _player.position;
    if (_jamModeActive) {
      _jamCallbacks.onLocalTransportEvent?.call(
        'PAUSE',
        position: currentPos,
        track: currentTrack,
      );
    }
    await _player.pause();
    unawaited(_pauseSolsticePcmTrackSafe());
    final fading = _fadingOutDeck;
    if (_fadeOutActive && fading != null) {
      await fading.pause();
    }
    final standby = _standbyPlayer;
    if (standby != null && !identical(standby, _player)) {
      try {
        await standby.pause();
      } catch (_) {}
    }
    _schedulePersistPlaybackSession();
    _cancelStandbyPauseInvalidate();
    _standbyPauseInvalidateTimer = Timer(
      _pauseCleanupDuration,
      () {
        _standbyPauseInvalidateTimer = null;
        if (_intendedPlaying ||
            _player.playing ||
            _recovering ||
            _stallRecovering ||
            _crossfadeActive ||
            _fadeOutActive ||
            _promotingStandby ||
            _midSongStallTimer != null) {
          return;
        }
        _standbyPlanSerial++;
        _prepGeneration++;
        _prepCancelToken?.cancel('Paused cleanup timeout');
        _prepCancelToken = null;
        _preparedStandby = null;
        unawaited(_stopStandbyDeck());
        unawaited(_audioSessionSetup.setActive(false));
        unawaited(persistPlaybackSessionNow());
      },
    );
  }

  @override
  Future<void> seek(Duration position) async {
    await _restoreSleepFadeMultiplier(cancelActiveIfFading: true);
    _markExpectedSeek(position.inMilliseconds);
    if (!_positionController.isClosed) {
      _positionController.add(position);
    }
    if (_pendingLazyRestore) {
      _pendingRestorePosition = position;
      _publishPlaybackState(
        processingStateOverride: AudioProcessingState.ready,
      );
      if (_jamModeActive) {
        _jamCallbacks.onLocalTransportEvent?.call(
          'SEEK',
          position: position,
          track: currentTrack,
        );
      }
      _schedulePersistPlaybackSession();
      return;
    }
    _publishPlaybackState();
    if (_jamModeActive) {
      _jamCallbacks.onLocalTransportEvent?.call(
        'SEEK',
        position: position,
        track: currentTrack,
      );
    }
    final wasFadingOrNudged =
        _fadeOutActive || (_player.speed - _basePlaybackSpeed).abs() > 0.005;
    _speedGlideTimer?.cancel();
    _speedGlideTimer = null;
    await _stopFadingOutDeck();
    if (wasFadingOrNudged) {
      await _player.setSpeed(_basePlaybackSpeed);
    }
    await _player.seek(position);
    if (!_positionController.isClosed) {
      _positionController.add(_player.position);
    }
    _publishPlaybackState();
    _schedulePersistPlaybackSession();

    // Seek backward / range-change guard: reset skipped flag and drop stale
    // standby if we sought back well outside the standby prebuffer window.
    final durMs = _player.duration?.inMilliseconds ?? (currentTrack?.durationMs ?? 0);
    final newRemainingMs = durMs > 0 ? math.max(0, durMs - position.inMilliseconds) : 999999;
    final window = _standbyWindows(_transitionPrefsSubject.value);
    if (newRemainingMs >= 4000) {
      _standbySkippedGen = -1;
    }
    if ((_preparedStandby != null || _standbyPreparingForGen) &&
        newRemainingMs > window.remoteWindowMs + 10000) {
      await _cancelUpcomingPrepOnly(reason: 'Sought backward outside window');
      _beginSolsticeAnalyzingState();
    }
    _maybeStartEarlySolsticeWarmup();
  }

  @override
  Future<void> skipToNext() async {
    await _restoreSleepFadeMultiplier(cancelActiveIfFading: true);
    if (_jamModeActive) {
      if (_jamCallbacks.onJamSkipNext != null) {
        await _jamCallbacks.onJamSkipNext!();
        return;
      }
      _jamCallbacks.onLocalControlBlocked?.call('skipToNext');
      return;
    }
    if (!hasNext) return;
    if (_isOfflineMode()) {
      for (var i = _currentIndex + 1; i < _queueTracks.length; i++) {
        if (await isTrackPlayableOffline(_queueTracks[i])) {
          await _loadAndPlayAtIndex(i, autoPlay: true);
          return;
        }
      }
      _intendedPlaying = false;
      await pause();
      if (!_noticeController.isClosed) {
        _noticeController.add('No downloaded tracks left in queue');
      }
      return;
    }
    await _loadAndPlayAtIndex(_currentIndex + 1, autoPlay: true);
  }

  @override
  Future<void> skipToPrevious() async {
    await _restoreSleepFadeMultiplier(cancelActiveIfFading: true);
    if (_jamModeActive) {
      _jamCallbacks.onLocalControlBlocked?.call('skipToPrevious');
      return;
    }
    if (_player.position > const Duration(seconds: 3)) {
      await seek(Duration.zero);
      return;
    }
    if (hasPrevious) {
      await _loadAndPlayAtIndex(_currentIndex - 1, autoPlay: true);
    } else if (_queueTracks.isNotEmpty) {
      await seek(Duration.zero);
    }
  }

  @override
  Future<void> skipToQueueItem(int index) async {
    await _restoreSleepFadeMultiplier(cancelActiveIfFading: true);
    if (_jamModeActive) {
      _jamCallbacks.onLocalControlBlocked?.call('skipToQueueItem');
      return;
    }
    if (index < 0 || index >= _queueTracks.length) return;
    // Explicit user tap: clear cooldowns and circuit-breaker state.
    _streamResolver.clearAllCooldowns();
    _consecutivePlaybackFailures = 0;
    await _loadAndPlayAtIndex(index, autoPlay: true);
  }

  @override
  Future<void> setSpeed(double speed) async {
    final nextSpeed = speed.clamp(0.5, 2.0);
    if ((nextSpeed - _basePlaybackSpeed).abs() > 0.001) {
      _speedGlideTimer?.cancel();
      _speedGlideTimer = null;
    }
    _basePlaybackSpeed = nextSpeed;
    await _player.setSpeed(_basePlaybackSpeed);
    final standby = _standbyPlayer;
    if (standby != null &&
        _preparedStandby != null &&
        !_fadeOutActive &&
        (_basePlaybackSpeed - 1.0).abs() > 0.005) {
      await standby.setSpeed(_basePlaybackSpeed);
    }
    _publishPlaybackState();
  }

  @override
  Future<void> stop() async {
    _loadGeneration++;
    _activeLoadCancelToken?.cancel('Stopped playback');
    _flushActiveTrackTelemetry(completedNaturally: false);
    _intendedPlaying = false;
    _solsticeEngine.onPlaybackPaused();
    _speedGlideTimer?.cancel();
    _speedGlideTimer = null;
    await _stopSolsticePcmTrackSafe();
    await _cancelStandbyAndCrossfade();
    await _player.stop();
    await _audioTelemetry.updatePlaybackState(isPlaying: false);
    _publishPlaybackState(processingStateOverride: AudioProcessingState.idle);
    _schedulePersistPlaybackSession();
    await super.stop();
  }

  int _effectiveRemainingMs() {
    final playerDurMs = _player.duration?.inMilliseconds ?? 0;
    final totalMs =
        playerDurMs > 0 ? playerDurMs : (currentTrack?.durationMs ?? 0);
    if (totalMs <= 0) return 999999;
    return math.max(0, totalMs - _player.position.inMilliseconds);
  }

  Track? _effectiveNextTrack() {
    if (_jamModeActive || _repeatModeSubject.value == MeloRepeatMode.one) {
      return null;
    }
    return hasNext ? _queueTracks[_currentIndex + 1] : null;
  }

  Future<void> _reconcileUpcomingAfterQueueMutation({
    required String? prevNextId,
  }) async {
    final newNext = _effectiveNextTrack();
    final mode = _transitionPrefsSubject.value.mode;
    if (newNext == null) {
      await _cancelUpcomingPrepOnly(reason: 'End of queue / repeat one');
      if (mode == TransitionMode.solstice) {
        _cancelSolsticeAnalyzingWatchdog();
        _solsticeEngine.markReady(diagnosticGen: _prepGeneration);
      }
      return;
    }
    if (newNext.id == prevNextId &&
        (_preparedStandby != null || _standbyPreparingForGen)) {
      return;
    }

    await _cancelUpcomingPrepOnly(reason: 'Next track changed');

    if (_isEndOfTrackSleepActive) {
      return;
    }

    if (mode == TransitionMode.off) {
      if (!_isOfflineMode()) {
        _warmUpcomingNextTrack();
      }
      return;
    }

    final remainingMs = _effectiveRemainingMs();
    if (remainingMs < 4000) {
      // < 4s remaining: let current song play out to 0:00 then load Track C cleanly.
      _standbySkippedGen = _loadGeneration;
      if (mode == TransitionMode.solstice) {
        _cancelSolsticeAnalyzingWatchdog();
        _solsticeEngine.setSmoothFade(
          reason: 'TIME_BUDGET',
          diagnosticGen: _prepGeneration,
        );
      }
      return;
    }

    final nextCached = mode != TransitionMode.solstice ||
        _solsticeEngine.hasCachedProfile(newNext.id);
    final skipSolsticeOnnx =
        mode == TransitionMode.solstice && remainingMs < 12000 && !nextCached;

    if (mode == TransitionMode.solstice) {
      if (skipSolsticeOnnx) {
        _cancelSolsticeAnalyzingWatchdog();
        _solsticeEngine.setSmoothFade(
          reason: 'TIME_BUDGET',
          diagnosticGen: _prepGeneration,
          remainingSec: (remainingMs / 1000).round(),
        );
      } else {
        _beginSolsticeAnalyzingState();
        _maybeStartEarlySolsticeWarmup();
      }
    }

    if (_standbyPlayer != null && !_fadeOutActive && !_crossfadeActive) {
      final window = _standbyWindows(_transitionPrefsSubject.value);
      final nextIsLocal = _isLikelyLocalTrack(newNext);
      final inWindow = remainingMs <= window.remoteWindowMs ||
          (nextIsLocal && remainingMs <= window.localXfadeWindowMs) ||
          remainingMs < 12000;
      if (inWindow) {
        unawaited(
          _prepareStandbyForNextTrack(
            _loadGeneration,
            allowLocalCrossfade: true,
            skipSolsticeOnnx: skipSolsticeOnnx,
            maxOverlapBudgetMs: skipSolsticeOnnx
                ? math.max(1500, remainingMs - 1000)
                : null,
          ),
        );
        return;
      }
    }
    if (mode == TransitionMode.solstice &&
        !skipSolsticeOnnx &&
        _player.position >= _solsticeWarmupLead &&
        _effectiveRemainingMs() >= 4000) {
      _solsticePreanalyzedForGen = true;
      unawaited(_warmSolsticeProfilesAhead(_loadGeneration, _prepGeneration));
    }
    _warmUpcomingNextTrack();
  }

  /// Stops playback cleanly ONLY when the user explicitly swipes MELØ away
  /// from Android Recent Apps (normal Home button / background / screen lock
  /// playback remains completely uninterrupted).
  @override
  Future<void> onTaskRemoved() async {
    await stop();
    await super.onTaskRemoved();
  }

  void _clearMidSongStallTimer() {
    _midSongStallTimer?.cancel();
    _midSongStallTimer = null;
  }

  bool _isResolvedStreamLocalFile(Track track, ResolvedStream resolved) =>
      resolved.isLocal ||
      _isLikelyLocalTrack(track) ||
      resolved.source == 'local' ||
      resolved.source == 'download' ||
      resolved.source == 'cache' ||
      resolved.resolvedFromTier == 'tier2_download' ||
      resolved.resolvedFromTier == 'tier1_cache' ||
      resolved.resolvedFromTier == 'local_device';

  bool _isLikelyLocalTrack(Track track) =>
      LocalAudioIndex.hasLocal(track) ||
      track.source == 'local' ||
      (track.localPath != null && track.localPath!.trim().isNotEmpty);

  Future<bool> _isTrackLocalOrDownloaded(Track track) async {
    if (_isLikelyLocalTrack(track)) return true;
    try {
      final cached = await _cacheManager.getCachedFile(track.id);
      if (cached != null) return true;
    } catch (_) {}
    return false;
  }

  bool _isCurrentPlaybackLocal() {
    if (_currentResolvedStream?.isLocal == true) return true;
    final active = currentTrack;
    return active != null && _isLikelyLocalTrack(active);
  }

  void _scheduleMidSongStallWatchdog(
    MeloAudioPlayer deck, {
    bool isInitialLoad = false,
  }) {
    if (_midSongStallTimer != null ||
        _recovering ||
        _stallRecovering ||
        _isOfflineMode() ||
        _isCurrentPlaybackLocal()) {
      return;
    }
    final snapshotPos = deck.position;
    final snapshotBuffered = deck.bufferedPosition;
    _bufferingSince ??= _nowProvider();
    _lastPlaybackPosition = snapshotPos;
    final threshold = isInitialLoad
        ? _initialStallThreshold
        : _midStallThreshold;
    _midSongStallTimer = Timer(threshold, () {
      _midSongStallTimer = null;
      try {
        if (!identical(deck, _player) ||
            !_intendedPlaying ||
            _recovering ||
            _stallRecovering ||
            _isOfflineMode() ||
            _isCurrentPlaybackLocal()) {
          return;
        }
        final state = deck.processingState;
        if (state != ProcessingState.buffering &&
            state != ProcessingState.loading) {
          _bufferingSince = null;
          return;
        }
        final posAdvanced =
            (deck.position.inMilliseconds - snapshotPos.inMilliseconds) >= 250;
        final bufferedGrew =
            (deck.bufferedPosition.inMilliseconds -
                snapshotBuffered.inMilliseconds) >=
            _stallBufferGrowthFloor.inMilliseconds;
        if (posAdvanced || bufferedGrew) {
          _lastPlaybackPosition = deck.position;
          _scheduleMidSongStallWatchdog(
            deck,
            isInitialLoad: isInitialLoad,
          );
          return;
        }
        final resumePosMs = deck.position.inMilliseconds > 0
            ? deck.position.inMilliseconds
            : _lastPlaybackPosition.inMilliseconds;
        unawaited(
          recoverFromMidSongStall(
            resumeAtMs: resumePosMs,
            isInitialLoad: isInitialLoad,
          ),
        );
      } catch (_) {}
    });
  }

  void _warmUpcomingNextTrack() {
    if (!hasNext) return;
    final nextTrack = _queueTracks[_currentIndex + 1];
    if (_isLikelyLocalTrack(nextTrack)) {
      unawaited(_stopStandbyDeck());
      return;
    }
    // Only pre-resolve the stream URL; the standby deck loads inside the tight
    // lookahead window so idle CDN TCP sockets never die.
    unawaited(_streamResolver.preResolve(nextTrack));
  }

  /// Recovers seamlessly from a buffering/loading stall (9s initial load, 9s
  /// mid-track rebuffer) with a single-flight, max-2-attempt sequence.
  @visibleForTesting
  Future<void> recoverFromMidSongStall({
    int? resumeAtMs,
    bool isInitialLoad = false,
  }) async {
    final track = currentTrack;
    if (track == null ||
        _recovering ||
        _stallRecovering ||
        !_intendedPlaying ||
        _isCurrentPlaybackLocal()) {
      return;
    }
    final gen = _loadGeneration;
    final now = _nowProvider();
    if (_stallRecoveryGen != gen ||
        (_lastStallRecoveryWindowStart != null &&
            now.difference(_lastStallRecoveryWindowStart!) >
                _stallRecoveryWindow)) {
      _stallRecoveryGen = gen;
      _stallRecoveryAttempts = 0;
      _lastStallRecoveryWindowStart = now;
    }
    _lastStallRecoveryWindowStart ??= now;
    if (_stallRecoveryAttempts >= _maxStallRecoveryAttempts) {
      _consecutivePlaybackFailures++;
      await _emitUnavailableAndAdvance(gen, countFailure: false);
      return;
    }
    _stallRecoveryAttempts++;
    if (_stallRecoveryAttempts >= 2) {
      await Future<void>.delayed(const Duration(milliseconds: 400));
    }
    _clearMidSongStallTimer();
    _cancelStandbyPauseInvalidate();
    _stallRecovering = true;
    _recovering = true;
    final exactMs = resumeAtMs ??
        (_lastStablePositionMs > 0
            ? _lastStablePositionMs
            : _player.position.inMilliseconds);
    var succeeded = false;
    try {
      final token = _activeLoadCancelToken ?? CancelToken();
      // Abort ExoPlayer's stuck ~54s HTTP retry loop immediately.
      try {
        await _player.stop();
      } catch (_) {}
      _streamResolver.evictTrack(track.id);
      if (_stallRecoveryAttempts >= 2) {
        // Attempt 2: drop dead keep-alive sockets and cached session state.
        await _streamResolver.resetNetworkTransport();
      }
      final refreshed = await _streamResolver
          .resolve(
            track,
            forceRefresh: true,
            cancelToken: token,
          )
          .timeout(const Duration(milliseconds: 7500));
      if (gen != _loadGeneration || token.isCancelled) return;
      if (refreshed != null) {
        _currentResolvedStream = refreshed;
        _currentResolvedStreamSubject.add(refreshed);
        final resumePos = Duration(milliseconds: math.max(0, exactMs));
        _markExpectedSeek(resumePos.inMilliseconds);
        final item = await _toMediaItem(track);
        if (gen != _loadGeneration) return;
        await _player.setResolvedSource(
          refreshed,
          mediaItem: item,
          initialPosition: resumePos,
        );
        if (gen != _loadGeneration) return;
        final dur = _player.duration;
        if (resumePos > const Duration(seconds: 2) &&
            dur != null &&
            resumePos < dur - const Duration(seconds: 3)) {
          await _player.seek(resumePos);
        }
        if (gen != _loadGeneration) return;
        if (_intendedPlaying) {
          await _player.play();
        }
        _publishPlaybackState();
        succeeded = true;
        _stallRecoveryAttempts = 0;
      }
    } catch (_) {
      succeeded = false;
    } finally {
      _stallRecovering = false;
      _recovering = false;
    }
    if (succeeded || gen != _loadGeneration) return;
    if (_stallRecoveryAttempts < _maxStallRecoveryAttempts) {
      await recoverFromMidSongStall(
        resumeAtMs: exactMs,
        isInitialLoad: isInitialLoad,
      );
      return;
    }
    _consecutivePlaybackFailures++;
    await _emitUnavailableAndAdvance(gen, countFailure: false);
  }

  /// User tapped Retry after the circuit breaker paused playback.
  Future<void> retryAfterCircuitBreak() async {
    _consecutivePlaybackFailures = 0;
    _stallRecoveryAttempts = 0;
    _stallRecoveryGen = -1;
    _streamResolver.clearAllCooldowns();
    await _streamResolver.resetNetworkTransport();
    final idx = _currentIndex >= 0 && _currentIndex < _queueTracks.length
        ? _currentIndex
        : 0;
    if (_queueTracks.isEmpty) return;
    _intendedPlaying = true;
    await _loadAndPlayAtIndex(idx, autoPlay: true);
  }

  /// Software reset of dead sockets/sessions, callable from lifecycle hooks.
  Future<void> resetNetworkTransport() async {
    _prefetchedNextForGen = false;
    await _streamResolver.resetNetworkTransport();
  }

  /// Checks URL freshness when the app returns to the foreground.
  Future<void> handleLifecycleResumed() async {
    final stream = _currentResolvedStream;
    if (stream == null || stream.isLocal) return;
    final expiry =
        stream.expiresAt ??
        InnerTubeProvider.parseExpiryFromStreamUrl(stream.uri);
    if (expiry != null &&
        expiry.isBefore(DateTime.now().add(const Duration(minutes: 2)))) {
      final trackId = currentTrack?.id;
      if (trackId != null) _streamResolver.evictTrack(trackId);
      await resetNetworkTransport();
    }
  }

  /// Called when network connectivity changes; always opens fresh sockets.
  Future<void> handleConnectivityRestored() async {
    await resetNetworkTransport();
  }

  /// Releases subscriptions, player, audio session, and telemetry resources.
  Future<void> dispose() async {
    _disposed = true;
    _cancelSolsticeAnalyzingWatchdog();
    _prepCancelToken?.cancel('Disposed');
    _prepCancelToken = null;
    _clearMidSongStallTimer();
    _standbyPauseInvalidateTimer?.cancel();
    _standbyPauseInvalidateTimer = null;
    _sessionSaveDebounce?.cancel();
    _sessionSaveDebounce = null;
    _crossfadeTimer?.cancel();
    _crossfadeTimer = null;
    _speedGlideTimer?.cancel();
    _speedGlideTimer = null;
    _sleepWatchTimer?.cancel();
    _sleepWatchTimer = null;
    _activeLoadCancelToken?.cancel('Disposed');
    _radioPopulateCancelToken?.cancel('Disposed');
    for (final sub in _subs) {
      await sub.cancel();
    }
    _subs.clear();
    await _audioSessionSetup.dispose();
    await _audioTelemetry.dispose();
    await _solsticeEngine.dispose();
    await _primaryDeck.dispose();
    if (_secondaryDeck != null) {
      await _secondaryDeck.dispose();
    }
    await _radioSessionSubject.close();
    await _radioLoadingSubject.close();
    await _positionController.close();
    await _durationController.close();
    await _transitionPrefsSubject.close();
    await _activeTransitionPlanSubject.close();
    await _solsticeMixTelemetrySubject.close();
    await _currentResolvedStreamSubject.close();
    await _currentLikedSubject.close();
    await _sleepTimerSubject.close();
    await _currentTrackSubject.close();
    await _queueTracksSubject.close();
    await _autoplayFlagsSubject.close();
    await _currentIndexSubject.close();
    await _repeatModeSubject.close();
    await _shuffleSubject.close();
    await _autoplayEnabledSubject.close();
    await _noticeController.close();
    await _sponsorSkipController.close();
  }

  void _scheduleSpeedGlideToBase({
    required int expectedGeneration,
    required double startRateNudge,
  }) {
    _speedGlideTimer?.cancel();
    if ((_basePlaybackSpeed - 1.0).abs() > 0.005) {
      unawaited(_player.setSpeed(_basePlaybackSpeed));
      return;
    }
    // Smooth 3.0s ease-out tempo glide back to _basePlaybackSpeed after fade completes.
    const totalSteps = 15;
    var step = 0;
    _speedGlideTimer = Timer.periodic(
      const Duration(milliseconds: 200),
      (timer) {
        if (expectedGeneration != _loadGeneration ||
            _crossfadeActive ||
            (_basePlaybackSpeed - 1.0).abs() > 0.005) {
          timer.cancel();
          return;
        }
        step++;
        final t = (step / totalSteps).clamp(0.0, 1.0);
        final eased = 1.0 - math.pow(1.0 - t, 2);
        final nudge = startRateNudge + (1.0 - startRateNudge) * eased;
        final nextSpeed = (_basePlaybackSpeed * nudge).clamp(0.5, 2.0);
        unawaited(_player.setSpeed(nextSpeed));
        if (step >= totalSteps) {
          timer.cancel();
          _speedGlideTimer = null;
        }
      },
    );
  }

  /// Ensures `File` references stay valid (helper for testing/artwork verification).
  @visibleForTesting
  Future<bool> hasLocalArtworkFile(String path) => File(path).exists();
}

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:audio_service/audio_service.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';

import '../core/audio/audio_effects_controller.dart';
import '../core/audio/audio_source_preference.dart';
import '../core/audio/osmosis_transition_engine.dart';
import '../core/constants/app_constants.dart';
import '../core/recommendations/radio_service.dart';
import '../core/recommendations/recommendation_engine.dart';
import '../core/recommendations/vibe_steerer.dart';
import '../core/utils/private_session_state.dart';
import '../core/utils/track_normalization.dart';
import '../data/db/daos/library_dao.dart';
import '../data/db/daos/tracks_dao.dart';
import '../data/integrations/sponsorblock_service.dart';
import '../data/models/track.dart';
import '../data/providers/stream_resolver.dart';
import '../features/player/sleep_timer_controller.dart';
import 'audio_session_setup.dart';
import 'audio_telemetry.dart';
import 'cache_manager.dart';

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
  minBufferDuration: Duration(seconds: 15),
  maxBufferDuration: Duration(seconds: 35),
  bufferForPlaybackDuration: Duration(milliseconds: 1200),
  bufferForPlaybackAfterRebufferDuration: Duration(milliseconds: 2500),
  targetBufferBytes: 12 * 1024 * 1024,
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
          audioLoadConfiguration: const AudioLoadConfiguration(
            androidLoadControl: defaultMeloAndroidLoadControl,
          ),
          audioPipeline: AudioPipeline(androidAudioEffects: [eq, loudness]),
        ),
        equalizer: eq,
        loudnessEnhancer: loudness,
      );
    }
    return JustAudioPlayerAdapter._internal(player: AudioPlayer());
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
  }) : _primaryDeck = player ?? JustAudioPlayerAdapter(),
       _secondaryDeck =
           secondaryPlayer ?? (player == null ? JustAudioPlayerAdapter() : null),
       // ignore: prefer_initializing_formals
       _trackMetricsProvider = trackMetricsProvider,
       _nowProvider = nowProvider ?? DateTime.now,
       // ignore: prefer_initializing_formals
       _radioOperationTimeout = radioOperationTimeout {
    _audioSessionSetup =
        audioSessionSetup ??
        AudioSessionSetup(
          isPlaying: () => _player.playing,
          onPause: _handleAudioFocusPause,
          onResume: _handleAudioFocusResume,
          onVolumeChange: setVolume,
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

  static const int _maxCascadingFallbackAttempts = 4;
  static const int _standbyPrebufferLeadMs = 35000;
  @visibleForTesting
  static const Duration midSongStallThreshold = Duration(seconds: 4);

  List<Track> _queueTracks = const [];
  List<bool> _autoplayFlags = const [];
  List<Track>? _preShuffleUpcomingTracks;
  int _currentIndex = -1;
  int _loadGeneration = 0;
  int _radioRequestId = 0;
  CancelToken? _activeLoadCancelToken;
  CancelToken? _radioPopulateCancelToken;
  ResolvedStream? _currentResolvedStream;
  final Set<String> _excludedSourcesForTrack = <String>{};
  int _recoveryAttempt = 0;
  bool _retriedSameSource = false;
  bool _recovering = false;
  bool _intendedPlaying = false;
  bool _prefetchedNextForGen = false;
  bool _completionHandledForGen = false;
  bool _historyRecordedForGen = false;
  bool _privateSession = false;
  double _volume = 1.0;

  bool get isPrivateSession => _privateSession;

  void setPrivateSession(bool enabled) {
    _privateSession = enabled;
    PrivateSessionGuard.setActive(enabled);
  }

  // Dual-deck Osmosis crossfade + audio effects state
  bool _standbyPreparingForGen = false;
  int _standbySkippedGen = -1;
  int _standbyPlanSerial = 0;
  _PreparedStandbyDeck? _preparedStandby;
  Timer? _crossfadeTimer;
  bool _crossfadeActive = false;
  bool _promotingStandby = false;
  double _basePlaybackSpeed = 1.0;
  AudioEffectsState _effectsState = const AudioEffectsState();
  bool _isCurrentLiked = false;

  // Foreground-service wall-clock sleep timer state
  Timer? _sleepWatchTimer;
  Timer? _midSongStallTimer;
  DateTime? _sleepTargetTime;
  int _sleepFadeOutSeconds = 5;
  double _sleepOriginalVolume = 1.0;
  bool _sleepExecutingExpiry = false;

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

  /// Anchors the foreground-service sleep timer on a real wall-clock deadline
  /// so countdown & 5s fade-out survive vendor screen-off timer throttling.
  void startSleepTimerMinutes(int minutes, {int fadeOutSeconds = 5}) {
    final total = minutes.clamp(1, 180) * 60;
    startSleepTimerSeconds(total, fadeOutSeconds: fadeOutSeconds);
  }

  void startSleepTimerSeconds(int seconds, {int fadeOutSeconds = 5}) {
    final total = math.max(1, seconds);
    _sleepWatchTimer?.cancel();
    _sleepExecutingExpiry = false;
    _sleepFadeOutSeconds = fadeOutSeconds.clamp(0, 30);
    _sleepOriginalVolume = _volume > 0.05 ? _volume : 1.0;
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
    _sleepFadeOutSeconds = 5;
    _sleepOriginalVolume = _volume > 0.05 ? _volume : 1.0;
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
    _sleepWatchTimer = Timer.periodic(
      const Duration(milliseconds: 500),
      (_) => unawaited(evaluateSleepTimerNow()),
    );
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
    if (!stillFading && current.isFadingOut) {
      unawaited(setVolume(_sleepOriginalVolume));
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
    _sleepWatchTimer?.cancel();
    _sleepWatchTimer = null;
    _sleepTargetTime = null;
    _sleepExecutingExpiry = false;
    final wasFading = _sleepTimerSubject.value.isFadingOut;
    _sleepTimerSubject.add(const SleepTimerState());
    if (wasFading) {
      await setVolume(_sleepOriginalVolume);
    }
  }

  Future<void> _completeEndOfTrackSleepTimer() async {
    _sleepWatchTimer?.cancel();
    _sleepWatchTimer = null;
    _sleepTargetTime = null;
    _sleepExecutingExpiry = false;
    await pause();
    await setVolume(_sleepOriginalVolume);
    _sleepTimerSubject.add(const SleepTimerState());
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
      await setVolume(0.0);
      await pause();
      await setVolume(_sleepOriginalVolume);
      _sleepTimerSubject.add(const SleepTimerState());
      _sleepExecutingExpiry = false;
      return;
    }

    final fadeWindowMs = _sleepFadeOutSeconds * 1000;
    if (fadeWindowMs > 0 && remainingMs <= fadeWindowMs) {
      final ratio = (remainingMs / fadeWindowMs).clamp(0.0, 1.0);
      await setVolume((_sleepOriginalVolume * ratio).clamp(0.0, 1.0));
      _sleepTimerSubject.add(
        current.copyWith(remainingSeconds: remainingSec, isFadingOut: true),
      );
    } else if (remainingSec != current.remainingSeconds || current.isFadingOut) {
      _sleepTimerSubject.add(
        current.copyWith(remainingSeconds: remainingSec, isFadingOut: false),
      );
    }
  }

  /// Updates the active 3-mode Transition / Osmosis preferences cleanly.
  Future<void> setTransitionPreferences(TransitionPreferences prefs) async {
    _transitionPrefsSubject.add(prefs);
    if (prefs.mode == TransitionMode.off && !_crossfadeActive) {
      _preparedStandby = null;
      _standbyPreparingForGen = false;
    } else if (_preparedStandby != null &&
        _preparedStandby!.sourceGeneration == _loadGeneration &&
        !_crossfadeActive) {
      // Re-plan standby deck if user switched modes mid-track before fade.
      await _replanPreparedStandby();
    }
  }

  /// Applies Android hardware Equalizer + Loudness Enhancer + Speed to decks.
  Future<void> applyAudioEffects(AudioEffectsState effects) async {
    _effectsState = effects;
    _basePlaybackSpeed = effects.playbackSpeed.clamp(0.5, 2.0);
    await _applyEffectsToDeck(_player, applySpeed: !_crossfadeActive);
    final standby = _standbyPlayer;
    if (standby != null && !_crossfadeActive) {
      await _applyEffectsToDeck(standby, applySpeed: false);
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

  /// Must be called once after handler construction to wire audio focus hooks.
  Future<void> initialize() async {
    await _audioSessionSetup.initialize();
    _publishPlaybackState();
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
          if (state == ProcessingState.buffering &&
              _intendedPlaying &&
              !_isCurrentPlaybackLocal() &&
              (_lastStablePositionMs > 0 || deck.position.inMilliseconds > 0)) {
            _scheduleMidSongStallWatchdog(deck);
          } else if (state == ProcessingState.ready ||
              state == ProcessingState.completed ||
              state == ProcessingState.idle) {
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
    _shuffleSubject.add(false);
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
        !_jamModeActive;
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

      _radioSessionSubject.add(RadioSessionState(seedTrack: seedTrack));
      _currentPlaySource = 'radio';
      _preShuffleUpcomingTracks = null;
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
    await pause();
  }

  Future<void> _handleAudioFocusResume() async {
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
    final prevNextId = hasNext ? _queueTracks[_currentIndex + 1].id : null;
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
    _preShuffleUpcomingTracks = null;
    _autoplayFlagsSubject.add(_autoplayFlags);
    _queueTracksSubject.add(_queueTracks);
    if (_currentIndex < 0) {
      _currentIndex = 0;
      _currentIndexSubject.add(0);
    }
    await _syncMediaQueue(_queueTracks);
    _updateProtectedCacheTracks();
    final newNextId = hasNext ? _queueTracks[_currentIndex + 1].id : null;
    if (newNextId != prevNextId || _preparedStandby == null) {
      await _invalidateAndRewarmNextTrack();
    }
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

    // Drop any stale Osmosis standby deck / next-track prefetch targeted at the
    // previous `_currentIndex + 1` track so end-of-song transition cannot hijack.
    await _cancelStandbyAndCrossfade();
    _prefetchedNextForGen = false;

    final updated = List<Track>.from(_queueTracks);
    final updatedFlags = List<bool>.from(_autoplayFlags);
    final targetNormKey = normalizedTrackKey(track);
    for (var i = updated.length - 1; i > _currentIndex; i--) {
      final candidate = updated[i];
      if (candidate.id == track.id ||
          (targetNormKey.isNotEmpty &&
              normalizedTrackKey(candidate) == targetNormKey)) {
        updated.removeAt(i);
        updatedFlags.removeAt(i);
      }
    }

    final insertAt = (_currentIndex + 1).clamp(0, updated.length);
    updated.insert(insertAt, track);
    updatedFlags.insert(insertAt, false);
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

    // Start resolving and priming the newly inserted next track immediately.
    await _invalidateAndRewarmNextTrack();

    // If the active song finished right around the tap, launch immediately.
    if (_completionHandledForGen ||
        _player.processingState == ProcessingState.completed) {
      await _loadAndPlayAtIndex(insertAt, autoPlay: true);
    }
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

    final prevNextId = hasNext ? _queueTracks[_currentIndex + 1].id : null;
    final updatedTracks = List<Track>.from(_queueTracks);
    final updatedFlags = List<bool>.from(_autoplayFlags);
    final movedTrack = updatedTracks.removeAt(base + oldUpcomingIndex);
    final movedFlag = updatedFlags.removeAt(base + oldUpcomingIndex);
    updatedTracks.insert(base + target, movedTrack);
    updatedFlags.insert(base + target, movedFlag);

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
    final newNextId = hasNext ? _queueTracks[_currentIndex + 1].id : null;
    if (newNextId != prevNextId) {
      await _invalidateAndRewarmNextTrack();
    }
  }

  /// Removes an item from the queue by absolute queue index.
  Future<void> removeFromQueueAt(int queueIndex) async {
    if (_jamModeActive) {
      _jamCallbacks.onLocalControlBlocked?.call('removeFromQueueAt');
      return;
    }
    if (queueIndex < 0 || queueIndex >= _queueTracks.length) return;

    final prevNextId = hasNext ? _queueTracks[_currentIndex + 1].id : null;
    final updatedTracks = List<Track>.from(_queueTracks)..removeAt(queueIndex);
    final updatedFlags = List<bool>.from(_autoplayFlags)..removeAt(queueIndex);

    final removedActive = queueIndex == _currentIndex;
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
      final newNextId = hasNext ? _queueTracks[_currentIndex + 1].id : null;
      if (newNextId != prevNextId) {
        await _invalidateAndRewarmNextTrack();
      }
    }
  }

  /// Removes all tracks queued after the currently playing item.
  Future<void> clearUpcomingQueue() async {
    if (_jamModeActive) {
      _jamCallbacks.onLocalControlBlocked?.call('clearUpcomingQueue');
      return;
    }
    if (_currentIndex < 0 || _currentIndex + 1 >= _queueTracks.length) return;
    _queueTracks = List<Track>.unmodifiable(
      _queueTracks.sublist(0, _currentIndex + 1),
    );
    _autoplayFlags = List<bool>.unmodifiable(
      _autoplayFlags.sublist(0, _currentIndex + 1),
    );
    _preShuffleUpcomingTracks = null;
    _autoplayFlagsSubject.add(_autoplayFlags);
    _queueTracksSubject.add(_queueTracks);
    if (_currentIndex < 0) {
      _currentIndex = 0;
      _currentIndexSubject.add(0);
    }
    await _syncMediaQueue(_queueTracks);
    _updateProtectedCacheTracks();
  }

  /// Appends recommendation-powered tracks to the end under `Autoplay`.
  Future<void> appendAutoplayTracks(List<Track> tracks) async {
    if (_jamModeActive || tracks.isEmpty) return;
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
  }

  void cycleRepeatMode() {
    final next = switch (_repeatModeSubject.value) {
      MeloRepeatMode.off => MeloRepeatMode.all,
      MeloRepeatMode.all => MeloRepeatMode.one,
      MeloRepeatMode.one => MeloRepeatMode.off,
    };
    _repeatModeSubject.add(next);
  }

  Future<void> toggleShuffle() async {
    if (_jamModeActive) {
      _jamCallbacks.onLocalControlBlocked?.call('toggleShuffle');
      return;
    }
    final nextShuffle = !_shuffleSubject.value;
    _shuffleSubject.add(nextShuffle);

    final base = _currentIndex + 1;
    if (base < 0 || base >= _queueTracks.length) return;

    if (nextShuffle) {
      _preShuffleUpcomingTracks = _queueTracks.sublist(base);
      final pairs = [
        for (var i = base; i < _queueTracks.length; i++)
          (track: _queueTracks[i], isAuto: _autoplayFlags[i]),
      ]..shuffle();
      _queueTracks = List<Track>.unmodifiable([
        ..._queueTracks.sublist(0, base),
        for (final p in pairs) p.track,
      ]);
      _autoplayFlags = List<bool>.unmodifiable([
        ..._autoplayFlags.sublist(0, base),
        for (final p in pairs) p.isAuto,
      ]);
    } else if (_preShuffleUpcomingTracks != null) {
      final remainingById = {
        for (var i = base; i < _queueTracks.length; i++)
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
        ..._queueTracks.sublist(0, base),
        ...restoredTracks,
      ]);
      _autoplayFlags = List<bool>.unmodifiable([
        ..._autoplayFlags.sublist(0, base),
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
  }

  Future<void> setAutoplayEnabled(bool enabled) async {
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
    } else if (enabled && !hasNext && currentTrack != null) {
      await maybePopulateAutoplay();
    }
  }

  Future<void> maybePopulateAutoplay({Track? seedTrack}) async {
    if (_jamModeActive || !isAutoplayEnabled || _fetchingAutoplay || _initializingRadio) {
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
    await _player.setVolume(_volume);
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

    await _cancelStandbyAndCrossfade();
    final gen = ++_loadGeneration;
    _activeLoadCancelToken?.cancel('Skipped to newer track');
    final cancelToken = CancelToken();
    _activeLoadCancelToken = cancelToken;

    _recoveryAttempt = 0;
    _retriedSameSource = false;
    _recovering = false;
    _currentResolvedStream = null;
    _excludedSourcesForTrack.clear();
    _prefetchedNextForGen = false;
    _completionHandledForGen = false;
    _historyRecordedForGen = false;
    _clearMidSongStallTimer();
    _intendedPlaying = autoPlay;

    _currentIndex = index;
    _currentIndexSubject.add(_currentIndex);
    final track = _queueTracks[index];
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
    unawaited(_syncCurrentTrackLiked(track));

    final remainingCount = _queueTracks.length - 1 - index;
    if (remainingCount < 8 &&
        isAutoplayEnabled &&
        !_jamModeActive &&
        !_initializingRadio &&
        _radioSessionSubject.value != null &&
        _radioService != null) {
      unawaited(maybePopulateAutoplay());
    }

    // Update lock-screen metadata immediately while stream resolves.
    final initialItem = await _toMediaItem(track);
    if (gen != _loadGeneration) return;
    mediaItem.add(initialItem);
    _publishPlaybackState(
      processingStateOverride: AudioProcessingState.loading,
    );

    final resolved = await _streamResolver.resolve(
      track,
      cancelToken: cancelToken,
    );
    if (gen != _loadGeneration || cancelToken.isCancelled) return;

    if (resolved == null) {
      await _emitUnavailableAndAdvance(gen);
      return;
    }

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

    if (!_isRecoverableSourceError(error)) {
      await _emitUnavailableAndAdvance(gen);
      return;
    }

    if (_recoveryAttempt >= _maxCascadingFallbackAttempts) {
      await _emitUnavailableAndAdvance(gen);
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

        final refreshed = await _streamResolver.resolve(
          track,
          forceRefresh: true,
          excludedSources: Set<String>.unmodifiable(_excludedSourcesForTrack),
          cancelToken: token,
        );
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
          if (!_isRecoverableSourceError(retryError)) {
            break;
          }
        }
      }

      if (gen == _loadGeneration) {
        await _emitUnavailableAndAdvance(gen);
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

  Future<void> _emitUnavailableAndAdvance(int generation) async {
    if (generation != _loadGeneration) return;
    if (!_noticeController.isClosed) {
      _noticeController.add(AppConstants.copyPlaybackUnavailable);
    }
    if (_jamModeActive) {
      await pause();
      return;
    }
    if (hasNext) {
      await skipToNext();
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
    if (hasNext) {
      final progressRatio = totalMs > 0 ? (position.inMilliseconds / totalMs) : 0.0;
      final remainingMs = totalMs > 0 ? (totalMs - position.inMilliseconds) : 999999;
      final inPreloadWindow =
          progressRatio >= 0.60 || remainingMs <= _standbyPrebufferLeadMs;
      if (_jamModeActive && inPreloadWindow && !_prefetchedNextForGen) {
        _prefetchedNextForGen = true;
        final nextTrack = _queueTracks[_currentIndex + 1];
        unawaited(_streamResolver.preResolve(nextTrack));
      } else if (!_jamModeActive && !_prefetchedNextForGen) {
        final reachedElapsed = position >= AppConstants.prefetchElapsedThreshold;
        final reachedRatio =
            progressRatio >= AppConstants.prefetchProgressThreshold;
        if (inPreloadWindow || reachedElapsed || reachedRatio) {
          _prefetchedNextForGen = true;
          final nextTrack = _queueTracks[_currentIndex + 1];
          if (!_isLikelyLocalTrack(nextTrack)) {
            unawaited(_streamResolver.preResolve(nextTrack));
            unawaited(_cacheManager.prefetchTrack(nextTrack));
          }
        }
      }
    }

    // 3. Dual-Deck Pre-Buffering (streamed at >= 60% / <= 35s; local files ONLY inside Osmosis crossfade window)
    final standby = _standbyPlayer;
    if (standby != null &&
        hasNext &&
        totalMs > 0 &&
        !_jamModeActive &&
        _repeatModeSubject.value != MeloRepeatMode.one) {
      final progressRatio = totalMs > 0 ? (position.inMilliseconds / totalMs) : 0.0;
      final remainingMs = totalMs - position.inMilliseconds;
      final prepared = _preparedStandby;
      final nextTrack = _queueTracks[_currentIndex + 1];
      final nextIsLocal = _isLikelyLocalTrack(nextTrack);
      final prefs = _transitionPrefsSubject.value;
      final localXfadeWindowMs = prefs.mode == TransitionMode.off
          ? 0
          : math.max(
              20000,
              (prefs.mode == TransitionMode.timed
                      ? prefs.clampedTimedSeconds * 1000
                      : 9000) +
                  1500,
            );
      final shouldPrepareLocal =
          nextIsLocal &&
          localXfadeWindowMs > 0 &&
          remainingMs <= localXfadeWindowMs &&
          remainingMs > 400;
      final shouldPrepareRemote =
          !nextIsLocal &&
          (progressRatio >= 0.60 || remainingMs <= _standbyPrebufferLeadMs) &&
          remainingMs > 1000;

      if (prepared == null &&
          !_standbyPreparingForGen &&
          _standbySkippedGen != _loadGeneration &&
          !_crossfadeActive &&
          (shouldPrepareLocal || shouldPrepareRemote)) {
        unawaited(
          _prepareStandbyForNextTrack(
            _loadGeneration,
            allowLocalCrossfade: shouldPrepareLocal ||
                (localXfadeWindowMs > 0 &&
                    remainingMs <= localXfadeWindowMs &&
                    remainingMs > 400),
          ),
        );
      } else if (prepared != null &&
          prepared.sourceGeneration == _loadGeneration &&
          !_crossfadeActive &&
          _player.playing &&
          prefs.mode != TransitionMode.off &&
          prepared.plan.useCrossfade &&
          prepared.plan.startOffsetBeforeEndMs > 0 &&
          remainingMs <= prepared.plan.startOffsetBeforeEndMs) {
        _startCrossfadeToStandby(prepared);
      }
    }
  }

  Future<void> _prepareStandbyForNextTrack(
    int generation, {
    bool allowLocalCrossfade = false,
  }) async {
    final standby = _standbyPlayer;
    if (standby == null ||
        _standbyPreparingForGen ||
        !hasNext ||
        generation != _loadGeneration) {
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
    _standbyPreparingForGen = true;
    try {
      final isLocalB = await _isTrackLocalOrDownloaded(trackB);
      if (planSerial != _standbyPlanSerial ||
          generation != _loadGeneration ||
          !hasNext ||
          _queueTracks[_currentIndex + 1].id != trackB.id) {
        return;
      }
      final xfadeEnabled = _transitionPrefsSubject.value.mode != TransitionMode.off;
      if (isLocalB && (!allowLocalCrossfade || !xfadeEnabled)) {
        if (!xfadeEnabled) {
          _standbySkippedGen = generation;
        }
        await _stopStandbyDeck();
        return;
      }

      final resolvedB = await _streamResolver.resolve(trackB);
      if (planSerial != _standbyPlanSerial ||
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
          (!allowLocalCrossfade || !xfadeEnabled)) {
        if (!xfadeEnabled) {
          _standbySkippedGen = generation;
        }
        await _stopStandbyDeck();
        return;
      }

      final plan = await _buildTransitionPlan(
        trackA: trackA,
        streamA: streamA,
        trackB: trackB,
        streamB: resolvedB,
      );
      if (planSerial != _standbyPlanSerial ||
          generation != _loadGeneration ||
          !hasNext ||
          _queueTracks[_currentIndex + 1].id != trackB.id) {
        return;
      }

      final nextItem = await _toMediaItem(trackB);
      if (planSerial != _standbyPlanSerial ||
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
          generation != _loadGeneration ||
          !hasNext ||
          _queueTracks[_currentIndex + 1].id != trackB.id) {
        await standby.stop();
        return;
      }
      await _applyEffectsToDeck(standby, applySpeed: false);
      final nudgeSpeed = (_basePlaybackSpeed * plan.trackBRateNudge).clamp(
        0.5,
        2.0,
      );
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
    final plan = await _buildTransitionPlan(
      trackA: trackA,
      streamA: streamA,
      trackB: prepared.nextTrack,
      streamB: prepared.resolved,
    );
    if (prepared.sourceGeneration != _loadGeneration) return;
    await standby.setSpeed(
      (_basePlaybackSpeed * plan.trackBRateNudge).clamp(0.5, 2.0),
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

    final input = OsmosisAnalysisInput(
      trackA: metricsA,
      trackB: metricsB,
      mode: prefs.mode,
      timedCrossfadeSeconds: prefs.clampedTimedSeconds,
      sameAlbumConsecutive: false,
    );
    if (prefs.mode == TransitionMode.off) {
      return OsmosisTransitionEngine.analyze(input);
    }
    return OsmosisTransitionEngine.analyzeAsync(input);
  }

  void _startCrossfadeToStandby(_PreparedStandbyDeck prepared) {
    final standby = _standbyPlayer;
    if (standby == null || _crossfadeActive) return;

    _crossfadeActive = true;
    _intendedPlaying = true;
    final overlapMs = math.max(500, prepared.plan.overlapMs);
    const stepMs = 40;
    final startedAt = DateTime.now();

    unawaited(standby.setVolume(0.0));
    unawaited(standby.play());

    _crossfadeTimer?.cancel();
    _crossfadeTimer = Timer.periodic(
      const Duration(milliseconds: stepMs),
      (timer) {
        if (!_crossfadeActive ||
            prepared.sourceGeneration != _loadGeneration ||
            _promotingStandby) {
          timer.cancel();
          return;
        }
        if (!_player.playing) {
          return;
        }
        final elapsedMs = DateTime.now().difference(startedAt).inMilliseconds;
        final t = (elapsedMs / overlapMs).clamp(0.0, 1.0);
        final gainA = OsmosisTransitionPlan.equalPowerOutGain(t) * _volume;
        final gainB = OsmosisTransitionPlan.equalPowerInGain(t) * _volume;
        unawaited(_player.setVolume(gainA));
        unawaited(standby.setVolume(gainB));

        if (t >= 1.0) {
          timer.cancel();
          unawaited(_promoteStandbyDeck());
        }
      },
    );
  }

  Future<void> _promoteStandbyDeck() async {
    final prepared = _preparedStandby;
    final standby = _standbyPlayer;
    if (prepared == null || standby == null || _promotingStandby) return;
    if (prepared.sourceGeneration != _loadGeneration) return;

    _promotingStandby = true;
    _flushActiveTrackTelemetry(completedNaturally: true);
    _crossfadeTimer?.cancel();
    _crossfadeTimer = null;
    _crossfadeActive = false;
    _preparedStandby = null;

    final outgoingDeck = _player;
    _activeIsPrimary = !_activeIsPrimary;

    try {
      await _player.setVolume(_volume);
      await _player.setSpeed(_basePlaybackSpeed);
      if (_intendedPlaying && !_player.playing) {
        await _player.play();
      }

      // Stop and reset outgoing deck cleanly.
      try {
        await outgoingDeck.stop();
        await outgoingDeck.setVolume(_volume);
        await outgoingDeck.setSpeed(_basePlaybackSpeed);
      } catch (_) {}

      final gen = ++_loadGeneration;
      _recoveryAttempt = 0;
      _retriedSameSource = false;
      _recovering = false;
      _prefetchedNextForGen = false;
      _completionHandledForGen = false;
      _historyRecordedForGen = false;
      _excludedSourcesForTrack.clear();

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
      _publishPlaybackState(
        processingStateOverride: _intendedPlaying
            ? AudioProcessingState.ready
            : null,
      );

      await _recordPlayHistorySafe(
        prepared.nextTrack,
        onlyIfAutoPlay: _intendedPlaying,
      );
      if (!prepared.resolved.isLocal) {
        unawaited(
          _cacheManager.cacheStreamInBackground(
            prepared.nextTrack,
            prepared.resolved,
          ),
        );
      }
      final cancelToken = CancelToken();
      _activeLoadCancelToken = cancelToken;
      unawaited(
        _setupSponsorBlockForTrack(
          prepared.nextTrack,
          prepared.resolved,
          gen,
          cancelToken,
        ),
      );
    } finally {
      _promotingStandby = false;
    }
    _standbyPreparingForGen = false;
    _standbySkippedGen = -1;
    _standbyPlanSerial++;
    if (hasNext &&
        !_jamModeActive &&
        _repeatModeSubject.value != MeloRepeatMode.one) {
      _warmUpcomingNextTrack();
    }
  }

  Future<void> _stopStandbyDeck() async {
    final standby = _standbyPlayer;
    if (standby == null) return;
    try {
      await standby.stop();
      await standby.setVolume(_volume);
      await standby.setSpeed(_basePlaybackSpeed);
    } catch (_) {}
  }

  Future<void> _cancelStandbyAndCrossfade() async {
    _crossfadeTimer?.cancel();
    _crossfadeTimer = null;
    _standbyPlanSerial++;
    final wasCrossfading = _crossfadeActive || _preparedStandby != null;
    _crossfadeActive = false;
    _standbyPreparingForGen = false;
    _standbySkippedGen = -1;
    _preparedStandby = null;
    if (!wasCrossfading) {
      await _stopStandbyDeck();
      return;
    }

    await _stopStandbyDeck();
    try {
      await _player.setVolume(_volume);
      await _player.setSpeed(_basePlaybackSpeed);
    } catch (_) {}
  }

  Future<void> _handleTrackCompleted() async {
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
    } else if (isAutoplayEnabled && _autoplayFetcher != null) {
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
    final cachedPath = await _cacheManager.getCachedArtworkPath(track.id);
    if (cachedPath != null) {
      artUri = Uri.file(cachedPath);
    } else if (track.artworkUrl != null && track.artworkUrl!.trim().isNotEmpty) {
      artUri = Uri.tryParse(track.artworkUrl!.trim());
    } else {
      final fallback = fallbackYouTubeArtworkUrl(track);
      if (fallback != null) {
        artUri = Uri.tryParse(fallback);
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
    final items = <MediaItem>[];
    for (final track in tracks) {
      items.add(await _toMediaItem(track));
    }
    queue.add(items);
  }

  void _publishPlaybackState({AudioProcessingState? processingStateOverride}) {
    final isPlaying = _player.playing;
    final isLocal = _isCurrentPlaybackLocal();
    final rawProcessing =
        processingStateOverride ??
        switch (_player.processingState) {
          ProcessingState.idle => AudioProcessingState.idle,
          ProcessingState.loading => AudioProcessingState.loading,
          ProcessingState.buffering => AudioProcessingState.buffering,
          ProcessingState.ready => AudioProcessingState.ready,
          ProcessingState.completed => AudioProcessingState.completed,
        };
    final mappedProcessing =
        (isLocal && isPlaying && rawProcessing == AudioProcessingState.loading)
        ? AudioProcessingState.ready
        : rawProcessing;

    final liveDuration =
        _player.duration ??
        (currentTrack != null && currentTrack!.durationMs > 0
            ? Duration(milliseconds: currentTrack!.durationMs)
            : null);
    final effectiveSpeed = isPlaying
        ? (_player.speed > 0 ? _player.speed : _basePlaybackSpeed)
        : 0.0;
    final pos = _player.position;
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
    _intendedPlaying = true;
    if (_jamModeActive) {
      _jamCallbacks.onLocalTransportEvent?.call(
        'PLAY',
        position: _player.position,
        track: currentTrack,
      );
    }
    await _player.play();
    final track = currentTrack;
    if (track != null && !_historyRecordedForGen) {
      await _recordPlayHistorySafe(track, onlyIfAutoPlay: true);
    }
  }

  @override
  Future<void> pause() async {
    _intendedPlaying = false;
    _clearMidSongStallTimer();
    final currentPos = _player.position;
    if (_jamModeActive) {
      _jamCallbacks.onLocalTransportEvent?.call(
        'PAUSE',
        position: currentPos,
        track: currentTrack,
      );
    }
    await _cancelStandbyAndCrossfade();
    await _player.pause();
  }

  @override
  Future<void> seek(Duration position) async {
    _markExpectedSeek(position.inMilliseconds);
    if (!_positionController.isClosed) {
      _positionController.add(position);
    }
    _publishPlaybackState();
    if (_jamModeActive) {
      _jamCallbacks.onLocalTransportEvent?.call(
        'SEEK',
        position: position,
        track: currentTrack,
      );
    }
    await _cancelStandbyAndCrossfade();
    await _player.seek(position);
    if (!_positionController.isClosed) {
      _positionController.add(_player.position);
    }
    _publishPlaybackState();
  }

  @override
  Future<void> skipToNext() async {
    if (_jamModeActive) {
      if (_jamCallbacks.onJamSkipNext != null) {
        await _jamCallbacks.onJamSkipNext!();
        return;
      }
      _jamCallbacks.onLocalControlBlocked?.call('skipToNext');
      return;
    }
    if (!hasNext) return;
    await _loadAndPlayAtIndex(_currentIndex + 1, autoPlay: true);
  }

  @override
  Future<void> skipToPrevious() async {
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
    if (_jamModeActive) {
      _jamCallbacks.onLocalControlBlocked?.call('skipToQueueItem');
      return;
    }
    if (index < 0 || index >= _queueTracks.length) return;
    await _loadAndPlayAtIndex(index, autoPlay: true);
  }

  @override
  Future<void> setSpeed(double speed) async {
    _basePlaybackSpeed = speed.clamp(0.5, 2.0);
    await _player.setSpeed(_basePlaybackSpeed);
    _publishPlaybackState();
  }

  @override
  Future<void> stop() async {
    _flushActiveTrackTelemetry(completedNaturally: false);
    _intendedPlaying = false;
    await _cancelStandbyAndCrossfade();
    _activeLoadCancelToken?.cancel('Stopped playback');
    await _player.stop();
    await _audioTelemetry.updatePlaybackState(isPlaying: false);
    _publishPlaybackState(processingStateOverride: AudioProcessingState.idle);
    await super.stop();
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

  void _scheduleMidSongStallWatchdog(MeloAudioPlayer deck) {
    if (_midSongStallTimer != null ||
        _recovering ||
        _isCurrentPlaybackLocal()) {
      return;
    }
    _midSongStallTimer = Timer(midSongStallThreshold, () {
      _midSongStallTimer = null;
      try {
        if (!identical(deck, _player) ||
            !_intendedPlaying ||
            _recovering ||
            _isCurrentPlaybackLocal() ||
            deck.processingState != ProcessingState.buffering) {
          return;
        }
        unawaited(recoverFromMidSongStall());
      } catch (_) {}
    });
  }

  Future<void> _invalidateAndRewarmNextTrack() async {
    final nextTrack = hasNext ? _queueTracks[_currentIndex + 1] : null;
    if (_preparedStandby?.nextTrack.id != nextTrack?.id ||
        _standbyPreparingForGen ||
        nextTrack == null) {
      await _cancelStandbyAndCrossfade();
    }
    _prefetchedNextForGen = false;
    _standbySkippedGen = -1;
    if (nextTrack == null ||
        _jamModeActive ||
        _repeatModeSubject.value == MeloRepeatMode.one) {
      return;
    }
    final playerDurMs = _player.duration?.inMilliseconds ??
        (currentTrack?.durationMs ?? 0);
    final posMs = _player.position.inMilliseconds;
    final remainingMs = playerDurMs > 0 ? (playerDurMs - posMs) : 999999;
    final progressRatio = playerDurMs > 0 ? (posMs / playerDurMs) : 0.0;
    final prefs = _transitionPrefsSubject.value;
    final xfadeWindowMs = prefs.mode == TransitionMode.off
        ? 0
        : math.max(
            20000,
            (prefs.mode == TransitionMode.timed
                    ? prefs.clampedTimedSeconds * 1000
                    : 9000) +
                1500,
          );
    if (_standbyPlayer != null &&
        _preparedStandby == null &&
        !_crossfadeActive &&
        (progressRatio >= 0.60 ||
            remainingMs <= _standbyPrebufferLeadMs ||
            (xfadeWindowMs > 0 && remainingMs <= xfadeWindowMs))) {
      await _prepareStandbyForNextTrack(
        _loadGeneration,
        allowLocalCrossfade: xfadeWindowMs > 0 && remainingMs <= xfadeWindowMs,
      );
      return;
    }
    _warmUpcomingNextTrack();
  }

  void _warmUpcomingNextTrack() {
    if (!hasNext) return;
    final nextTrack = _queueTracks[_currentIndex + 1];
    if (_isLikelyLocalTrack(nextTrack)) {
      unawaited(_stopStandbyDeck());
      return;
    }
    unawaited(_streamResolver.preResolve(nextTrack));
    if (!_jamModeActive &&
        _standbyPlayer != null &&
        _preparedStandby == null &&
        !_standbyPreparingForGen) {
      unawaited(_prepareStandbyForNextTrack(_loadGeneration));
    }
  }

  /// Recovers seamlessly from a mid-song >4s buffering stall by re-resolving
  /// the current track stream and resuming at the exact [resumeAtMs] without
  /// dropping out of intended play state.
  @visibleForTesting
  Future<void> recoverFromMidSongStall({int? resumeAtMs}) async {
    final track = currentTrack;
    if (track == null ||
        _recovering ||
        !_intendedPlaying ||
        _isCurrentPlaybackLocal()) {
      return;
    }
    _clearMidSongStallTimer();
    _recovering = true;
    final gen = _loadGeneration;
    final exactMs = resumeAtMs ??
        (_lastStablePositionMs > 0
            ? _lastStablePositionMs
            : _player.position.inMilliseconds);
    try {
      final token = _activeLoadCancelToken ?? CancelToken();
      final refreshed = await _streamResolver.resolve(
        track,
        forceRefresh: true,
        cancelToken: token,
      );
      if (gen != _loadGeneration || token.isCancelled) return;
      if (refreshed == null) {
        await _handlePlaybackFailure(
          StateError('Mid-song stall re-resolution returned null'),
        );
        return;
      }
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
      if (_intendedPlaying) {
        await _player.play();
      }
      _publishPlaybackState();
    } catch (e) {
      _recovering = false;
      await _handlePlaybackFailure(e);
      return;
    } finally {
      _recovering = false;
    }
  }

  /// Releases subscriptions, player, audio session, and telemetry resources.
  Future<void> dispose() async {
    _clearMidSongStallTimer();
    _crossfadeTimer?.cancel();
    _crossfadeTimer = null;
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

  /// Ensures `File` references stay valid (helper for testing/artwork verification).
  @visibleForTesting
  Future<bool> hasLocalArtworkFile(String path) => File(path).exists();
}

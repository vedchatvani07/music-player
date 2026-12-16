import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:just_audio/just_audio.dart' show ProcessingState;

import '../../audio/melo_audio_handler.dart';
import '../../data/db/daos/settings_dao.dart';
import '../../data/models/track.dart';
import '../utils/track_normalization.dart';
import 'wavelength_models.dart';
import 'wavelength_service.dart';

typedef WavelengthAutoplayFetcher = Future<List<Track>> Function(Track seedTrack);

/// Bidirectional synchronization orchestrator bridging [WavelengthService] and
/// [MeloAudioHandler] with `isApplyingRemoteSync` re-entrancy guards, burst
/// clock-offset compensation, post-buffer catch-up snapping, and continuous
/// `1.5s` drift rate-nudging / hard-seek sync.
class WavelengthController extends StateNotifier<WavelengthSessionState> {
  WavelengthController({
    required WavelengthService service,
    this._audioHandler,
    this._settingsDao,
    this._autoplayFetcher,
    DateTime Function()? nowProvider,
  }) : _service = service,
       _now = nowProvider ?? DateTime.now,
       super(service.state) {
    _service.onRemoteSyncState = _handleRemoteSyncState;
    _service.onRemoteTrackChange = _handleRemoteTrackChange;
    _service.onRemotePlaybackState = _handleRemotePlaybackState;

    _stateSub = _service.stateStream.listen((next) {
      if (!mounted) return;
      state = next;
      _syncAudioHandlerQueueFromState(next);
    });

    unawaited(_hydrateDisplayName());
  }

  static const String settingDisplayName = 'wavelength_display_name';
  static const int lockedDriftThresholdMs = 50;
  static const int nudgeReleaseThresholdMs = 25;
  static const int hardSeekDriftThresholdMs = 200;
  static const int sameTrackDriftThresholdMs = hardSeekDriftThresholdMs;
  static const int readySnapThresholdMs = 50;
  static const int decoderStartupLeadMs = 80;
  static const Duration maxNudgeDuration = Duration(seconds: 2);
  static const Duration postSeekCooldown = Duration(milliseconds: 1500);
  static const Duration hostHeartbeatInterval = Duration(seconds: 6);
  static const Duration continuousDriftInterval = Duration(milliseconds: 1000);

  final WavelengthService _service;
  final MeloAudioHandler? _audioHandler;
  final SettingsDao? _settingsDao;
  final WavelengthAutoplayFetcher? _autoplayFetcher;
  final DateTime Function() _now;

  StreamSubscription<WavelengthSessionState>? _stateSub;
  StreamSubscription<ProcessingState>? _readySnapSub;
  Timer? _heartbeatTimer;
  Timer? _driftCheckTimer;
  Timer? _scheduledExecTimer;
  Timer? _postReadyVerifyTimer;

  bool _isApplyingRemoteSync = false;
  DateTime? _lastRemoteMutationAt;
  String? _lastQueueSignature;
  String? _lastPreResolvedId;

  String? _anchorTrackId;
  int _anchorPositionMs = 0;
  int _anchorUpdatedAtServerMs = 0;
  bool _anchorIsPlaying = false;
  bool _rateNudgeActive = false;
  DateTime? _rateNudgeStartedAt;
  DateTime? _lastHardSeekAt;

  bool get isApplyingRemoteSync => _isApplyingRemoteSync;

  Future<void> _hydrateDisplayName() async {
    final settings = _settingsDao;
    if (settings == null) return;
    try {
      final saved = await settings.getSetting(settingDisplayName);
      if (saved != null && saved.trim().isNotEmpty) {
        _service.setServerUserName(saved.trim());
      }
    } catch (_) {}
  }

  Future<void> setDisplayName(String name) async {
    final clean = name.trim();
    if (clean.isEmpty) return;
    _service.setServerUserName(clean);
    try {
      await _settingsDao?.setSetting(settingDisplayName, clean);
    } catch (_) {}
  }

  /// Computes server-compensated playback position in milliseconds matching
  /// Desktop's `computeJamTargetSec`.
  static int computeTargetPositionMs({
    required bool isPlaying,
    required int positionMs,
    required int updatedAtServerMs,
    required double clockOffsetMs,
    required int localNowMs,
  }) {
    final clampedPos = math.max(0, positionMs);
    if (!isPlaying) return clampedPos;
    final estimatedServerNowMs = localNowMs + clockOffsetMs;
    final elapsedMs = math.max(0.0, estimatedServerNowMs - updatedAtServerMs);
    return clampedPos + elapsedMs.round();
  }

  static bool shouldSeekForDrift({
    required int localPositionMs,
    required int targetPositionMs,
    required int thresholdMs,
  }) {
    return (localPositionMs - targetPositionMs).abs() > thresholdMs;
  }

  /// Returns `1.02` (catch up), `0.98` (slow down), or `1.0` (locked) for gentle
  /// continuous rate synchronization between `50ms` and `200ms` drift.
  static double computeDriftPlaybackRate({
    required int localPositionMs,
    required int targetPositionMs,
    bool isCurrentlyNudging = false,
  }) {
    final driftMs = targetPositionMs - localPositionMs;
    final absDrift = driftMs.abs();
    if (isCurrentlyNudging
        ? absDrift <= nudgeReleaseThresholdMs
        : absDrift <= lockedDriftThresholdMs) {
      return 1.0;
    }
    if (absDrift > hardSeekDriftThresholdMs) return 1.0;
    return driftMs > 0 ? 1.02 : 0.98;
  }

  static String _bareId(String raw) {
    final clean = raw.trim();
    final colon = clean.indexOf(':');
    return colon >= 0 ? clean.substring(colon + 1) : clean;
  }

  static bool _tracksMatch(Track? local, WavelengthTrack remote) {
    if (local == null) return false;
    final lSource = _bareId(local.sourceId);
    final lId = _bareId(local.id);
    final rId = _bareId(remote.providerTrackId);
    if (rId.isNotEmpty && (lSource == rId || lId == rId)) {
      return true;
    }
    return normalizedTrackKey(local) == normalizedTrackKey(remote.toTrack());
  }

  int computeCurrentAnchorTargetMs({int startupLeadMs = 0}) {
    final base = computeTargetPositionMs(
      isPlaying: _anchorIsPlaying,
      positionMs: _anchorPositionMs,
      updatedAtServerMs: _anchorUpdatedAtServerMs,
      clockOffsetMs: state.clockOffsetMs,
      localNowMs: _now().millisecondsSinceEpoch,
    );
    return _anchorIsPlaying ? base + startupLeadMs : base;
  }

  Future<String?> startRoom({
    String? hostName,
    bool allowGuestControl = true,
  }) async {
    if (hostName != null && hostName.trim().isNotEmpty) {
      await setDisplayName(hostName);
    }
    final handler = _audioHandler;
    final current = handler?.currentTrack;
    final localPlaying = handler?.playbackState.value.playing ?? false;
    final localPosMs = math.max(0, handler?.currentPosition.inMilliseconds ?? 0);
    final initialJamTrack =
        current != null ? WavelengthTrack.fromTrack(current) : null;

    if (initialJamTrack != null) {
      _setAnchor(
        trackId: initialJamTrack.providerTrackId,
        positionMs: localPosMs,
        updatedAtServerMs:
            _now().millisecondsSinceEpoch + state.clockOffsetMs.round(),
        isPlaying: localPlaying,
      );
    }

    if (handler != null) {
      await handler.enterJamMode(
        callbacks: _buildJamCallbacks(),
        keepCurrentTrack: current != null,
        initialQueue: current != null ? [current] : const [],
      );
    }

    final code = await _service.createRoom(
      hostName: state.userName,
      initialTrack: initialJamTrack,
      initialIsPlaying: localPlaying,
      initialPositionMs: localPosMs,
      allowGuestControl: allowGuestControl,
    );
    _startHostHeartbeat();
    _startDriftMonitor();
    return code;
  }

  Future<bool> joinRoom({
    required String roomCode,
    String? displayName,
  }) async {
    if (displayName != null && displayName.trim().isNotEmpty) {
      await setDisplayName(displayName);
    }
    final handler = _audioHandler;
    if (handler != null) {
      await handler.enterJamMode(
        callbacks: _buildJamCallbacks(),
        keepCurrentTrack: handler.currentTrack != null,
      );
    }
    final ok = await _service.joinRoom(
      roomCode: roomCode,
      displayName: state.userName,
    );
    if (!ok && handler != null) {
      await handler.exitJamMode();
    } else if (ok) {
      _startHostHeartbeat();
      _startDriftMonitor();
    }
    return ok;
  }

  Future<void> leaveRoom({bool resumePersonalPlayback = false}) async {
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
    _driftCheckTimer?.cancel();
    _driftCheckTimer = null;
    _scheduledExecTimer?.cancel();
    _scheduledExecTimer = null;
    _postReadyVerifyTimer?.cancel();
    _postReadyVerifyTimer = null;
    await _readySnapSub?.cancel();
    _readySnapSub = null;
    _lastQueueSignature = null;
    _lastPreResolvedId = null;
    _anchorTrackId = null;
    _anchorIsPlaying = false;
    _lastHardSeekAt = null;
    _rateNudgeStartedAt = null;
    if (_rateNudgeActive) {
      _rateNudgeActive = false;
    }
    await _audioHandler?.restoreBasePlaybackRate();
    _service.leaveRoom();
    await _audioHandler?.exitJamMode(
      resumePersonalPlayback: resumePersonalPlayback,
    );
  }

  void setAllowGuestControl(bool allow) {
    _service.setAllowGuestControl(allow);
  }

  void setAutoplayEnabled(bool enabled) {
    _service.setAutoplayEnabled(enabled);
  }

  Future<void> playTrack(Track track) async {
    if (!state.isInRoom) {
      await _audioHandler?.playTrack(track);
      return;
    }
    if (!state.canControlRoom) return;

    final canonical = WavelengthTrack.fromTrack(track);
    _setAnchor(
      trackId: canonical.providerTrackId,
      positionMs: 0,
      updatedAtServerMs:
          _now().millisecondsSinceEpoch + state.clockOffsetMs.round(),
      isPlaying: true,
    );
    _service.sendTrackChange(canonical, isPlaying: true, positionMs: 0);
    await _runUnderRemoteLock(() async {
      await _audioHandler?.loadJamTrack(
        track,
        autoPlay: true,
        upcomingQueue: _upcomingHandlerTracks(state),
      );
    });
  }

  Future<void> togglePlayPause() async {
    final handler = _audioHandler;
    if (handler == null) return;
    if (state.isInRoom && !state.canControlRoom) return;
    if (handler.playbackState.value.playing) {
      await handler.pause();
    } else {
      await handler.play();
    }
  }

  Future<void> seekTo(Duration position) async {
    final handler = _audioHandler;
    if (handler == null) return;
    if (state.isInRoom && !state.canControlRoom) return;
    await handler.seek(position);
  }

  bool addToQueue(Track track) => _service.addToQueue(track);
  bool playNextInQueue(Track track) => _service.playNextInQueue(track);
  bool removeFromQueue(String queueItemId) =>
      _service.removeFromQueue(queueItemId);
  bool reorderQueue(int fromIndex, int toIndex) =>
      _service.reorderQueue(fromIndex, toIndex);

  Future<bool> playFromQueue(int index) async {
    final preState = _service.state;
    if (!preState.isInRoom || !preState.canControlRoom) return false;
    final popped = _service.popQueueItem(index);
    if (popped == null) return false;
    final nextState = _service.state;
    _lastQueueSignature = nextState.queue.map((q) => q.queueItemId).join('|');
    _setAnchor(
      trackId: popped.providerTrackId,
      positionMs: 0,
      updatedAtServerMs:
          _now().millisecondsSinceEpoch + nextState.clockOffsetMs.round(),
      isPlaying: true,
    );
    _service.sendTrackChange(popped, isPlaying: true, positionMs: 0);
    await _runUnderRemoteLock(() async {
      await _audioHandler?.loadJamTrack(
        popped.toTrack(),
        autoPlay: true,
        upcomingQueue: _upcomingHandlerTracks(nextState),
      );
    });
    return true;
  }

  Future<bool> skipNext() async {
    final liveState = _service.state;
    if (!liveState.isInRoom || !liveState.canControlRoom) return false;
    if (liveState.queue.isNotEmpty) {
      return playFromQueue(0);
    }
    final handler = _audioHandler;
    if (handler != null) {
      final q = handler.queueTracks;
      final idx = handler.currentIndex;
      if (idx >= 0 && idx + 1 < q.length) {
        final nextTrack = q[idx + 1];
        await playTrack(nextTrack);
        return true;
      }
    }
    if (liveState.isHost && liveState.autoplayEnabled) {
      return _triggerHostAutoplay(seedTrack: handler?.currentTrack);
    }
    return false;
  }

  void sendReaction(String emoji) {
    _service.sendReaction(emoji);
  }

  List<Track> _upcomingHandlerTracks(WavelengthSessionState s) {
    return [for (final item in s.queue) item.track.toTrack()];
  }

  void _syncAudioHandlerQueueFromState(WavelengthSessionState next) {
    final handler = _audioHandler;
    if (!next.isInRoom) return;

    final sig = next.queue.map((q) => q.queueItemId).join('|');
    if (sig != _lastQueueSignature) {
      _lastQueueSignature = sig;
      if (handler != null) {
        unawaited(handler.replaceWavelengthQueue(_upcomingHandlerTracks(next)));
      }
    }

    if (next.queue.isNotEmpty && handler != null) {
      final firstTrack = next.queue.first.track;
      if (firstTrack.providerTrackId != _lastPreResolvedId) {
        _lastPreResolvedId = firstTrack.providerTrackId;
        unawaited(handler.preResolveTrack(firstTrack.toTrack()));
      }
    }
  }

  void _setAnchor({
    required String trackId,
    required int positionMs,
    required int updatedAtServerMs,
    required bool isPlaying,
  }) {
    _anchorTrackId = trackId;
    _anchorPositionMs = math.max(0, positionMs);
    _anchorUpdatedAtServerMs = updatedAtServerMs;
    _anchorIsPlaying = isPlaying;
  }

  JamModeCallbacks _buildJamCallbacks() {
    return JamModeCallbacks(
      onTrackEnded: _handleLocalTrackEnded,
      onLocalTransportEvent: _handleLocalTransportEvent,
      onJamSkipNext: skipNext,
      onLocalTrackSelect: _handleLocalTrackSelect,
      onLocalPlayNext: (track) async {
        final liveState = _service.state;
        if (liveState.isInRoom && liveState.canControlRoom) {
          final ok = _service.playNextInQueue(track);
          if (ok && _audioHandler != null) {
            await _audioHandler.replaceWavelengthQueue(
              _upcomingHandlerTracks(_service.state),
            );
            unawaited(_audioHandler.preResolveTrack(track));
          }
        }
      },
      onLocalEnqueue: (track) async {
        final liveState = _service.state;
        if (liveState.isInRoom && liveState.canControlRoom) {
          final ok = _service.addToQueue(track);
          if (ok && _audioHandler != null) {
            await _audioHandler.replaceWavelengthQueue(
              _upcomingHandlerTracks(_service.state),
            );
            unawaited(_audioHandler.preResolveTrack(track));
          }
        }
      },
    );
  }

  Future<void> _handleLocalTrackSelect(Track track) async {
    if (!state.isInRoom) {
      await _audioHandler?.playTrack(track);
      return;
    }
    if (!state.canControlRoom) return;
    await playTrack(track);
  }

  Future<void> _scheduleOrRunRemoteExecution({
    int? executeAtServerMs,
    required Future<void> Function() task,
  }) async {
    _scheduledExecTimer?.cancel();
    _scheduledExecTimer = null;
    if (executeAtServerMs != null) {
      final estimatedServerNow =
          _now().millisecondsSinceEpoch + state.clockOffsetMs.round();
      final delayMs = executeAtServerMs - estimatedServerNow;
      if (delayMs > 5 && delayMs <= 300) {
        final completer = Completer<void>();
        _scheduledExecTimer = Timer(Duration(milliseconds: delayMs), () async {
          try {
            if (mounted && state.isInRoom) {
              await task();
            }
          } finally {
            if (!completer.isCompleted) completer.complete();
          }
        });
        return completer.future;
      }
    }
    await task();
  }

  void _handleLocalTransportEvent(
    String action, {
    Duration? position,
    Track? track,
  }) {
    final liveState = _service.state;
    if (!liveState.isInRoom || !liveState.canControlRoom) return;
    if (_isApplyingRemoteSync) return;

    final posMs = math.max(0, (position ?? Duration.zero).inMilliseconds);
    final trackId = track != null
        ? WavelengthTrack.fromTrack(track).providerTrackId
        : liveState.currentTrack?.providerTrackId;

    switch (action) {
      case 'PLAY':
        if (trackId != null) {
          _setAnchor(
            trackId: trackId,
            positionMs: posMs,
            updatedAtServerMs:
                _now().millisecondsSinceEpoch + state.clockOffsetMs.round(),
            isPlaying: true,
          );
        }
        _service.sendPlaybackState(
          isPlaying: true,
          positionMs: posMs,
          trackId: trackId,
        );
        break;
      case 'PAUSE':
        if (trackId != null) {
          _setAnchor(
            trackId: trackId,
            positionMs: posMs,
            updatedAtServerMs:
                _now().millisecondsSinceEpoch + state.clockOffsetMs.round(),
            isPlaying: false,
          );
        }
        _service.sendPlaybackState(
          isPlaying: false,
          positionMs: posMs,
          trackId: trackId,
        );
        break;
      case 'SEEK':
        final playing =
            _audioHandler?.playbackState.value.playing ?? state.isPlaying;
        if (trackId != null) {
          _setAnchor(
            trackId: trackId,
            positionMs: posMs,
            updatedAtServerMs:
                _now().millisecondsSinceEpoch + state.clockOffsetMs.round(),
            isPlaying: playing,
          );
        }
        _service.sendPlaybackState(
          isPlaying: playing,
          positionMs: posMs,
          trackId: trackId,
          isSeek: true,
        );
        break;
    }
  }

  Future<void> _handleLocalTrackEnded(Track finished) async {
    if (!state.isInRoom) return;
    _service.recordPlayedTrack(WavelengthTrack.fromTrack(finished).id);

    if (!state.isHost) {
      await _runUnderRemoteLock(() async {
        await _audioHandler?.pause();
      });
      return;
    }

    if (state.queue.isNotEmpty) {
      await playFromQueue(0);
      return;
    }

    if (state.autoplayEnabled) {
      final advanced = await _triggerHostAutoplay(seedTrack: finished);
      if (advanced) return;
    }

    await _runUnderRemoteLock(() async {
      await _audioHandler?.stop();
    });
    _service.sendPlaybackState(
      isPlaying: false,
      positionMs: 0,
      trackId: WavelengthTrack.fromTrack(finished).providerTrackId,
    );
  }

  Future<bool> _triggerHostAutoplay({Track? seedTrack}) async {
    final fetcher = _autoplayFetcher;
    final seed = seedTrack ?? state.currentTrack?.toTrack();
    if (fetcher == null || seed == null) return false;

    final excluded = <String>{
      seed.id,
      seed.sourceId,
      ...state.historyIds,
      ...state.queue.map((q) => q.track.providerTrackId),
    };
    try {
      final candidates = await fetcher(seed);
      final picked = candidates.firstWhere(
        (t) =>
            !excluded.contains(t.id) &&
            !excluded.contains(t.sourceId) &&
            t.title.trim().isNotEmpty,
        orElse: () => const Track(
          id: '',
          title: '',
          artist: '',
          durationMs: 0,
          source: 'youtube',
          sourceId: '',
        ),
      );
      if (picked.id.isEmpty) return false;
      final canonical = WavelengthTrack.fromTrack(picked);
      _setAnchor(
        trackId: canonical.providerTrackId,
        positionMs: 0,
        updatedAtServerMs:
            _now().millisecondsSinceEpoch + state.clockOffsetMs.round(),
        isPlaying: true,
      );
      _service.sendTrackChange(canonical, isPlaying: true, positionMs: 0);
      await _runUnderRemoteLock(() async {
        await _audioHandler?.loadJamTrack(
          picked,
          autoPlay: true,
          upcomingQueue: _upcomingHandlerTracks(state),
        );
      });
      return true;
    } catch (_) {
      return false;
    }
  }

  void _startHostHeartbeat() {
    _heartbeatTimer?.cancel();
    _heartbeatTimer = Timer.periodic(hostHeartbeatInterval, (_) {
      if (!state.isInRoom || !state.isHost) return;
      final handler = _audioHandler;
      if (handler == null || !handler.playbackState.value.playing) return;
      if (_lastRemoteMutationAt != null &&
          _now().difference(_lastRemoteMutationAt!) <
              const Duration(seconds: 5)) {
        return;
      }
      final track = handler.currentTrack;
      final posMs = handler.currentPosition.inMilliseconds;
      _service.sendPlaybackState(
        isPlaying: true,
        positionMs: posMs,
        trackId: track != null
            ? WavelengthTrack.fromTrack(track).providerTrackId
            : state.currentTrack?.providerTrackId,
        heartbeat: true,
      );
    });
  }

  void _startDriftMonitor() {
    _driftCheckTimer?.cancel();
    _driftCheckTimer = null;
    if (!state.isInRoom || state.roomCode == null) return;
    _driftCheckTimer = Timer.periodic(continuousDriftInterval, (_) {
      if (!state.isInRoom ||
          state.roomCode == null ||
          state.isHost ||
          !_anchorIsPlaying) {
        if (!state.isInRoom || state.roomCode == null) {
          _driftCheckTimer?.cancel();
          _driftCheckTimer = null;
        }
        return;
      }
      final handler = _audioHandler;
      if (handler == null || _anchorTrackId == null) return;
      if (_isApplyingRemoteSync) return;
      if (!handler.playbackState.value.playing ||
          handler.processingState != ProcessingState.ready) {
        return;
      }

      final targetMs = computeCurrentAnchorTargetMs();
      final localMs = handler.currentPosition.inMilliseconds;
      final absDrift = (targetMs - localMs).abs();
      final now = _now();

      if (_rateNudgeActive && absDrift <= nudgeReleaseThresholdMs ||
          (!_rateNudgeActive && absDrift <= lockedDriftThresholdMs)) {
        if (_rateNudgeActive) {
          _rateNudgeActive = false;
          _rateNudgeStartedAt = null;
          unawaited(handler.restoreBasePlaybackRate());
        }
        return;
      }

      if (absDrift > hardSeekDriftThresholdMs) {
        final inCooldown = _lastHardSeekAt != null &&
            now.difference(_lastHardSeekAt!) < postSeekCooldown;
        if (!inCooldown) {
          _rateNudgeActive = false;
          _rateNudgeStartedAt = null;
          _lastHardSeekAt = now;
          unawaited(
            _runUnderRemoteLock(() async {
              await handler.restoreBasePlaybackRate();
              await handler.seek(Duration(milliseconds: targetMs));
            }),
          );
        }
        return;
      }

      if (_rateNudgeActive &&
          _rateNudgeStartedAt != null &&
          now.difference(_rateNudgeStartedAt!) > maxNudgeDuration) {
        _rateNudgeActive = false;
        _rateNudgeStartedAt = null;
        unawaited(handler.restoreBasePlaybackRate());
        return;
      }

      final rate = computeDriftPlaybackRate(
        localPositionMs: localMs,
        targetPositionMs: targetMs,
        isCurrentlyNudging: _rateNudgeActive,
      );
      if ((rate - 1.0).abs() > 0.001) {
        if (!_rateNudgeActive) {
          _rateNudgeStartedAt = now;
        }
        _rateNudgeActive = true;
        unawaited(handler.setTemporaryPlaybackRate(rate));
      }
    });
  }

  Future<T> _runUnderRemoteLock<T>(Future<T> Function() action) async {
    _isApplyingRemoteSync = true;
    try {
      return await action();
    } finally {
      _isApplyingRemoteSync = false;
    }
  }

  Future<void> _handleRemoteSyncState({
    required WavelengthTrack track,
    required bool isPlaying,
    required int positionMs,
    required int updatedAtServerMs,
    int? executeAtServerMs,
    required int seqId,
    int stateVersion = 0,
    String? senderName,
  }) async {
    _lastRemoteMutationAt = _now();
    await _scheduleOrRunRemoteExecution(
      executeAtServerMs: executeAtServerMs,
      task: () => _applyRemoteTrackAndPlayback(
        track: track,
        isPlaying: isPlaying,
        positionMs: positionMs,
        updatedAtServerMs: updatedAtServerMs,
      ),
    );
  }

  Future<void> _handleRemoteTrackChange({
    required WavelengthTrack track,
    required bool isPlaying,
    required int positionMs,
    required int updatedAtServerMs,
    int? executeAtServerMs,
    required int seqId,
    int stateVersion = 0,
    String? senderName,
  }) async {
    _lastRemoteMutationAt = _now();
    await _scheduleOrRunRemoteExecution(
      executeAtServerMs: executeAtServerMs,
      task: () => _applyRemoteTrackAndPlayback(
        track: track,
        isPlaying: isPlaying,
        positionMs: positionMs,
        updatedAtServerMs: updatedAtServerMs,
      ),
    );
  }

  Future<void> _handleRemotePlaybackState({
    required bool isPlaying,
    required int positionMs,
    required int updatedAtServerMs,
    int? executeAtServerMs,
    required int seqId,
    int stateVersion = 0,
    WavelengthTrack? track,
    String? trackId,
    bool isSeek = false,
    bool heartbeat = false,
    String? senderName,
  }) async {
    if (!heartbeat) {
      _lastRemoteMutationAt = _now();
    }
    final activeId =
        track?.providerTrackId ?? trackId ?? _anchorTrackId ?? '';
    if (activeId.isNotEmpty) {
      _setAnchor(
        trackId: activeId,
        positionMs: positionMs,
        updatedAtServerMs: updatedAtServerMs,
        isPlaying: isPlaying,
      );
    }

    // Never delay an explicit remote pause or seek.
    final effectiveExecAt =
        (heartbeat || !isPlaying || isSeek) ? null : executeAtServerMs;

    await _scheduleOrRunRemoteExecution(
      executeAtServerMs: effectiveExecAt,
      task: () async {
        final handler = _audioHandler;
        if (handler == null) return;

        if (track != null && !_tracksMatch(handler.currentTrack, track)) {
          await _applyRemoteTrackAndPlayback(
            track: track,
            isPlaying: isPlaying,
            positionMs: positionMs,
            updatedAtServerMs: updatedAtServerMs,
          );
          return;
        }

        if (track == null && trackId != null && trackId.trim().isNotEmpty) {
          final incomingBare = _bareId(trackId);
          final loaded = handler.currentTrack;
          final loadedMatches =
              loaded != null &&
              (_bareId(loaded.id) == incomingBare ||
                  _bareId(loaded.sourceId) == incomingBare);
          if (!loadedMatches) {
            final knownTrack =
                (_service.state.currentTrack != null &&
                        _bareId(_service.state.currentTrack!.providerTrackId) ==
                            incomingBare)
                    ? _service.state.currentTrack!
                    : _service.state.queue
                          .map((q) => q.track)
                          .where(
                            (t) => _bareId(t.providerTrackId) == incomingBare,
                          )
                          .firstOrNull;
            if (knownTrack != null) {
              await _applyRemoteTrackAndPlayback(
                track: knownTrack,
                isPlaying: isPlaying,
                positionMs: positionMs,
                updatedAtServerMs: updatedAtServerMs,
              );
            }
            // Never seek the wrong/old loaded track (e.g., to positionMs: 0).
            return;
          }
        }

        final targetMs = computeCurrentAnchorTargetMs();
        await _runUnderRemoteLock(() async {
          final localPosMs = handler.currentPosition.inMilliseconds;
          if (shouldSeekForDrift(
                localPositionMs: localPosMs,
                targetPositionMs: targetMs,
                thresholdMs: hardSeekDriftThresholdMs,
              ) ||
              (isSeek && (localPosMs - targetMs).abs() > readySnapThresholdMs) ||
              (!heartbeat &&
                  (localPosMs - targetMs).abs() > readySnapThresholdMs)) {
            _rateNudgeActive = false;
            _rateNudgeStartedAt = null;
            _lastHardSeekAt = _now();
            await handler.restoreBasePlaybackRate();
            await handler.seek(Duration(milliseconds: targetMs));
          }

          final localPlaying = handler.playbackState.value.playing;
          if (isPlaying && !localPlaying) {
            await handler.play();
          } else if (!isPlaying && localPlaying) {
            if (_rateNudgeActive) {
              _rateNudgeActive = false;
              _rateNudgeStartedAt = null;
              await handler.restoreBasePlaybackRate();
            }
            await handler.pause();
          }
        });
      },
    );
  }

  Future<void> _applyRemoteTrackAndPlayback({
    required WavelengthTrack track,
    required bool isPlaying,
    required int positionMs,
    required int updatedAtServerMs,
  }) async {
    _setAnchor(
      trackId: track.providerTrackId,
      positionMs: positionMs,
      updatedAtServerMs: updatedAtServerMs,
      isPlaying: isPlaying,
    );

    final handler = _audioHandler;
    if (handler == null) return;

    if (_tracksMatch(handler.currentTrack, track)) {
      final targetMs = computeCurrentAnchorTargetMs();
      await _runUnderRemoteLock(() async {
        final localPosMs = handler.currentPosition.inMilliseconds;
        if (shouldSeekForDrift(
          localPositionMs: localPosMs,
          targetPositionMs: targetMs,
          thresholdMs: hardSeekDriftThresholdMs,
        )) {
          await handler.seek(Duration(milliseconds: targetMs));
        }
        final localPlaying = handler.playbackState.value.playing;
        if (isPlaying && !localPlaying) {
          await handler.play();
        } else if (!isPlaying && localPlaying) {
          await handler.pause();
        }
      });
      return;
    }

    await _readySnapSub?.cancel();
    _readySnapSub = null;
    _rateNudgeStartedAt = null;
    if (_rateNudgeActive) {
      _rateNudgeActive = false;
      await handler.restoreBasePlaybackRate();
    }

    final initialTargetMs = computeCurrentAnchorTargetMs(
      startupLeadMs: isPlaying ? decoderStartupLeadMs : 0,
    );
    await _runUnderRemoteLock(() async {
      await handler.loadJamTrack(
        track.toTrack(),
        initialPosition: Duration(milliseconds: initialTargetMs),
        autoPlay: isPlaying,
        upcomingQueue: _upcomingHandlerTracks(state),
        resolveLivePositionAfterBuffer: () => Duration(
          milliseconds: computeCurrentAnchorTargetMs(
            startupLeadMs: _anchorIsPlaying ? decoderStartupLeadMs : 0,
          ),
        ),
      );
    });

    if (!mounted || !state.isInRoom) return;
    _attachPostReadySnap(handler, track.providerTrackId);
  }

  void _attachPostReadySnap(MeloAudioHandler handler, String expectedTrackId) {
    _readySnapSub?.cancel();
    if (handler.processingState == ProcessingState.ready) {
      _snapIfNeededOnReady(handler, expectedTrackId);
      return;
    }
    _readySnapSub = handler.processingStateStream.listen((procState) {
      if (procState != ProcessingState.ready) return;
      unawaited(_readySnapSub?.cancel());
      _readySnapSub = null;
      _snapIfNeededOnReady(handler, expectedTrackId);
    });
  }

  void _snapIfNeededOnReady(MeloAudioHandler handler, String expectedTrackId) {
    if (!mounted || !state.isInRoom || _anchorTrackId != expectedTrackId) {
      return;
    }
    final liveTargetMs = computeCurrentAnchorTargetMs(
      startupLeadMs: _anchorIsPlaying ? decoderStartupLeadMs : 0,
    );
    final currentMs = handler.currentPosition.inMilliseconds;
    if ((liveTargetMs - currentMs).abs() > readySnapThresholdMs) {
      unawaited(
        _runUnderRemoteLock(() async {
          await handler.seek(Duration(milliseconds: liveTargetMs));
        }),
      );
    }
    _postReadyVerifyTimer?.cancel();
    _postReadyVerifyTimer = Timer(const Duration(milliseconds: 250), () {
      if (!mounted || !state.isInRoom || _anchorTrackId != expectedTrackId) {
        return;
      }
      final postTargetMs = computeCurrentAnchorTargetMs(
        startupLeadMs: _anchorIsPlaying ? decoderStartupLeadMs : 0,
      );
      final postCurrentMs = handler.currentPosition.inMilliseconds;
      if ((postTargetMs - postCurrentMs).abs() > readySnapThresholdMs) {
        unawaited(
          _runUnderRemoteLock(() async {
            await handler.seek(Duration(milliseconds: postTargetMs));
          }),
        );
      }
    });
  }

  @override
  void dispose() {
    _heartbeatTimer?.cancel();
    _driftCheckTimer?.cancel();
    _scheduledExecTimer?.cancel();
    _postReadyVerifyTimer?.cancel();
    unawaited(_readySnapSub?.cancel());
    unawaited(_stateSub?.cancel());
    super.dispose();
  }
}

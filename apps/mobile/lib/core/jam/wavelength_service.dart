import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../../data/models/track.dart';
import 'wavelength_models.dart';

typedef WebSocketChannelFactory = WebSocketChannel Function(Uri uri);

typedef RemoteTrackSyncCallback = Future<void> Function({
  required WavelengthTrack track,
  required bool isPlaying,
  required int positionMs,
  required int updatedAtServerMs,
  int? executeAtServerMs,
  required int seqId,
  int stateVersion,
  String? senderName,
});

typedef RemotePlaybackSyncCallback = Future<void> Function({
  required bool isPlaying,
  required int positionMs,
  required int updatedAtServerMs,
  int? executeAtServerMs,
  required int seqId,
  int stateVersion,
  WavelengthTrack? track,
  String? trackId,
  bool isSeek,
  bool heartbeat,
  String? senderName,
});

/// 1:1 Flutter port of MELØ Desktop's `ListenTogetherRelay` talking to the
/// shared Cloudflare Worker Durable Object room endpoints (`/room/:code`).
class WavelengthService {
  WavelengthService({
    WebSocketChannelFactory? channelFactory,
    DateTime Function()? nowProvider,
    String? serverBaseUrl,
  }) : _channelFactory = channelFactory ?? WebSocketChannel.connect,
       _now = nowProvider ?? DateTime.now,
       _serverBaseUrl = serverBaseUrl ?? defaultWavelengthServerWsUrl;

  static const Duration pingIntervalDuration = Duration(seconds: 30);
  static const List<Duration> reconnectBackoff = <Duration>[
    Duration(milliseconds: 500),
    Duration(milliseconds: 1000),
    Duration(milliseconds: 2000),
    Duration(milliseconds: 4000),
  ];

  final WebSocketChannelFactory _channelFactory;
  final DateTime Function() _now;
  final String _serverBaseUrl;

  WebSocketChannel? _channel;
  StreamSubscription<dynamic>? _subscription;
  Timer? _pingTimer;
  Timer? _reconnectTimer;
  final List<Timer> _pingBurstTimers = <Timer>[];

  bool _intentionalClose = false;
  bool _disposed = false;
  int _reconnectAttempt = 0;
  int _latestSeqId = 0;
  int _stateVersion = 0;
  int _localActionSeq = 0;
  final Set<int> _recentSentActionSeqs = <int>{};
  String? _activeRoomCode;
  String _activeUserName = 'Listener';
  final String _userId = _generateUserId();

  WavelengthTrack? _pendingInitialTrack;
  bool _pendingInitialIsPlaying = false;
  int _pendingInitialPositionMs = 0;
  bool _pendingInitialAllowGuest = true;
  bool _inPeriodicRecalibration = false;
  final List<({int rttMs, double offsetMs})> _pingBurstSamples =
      <({int rttMs, double offsetMs})>[];

  DateTime? _lastTrackSendAt;
  String _lastTrackSendId = '';
  DateTime? _lastPlaybackSendAt;
  String _lastPlaybackSendKey = '';
  DateTime? _lastSeekSentAt;
  Timer? _seekCoalesceTimer;
  ({bool isPlaying, int positionMs, String? trackId})? _pendingSeekPayload;

  late WavelengthSessionState _state = WavelengthSessionState(userId: _userId);

  final StreamController<WavelengthSessionState> _stateController =
      StreamController<WavelengthSessionState>.broadcast();

  RemoteTrackSyncCallback? onRemoteSyncState;
  RemoteTrackSyncCallback? onRemoteTrackChange;
  RemotePlaybackSyncCallback? onRemotePlaybackState;

  static String _generateUserId() {
    final rng = math.Random();
    return 'user_${rng.nextInt(0x7fffffff).toRadixString(36)}';
  }

  WavelengthSessionState get state => _state;
  Stream<WavelengthSessionState> get stateStream => _stateController.stream;

  void _emit(WavelengthSessionState next) {
    _state = next;
    if (!_stateController.isClosed) {
      _stateController.add(next);
    }
  }

  void setServerUserName(String displayName) {
    final clean = displayName.trim();
    if (clean.isEmpty) return;
    _activeUserName = clean;
    _emit(_state.copyWith(userName: clean));
  }

  void setAutoplayEnabled(bool enabled) {
    _emit(_state.copyWith(autoplayEnabled: enabled));
  }

  void recordPlayedTrack(String trackId) {
    final clean = trackId.trim();
    if (clean.isEmpty) return;
    final next = [
      clean,
      ..._state.historyIds.where((id) => id != clean),
    ].take(80).toList(growable: false);
    _emit(_state.copyWith(historyIds: next));
  }

  Future<String?> createRoom({
    required String hostName,
    WavelengthTrack? initialTrack,
    bool initialIsPlaying = false,
    int initialPositionMs = 0,
    bool allowGuestControl = true,
  }) async {
    final code = generateWavelengthRoomCode();
    final effectiveName = hostName.trim().isNotEmpty ? hostName.trim() : 'Listener';
    _activeUserName = effectiveName;
    _inPeriodicRecalibration = false;
    _pingBurstSamples.clear();
    _latestSeqId = 0;
    _stateVersion = 0;
    _pendingInitialTrack = initialTrack;
    _pendingInitialIsPlaying = initialIsPlaying;
    _pendingInitialPositionMs = math.max(0, initialPositionMs);
    _pendingInitialAllowGuest = allowGuestControl;

    _emit(
      _state.copyWith(
        isInRoom: true,
        isConnecting: true,
        isConnected: false,
        roomCode: code,
        userName: effectiveName,
        isHost: true,
        hostId: _state.userId,
        hostName: effectiveName,
        controlMode: allowGuestControl
            ? WavelengthControlMode.shared
            : WavelengthControlMode.hostOnly,
        members: [
          WavelengthMember(
            id: _state.userId,
            name: effectiveName,
            isHost: true,
            joinedAtMs: _now().millisecondsSinceEpoch,
            platform: 'mobile',
          ),
        ],
        queue: const [],
        currentTrack: initialTrack,
        isPlaying: initialIsPlaying,
        positionMs: math.max(0, initialPositionMs),
        clearCurrentTrack: initialTrack == null,
        seqId: 0,
        reactions: const [],
        statusMessage: 'Created room $code',
      ),
    );

    _openConnection(code, effectiveName);
    return code;
  }

  Future<bool> joinRoom({
    required String roomCode,
    required String displayName,
  }) async {
    final cleanCode =
        roomCode.trim().toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');
    if (!wavelengthRoomCodeRegex.hasMatch(cleanCode)) {
      _emit(
        _state.copyWith(
          statusMessage: 'Please enter a valid 6-character code.',
        ),
      );
      return false;
    }

    final effectiveName =
        displayName.trim().isNotEmpty ? displayName.trim() : 'Listener';
    _activeUserName = effectiveName;
    _latestSeqId = 0;
    _stateVersion = 0;
    _pendingInitialTrack = null;

    _emit(
      _state.copyWith(
        isInRoom: true,
        isConnecting: true,
        isConnected: false,
        roomCode: cleanCode,
        userName: effectiveName,
        isHost: false,
        hostId: '',
        hostName: '',
        members: [
          WavelengthMember(
            id: _state.userId,
            name: effectiveName,
            isHost: false,
            joinedAtMs: _now().millisecondsSinceEpoch,
            platform: 'mobile',
          ),
        ],
        queue: const [],
        seqId: 0,
        reactions: const [],
        statusMessage: 'Joining $cleanCode...',
      ),
    );

    _openConnection(cleanCode, effectiveName);
    return true;
  }

  void leaveRoom() {
    _activeRoomCode = null;
    _pendingInitialTrack = null;
    _latestSeqId = 0;
    _stateVersion = 0;
    _recentSentActionSeqs.clear();
    _closeSocket(intentional: true);
    _emit(
      WavelengthSessionState(
        userId: _userId,
        userName: _activeUserName,
        statusMessage: 'Left Wavelength session',
      ),
    );
  }

  void _openConnection(String roomCode, String userName) {
    if (_disposed) return;
    _closeSocket(intentional: false);
    _intentionalClose = false;
    _activeRoomCode = roomCode;

    final baseWs = normalizeWavelengthWsUrl(_serverBaseUrl);
    final uri = Uri.parse('$baseWs/room/${Uri.encodeComponent(roomCode)}');

    WebSocketChannel channel;
    try {
      channel = _channelFactory(uri);
    } catch (_) {
      _scheduleReconnect(roomCode, userName);
      return;
    }

    _channel = channel;

    unawaited(
      channel.ready
          .then((_) {
            if (_channel != channel || _disposed || _intentionalClose) return;
            _reconnectAttempt = 0;
            _emit(_state.copyWith(isConnected: true, isConnecting: false));

            _sendRaw({
              'type': 'JOIN',
              'userId': _state.userId,
              'displayName': userName,
              'platform': 'mobile',
            });

            _inPeriodicRecalibration = false;
            _pingBurstSamples.clear();
            _sendPingBurst();
            _pingTimer?.cancel();
            _pingTimer = Timer.periodic(pingIntervalDuration, (_) {
              _inPeriodicRecalibration = true;
              _pingBurstSamples.clear();
              _sendPingBurst();
            });
          })
          .catchError((_) {
            if (_channel == channel && !_intentionalClose) {
              _scheduleReconnect(roomCode, userName);
            }
          }),
    );

    _subscription = channel.stream.listen(
      (rawData) {
        if (_channel != channel || rawData is! String) return;
        _handleRawMessage(rawData, roomCode: roomCode);
      },
      onDone: () {
        if (_channel != channel) return;
        _channel = null;
        _scheduleReconnect(roomCode, userName);
      },
      onError: (_) {
        if (_channel != channel) return;
        _channel = null;
        _scheduleReconnect(roomCode, userName);
      },
      cancelOnError: false,
    );
  }

  void _scheduleReconnect(String roomCode, String userName) {
    if (_intentionalClose || _disposed) return;
    if (!_state.isInRoom || _state.roomCode != roomCode) return;

    _pingTimer?.cancel();
    _pingTimer = null;
    _reconnectTimer?.cancel();

    final idx = math.min(_reconnectAttempt, reconnectBackoff.length - 1);
    final delay = reconnectBackoff[idx];
    _reconnectAttempt++;

    _emit(_state.copyWith(isConnecting: true, isConnected: false));
    _reconnectTimer = Timer(delay, () {
      if (!_intentionalClose &&
          !_disposed &&
          _state.isInRoom &&
          _state.roomCode == roomCode) {
        _openConnection(roomCode, userName);
      }
    });
  }

  void _cancelPingBurstTimers() {
    for (final timer in _pingBurstTimers) {
      timer.cancel();
    }
    _pingBurstTimers.clear();
  }

  void _closeSocket({required bool intentional}) {
    _intentionalClose = intentional;
    _pingTimer?.cancel();
    _pingTimer = null;
    _cancelPingBurstTimers();
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _seekCoalesceTimer?.cancel();
    _seekCoalesceTimer = null;
    _pendingSeekPayload = null;
    unawaited(_subscription?.cancel());
    _subscription = null;
    final current = _channel;
    _channel = null;
    if (current != null) {
      try {
        unawaited(
          current.sink.close(
            1000,
            intentional ? 'Left room' : 'Reconnecting',
          ),
        );
      } catch (_) {}
    }
  }

  int _nextActionSeq() {
    _localActionSeq += 1;
    _recentSentActionSeqs.add(_localActionSeq);
    if (_recentSentActionSeqs.length > 64) {
      _recentSentActionSeqs.remove(_recentSentActionSeqs.first);
    }
    return _localActionSeq;
  }

  int _estimatedServerNowMs() =>
      (_now().millisecondsSinceEpoch + _state.clockOffsetMs).round();

  bool _sendRaw(Map<String, dynamic> payload) {
    final ch = _channel;
    if (ch == null) return false;
    try {
      ch.sink.add(jsonEncode(payload));
      return true;
    } catch (_) {
      return false;
    }
  }

  void _sendPingBurst() {
    _cancelPingBurstTimers();
    for (var i = 0; i < 5; i++) {
      if (i == 0) {
        _sendRaw({'type': 'PING', 'clientTimeMs': _now().millisecondsSinceEpoch});
      } else {
        _pingBurstTimers.add(
          Timer(Duration(milliseconds: i * 120), () {
            if (_channel == null || _intentionalClose || _disposed) return;
            _sendRaw({
              'type': 'PING',
              'clientTimeMs': _now().millisecondsSinceEpoch,
            });
          }),
        );
      }
    }
  }

  /// Exposed purely for deterministic tests pushing simulated server payloads.
  @visibleForTesting
  void handleServerMessageForTest(String rawJson, {String roomCode = 'TEST01'}) {
    _handleRawMessage(rawJson, roomCode: roomCode);
  }

  void _handleRawMessage(String rawJson, {required String roomCode}) {
    dynamic decoded;
    try {
      decoded = jsonDecode(rawJson);
    } catch (_) {
      return;
    }
    if (decoded is! Map) return;
    final msg = decoded.cast<String, dynamic>();
    final type = msg['type']?.toString();
    if (type == null || type.isEmpty) return;

    switch (type) {
      case 'PONG':
        final now = _now().millisecondsSinceEpoch;
        final sent = (msg['clientTimeMs'] as num?)?.toInt() ?? now;
        final serverTime = (msg['serverTimeMs'] as num?)?.toInt() ?? now;
        final rtt = math.max(0, now - sent);
        final sampleOffset = serverTime - (sent + rtt / 2.0);
        _pingBurstSamples.add((rttMs: rtt, offsetMs: sampleOffset));
        if (_pingBurstSamples.length > 5) {
          _pingBurstSamples.removeAt(0);
        }

        // Discard highest-RTT outliers, then take median offset of lowest-RTT samples.
        final sortedByRtt = List<({int rttMs, double offsetMs})>.from(
          _pingBurstSamples,
        )..sort((a, b) => a.rttMs.compareTo(b.rttMs));
        final keepCount = sortedByRtt.length <= 2
            ? 1
            : (sortedByRtt.length >= 5 ? 3 : 2);
        final keptOffsets = sortedByRtt
            .take(keepCount)
            .map((e) => e.offsetMs)
            .toList()
          ..sort();
        final mid = keptOffsets.length ~/ 2;
        final medianOffset = keptOffsets.length.isOdd
            ? keptOffsets[mid]
            : (keptOffsets[mid - 1] + keptOffsets[mid]) / 2.0;

        final prevOffset = _state.clockOffsetMs;
        final nextOffset =
            !_inPeriodicRecalibration ||
                (medianOffset - prevOffset).abs() > 250.0
            ? medianOffset
            : (prevOffset * 0.7 + medianOffset * 0.3);
        _emit(
          _state.copyWith(
            latencyMs: (sortedByRtt.first.rttMs / 2).round(),
            clockOffsetMs: nextOffset,
          ),
        );
        return;

      case 'ROOM_SNAPSHOT':
        final incomingSeq =
            (msg['stateVersion'] ?? msg['seqId'] as num?)?.toInt() ?? 0;
        _latestSeqId = incomingSeq;
        _stateVersion = incomingSeq;
        final hostId = (msg['hostId'] ?? '').toString();
        final amHost = hostId.isNotEmpty && hostId == _state.userId;
        final rawMembers = msg['members'] as List<dynamic>? ?? const [];
        final members = rawMembers
            .whereType<Map>()
            .map(
              (m) => WavelengthMember.fromJson(
                m.cast<String, dynamic>(),
                hostId: hostId,
              ),
            )
            .toList(growable: false);
        final hostMember =
            members.where((m) => m.id == hostId).firstOrNull;
        final rawQueue = msg['queue'] as List<dynamic>? ?? const [];
        final queue = rawQueue
            .map(WavelengthQueueItem.tryFromJson)
            .whereType<WavelengthQueueItem>()
            .toList(growable: false);
        final controlMode = WavelengthControlMode.fromWire(
          msg['controlMode'],
          sharedControl: msg['sharedControl'] as bool?,
        );
        final snapTrack = WavelengthTrack.tryFromJson(msg['track']);
        final snapPlaying = msg['isPlaying'] == true;
        final snapPosMs = math.max(0, (msg['positionMs'] as num?)?.toInt() ?? 0);

        _emit(
          _state.copyWith(
            roomCode: (msg['roomCode'] ?? roomCode).toString(),
            isHost: amHost,
            hostId: hostId,
            hostName: hostMember?.name ?? (amHost ? _state.userName : ''),
            controlMode: controlMode,
            members: members,
            queue: queue,
            currentTrack: snapTrack,
            clearCurrentTrack: snapTrack == null,
            isPlaying: snapPlaying,
            positionMs: snapPosMs,
            seqId: incomingSeq,
            stateVersion: incomingSeq,
            isConnecting: false,
            isConnected: true,
          ),
        );

        if (amHost && _pendingInitialTrack != null && msg['track'] == null) {
          final initTrack = _pendingInitialTrack!;
          final initPlaying = _pendingInitialIsPlaying;
          final initPosMs = _pendingInitialPositionMs;
          final initAllow = _pendingInitialAllowGuest;
          _pendingInitialTrack = null;
          if (!initAllow) {
            _sendRaw({'type': 'SET_CONTROL_MODE', 'sharedControl': false});
          }
          _sendRaw({
            'type': 'TRACK_CHANGE',
            'track': initTrack.toJson(),
            'isPlaying': initPlaying,
            'positionMs': initPosMs,
          });
          return;
        }
        _pendingInitialTrack = null;

        final senderId = msg['senderId']?.toString();
        if (snapTrack != null && senderId != _state.userId) {
          unawaited(
            onRemoteSyncState?.call(
                  track: snapTrack,
                  isPlaying: snapPlaying,
                  positionMs: snapPosMs,
                  updatedAtServerMs:
                      (msg['updatedAtServerMs'] as num?)?.toInt() ??
                      _now().millisecondsSinceEpoch,
                  executeAtServerMs:
                      (msg['executeAtServerMs'] as num?)?.toInt(),
                  seqId: incomingSeq,
                  stateVersion: incomingSeq,
                ) ??
                Future<void>.value(),
          );
        }
        return;

      case 'MEMBERS_UPDATE':
        final hostId = (msg['hostId'] ?? '').toString();
        final amHost = hostId.isNotEmpty && hostId == _state.userId;
        final rawMembers = msg['members'] as List<dynamic>? ?? const [];
        final members = rawMembers
            .whereType<Map>()
            .map(
              (m) => WavelengthMember.fromJson(
                m.cast<String, dynamic>(),
                hostId: hostId,
              ),
            )
            .toList(growable: false);
        final hostMember =
            members.where((m) => m.id == hostId).firstOrNull;
        _emit(
          _state.copyWith(
            hostId: hostId,
            isHost: amHost,
            hostName: hostMember?.name ?? _state.hostName,
            members: members,
          ),
        );
        return;

      case 'CONTROL_MODE_UPDATE':
        final incomingSeq =
            (msg['stateSeq'] ?? msg['stateVersion'] ?? msg['seqId'] as num?)
                    ?.toInt() ??
                0;
        if (incomingSeq > 0 && incomingSeq < _latestSeqId) return;
        if (incomingSeq > _latestSeqId) {
          _latestSeqId = incomingSeq;
        }
        final mode = WavelengthControlMode.fromWire(
          msg['controlMode'],
          sharedControl: msg['sharedControl'] as bool?,
        );
        _emit(
          _state.copyWith(
            controlMode: mode,
            seqId: math.max(_state.seqId, incomingSeq),
            statusMessage: mode == WavelengthControlMode.shared
                ? 'Everyone can now control playback and queue'
                : 'Host-only control is active',
          ),
        );
        return;

      case 'QUEUE_UPDATE':
        final incomingSeq =
            (msg['stateSeq'] ?? msg['stateVersion'] ?? msg['seqId'] as num?)
                    ?.toInt() ??
                0;
        if (incomingSeq > 0 && incomingSeq < _latestSeqId) return;
        if (incomingSeq >= _latestSeqId) {
          _latestSeqId = incomingSeq;
        }
        final prevCount = _state.queue.length;
        final nextQueue = (msg['queue'] as List<dynamic>? ?? const [])
            .map(WavelengthQueueItem.tryFromJson)
            .whereType<WavelengthQueueItem>()
            .toList(growable: false);
        final actorId = (msg['actorId'] ?? msg['senderId'])?.toString();
        final senderName = msg['senderName']?.toString() ?? 'Listener';
        _emit(
          _state.copyWith(
            queue: nextQueue,
            seqId: math.max(_state.seqId, incomingSeq),
            statusMessage: nextQueue.length > prevCount &&
                    actorId != null &&
                    actorId != _state.userId
                ? 'Queued by $senderName'
                : null,
          ),
        );
        return;

      case 'TRACK_CHANGE':
        final incomingVersion =
            (msg['stateSeq'] ?? msg['stateVersion'] ?? msg['seqId'] as num?)
                    ?.toInt() ??
                0;
        if (incomingVersion > 0 && incomingVersion < _stateVersion) return;
        if (incomingVersion > 0 && incomingVersion == _stateVersion) return;
        if (incomingVersion > 0) {
          _latestSeqId = math.max(_latestSeqId, incomingVersion);
          _stateVersion = incomingVersion;
        }
        final actorId = (msg['actorId'] ?? msg['senderId'])?.toString();
        final isSelfEcho = actorId != null && actorId == _state.userId;
        final parsed = WavelengthTrack.tryFromJson(msg['track']);
        if (parsed != null) recordPlayedTrack(parsed.id);
        final playing = msg['isPlaying'] == true;
        final posMs = math.max(0, (msg['positionMs'] as num?)?.toInt() ?? 0);
        _emit(
          _state.copyWith(
            currentTrack: parsed,
            isPlaying: playing,
            positionMs: posMs,
            seqId: math.max(_state.seqId, incomingVersion),
            stateVersion: math.max(_state.stateVersion, incomingVersion),
          ),
        );
        if (isSelfEcho || parsed == null) {
          return;
        }
        unawaited(
          onRemoteTrackChange?.call(
                track: parsed,
                isPlaying: playing,
                positionMs: posMs,
                updatedAtServerMs:
                    (msg['updatedAtServerMs'] ?? msg['updatedAt'] as num?)
                        ?.toInt() ??
                    _now().millisecondsSinceEpoch,
                executeAtServerMs: (msg['executeAtServerMs'] as num?)?.toInt(),
                seqId: incomingVersion,
                stateVersion: incomingVersion,
                senderName: msg['senderName']?.toString(),
              ) ??
              Future<void>.value(),
        );
        return;

      case 'PLAYBACK_STATE':
        final incomingVersion =
            (msg['stateSeq'] ?? msg['stateVersion'] ?? msg['seqId'] as num?)
                    ?.toInt() ??
                0;
        final isHeartbeat = msg['heartbeat'] == true;
        if (incomingVersion > 0 && incomingVersion < _stateVersion) return;
        if (!isHeartbeat &&
            incomingVersion > 0 &&
            incomingVersion == _stateVersion) {
          return;
        }
        if (incomingVersion > _stateVersion) {
          _latestSeqId = math.max(_latestSeqId, incomingVersion);
          _stateVersion = incomingVersion;
        }
        final actorId = (msg['actorId'] ?? msg['senderId'])?.toString();
        final isSelfEcho = actorId != null && actorId == _state.userId;
        final parsedTrack = WavelengthTrack.tryFromJson(msg['track']);
        final playing = msg['isPlaying'] == true;
        final posMs = math.max(0, (msg['positionMs'] as num?)?.toInt() ?? 0);
        _emit(
          _state.copyWith(
            currentTrack: parsedTrack,
            isPlaying: playing,
            positionMs: posMs,
            seqId: math.max(_state.seqId, incomingVersion),
            stateVersion: math.max(_state.stateVersion, incomingVersion),
          ),
        );
        if (isSelfEcho) return;
        unawaited(
          onRemotePlaybackState?.call(
                track: parsedTrack,
                isPlaying: playing,
                positionMs: posMs,
                trackId: msg['trackId']?.toString(),
                isSeek: msg['isSeek'] == true,
                heartbeat: isHeartbeat,
                updatedAtServerMs:
                    (msg['updatedAtServerMs'] ?? msg['updatedAt'] as num?)
                        ?.toInt() ??
                    _now().millisecondsSinceEpoch,
                executeAtServerMs: (msg['executeAtServerMs'] as num?)?.toInt(),
                seqId: incomingVersion,
                stateVersion: incomingVersion,
                senderName: msg['senderName']?.toString(),
              ) ??
              Future<void>.value(),
        );
        return;

      case 'REACTION':
        if (msg['senderId']?.toString() == _state.userId) return;
        final reaction = WavelengthReaction(
          id: (msg['id'] ?? _now().millisecondsSinceEpoch).toString(),
          emoji: (msg['emoji'] ?? '').toString(),
          sender: (msg['senderName'] ?? 'Listener').toString(),
          timestampMs:
              (msg['timestamp'] as num?)?.toInt() ??
              _now().millisecondsSinceEpoch,
        );
        if (reaction.emoji.isEmpty) return;
        _emit(
          _state.copyWith(
            reactions: [..._state.reactions, reaction].take(20).toList(),
          ),
        );
        return;
    }
  }

  void setAllowGuestControl(bool allow) {
    final nextMode = allow
        ? WavelengthControlMode.shared
        : WavelengthControlMode.hostOnly;
    _emit(_state.copyWith(controlMode: nextMode));
    if (!_state.isInRoom || !_state.isHost) return;
    _sendRaw({
      'type': 'SET_CONTROL_MODE',
      'sharedControl': allow,
      'controlMode': nextMode.wireValue,
    });
  }

  void sendTrackChange(
    WavelengthTrack track, {
    bool isPlaying = true,
    int positionMs = 0,
  }) {
    if (!_state.isInRoom || _activeRoomCode == null || !_state.canControlRoom) {
      return;
    }
    final now = _now();
    if (track.id == _lastTrackSendId &&
        _lastTrackSendAt != null &&
        now.difference(_lastTrackSendAt!) < const Duration(milliseconds: 350)) {
      return;
    }
    _lastTrackSendId = track.id;
    _lastTrackSendAt = now;
    recordPlayedTrack(track.id);
    _emit(
      _state.copyWith(
        currentTrack: track,
        isPlaying: isPlaying,
        positionMs: positionMs,
      ),
    );
    _seekCoalesceTimer?.cancel();
    _seekCoalesceTimer = null;
    _pendingSeekPayload = null;
    final actionSeq = _nextActionSeq();
    final executeAtServerMs = _estimatedServerNowMs() + 120;
    _sendRaw({
      'type': 'TRACK_CHANGE',
      'track': track.toJson(),
      'isPlaying': isPlaying,
      'positionMs': math.max(0, positionMs),
      'stateSeq': _stateVersion,
      'stateVersion': _stateVersion,
      'actionSeq': actionSeq,
      'executeAtServerMs': executeAtServerMs,
    });
  }

  void _dispatchPlaybackStateNow({
    required bool isPlaying,
    required int positionMs,
    String? trackId,
    bool heartbeat = false,
    bool isSeek = false,
  }) {
    if (!_state.isInRoom || _activeRoomCode == null || !_state.canControlRoom) {
      return;
    }
    final dedupeKey = '$isSeek:$isPlaying:${trackId ?? ''}';
    final now = _now();
    if (!isSeek &&
        !heartbeat &&
        dedupeKey == _lastPlaybackSendKey &&
        _lastPlaybackSendAt != null &&
        now.difference(_lastPlaybackSendAt!) < const Duration(milliseconds: 180)) {
      return;
    }
    _lastPlaybackSendKey = dedupeKey;
    _lastPlaybackSendAt = now;
    if (isSeek) {
      _lastSeekSentAt = now;
    }

    final actionSeq = heartbeat ? null : _nextActionSeq();
    final executeAtServerMs =
        heartbeat ? null : _estimatedServerNowMs() + 120;
    _sendRaw({
      'type': 'PLAYBACK_STATE',
      'isPlaying': isPlaying,
      'positionMs': math.max(0, positionMs),
      'trackId': ?trackId,
      'isSeek': isSeek,
      'heartbeat': heartbeat,
      'stateSeq': _stateVersion,
      'stateVersion': _stateVersion,
      'expectedSeqId': _latestSeqId,
      'actionSeq': ?actionSeq,
      'executeAtServerMs': ?executeAtServerMs,
    });
  }

  void sendPlaybackState({
    required bool isPlaying,
    required int positionMs,
    String? trackId,
    bool heartbeat = false,
    bool isSeek = false,
  }) {
    if (!_state.isInRoom || _activeRoomCode == null || !_state.canControlRoom) {
      return;
    }
    if (isSeek) {
      final now = _now();
      _pendingSeekPayload = (
        isPlaying: isPlaying,
        positionMs: positionMs,
        trackId: trackId,
      );
      final elapsedMs = _lastSeekSentAt == null
          ? 150
          : now.difference(_lastSeekSentAt!).inMilliseconds;
      if (elapsedMs >= 150 && _seekCoalesceTimer == null) {
        final current = _pendingSeekPayload!;
        _pendingSeekPayload = null;
        _dispatchPlaybackStateNow(
          isPlaying: current.isPlaying,
          positionMs: current.positionMs,
          trackId: current.trackId,
          isSeek: true,
        );
        return;
      }
      _seekCoalesceTimer?.cancel();
      final waitMs = (150 - elapsedMs.clamp(0, 150)).clamp(25, 150);
      _seekCoalesceTimer = Timer(Duration(milliseconds: waitMs), () {
        _seekCoalesceTimer = null;
        final latest = _pendingSeekPayload;
        _pendingSeekPayload = null;
        if (latest != null && !_disposed) {
          _dispatchPlaybackStateNow(
            isPlaying: latest.isPlaying,
            positionMs: latest.positionMs,
            trackId: latest.trackId,
            isSeek: true,
          );
        }
      });
      return;
    }

    _seekCoalesceTimer?.cancel();
    _seekCoalesceTimer = null;
    _pendingSeekPayload = null;
    _dispatchPlaybackStateNow(
      isPlaying: isPlaying,
      positionMs: positionMs,
      trackId: trackId,
      heartbeat: heartbeat,
      isSeek: false,
    );
  }

  bool addToQueue(Track track) {
    if (!_state.isInRoom || !_state.canControlRoom) return false;
    final canonical = WavelengthTrack.fromTrack(track);
    final item = WavelengthQueueItem(
      queueItemId: 'jam_${_now().millisecondsSinceEpoch}_${math.Random().nextInt(99999)}',
      track: canonical,
      addedByUserId: _state.userId,
      addedByName: _state.userName,
      addedAtMs: _now().millisecondsSinceEpoch,
    );
    _emit(_state.copyWith(queue: [..._state.queue, item]));
    _sendRaw({'type': 'QUEUE_ADD', 'track': canonical.toJson()});
    return true;
  }

  bool playNextInQueue(Track track) {
    if (!_state.isInRoom || !_state.canControlRoom) return false;
    final canonical = WavelengthTrack.fromTrack(track);
    final item = WavelengthQueueItem(
      queueItemId: 'jam_${_now().millisecondsSinceEpoch}_${math.Random().nextInt(99999)}',
      track: canonical,
      addedByUserId: _state.userId,
      addedByName: _state.userName,
      addedAtMs: _now().millisecondsSinceEpoch,
    );
    _emit(_state.copyWith(queue: [item, ..._state.queue]));
    _sendRaw({
      'type': 'QUEUE_ADD',
      'track': canonical.toJson(),
      'atFront': true,
      'queueItemId': item.queueItemId,
    });
    return true;
  }

  bool removeFromQueue(String queueItemId) {
    if (!_state.isInRoom || !_state.canControlRoom) return false;
    _emit(
      _state.copyWith(
        queue: _state.queue
            .where((i) => i.queueItemId != queueItemId)
            .toList(growable: false),
      ),
    );
    _sendRaw({'type': 'QUEUE_REMOVE', 'queueItemId': queueItemId});
    return true;
  }

  bool reorderQueue(int fromIndex, int toIndex) {
    if (!_state.isInRoom || !_state.canControlRoom) return false;
    if (fromIndex < 0 ||
        toIndex < 0 ||
        fromIndex >= _state.queue.length ||
        toIndex >= _state.queue.length ||
        fromIndex == toIndex) {
      return false;
    }
    final next = List<WavelengthQueueItem>.from(_state.queue);
    final moved = next.removeAt(fromIndex);
    next.insert(toIndex, moved);
    _emit(_state.copyWith(queue: next));
    _sendRaw({
      'type': 'QUEUE_REORDER',
      'fromIndex': fromIndex,
      'toIndex': toIndex,
    });
    return true;
  }

  WavelengthTrack? popQueueItem(int index) {
    if (!_state.isInRoom || !_state.canControlRoom) return null;
    if (index < 0 || index >= _state.queue.length) return null;
    final target = _state.queue[index];
    final remaining = [
      for (var i = 0; i < _state.queue.length; i++)
        if (i != index) _state.queue[i],
    ];
    _emit(_state.copyWith(queue: remaining));
    _sendRaw({'type': 'QUEUE_REMOVE', 'queueItemId': target.queueItemId});
    return target.track;
  }

  void sendReaction(String emoji) {
    if (!_state.isInRoom || _activeRoomCode == null || emoji.trim().isEmpty) {
      return;
    }
    _sendRaw({'type': 'REACTION', 'emoji': emoji});
    final reaction = WavelengthReaction(
      id: '${_now().millisecondsSinceEpoch}-${math.Random().nextInt(9999)}',
      emoji: emoji,
      sender: _state.userName,
      timestampMs: _now().millisecondsSinceEpoch,
    );
    _emit(
      _state.copyWith(
        reactions: [..._state.reactions, reaction].take(20).toList(),
      ),
    );
  }

  void dispose() {
    _disposed = true;
    _closeSocket(intentional: true);
    unawaited(_stateController.close());
  }
}

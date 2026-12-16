import 'dart:math' as math;

import '../../data/models/track.dart';

/// Shared Cloudflare Durable Object base URL matching MELØ Desktop's relay.
const String defaultWavelengthServerWsUrl =
    'wss://melo-jam.melo-ved.workers.dev';

/// Ambiguity-free uppercase room code alphabet matching Desktop (`32` chars).
const String wavelengthRoomCodeAlphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';

final RegExp wavelengthRoomCodeRegex = RegExp(r'^[A-Z0-9]{6}$');

/// Generates a random 6-character Wavelength room code.
String generateWavelengthRoomCode([math.Random? random]) {
  final rng = random ?? math.Random.secure();
  final buffer = StringBuffer();
  for (var i = 0; i < 6; i++) {
    buffer.write(
      wavelengthRoomCodeAlphabet[rng.nextInt(wavelengthRoomCodeAlphabet.length)],
    );
  }
  return buffer.toString();
}

/// Normalizes HTTP(S)/WS(S) relay base URLs into a clean `ws://`/`wss://` origin.
String normalizeWavelengthWsUrl(String? rawUrl) {
  final trimmed = (rawUrl ?? '').trim().replaceFirst(RegExp(r'/+$'), '');
  if (trimmed.isEmpty) return defaultWavelengthServerWsUrl;
  if (trimmed.startsWith('https://')) {
    return 'wss://${trimmed.substring(8)}';
  }
  if (trimmed.startsWith('http://')) {
    return 'ws://${trimmed.substring(7)}';
  }
  if (trimmed.startsWith('wss://') || trimmed.startsWith('ws://')) {
    return trimmed;
  }
  return 'wss://$trimmed';
}

enum WavelengthControlMode {
  shared('shared'),
  hostOnly('host-only');

  const WavelengthControlMode(this.wireValue);
  final String wireValue;

  static WavelengthControlMode fromWire(dynamic mode, {bool? sharedControl}) {
    if (mode == 'host-only') return WavelengthControlMode.hostOnly;
    if (mode == 'shared') return WavelengthControlMode.shared;
    if (sharedControl != null) {
      return sharedControl
          ? WavelengthControlMode.shared
          : WavelengthControlMode.hostOnly;
    }
    return WavelengthControlMode.shared;
  }
}

class WavelengthMember {
  const WavelengthMember({
    required this.id,
    required this.name,
    required this.isHost,
    required this.joinedAtMs,
    this.platform,
  });

  final String id;
  final String name;
  final bool isHost;
  final int joinedAtMs;
  final String? platform;

  factory WavelengthMember.fromJson(
    Map<String, dynamic> raw, {
    required String hostId,
  }) {
    final id = (raw['id'] ?? raw['userId'] ?? '').toString();
    final name = (raw['name'] ?? raw['displayName'] ?? 'Listener').toString();
    final isHost = raw['isHost'] == true || (hostId.isNotEmpty && id == hostId);
    final joinedAt = (raw['joinedAt'] as num?)?.toInt() ??
        DateTime.now().millisecondsSinceEpoch;
    final platform = raw['platform']?.toString();
    return WavelengthMember(
      id: id,
      name: name,
      isHost: isHost,
      joinedAtMs: joinedAt,
      platform: platform,
    );
  }
}

final RegExp _youtubeVideoIdRegex = RegExp(r'^[A-Za-z0-9_-]{11}$');

String _stripTrackPrefix(String raw) {
  final clean = raw.trim();
  final idx = clean.indexOf(':');
  return idx >= 0 ? clean.substring(idx + 1).trim() : clean;
}

class WavelengthTrack {
  const WavelengthTrack({
    required this.id,
    required this.providerTrackId,
    this.videoId,
    required this.title,
    required this.artist,
    this.album = '',
    this.albumArt = '',
    this.durationSec = 0,
    this.provider = 'youtube',
    this.audioUrl,
    this.streamUrl,
  });

  final String id;
  final String providerTrackId;
  final String? videoId;
  final String title;
  final String artist;
  final String album;
  final String albumArt;
  final double durationSec;
  final String provider;
  final String? audioUrl;
  final String? streamUrl;

  factory WavelengthTrack.fromTrack(Track track) {
    final bareId = _stripTrackPrefix(
      track.sourceId.trim().isNotEmpty ? track.sourceId : track.id,
    );
    final isYt = track.source == 'youtube' ||
        track.source == 'local' ||
        _youtubeVideoIdRegex.hasMatch(bareId);
    final cleanProvider = track.source == 'local'
        ? 'youtube'
        : (track.source.trim().isNotEmpty ? track.source.trim() : 'youtube');
    final ytId = isYt && _youtubeVideoIdRegex.hasMatch(bareId) ? bareId : null;
    final canonicalId = bareId.isNotEmpty ? bareId : track.id.trim();
    return WavelengthTrack(
      id: canonicalId,
      providerTrackId: canonicalId,
      videoId: ytId,
      title: track.title.trim().isEmpty ? 'Untitled Track' : track.title.trim(),
      artist:
          track.artist.trim().isEmpty ? 'Unknown Artist' : track.artist.trim(),
      album: (track.album ?? '').trim(),
      albumArt: (track.artworkUrl ?? '').trim(),
      durationSec: track.durationMs > 0 ? track.durationMs / 1000.0 : 0.0,
      provider: cleanProvider,
    );
  }

  static WavelengthTrack? tryFromJson(dynamic raw) {
    if (raw is! Map) return null;
    final map = raw.cast<String, dynamic>();
    final explicitVideoId = _stripTrackPrefix((map['videoId'] ?? '').toString());
    final rawCandidateId = _stripTrackPrefix(
      (map['videoId'] ??
              map['providerTrackId'] ??
              map['sourceId'] ??
              map['id'] ??
              '')
          .toString(),
    );
    final id = rawCandidateId.isNotEmpty
        ? rawCandidateId
        : (map['title'] ?? '').toString().trim();
    final title = (map['title'] ?? '').toString().trim();
    if (id.isEmpty && title.isEmpty) return null;
    final art = (map['thumbnailUrl'] ??
            map['thumbnail'] ??
            map['albumArt'] ??
            map['coverUrl'] ??
            map['artworkUrl'] ??
            map['image'] ??
            '')
        .toString()
        .trim();

    var artist = (map['artist'] ?? '').toString().trim();
    if (artist.isEmpty && map['artists'] is List) {
      final list = (map['artists'] as List<dynamic>)
          .map((e) => e is Map ? (e['name'] ?? '').toString().trim() : e.toString().trim())
          .where((s) => s.isNotEmpty)
          .toList(growable: false);
      if (list.isNotEmpty) {
        artist = list.join(', ');
      }
    }

    final rawDuration = map['duration'] ?? map['durationSec'];
    final rawDurationMs = map['durationMs'] ?? map['duration_ms'];
    final duration = (rawDuration as num?)?.toDouble() ??
        (rawDurationMs != null
            ? (rawDurationMs as num).toDouble() / 1000.0
            : 0.0);
    var source =
        (map['source'] ?? map['provider'] ?? 'youtube').toString().trim();
    if (source.isEmpty || source == 'local') source = 'youtube';
    final resolvedVideoId = _youtubeVideoIdRegex.hasMatch(explicitVideoId)
        ? explicitVideoId
        : (source == 'youtube' && _youtubeVideoIdRegex.hasMatch(id) ? id : null);
    return WavelengthTrack(
      id: id.isNotEmpty ? id : title,
      providerTrackId: id.isNotEmpty ? id : title,
      videoId: resolvedVideoId,
      title: title.isNotEmpty ? title : 'Untitled Track',
      artist: artist.isNotEmpty ? artist : 'Unknown Artist',
      album: (map['album'] ?? '').toString().trim(),
      albumArt: art,
      durationSec: duration,
      provider: source,
      audioUrl: map['audioUrl']?.toString(),
      streamUrl: map['streamUrl']?.toString(),
    );
  }

  Map<String, dynamic> toJson() {
    final bareId = _stripTrackPrefix(
      (videoId != null && videoId!.isNotEmpty)
          ? videoId!
          : (providerTrackId.isNotEmpty ? providerTrackId : id),
    );
    return <String, dynamic>{
      'id': bareId,
      'providerTrackId': bareId,
      if (videoId != null && videoId!.isNotEmpty) 'videoId': videoId,
      'title': title,
      'artist': artist,
      'album': album,
      'albumArt': albumArt,
      'coverUrl': albumArt,
      'thumbnail': albumArt,
      'thumbnailUrl': albumArt,
      'duration': durationSec,
      'durationMs': durationSec > 0 ? (durationSec * 1000).round() : 0,
      'provider': provider,
      'source': provider,
      if (audioUrl != null && audioUrl!.isNotEmpty) 'audioUrl': audioUrl,
      if (streamUrl != null && streamUrl!.isNotEmpty) 'streamUrl': streamUrl,
    };
  }

  Track toTrack() {
    final cleanSource = provider.isEmpty || provider == 'local'
        ? 'youtube'
        : provider;
    final prefix = switch (cleanSource) {
      'jiosaavn' => 'js',
      'soundcloud' => 'sc',
      'bandcamp' => 'bc',
      'lossless' => 'lossless',
      _ => 'yt',
    };
    final sourceId = _stripTrackPrefix(
      (videoId != null && videoId!.isNotEmpty)
          ? videoId!
          : (providerTrackId.isNotEmpty ? providerTrackId : id),
    );
    final canonicalId = '$prefix:$sourceId';
    return Track(
      id: canonicalId,
      title: title,
      artist: artist,
      album: album.isEmpty ? null : album,
      durationMs: durationSec > 0 ? (durationSec * 1000).round() : 0,
      artworkUrl: albumArt.isEmpty ? null : albumArt,
      source: cleanSource,
      sourceId: sourceId,
    );
  }
}

class WavelengthQueueItem {
  const WavelengthQueueItem({
    required this.queueItemId,
    required this.track,
    required this.addedByUserId,
    required this.addedByName,
    required this.addedAtMs,
  });

  final String queueItemId;
  final WavelengthTrack track;
  final String addedByUserId;
  final String addedByName;
  final int addedAtMs;

  static WavelengthQueueItem? tryFromJson(dynamic raw) {
    if (raw is! Map) return null;
    final map = raw.cast<String, dynamic>();
    final parsedTrack = WavelengthTrack.tryFromJson(map['track'] ?? map);
    if (parsedTrack == null) return null;
    return WavelengthQueueItem(
      queueItemId: (map['queueItemId'] ??
              map['id'] ??
              '${parsedTrack.id}_${DateTime.now().millisecondsSinceEpoch}')
          .toString(),
      track: parsedTrack,
      addedByUserId: (map['addedByUserId'] ?? '').toString(),
      addedByName: (map['addedByName'] ?? 'Listener').toString(),
      addedAtMs: (map['addedAtMs'] as num?)?.toInt() ??
          DateTime.now().millisecondsSinceEpoch,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'queueItemId': queueItemId,
        'track': track.toJson(),
        'addedByUserId': addedByUserId,
        'addedByName': addedByName,
        'addedAtMs': addedAtMs,
      };
}

class WavelengthReaction {
  const WavelengthReaction({
    required this.id,
    required this.emoji,
    required this.sender,
    required this.timestampMs,
  });

  final String id;
  final String emoji;
  final String sender;
  final int timestampMs;
}

class WavelengthSessionState {
  const WavelengthSessionState({
    this.isInRoom = false,
    this.isConnected = false,
    this.isConnecting = false,
    this.roomCode,
    required this.userId,
    this.userName = 'Listener',
    this.hostId = '',
    this.hostName = '',
    this.isHost = false,
    this.controlMode = WavelengthControlMode.shared,
    this.members = const <WavelengthMember>[],
    this.queue = const <WavelengthQueueItem>[],
    this.currentTrack,
    this.isPlaying = false,
    this.positionMs = 0,
    this.seqId = 0,
    this.stateVersion = 0,
    this.latencyMs = 0,
    this.clockOffsetMs = 0,
    this.autoplayEnabled = true,
    this.reactions = const <WavelengthReaction>[],
    this.historyIds = const <String>[],
    this.statusMessage,
  });

  final bool isInRoom;
  final bool isConnected;
  final bool isConnecting;
  final String? roomCode;
  final String userId;
  final String userName;
  final String hostId;
  final String hostName;
  final bool isHost;
  final WavelengthControlMode controlMode;
  final List<WavelengthMember> members;
  final List<WavelengthQueueItem> queue;
  final WavelengthTrack? currentTrack;
  final bool isPlaying;
  final int positionMs;
  final int seqId;
  final int stateVersion;
  final int latencyMs;
  final double clockOffsetMs;
  final bool autoplayEnabled;
  final List<WavelengthReaction> reactions;
  final List<String> historyIds;
  final String? statusMessage;

  bool get allowGuestControl => controlMode == WavelengthControlMode.shared;
  bool get canControlRoom => isHost || allowGuestControl;

  WavelengthSessionState copyWith({
    bool? isInRoom,
    bool? isConnected,
    bool? isConnecting,
    String? roomCode,
    bool clearRoomCode = false,
    String? userId,
    String? userName,
    String? hostId,
    String? hostName,
    bool? isHost,
    WavelengthControlMode? controlMode,
    List<WavelengthMember>? members,
    List<WavelengthQueueItem>? queue,
    WavelengthTrack? currentTrack,
    bool clearCurrentTrack = false,
    bool? isPlaying,
    int? positionMs,
    int? seqId,
    int? stateVersion,
    int? latencyMs,
    double? clockOffsetMs,
    bool? autoplayEnabled,
    List<WavelengthReaction>? reactions,
    List<String>? historyIds,
    String? statusMessage,
    bool clearStatusMessage = false,
  }) {
    return WavelengthSessionState(
      isInRoom: isInRoom ?? this.isInRoom,
      isConnected: isConnected ?? this.isConnected,
      isConnecting: isConnecting ?? this.isConnecting,
      roomCode: clearRoomCode ? null : (roomCode ?? this.roomCode),
      userId: userId ?? this.userId,
      userName: userName ?? this.userName,
      hostId: hostId ?? this.hostId,
      hostName: hostName ?? this.hostName,
      isHost: isHost ?? this.isHost,
      controlMode: controlMode ?? this.controlMode,
      members: members ?? this.members,
      queue: queue ?? this.queue,
      currentTrack:
          clearCurrentTrack ? null : (currentTrack ?? this.currentTrack),
      isPlaying: isPlaying ?? this.isPlaying,
      positionMs: positionMs ?? this.positionMs,
      seqId: seqId ?? this.seqId,
      stateVersion: stateVersion ?? this.stateVersion,
      latencyMs: latencyMs ?? this.latencyMs,
      clockOffsetMs: clockOffsetMs ?? this.clockOffsetMs,
      autoplayEnabled: autoplayEnabled ?? this.autoplayEnabled,
      reactions: reactions ?? this.reactions,
      historyIds: historyIds ?? this.historyIds,
      statusMessage: clearStatusMessage
          ? null
          : (statusMessage ?? this.statusMessage),
    );
  }
}

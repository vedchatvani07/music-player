import 'package:flutter/foundation.dart';

/// Audio streaming & download quality presets exposed in MELØ Settings.
enum AudioQualityPreset {
  lossless,
  high,
  balanced,
  dataSaver;

  static AudioQualityPreset fromString(String? value) {
    switch (value?.trim().toLowerCase()) {
      case 'lossless':
        return AudioQualityPreset.lossless;
      case 'balanced':
        return AudioQualityPreset.balanced;
      case 'datasaver':
      case 'data_saver':
        return AudioQualityPreset.dataSaver;
      case 'high':
      default:
        return AudioQualityPreset.high;
    }
  }

  String get storageKey => switch (this) {
    AudioQualityPreset.lossless => 'lossless',
    AudioQualityPreset.high => 'high',
    AudioQualityPreset.balanced => 'balanced',
    AudioQualityPreset.dataSaver => 'data_saver',
  };

  String get label => switch (this) {
    AudioQualityPreset.lossless => 'Lossless',
    AudioQualityPreset.high => 'High',
    AudioQualityPreset.balanced => 'Balanced',
    AudioQualityPreset.dataSaver => 'Data Saver',
  };
}

/// Canonical immutable track model shared across resolvers, SQLite, queue, and UI.
@immutable
class Track {
  const Track({
    required this.id,
    required this.title,
    required this.artist,
    this.album,
    required this.durationMs,
    this.artworkUrl,
    required this.source,
    required this.sourceId,
    this.localPath,
    this.language,
    this.createdAt,
  });

  final String id;
  final String title;
  final String artist;
  final String? album;
  final int durationMs;
  final String? artworkUrl;

  /// `'youtube' | 'jiosaavn' | 'soundcloud' | 'addon' | 'local' | 'spotify_import'`
  final String source;
  final String sourceId;
  final String? localPath;
  final String? language;
  final DateTime? createdAt;

  Track copyWith({
    String? id,
    String? title,
    String? artist,
    String? album,
    bool clearAlbum = false,
    int? durationMs,
    String? artworkUrl,
    bool clearArtworkUrl = false,
    String? source,
    String? sourceId,
    String? localPath,
    bool clearLocalPath = false,
    String? language,
    DateTime? createdAt,
  }) {
    return Track(
      id: id ?? this.id,
      title: title ?? this.title,
      artist: artist ?? this.artist,
      album: clearAlbum ? null : (album ?? this.album),
      durationMs: durationMs ?? this.durationMs,
      artworkUrl: clearArtworkUrl ? null : (artworkUrl ?? this.artworkUrl),
      source: source ?? this.source,
      sourceId: sourceId ?? this.sourceId,
      localPath: clearLocalPath ? null : (localPath ?? this.localPath),
      language: language ?? this.language,
      createdAt: createdAt ?? this.createdAt,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    'artist': artist,
    'album': album,
    'durationMs': durationMs,
    'artworkUrl': artworkUrl,
    'source': source,
    'sourceId': sourceId,
    'localPath': localPath,
    'language': language,
    'createdAt': createdAt?.toIso8601String(),
  };

  factory Track.fromJson(Map<String, dynamic> json) {
    return Track(
      id: json['id'] as String? ?? '',
      title: json['title'] as String? ?? '',
      artist: json['artist'] as String? ?? '',
      album: json['album'] as String?,
      durationMs: (json['durationMs'] as num?)?.toInt() ?? 0,
      artworkUrl: json['artworkUrl'] as String?,
      source: json['source'] as String? ?? 'youtube',
      sourceId: json['sourceId'] as String? ?? '',
      localPath: json['localPath'] as String?,
      language: json['language'] as String?,
      createdAt: json['createdAt'] != null
          ? DateTime.tryParse(json['createdAt'] as String)
          : null,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is Track &&
            runtimeType == other.runtimeType &&
            id == other.id &&
            title == other.title &&
            artist == other.artist &&
            album == other.album &&
            durationMs == other.durationMs &&
            artworkUrl == other.artworkUrl &&
            source == other.source &&
            sourceId == other.sourceId &&
            localPath == other.localPath;
  }

  @override
  int get hashCode => Object.hash(
    id,
    title,
    artist,
    album,
    durationMs,
    artworkUrl,
    source,
    sourceId,
    localPath,
  );
}

/// Output of [StreamResolver] pointing either to a local file or a remote audio stream.
@immutable
class ResolvedStream {
  const ResolvedStream({
    required this.uri,
    required this.isLocal,
    required this.format,
    required this.bitrateKbps,
    required this.source,
    this.expiresAt,
    this.headers = const <String, String>{},
    this.resolvedFromTier = 'network',
  }) : assert(uri != '', 'ResolvedStream uri cannot be empty');

  /// Remote HTTPS URL or local filesystem path.
  final String uri;
  final bool isLocal;

  /// E.g. `'m4a'`, `'opus'`, `'mp3'`, `'flac'`.
  final String format;
  final int bitrateKbps;
  final DateTime? expiresAt;
  final String source;
  final Map<String, String> headers;

  /// Diagnostic tier tag for internal routing tests: `'tier2_download' | 'tier1_cache' | 'local' | 'addon' | 'network'`.
  final String resolvedFromTier;

  String? get url => isLocal ? null : uri;
  String? get filePath => isLocal ? uri : null;

  bool get isExpired =>
      expiresAt != null && DateTime.now().isAfter(expiresAt!);

  ResolvedStream copyWith({
    String? uri,
    bool? isLocal,
    String? format,
    int? bitrateKbps,
    DateTime? expiresAt,
    String? source,
    Map<String, String>? headers,
    String? resolvedFromTier,
  }) {
    return ResolvedStream(
      uri: uri ?? this.uri,
      isLocal: isLocal ?? this.isLocal,
      format: format ?? this.format,
      bitrateKbps: bitrateKbps ?? this.bitrateKbps,
      expiresAt: expiresAt ?? this.expiresAt,
      source: source ?? this.source,
      headers: headers ?? this.headers,
      resolvedFromTier: resolvedFromTier ?? this.resolvedFromTier,
    );
  }
}

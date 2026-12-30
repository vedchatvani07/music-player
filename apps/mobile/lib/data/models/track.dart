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
    this.releaseYear,
    this.albumId,
    this.isrc,
  });

  final String id;
  final String title;
  final String artist;
  final String? album;
  final int durationMs;
  final String? artworkUrl;

  /// `'youtube' | 'jiosaavn' | 'soundcloud' | 'addon' | 'opensubsonic' | 'local' | 'spotify_import'`
  final String source;
  final String sourceId;
  final String? localPath;
  final String? language;
  final DateTime? createdAt;

  /// Verified or metadata release year (used by Fresh Finds pre-2000 gate and
  /// Listening Insights eras). Never set from guesses.
  final int? releaseYear;

  /// Optional YouTube Music album browse id parsed from search metadata.
  final String? albumId;

  /// Optional ISRC identifier when known from addon/lyrics/importer metadata.
  final String? isrc;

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
    int? releaseYear,
    bool clearReleaseYear = false,
    String? albumId,
    String? isrc,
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
      releaseYear: clearReleaseYear ? null : (releaseYear ?? this.releaseYear),
      albumId: albumId ?? this.albumId,
      isrc: isrc ?? this.isrc,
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
    'releaseYear': releaseYear,
    'albumId': albumId,
    if (isrc != null) 'isrc': isrc,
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
      releaseYear: (json['releaseYear'] as num?)?.toInt(),
      albumId: json['albumId'] as String?,
      isrc: json['isrc'] as String?,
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
    this.claimedFormat,
    this.claimedBitrateKbps,
    this.sampleRateHz,
    this.bitDepth,
    this.channels,
    this.contentLengthBytes,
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

  /// Diagnostic tier tag for internal routing tests: `'tier2_download' | 'tier1_cache' | 'local' | 'addon' | 'opensubsonic' | 'network'`.
  final String resolvedFromTier;

  /// Source-claimed vs verified audio stream properties.
  final String? claimedFormat;
  final int? claimedBitrateKbps;
  final int? sampleRateHz;
  final int? bitDepth;
  final int? channels;
  final int? contentLengthBytes;

  /// True strictly when the actual resolved stream format is a lossless codec
  /// (and was not downgraded onto compressed lossy audio).
  bool get isVerifiedLossless {
    final f = format.trim().toLowerCase();
    const losslessCodecs = {'flac', 'alac', 'wav', 'aiff', 'dsd', 'dsf', 'dff'};
    if (!losslessCodecs.contains(f)) return false;
    // Never advertise lossless on lossy YouTube / JioSaavn compressed cuts.
    final src = source.trim().toLowerCase();
    if (src == 'youtube' || src == 'jiosaavn' || src == 'soundcloud') {
      return false;
    }
    return true;
  }

  /// True if the source claimed lossless/high-res but the actual stream resolved
  /// to a compressed lossy format or materially lower spec.
  bool get isFormatDowngraded {
    final cf = claimedFormat?.trim().toLowerCase();
    const losslessCodecs = {'flac', 'alac', 'wav', 'aiff'};
    if (cf != null && losslessCodecs.contains(cf) && !isVerifiedLossless) {
      return true;
    }
    return false;
  }

  String? get url => isLocal ? null : uri;
  String? get filePath => isLocal ? uri : null;

  bool get isExpired =>
      expiresAt != null && DateTime.now().isAfter(expiresAt!);

  /// Codec label for badges: `OPUS` for WebM/Opus, `M4A` for AAC/MP4.
  String get codecLabel {
    final f = format.trim().toLowerCase();
    if (f == 'opus' || f == 'webm') return 'OPUS';
    if (f == 'm4a' || f == 'aac' || f == 'mp4') return 'M4A';
    return f.toUpperCase();
  }

  ResolvedStream copyWith({
    String? uri,
    bool? isLocal,
    String? format,
    int? bitrateKbps,
    DateTime? expiresAt,
    String? source,
    Map<String, String>? headers,
    String? resolvedFromTier,
    String? claimedFormat,
    int? claimedBitrateKbps,
    int? sampleRateHz,
    int? bitDepth,
    int? channels,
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
      claimedFormat: claimedFormat ?? this.claimedFormat,
      claimedBitrateKbps: claimedBitrateKbps ?? this.claimedBitrateKbps,
      sampleRateHz: sampleRateHz ?? this.sampleRateHz,
      bitDepth: bitDepth ?? this.bitDepth,
      channels: channels ?? this.channels,
    );
  }
}

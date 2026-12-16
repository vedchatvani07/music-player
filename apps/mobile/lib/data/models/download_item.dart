import 'package:flutter/foundation.dart';

/// Lifecycle state for a Tier 2 permanent offline download.
enum DownloadStatus {
  queued,
  downloading,
  paused,
  completed,
  failed;

  static DownloadStatus fromString(String? value) {
    switch (value?.trim().toLowerCase()) {
      case 'downloading':
        return DownloadStatus.downloading;
      case 'paused':
        return DownloadStatus.paused;
      case 'completed':
        return DownloadStatus.completed;
      case 'failed':
        return DownloadStatus.failed;
      case 'queued':
      default:
        return DownloadStatus.queued;
    }
  }
}

/// Immutable representation of a row in the Drift `Downloads` table.
@immutable
class DownloadItem {
  const DownloadItem({
    required this.trackId,
    required this.filePath,
    this.artworkPath,
    required this.format,
    required this.sizeBytes,
    required this.status,
    required this.progress,
    required this.downloadedAt,
  });

  final String trackId;
  final String filePath;
  final String? artworkPath;
  final String format;
  final int sizeBytes;
  final DownloadStatus status;
  final double progress;
  final DateTime downloadedAt;

  bool get isCompleted => status == DownloadStatus.completed;

  DownloadItem copyWith({
    String? trackId,
    String? filePath,
    String? artworkPath,
    bool clearArtworkPath = false,
    String? format,
    int? sizeBytes,
    DownloadStatus? status,
    double? progress,
    DateTime? downloadedAt,
  }) {
    return DownloadItem(
      trackId: trackId ?? this.trackId,
      filePath: filePath ?? this.filePath,
      artworkPath: clearArtworkPath ? null : (artworkPath ?? this.artworkPath),
      format: format ?? this.format,
      sizeBytes: sizeBytes ?? this.sizeBytes,
      status: status ?? this.status,
      progress: progress ?? this.progress,
      downloadedAt: downloadedAt ?? this.downloadedAt,
    );
  }

  Map<String, dynamic> toJson() => {
    'trackId': trackId,
    'filePath': filePath,
    'artworkPath': artworkPath,
    'format': format,
    'sizeBytes': sizeBytes,
    'status': status.name,
    'progress': progress,
    'downloadedAt': downloadedAt.toIso8601String(),
  };

  factory DownloadItem.fromJson(Map<String, dynamic> json) {
    return DownloadItem(
      trackId: json['trackId'] as String? ?? '',
      filePath: json['filePath'] as String? ?? '',
      artworkPath: json['artworkPath'] as String?,
      format: json['format'] as String? ?? 'm4a',
      sizeBytes: (json['sizeBytes'] as num?)?.toInt() ?? 0,
      status: DownloadStatus.fromString(json['status'] as String?),
      progress: (json['progress'] as num?)?.toDouble() ?? 0.0,
      downloadedAt:
          DateTime.tryParse(json['downloadedAt'] as String? ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0),
    );
  }
}

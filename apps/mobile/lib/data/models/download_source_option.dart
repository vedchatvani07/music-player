import 'package:flutter/foundation.dart';

import 'track.dart';

/// Represents a verified, reachable audio source option displayed inside the
/// reusable download source picker sheet.
@immutable
class DownloadSourceOption {
  const DownloadSourceOption({
    required this.sourceId,
    required this.displayName,
    required this.qualityLabel,
    this.sizeBytes,
    required this.stream,
    required this.sortPriority,
  });

  final String sourceId;
  final String displayName;
  final String qualityLabel;
  final int? sizeBytes;
  final ResolvedStream stream;
  final int sortPriority;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is DownloadSourceOption &&
            runtimeType == other.runtimeType &&
            sourceId == other.sourceId &&
            displayName == other.displayName &&
            qualityLabel == other.qualityLabel &&
            sizeBytes == other.sizeBytes &&
            stream == other.stream &&
            sortPriority == other.sortPriority;
  }

  @override
  int get hashCode => Object.hash(
    sourceId,
    displayName,
    qualityLabel,
    sizeBytes,
    stream,
    sortPriority,
  );
}

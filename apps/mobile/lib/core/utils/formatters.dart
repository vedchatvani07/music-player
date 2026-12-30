/// Formatting and filename sanitization utilities for MELØ Mobile.
abstract final class MeloFormatters {
  /// Formats a duration in milliseconds as `m:ss` (or `h:mm:ss` for >= 1h).
  static String formatDurationMs(int durationMs) {
    if (durationMs <= 0) return '0:00';
    final totalSeconds = durationMs ~/ 1000;
    final hours = totalSeconds ~/ 3600;
    final minutes = (totalSeconds % 3600) ~/ 60;
    final seconds = totalSeconds % 60;
    final paddedSeconds = seconds.toString().padLeft(2, '0');
    if (hours > 0) {
      final paddedMinutes = minutes.toString().padLeft(2, '0');
      return '$hours:$paddedMinutes:$paddedSeconds';
    }
    return '$minutes:$paddedSeconds';
  }

  /// Formats an artist subtitle, hiding `0:00` when [durationMs] is missing.
  static String formatArtistSubtitle(String artist, int durationMs) =>
      durationMs > 0 ? '$artist · ${formatDurationMs(durationMs)}' : artist;

  /// Formats a [Duration] object using [formatDurationMs].
  static String formatDuration(Duration duration) =>
      formatDurationMs(duration.inMilliseconds);

  /// Sanitizes an arbitrary track or playlist identifier into a safe filename stem.
  static String sanitizeFileName(String raw) {
    final cleaned = raw
        .trim()
        .replaceAll(RegExp(r'[^a-zA-Z0-9._-]+'), '_')
        .replaceAll(RegExp(r'_+'), '_')
        .replaceAll(RegExp(r'^_+|_+$'), '');
    if (cleaned.isEmpty) return 'track';
    if (cleaned.length > 96) {
      return cleaned.substring(0, 96);
    }
    return cleaned;
  }

  /// Strips filesystem-reserved characters while keeping human-readable spaces.
  static String sanitizeHumanFileComponent(
    String raw, {
    String fallback = 'Unknown',
    int maxLength = 72,
  }) {
    var cleaned = raw
        .replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1F]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim()
        .replaceAll(RegExp(r'^[.\s]+|[.\s]+$'), '');
    if (cleaned.isEmpty) {
      cleaned = fallback;
    }
    if (cleaned.length > maxLength) {
      cleaned = cleaned.substring(0, maxLength).trimRight();
      cleaned = cleaned.replaceAll(RegExp(r'[.\s]+$'), '');
    }
    return cleaned.isEmpty ? fallback : cleaned;
  }

  /// Builds a clean `<Sanitized Artist> - <Sanitized Title>.<ext>` filename.
  /// When [videoId] is supplied the filename is portable across reinstalls:
  /// `<Artist> - <Title> [<videoId>].<ext>`.
  static String buildHumanReadableAudioFileName({
    required String artist,
    required String title,
    required String ext,
    String? videoId,
    int? duplicateIndex,
  }) {
    final cleanArtist = sanitizeHumanFileComponent(
      artist,
      fallback: 'Unknown Artist',
      maxLength: 60,
    );
    final cleanTitle = sanitizeHumanFileComponent(
      title,
      fallback: 'Unknown Track',
      maxLength: 75,
    );
    var stem = '$cleanArtist - $cleanTitle';
    final cleanVideoId = videoId?.trim() ?? '';
    final hasVideoId = RegExp(
      r'^[A-Za-z0-9_-]{6,32}$',
    ).hasMatch(cleanVideoId);
    if (hasVideoId) {
      stem = '$stem [$cleanVideoId]';
    }
    if (stem.length > 160) {
      if (hasVideoId) {
        // Keep the trailing `[videoId]` intact while clamping the title part.
        final suffix = ' [$cleanVideoId]';
        stem = '${stem.substring(0, 160 - suffix.length).trimRight()}$suffix';
      } else {
        stem = stem.substring(0, 140).trimRight();
      }
    }
    if (duplicateIndex != null && duplicateIndex > 1) {
      stem = '$stem ($duplicateIndex)';
    }
    final cleanExt = ext.trim().toLowerCase().replaceAll('.', '');
    final finalExt = cleanExt.isEmpty ? 'm4a' : cleanExt;
    return '$stem.$finalExt';
  }

  /// Formats a byte count cleanly for Settings and Downloads displays.
  static String formatBytes(int bytes) {
    if (bytes <= 0) return '0 MB';
    const kb = 1024;
    const mb = kb * 1024;
    const gb = mb * 1024;
    if (bytes >= gb) {
      return '${(bytes / gb).toStringAsFixed(2)} GB';
    }
    if (bytes >= mb) {
      return '${(bytes / mb).toStringAsFixed(1)} MB';
    }
    if (bytes >= kb) {
      return '${(bytes / kb).toStringAsFixed(0)} KB';
    }
    return '$bytes B';
  }
}

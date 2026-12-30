import 'dart:math' as math;

import '../data/models/track.dart';

/// Result of slicing a full playback queue into a bounded `MediaSession` window.
class MediaSessionQueueWindow {
  const MediaSessionQueueWindow({
    required this.tracks,
    required this.startIndex,
    required this.endExclusive,
    required this.remainingAhead,
  });

  final List<Track> tracks;
  final int startIndex;
  final int endExclusive;
  final int remainingAhead;
}

/// Result of shuffling upcoming tracks while preserving pinned user-queued items.
class BoundedShuffleResult {
  const BoundedShuffleResult({
    required this.tracks,
    required this.autoplayFlags,
    required this.userQueueCount,
  });

  final List<Track> tracks;
  final List<bool> autoplayFlags;
  final int userQueueCount;
}

/// Bounded queue windowing and user-queue-safe shuffle planner.
abstract final class BoundedQueuePlanner {
  static const int windowAhead = 25;
  static const int lowWater = 12;
  static const int maxHistoryRetained = 50;

  /// Returns whether upcoming track count has fallen below [lowWater]
  /// and background autoplay/radio replenishment should run.
  static bool needsRefill(
    int totalLength,
    int currentIndex, {
    int threshold = lowWater,
  }) {
    if (totalLength <= 0) return false;
    final safeIdx = currentIndex < 0 ? 0 : currentIndex;
    final remaining = totalLength - 1 - safeIdx;
    return remaining < threshold;
  }

  /// Extracts a bounded slice centered around [currentIndex] for system
  /// `MediaSession` IPC (`maxHistory` past items + current + [ahead] upcoming).
  static MediaSessionQueueWindow buildMediaSessionSlice(
    List<Track> tracks,
    int currentIndex, {
    int ahead = windowAhead,
    int maxHistory = maxHistoryRetained,
  }) {
    if (tracks.isEmpty) {
      return const MediaSessionQueueWindow(
        tracks: <Track>[],
        startIndex: 0,
        endExclusive: 0,
        remainingAhead: 0,
      );
    }
    final int safeIdx = currentIndex.clamp(0, tracks.length - 1).toInt();
    final int start = math.max<int>(0, safeIdx - math.max<int>(0, maxHistory));
    final int end = math.min<int>(
      tracks.length,
      safeIdx + 1 + math.max<int>(1, ahead),
    );
    final int remainingAhead = math.max<int>(0, tracks.length - 1 - safeIdx);
    return MediaSessionQueueWindow(
      tracks: List<Track>.unmodifiable(tracks.sublist(start, end)),
      startIndex: start,
      endExclusive: end,
      remainingAhead: remainingAhead,
    );
  }

  /// Trims played history older than [maxHistory] tracks behind [currentIndex].
  static ({
    List<Track> tracks,
    List<bool> autoplayFlags,
    int currentIndex,
    int trimmedCount,
  }) trimPlayedHistory({
    required List<Track> tracks,
    required List<bool> autoplayFlags,
    required int currentIndex,
    int maxHistory = maxHistoryRetained,
  }) {
    if (tracks.isEmpty || currentIndex <= maxHistory) {
      return (
        tracks: tracks,
        autoplayFlags: autoplayFlags,
        currentIndex: currentIndex,
        trimmedCount: 0,
      );
    }
    final trim = currentIndex - maxHistory;
    final nextTracks = List<Track>.unmodifiable(tracks.sublist(trim));
    final nextFlags = autoplayFlags.length == tracks.length
        ? List<bool>.unmodifiable(autoplayFlags.sublist(trim))
        : List<bool>.unmodifiable(List<bool>.filled(nextTracks.length, false));
    return (
      tracks: nextTracks,
      autoplayFlags: nextFlags,
      currentIndex: currentIndex - trim,
      trimmedCount: trim,
    );
  }

  /// Shuffles all unpinned upcoming tracks starting after [userQueueCount]
  /// pinned items, preserving `[0 .. currentIndex]` and pinned user-queue items.
  static BoundedShuffleResult shuffleUpcomingPreservingUserQueue({
    required List<Track> tracks,
    required List<bool> autoplayFlags,
    required int currentIndex,
    required int userQueueCount,
    math.Random? random,
  }) {
    final safeBase = (currentIndex + 1).clamp(0, tracks.length).toInt();
    final pinnedEnd = (safeBase + math.max(0, userQueueCount))
        .clamp(safeBase, tracks.length)
        .toInt();
    final safeFlags = autoplayFlags.length == tracks.length
        ? autoplayFlags
        : List<bool>.filled(tracks.length, false);

    if (pinnedEnd >= tracks.length) {
      return BoundedShuffleResult(
        tracks: List<Track>.unmodifiable(tracks),
        autoplayFlags: List<bool>.unmodifiable(safeFlags),
        userQueueCount: pinnedEnd - safeBase,
      );
    }

    final pairs = [
      for (var i = pinnedEnd; i < tracks.length; i++)
        (track: tracks[i], isAuto: safeFlags[i]),
    ]..shuffle(random);

    return BoundedShuffleResult(
      tracks: List<Track>.unmodifiable([
        ...tracks.sublist(0, pinnedEnd),
        for (final p in pairs) p.track,
      ]),
      autoplayFlags: List<bool>.unmodifiable([
        ...safeFlags.sublist(0, pinnedEnd),
        for (final p in pairs) p.isAuto,
      ]),
      userQueueCount: pinnedEnd - safeBase,
    );
  }
}

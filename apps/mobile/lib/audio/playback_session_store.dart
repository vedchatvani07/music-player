import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../data/models/track.dart';

/// Compact, locally stored snapshot of the user's personal playback session.
///
/// Stored 100% on-device (SharedPreferences) under
/// `melo_last_playback_session_v1`. Never synced to Cloudflare D1.
class PlaybackSessionSnapshot {
  const PlaybackSessionSnapshot({
    required this.queue,
    required this.currentIndex,
    required this.positionMs,
    required this.shuffleEnabled,
    required this.repeatModeName,
    required this.queueSourceLabel,
    required this.savedAtMs,
    this.autoplayFlags = const <bool>[],
  });

  static const int maxQueueLength = 150;

  final List<Track> queue;
  final List<bool> autoplayFlags;
  final int currentIndex;
  final int positionMs;
  final bool shuffleEnabled;
  final String repeatModeName;
  final String queueSourceLabel;
  final int savedAtMs;

  bool get isValid =>
      queue.isNotEmpty &&
      currentIndex >= 0 &&
      currentIndex < queue.length &&
      positionMs >= 0;

  /// Builds a bounded snapshot sliced cleanly around [currentIndex].
  static PlaybackSessionSnapshot build({
    required List<Track> queue,
    required List<bool> autoplayFlags,
    required int currentIndex,
    required int positionMs,
    required int trackDurationMs,
    required bool shuffleEnabled,
    required String repeatModeName,
    required String queueSourceLabel,
    required int savedAtMs,
    int maxQueueLength = maxQueueLength,
  }) {
    if (queue.isEmpty) {
      return PlaybackSessionSnapshot(
        queue: const <Track>[],
        autoplayFlags: const <bool>[],
        currentIndex: -1,
        positionMs: 0,
        shuffleEnabled: shuffleEnabled,
        repeatModeName: repeatModeName,
        queueSourceLabel: queueSourceLabel,
        savedAtMs: savedAtMs,
      );
    }
    final safeIndex = currentIndex.clamp(0, queue.length - 1);
    var start = 0;
    var end = queue.length;
    if (queue.length > maxQueueLength) {
      start = (safeIndex - maxQueueLength ~/ 2).clamp(
        0,
        queue.length - maxQueueLength,
      );
      end = start + maxQueueLength;
    }
    final slicedQueue = List<Track>.unmodifiable(queue.sublist(start, end));
    final slicedFlags = List<bool>.unmodifiable([
      for (var i = start; i < end; i++)
        i < autoplayFlags.length ? autoplayFlags[i] : false,
    ]);
    final slicedIndex = safeIndex - start;

    var safePosition = positionMs < 0 ? 0 : positionMs;
    if (trackDurationMs > 0) {
      if (safePosition > trackDurationMs) safePosition = trackDurationMs;
      if (trackDurationMs - safePosition <= 3000) safePosition = 0;
    }
    return PlaybackSessionSnapshot(
      queue: slicedQueue,
      autoplayFlags: slicedFlags,
      currentIndex: slicedIndex,
      positionMs: safePosition,
      shuffleEnabled: shuffleEnabled,
      repeatModeName: repeatModeName,
      queueSourceLabel: queueSourceLabel,
      savedAtMs: savedAtMs,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'queue': [for (final t in queue) t.toJson()],
    'autoplayFlags': autoplayFlags,
    'currentIndex': currentIndex,
    'positionMs': positionMs,
    'shuffleMode': shuffleEnabled,
    'repeatMode': repeatModeName,
    'queueSourceLabel': queueSourceLabel,
    'savedAtMs': savedAtMs,
  };

  static PlaybackSessionSnapshot? tryParse(Object? raw) {
    try {
      if (raw is! String || raw.trim().isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      final map = decoded.cast<String, dynamic>();
      final rawQueue = map['queue'];
      if (rawQueue is! List || rawQueue.isEmpty) return null;
      final tracks = <Track>[];
      for (final item in rawQueue) {
        if (item is! Map) continue;
        final track = Track.fromJson(item.cast<String, dynamic>());
        if (track.id.trim().isEmpty) continue;
        tracks.add(track);
      }
      if (tracks.isEmpty) return null;
      final idxRaw = (map['currentIndex'] as num?)?.toInt() ?? 0;
      final idx = idxRaw.clamp(0, tracks.length - 1);
      final pos = ((map['positionMs'] as num?)?.toInt() ?? 0).clamp(
        0,
        1 << 30,
      );
      final rawFlags = map['autoplayFlags'];
      final flags = <bool>[
        for (var i = 0; i < tracks.length; i++)
          rawFlags is List && i < rawFlags.length
              ? rawFlags[i] == true
              : false,
      ];
      return PlaybackSessionSnapshot(
        queue: List<Track>.unmodifiable(tracks),
        autoplayFlags: List<bool>.unmodifiable(flags),
        currentIndex: idx,
        positionMs: pos,
        shuffleEnabled: map['shuffleMode'] == true,
        repeatModeName: (map['repeatMode'] as String?) ?? 'off',
        queueSourceLabel: (map['queueSourceLabel'] as String?) ?? 'library',
        savedAtMs: (map['savedAtMs'] as num?)?.toInt() ?? 0,
      );
    } catch (_) {
      return null;
    }
  }
}

/// Persistence contract for the personal playback session snapshot.
abstract class PlaybackSessionStore {
  Future<PlaybackSessionSnapshot?> load();
  Future<void> save(PlaybackSessionSnapshot snapshot);
  Future<void> clear();
}

/// Default on-device store backed by [SharedPreferences].
class SharedPrefsPlaybackSessionStore implements PlaybackSessionStore {
  const SharedPrefsPlaybackSessionStore();

  static const String storageKey = 'melo_last_playback_session_v1';

  @override
  Future<PlaybackSessionSnapshot?> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return PlaybackSessionSnapshot.tryParse(prefs.getString(storageKey));
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> save(PlaybackSessionSnapshot snapshot) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(storageKey, jsonEncode(snapshot.toJson()));
    } catch (_) {
      // Local snapshot persistence is best-effort and must never break playback.
    }
  }

  @override
  Future<void> clear() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(storageKey);
    } catch (_) {}
  }
}

/// Simple in-memory store for deterministic tests.
class InMemoryPlaybackSessionStore implements PlaybackSessionStore {
  PlaybackSessionSnapshot? snapshot;
  int saveCount = 0;
  int clearCount = 0;

  @override
  Future<PlaybackSessionSnapshot?> load() async => snapshot;

  @override
  Future<void> save(PlaybackSessionSnapshot value) async {
    snapshot = value;
    saveCount++;
  }

  @override
  Future<void> clear() async {
    snapshot = null;
    clearCount++;
  }
}

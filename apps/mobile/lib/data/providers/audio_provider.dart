import 'package:dio/dio.dart';

import '../../core/utils/track_normalization.dart';
import '../models/track.dart';

/// Process-wide zero-I/O local audio index populated by `CacheManager` on
/// startup and updated whenever downloads complete or are deleted.
/// Maps both `trackId -> filePath` AND normalized `"title|primaryArtist" -> filePath`
/// so cross-source playlist tracks hit local files in 0 ms without network calls.
abstract final class LocalAudioIndex {
  static Map<String, String> _byTrackId = const <String, String>{};
  static Map<String, String> _byNormalizedKey = const <String, String>{};

  static String normalizedKey(String? title, String? artist) =>
      canonicalTrackLookupKey(title, artist);

  static ({String trackId, String filePath})? lookupEntry(Track track) {
    final direct = _byTrackId[track.id];
    if (direct != null && direct.isNotEmpty) {
      return (trackId: track.id, filePath: direct);
    }
    final key = normalizedKey(track.title, track.artist);
    if (key.isNotEmpty) {
      final normHit = _byNormalizedKey[key];
      if (normHit != null && normHit.isNotEmpty) {
        for (final entry in _byTrackId.entries) {
          if (entry.value == normHit) {
            return (trackId: entry.key, filePath: normHit);
          }
        }
        return (trackId: track.id, filePath: normHit);
      }
    }
    return null;
  }

  static String? lookup(Track track) => lookupEntry(track)?.filePath;

  static String? lookupByTrackId(String? trackId) {
    if (trackId == null || trackId.isEmpty) return null;
    return _byTrackId[trackId];
  }

  static bool hasLocal(Track track) => lookup(track) != null;

  static void replaceAll({
    required Map<String, String> byTrackId,
    Map<String, String> byNormalizedKey = const <String, String>{},
  }) {
    _byTrackId = Map<String, String>.unmodifiable(byTrackId);
    _byNormalizedKey = Map<String, String>.unmodifiable(byNormalizedKey);
  }

  static void put(
    String trackId,
    String filePath, {
    String? title,
    String? artist,
  }) {
    if (trackId.isEmpty || filePath.isEmpty) return;
    final nextIds = Map<String, String>.from(_byTrackId)..[trackId] = filePath;
    _byTrackId = Map<String, String>.unmodifiable(nextIds);
    final key = normalizedKey(title, artist);
    if (key.isNotEmpty) {
      final nextNorm = Map<String, String>.from(_byNormalizedKey)
        ..[key] = filePath;
      _byNormalizedKey = Map<String, String>.unmodifiable(nextNorm);
    }
  }

  static void remove(String trackId, {String? title, String? artist}) {
    if (!_byTrackId.containsKey(trackId)) return;
    final removedPath = _byTrackId[trackId];
    final nextIds = Map<String, String>.from(_byTrackId)..remove(trackId);
    _byTrackId = Map<String, String>.unmodifiable(nextIds);
    final key = normalizedKey(title, artist);
    if (key.isNotEmpty && _byNormalizedKey[key] == removedPath) {
      final nextNorm = Map<String, String>.from(_byNormalizedKey)..remove(key);
      _byNormalizedKey = Map<String, String>.unmodifiable(nextNorm);
    }
  }

  static void clear() {
    _byTrackId = const <String, String>{};
    _byNormalizedKey = const <String, String>{};
  }
}

/// Pure Dart audio source provider contract for MELØ Mobile.
abstract interface class AudioSourceProvider {
  String get sourceKey;

  Future<List<Track>> search(
    String query, {
    int limit = 20,
    CancelToken? cancelToken,
  });

  Future<ResolvedStream?> resolveStream(
    Track track, {
    required AudioQualityPreset quality,
    CancelToken? cancelToken,
  });
}

/// Abstract seam allowing [StreamResolver] to check Tier 1 stream cache
/// without directly depending on Step 1C's `CacheManager`.
abstract interface class StreamCacheLookup {
  Future<ResolvedStream?> getCachedStream(String trackId);
}

class NoOpStreamCacheLookup implements StreamCacheLookup {
  const NoOpStreamCacheLookup();

  @override
  Future<ResolvedStream?> getCachedStream(String trackId) async => null;
}

/// Decodes common HTML entities returned by public music catalog endpoints.
String decodeHtmlEntities(String input) {
  if (!input.contains('&')) return input;
  var out = input
      .replaceAll('&amp;', '&')
      .replaceAll('&quot;', '"')
      .replaceAll('&#039;', "'")
      .replaceAll('&#39;', "'")
      .replaceAll('&apos;', "'")
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&nbsp;', ' ');

  out = out.replaceAllMapped(RegExp(r'&#x([0-9a-fA-F]+);'), (m) {
    final code = int.tryParse(m.group(1)!, radix: 16);
    return code != null ? String.fromCharCode(code) : m.group(0)!;
  });
  out = out.replaceAllMapped(RegExp(r'&#(\d+);'), (m) {
    final code = int.tryParse(m.group(1)!);
    return code != null ? String.fromCharCode(code) : m.group(0)!;
  });
  return out;
}

/// Builds a concise cross-source search query (strips `[...]` and `(From ...)`
/// soundtrack tags and keeps only the primary artist before `,`, `&`, `/`).
String buildCleanSearchQuery(Track track) {
  final cleanTitle = track.title
      .replaceAll(RegExp(r'\s*\[[^\]]*\]'), '')
      .replaceAll(
        RegExp(
          r'\s*\((?:from|original|official|lyric|audio|video|music|remaster(?:ed)?|feat\.?|ft\.?)[^)]*\)',
          caseSensitive: false,
        ),
        '',
      )
      .trim();
  final primaryArtist = track.artist.split(RegExp(r'[,&/]')).first.trim();
  final query = '$cleanTitle $primaryArtist'.trim();
  return query.isNotEmpty ? query : '${track.title} ${track.artist}'.trim();
}

/// Normalizes titles and artists for cross-source and imported track matching.
String normalizeMatchText(String text) {
  return decodeHtmlEntities(text)
      .toLowerCase()
      .replaceAll(
        RegExp(
          r'\((?:from|original|official|lyric|audio|video|music|hd|4k|remaster(?:ed)?|feat\.?|ft\.?)[^)]*\)',
          caseSensitive: false,
        ),
        ' ',
      )
      .replaceAll(RegExp(r'\[[^\]]*\]'), ' ')
      .replaceAll(
        RegExp(r'\b(?:feat|ft)\b', caseSensitive: false),
        ' ',
      )
      .replaceAll(RegExp(r'[^\p{L}\p{M}\p{N}\s]', unicode: true), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
}

Set<String> _tokenize(String text) {
  final norm = normalizeMatchText(text);
  if (norm.isEmpty) return const <String>{};
  return norm.split(' ').where((w) => w.isNotEmpty).toSet();
}

double _tokenOverlapScore(Set<String> a, Set<String> b) {
  if (a.isEmpty || b.isEmpty) return 0.0;
  var hits = 0;
  for (final token in a) {
    if (b.contains(token)) hits++;
  }
  return (2.0 * hits) / (a.length + b.length);
}

/// Strips trailing parenthetical/bracket tags when comparing core track titles.
String _stripTitleTagsForMatch(String title) {
  return decodeHtmlEntities(title)
      .replaceAll(RegExp(r'\s*\([^)]*\)'), ' ')
      .replaceAll(RegExp(r'\s*\[[^\]]*\]'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
}

/// Selects the strongest match from [candidates] respecting [maxDurationDeltaMs]
/// and strict primary-title + artist validation so unrelated tracks on the same
/// album (e.g. "Superhero" vs "Creepin'") never cross-match.
Track? findBestTrackMatch(
  Track target,
  List<Track> candidates, {
  int maxDurationDeltaMs = 10000,
}) {
  if (candidates.isEmpty) return null;

  final strippedTargetTitle = _stripTitleTagsForMatch(target.title);
  final targetTitleTokens = _tokenize(
    strippedTargetTitle.isNotEmpty ? strippedTargetTitle : target.title,
  );
  final targetArtistTokens = _tokenize(target.artist);
  final targetNormTitle = normalizeMatchText(
    strippedTargetTitle.isNotEmpty ? strippedTargetTitle : target.title,
  );

  Track? best;
  var bestScore = -1.0;

  for (final candidate in candidates) {
    if (target.durationMs > 0 && candidate.durationMs > 0) {
      final delta = (target.durationMs - candidate.durationMs).abs();
      if (delta > maxDurationDeltaMs) {
        continue;
      }
    }

    final strippedCandTitle = _stripTitleTagsForMatch(candidate.title);
    final candTitleTokens = _tokenize(
      strippedCandTitle.isNotEmpty ? strippedCandTitle : candidate.title,
    );
    final titleScore = _tokenOverlapScore(targetTitleTokens, candTitleTokens);
    final candNorm = normalizeMatchText(
      strippedCandTitle.isNotEmpty ? strippedCandTitle : candidate.title,
    );
    final exactContains = targetNormTitle.isNotEmpty &&
        candNorm.isNotEmpty &&
        (candNorm.contains(targetNormTitle) ||
            targetNormTitle.contains(candNorm));

    if (titleScore < 0.50 && !exactContains) {
      continue;
    }

    final artistScore = targetArtistTokens.isEmpty
        ? 0.5
        : _tokenOverlapScore(
            targetArtistTokens,
            _tokenize(candidate.artist),
          );
    if (targetArtistTokens.isNotEmpty && artistScore < 0.25) {
      continue;
    }

    var durationBonus = 0.0;
    if (target.durationMs > 0 && candidate.durationMs > 0) {
      final delta = (target.durationMs - candidate.durationMs).abs();
      durationBonus = (1.0 - (delta / maxDurationDeltaMs)).clamp(0.0, 1.0) * 0.25;
    }

    final totalScore = titleScore * 0.55 + artistScore * 0.20 + durationBonus;
    if (totalScore > bestScore) {
      bestScore = totalScore;
      best = candidate;
    }
  }

  return best;
}

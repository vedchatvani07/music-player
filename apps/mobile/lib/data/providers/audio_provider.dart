import 'package:dio/dio.dart';

import '../models/track.dart';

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
      .replaceAll(RegExp(r'[^a-z0-9\s]'), ' ')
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

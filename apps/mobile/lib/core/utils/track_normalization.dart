import 'dart:math' as math;

import '../../data/models/track.dart';

final RegExp _topicDashRegex = RegExp(r'\s*-\s*topic\b', caseSensitive: false);
final RegExp _bracketChannelRegex = RegExp(
  r'\s*[\(\[]\s*(?:official|topic|vevo)\s*[\)\]]$',
  caseSensitive: false,
);
final RegExp _trailingChannelWordRegex = RegExp(
  r'\s+(?:vevo|official)$',
  caseSensitive: false,
);
final RegExp _trailingCamelVevoRegex = RegExp(r'(?<=[A-Za-z])(?:VEVO|Vevo)$');
final RegExp _collabSplitRegex = RegExp(
  r',|&|/|\b(?:feat|ft|featuring|with|x)\b\.?',
  caseSensitive: false,
);
final RegExp _leadingTheRegex = RegExp(r'^the\s+');

/// Strips auto-generated channel suffixes (`- Topic`, `VEVO`, `Official`)
/// and extracts the primary artist name for clean UI presentation.
String cleanDisplayArtistName(String raw) {
  var cleaned = raw.trim();
  if (cleaned.isEmpty) return '';
  cleaned = cleaned
      .replaceAll(_topicDashRegex, '')
      .replaceAll(_bracketChannelRegex, '')
      .replaceAll(_trailingChannelWordRegex, '')
      .replaceAll(_trailingCamelVevoRegex, '')
      .trim();
  return extractPrimaryArtist(cleaned);
}

/// Extracts the primary artist segment before featuring/collaboration delimiters.
String extractPrimaryArtist(String raw) {
  final cleaned = raw.trim();
  if (cleaned.isEmpty) return '';
  final parts = cleaned.split(_collabSplitRegex);
  final first = parts.first.trim();
  return first.isNotEmpty ? first : cleaned;
}

/// Folds common accented Latin characters to ASCII equivalents.
String _foldLatinAccents(String input) {
  var hasNonAscii = false;
  for (var i = 0; i < input.length; i++) {
    if (input.codeUnitAt(i) > 127) {
      hasNonAscii = true;
      break;
    }
  }
  if (!hasNonAscii) return input;
  const map = {
    'á': 'a',
    'à': 'a',
    'â': 'a',
    'ä': 'a',
    'ã': 'a',
    'å': 'a',
    'é': 'e',
    'è': 'e',
    'ê': 'e',
    'ë': 'e',
    'í': 'i',
    'ì': 'i',
    'î': 'i',
    'ï': 'i',
    'ó': 'o',
    'ò': 'o',
    'ô': 'o',
    'ö': 'o',
    'õ': 'o',
    'ø': 'o',
    'ú': 'u',
    'ù': 'u',
    'û': 'u',
    'ü': 'u',
    'ñ': 'n',
    'ç': 'c',
    'ý': 'y',
    'ÿ': 'y',
  };
  final buffer = StringBuffer();
  for (final rune in input.runes) {
    final ch = String.fromCharCode(rune);
    buffer.write(map[ch] ?? ch);
  }
  return buffer.toString();
}

/// Normalizes an artist name into a canonical lowercase lookup key.
String normalizePrimaryArtist(String raw) {
  final primary = cleanDisplayArtistName(raw).toLowerCase();
  return _foldLatinAccents(primary)
      .replaceAll(_nonAlnumSpaceRegex, ' ')
      .replaceAll(_collapseWhitespaceRegex, ' ')
      .trim();
}

/// Canonical artist deduplication key that strips `- Topic`, `VEVO`, `Official`,
/// collaborators, accents, punctuation, and a leading `"the "` article.
String canonicalArtistKey(String rawArtist) {
  final norm = normalizePrimaryArtist(rawArtist);
  return norm.replaceFirst(_leadingTheRegex, '').trim();
}

/// Computes Levenshtein edit distance between two canonical artist keys.
int artistEditDistance(String a, String b) {
  if (a == b) return 0;
  if (a.isEmpty) return b.length;
  if (b.isEmpty) return a.length;

  var prev = List<int>.generate(b.length + 1, (i) => i);
  var curr = List<int>.filled(b.length + 1, 0);

  for (var i = 1; i <= a.length; i++) {
    curr[0] = i;
    final ca = a.codeUnitAt(i - 1);
    for (var j = 1; j <= b.length; j++) {
      final cost = ca == b.codeUnitAt(j - 1) ? 0 : 1;
      curr[j] = math.min(
        math.min(curr[j - 1] + 1, prev[j] + 1),
        prev[j - 1] + cost,
      );
    }
    final tmp = prev;
    prev = curr;
    curr = tmp;
  }
  return prev[b.length];
}

/// Returns true when two canonical artist keys represent the same artist or
/// near-identical clone spelling (e.g., `"weeknd"` vs `"weekend"`).
bool isNearDuplicateArtistKey(String keyA, String keyB) {
  if (keyA.isEmpty || keyB.isEmpty) return false;
  if (keyA == keyB) return true;
  if (math.min(keyA.length, keyB.length) < 6) return false;
  if ((keyA.length - keyB.length).abs() > 1) return false;
  return artistEditDistance(keyA, keyB) <= 1;
}

/// Deduplicates artist entries using [canonicalArtistKey] and near-duplicate
/// clone matching, preserving the highest-quality canonical representative.
List<T> deduplicateArtistEntries<T>(
  Iterable<T> entries, {
  required String Function(T item) nameOf,
  String? Function(T item)? artworkOf,
  double Function(T item)? scoreOf,
  T Function(T winner, T loser)? onMerge,
}) {
  final clusters = <({String key, T item, double quality})>[];

  double qualityRank(T item) {
    final raw = nameOf(item).trim();
    final cleaned = cleanDisplayArtistName(raw);
    final score = scoreOf?.call(item) ?? 0.0;
    final hasArt = (artworkOf?.call(item)?.trim().isNotEmpty ?? false) ? 100.0 : 0.0;
    final cleanBonus = raw == cleaned ? 20.0 : 0.0;
    final articleBonus =
        cleaned.toLowerCase().startsWith('the ') ? 10.0 : 0.0;
    return score * 1000.0 + hasArt + cleanBonus + articleBonus;
  }

  for (final item in entries) {
    final key = canonicalArtistKey(nameOf(item));
    if (key.isEmpty) continue;
    final quality = qualityRank(item);

    var matchedIdx = -1;
    for (var i = 0; i < clusters.length; i++) {
      if (isNearDuplicateArtistKey(clusters[i].key, key)) {
        matchedIdx = i;
        break;
      }
    }

    if (matchedIdx == -1) {
      clusters.add((key: key, item: item, quality: quality));
    } else {
      final existing = clusters[matchedIdx];
      if (quality > existing.quality) {
        final merged =
            onMerge != null ? onMerge(item, existing.item) : item;
        clusters[matchedIdx] = (key: key, item: merged, quality: quality);
      } else {
        final merged =
            onMerge != null ? onMerge(existing.item, item) : existing.item;
        clusters[matchedIdx] = (
          key: existing.key,
          item: merged,
          quality: existing.quality,
        );
      }
    }
  }

  return clusters.map((c) => c.item).toList(growable: false);
}

final RegExp _bracketedSegmentRegex = RegExp(r'[\(\[]([^\)\]]+)[\)\]]');
final RegExp _nonAlnumSpaceRegex = RegExp(
  r'[^\p{L}\p{M}\p{N}\s]+',
  unicode: true,
);
final RegExp _collapseWhitespaceRegex = RegExp(r'\s+');
const List<String> _stripBracketKeywords = <String>[
  'feat',
  'ft',
  'official',
  'lyric',
  'video',
  'audio',
  'hd',
  '4k',
  'remaster',
  'from',
];

final RegExp _canonicalStripFeatRegex = RegExp(
  r'\b(?:feat\.?|ft\.?|featuring)\b.*$',
  caseSensitive: false,
);
final RegExp _canonicalFromRegex = RegExp(
  r'\(\s*from\s+[^)]*\)',
  caseSensitive: false,
);

/// Single canonical track lookup key shared across LocalAudioIndex,
/// LocalArtworkIndex, StreamResolver search deduplication, playlist duplicate
/// detection, and Discovery Paradise unheard/dismissed filtering.
String canonicalTrackLookupKey(String? title, String? artist) {
  var rawTitle = (title ?? '').toLowerCase().trim();
  if (rawTitle.isEmpty) return '';
  rawTitle = rawTitle
      .replaceAll(_canonicalFromRegex, ' ')
      .replaceAll(RegExp(r'\s*\[[^\]]*\]'), ' ')
      .replaceAllMapped(_bracketedSegmentRegex, (m) {
        final inner = m.group(1) ?? '';
        for (final kw in _stripBracketKeywords) {
          if (inner.contains(kw)) return ' ';
        }
        return inner;
      })
      .replaceAll(_canonicalStripFeatRegex, ' ');
  final normTitle = _foldLatinAccents(rawTitle)
      .replaceAll(_nonAlnumSpaceRegex, ' ')
      .replaceAll(_collapseWhitespaceRegex, ' ')
      .trim();
  if (normTitle.isEmpty) return '';
  final normArtist = normalizePrimaryArtist(artist ?? '');
  return '$normTitle|$normArtist';
}

/// Normalizes a track title by stripping parenthetical descriptors and
/// non-alphanumeric punctuation for cross-source deduplication in O(N) time.
String normalizeRecommendationTitle(String raw) {
  var lower = raw.toLowerCase().trim();
  lower = lower.replaceAllMapped(_bracketedSegmentRegex, (m) {
    final inner = m.group(1) ?? '';
    for (final kw in _stripBracketKeywords) {
      if (inner.contains(kw)) return ' ';
    }
    return m.group(0)!;
  });
  lower = lower.replaceAll(_nonAlnumSpaceRegex, ' ');
  return lower.replaceAll(_collapseWhitespaceRegex, ' ').trim();
}

/// Canonical cross-provider track key (`normalizedTitle::normalizedPrimaryArtist`).
String normalizedTrackKey(Track track) {
  final title = normalizeRecommendationTitle(track.title);
  final artist = normalizePrimaryArtist(track.artist);
  return '$title::$artist';
}

/// Normalizes artwork URLs by stripping provider-specific dimension suffixes
/// so duplicate covers collapse cleanly.
String normalizeArtworkKey(String? rawUrl) {
  final raw = rawUrl?.trim() ?? '';
  if (raw.isEmpty) return '';
  final uri = Uri.tryParse(raw);
  if (uri == null) return raw.toLowerCase();
  final cleanPath = uri.path
      .replaceAll(RegExp(r'=w\d+[^/]*$', caseSensitive: false), '')
      .replaceAll(RegExp(r'=s\d+[^/]*$', caseSensitive: false), '')
      .replaceAll(RegExp(r'/\d+x\d+[^/]*$', caseSensitive: false), '')
      .replaceAll(RegExp(r'-\d+x\d+(?=\.[a-z0-9]+$)', caseSensitive: false), '')
      .replaceAll(
        RegExp(r'/(?:maxres|sd|hq|mq)?default\.(?:jpg|webp)$', caseSensitive: false),
        '',
      );
  return '${uri.scheme}://${uri.host.toLowerCase()}${cleanPath.toLowerCase()}';
}

final RegExp _youtubeVideoIdPattern = RegExp(r'^[a-zA-Z0-9_-]{6,20}$');

/// Extracts a valid YouTube thumbnail URL when a track belongs to YouTube.
String? fallbackYouTubeArtworkUrl(Track track) {
  final isYoutube =
      track.source == 'youtube' || track.id.startsWith('yt:');
  if (!isYoutube) return null;

  var candidateId = track.sourceId.trim();
  if (candidateId.isEmpty && track.id.startsWith('yt:')) {
    candidateId = track.id.substring(3).trim();
  }
  if (_youtubeVideoIdPattern.hasMatch(candidateId)) {
    return 'https://i.ytimg.com/vi/$candidateId/hqdefault.jpg';
  }
  return null;
}

/// Returns [track] with a non-empty fallback cover URL if missing.
Track ensureTrackArtworkFallback(Track track) {
  final current = track.artworkUrl?.trim() ?? '';
  if (current.isNotEmpty) return track;
  final fallback = fallbackYouTubeArtworkUrl(track);
  if (fallback == null) return track;
  return track.copyWith(artworkUrl: fallback);
}

final RegExp _junkDiscoveryVariantRegex = RegExp(
  r'[\(\[]\s*(?:live|acoustic|slowed|sped\s*up|karaoke|tribute|cover|remix)\b|\s*-\s*(?:live|slowed|sped\s*up|karaoke|acoustic|remix)\b|\blive\s+at\b|\blive\s+from\b|\blive\s+version\b|\breverb\b|\bnightcore\b|\b8d\s+audio\b|\bmashup\b',
  caseSensitive: false,
);
final RegExp _junkInstrumentalRegex = RegExp(
  r'\(\s*instrumental\b|\[\s*instrumental\b',
  caseSensitive: false,
);
final RegExp _discoveryVariantSuffixRegex = RegExp(
  r'\s*[\(\[]\s*(?:live|acoustic|slowed|sped\s*up|remix|version|edit|reverb|karaoke|instrumental|unplugged|demo|radio\s+edit)[^\)\]]*[\)\]]|\s*-\s*(?:live|remix|slowed|acoustic|sped\s*up|instrumental|version|edit)\b.*$',
  caseSensitive: false,
);

/// Rejects live, acoustic, slowed, sped-up, karaoke, tribute, cover, mashup,
/// 8D, and (unless [allowInstrumental]) instrumental variants from Discovery.
bool isJunkDiscoveryVariant(
  String title, {
  bool allowInstrumental = false,
}) {
  final clean = title.trim();
  if (clean.isEmpty) return true;
  if (_junkDiscoveryVariantRegex.hasMatch(clean)) return true;
  if (!allowInstrumental && _junkInstrumentalRegex.hasMatch(clean)) {
    return true;
  }
  return false;
}

/// Strips variant suffixes (`(live ...)`, `(acoustic ...)`, `(slowed ...)`,
/// `(remix ...)`, `- live`, etc.) before computing [canonicalTrackLookupKey]
/// so playing `"Starboy"` blocks `"Starboy (Live)"`, `"Starboy (Slowed)"`, etc.
String discoveryBaseTrackKey(String? title, String? artist) {
  final raw = (title ?? '').trim();
  if (raw.isEmpty) return '';
  final stripped = raw
      .replaceAll(_discoveryVariantSuffixRegex, ' ')
      .replaceAll(_collapseWhitespaceRegex, ' ')
      .trim();
  return canonicalTrackLookupKey(stripped.isEmpty ? raw : stripped, artist);
}

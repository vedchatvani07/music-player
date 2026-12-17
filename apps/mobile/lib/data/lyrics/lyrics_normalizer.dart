import 'dart:collection';

/// Pure-Dart title/artist normalization, strict result validation, TTML-to-LRC
/// conversion, and client rate-limiting helpers for the 4-tier lyrics waterfall.
class LyricsNormalizer {
  LyricsNormalizer._();

  static final RegExp _noiseBracketRegex = RegExp(
    r'[\(\[](?:[^)\]]*(?:official|audio|video|visualizer|lyric|lyrics|remaster|remastered|deluxe|explicit|clean|version|edit|hd|4k|uhd|hq|mv|slowed|reverb|sped\s*up|acoustic|live|radio|mono|stereo|feat\.?|ft\.?|bonus|soundtrack|ost|from\s+")[^)\]]*)[\)\]]',
    caseSensitive: false,
  );
  static final RegExp _trailingFeatRegex = RegExp(
    r'\s+(?:feat\.?|ft\.?|featuring|with)\s+.+$',
    caseSensitive: false,
  );
  static final RegExp _trailingDashTagRegex = RegExp(
    r'\s*[-–—]\s*(?:official|audio|video|visualizer|lyric\s*video|remaster(?:ed)?|deluxe|live|explicit).*$',
    caseSensitive: false,
  );

  /// Cleans bracketed noise, "feat." tails, and release annotations so
  /// LRCLIB / Unison / SimpMusic lookups match high-hit canonical titles.
  static String normalizeLookupTitle(String rawTitle) {
    var clean = rawTitle.trim();
    if (clean.isEmpty) return '';
    clean = clean.replaceAll(_noiseBracketRegex, ' ');
    clean = clean.replaceAll(_trailingDashTagRegex, '');
    clean = clean.replaceAll(_trailingFeatRegex, '');
    clean = clean.replaceAll(RegExp(r'\s+'), ' ').trim();
    return clean.isNotEmpty ? clean : rawTitle.trim();
  }

  /// Extracts the primary artist before collaborators (`feat.`, `,`, `&`, `•`).
  static String extractPrimaryArtist(String rawArtist) {
    var clean = rawArtist.trim();
    if (clean.isEmpty) return '';
    clean = clean.split(RegExp(r'\s*(?:,|&|•|\bfeat\.?\b|\bft\.?\b|\bx\b)\s*', caseSensitive: false)).first;
    clean = clean.replaceAll(RegExp(r'\s+'), ' ').trim();
    return clean.isNotEmpty ? clean : rawArtist.trim();
  }

  /// Tokenizes strings into normalized lowercase Unicode word tokens.
  static Set<String> tokenizeNormalized(String input) {
    final cleaned = input
        .toLowerCase()
        .replaceAll(RegExp(r"['’`]+"), '')
        .replaceAll(RegExp(r'[^\p{L}\p{N}\s]+', unicode: true), ' ')
        .trim();
    if (cleaned.isEmpty) return const <String>{};
    return cleaned
        .split(RegExp(r'\s+'))
        .where((t) => t.isNotEmpty)
        .toSet();
  }

  static double tokenOverlapRatio(String a, String b) {
    final ta = tokenizeNormalized(a);
    final tb = tokenizeNormalized(b);
    if (ta.isEmpty || tb.isEmpty) return 0.0;
    final intersection = ta.intersection(tb).length;
    final denom = ta.length < tb.length ? ta.length : tb.length;
    if (denom == 0) return 0.0;
    // Also factor union slightly to guard against bloated spam titles.
    final containment = intersection / denom;
    final jaccard = intersection / ta.union(tb).length;
    return containment >= 0.6 && jaccard >= 0.35 ? containment : jaccard;
  }

  static bool artistsMatch(String targetArtist, String candidateArtist) {
    final a = extractPrimaryArtist(targetArtist).toLowerCase().trim();
    final b = extractPrimaryArtist(candidateArtist).toLowerCase().trim();
    if (a.isEmpty || b.isEmpty) return true;

    final normA = tokenizeNormalized(a).join(' ');
    final normB = tokenizeNormalized(b).join(' ');
    if (normA.isEmpty || normB.isEmpty) return true;
    if (normA == normB) return true;
    if (normA.contains(normB) || normB.contains(normA)) return true;

    final tokensA = tokenizeNormalized(targetArtist);
    final tokensB = tokenizeNormalized(candidateArtist);
    if (tokensA.isEmpty || tokensB.isEmpty) return false;
    final inter = tokensA.intersection(tokensB).length;
    final minLen = tokensA.length < tokensB.length ? tokensA.length : tokensB.length;
    return minLen > 0 && (inter / minLen) >= 0.5;
  }

  /// Strict cross-provider result validator:
  /// - Rejects duration delta > 4 seconds whenever both durations are positive.
  /// - Requires normalized title token overlap >= 0.6.
  /// - Requires primary artist match.
  static bool isStrictLyricsMatch({
    required String targetTitle,
    required String targetArtist,
    required int targetDurationMs,
    required String candidateTitle,
    required String candidateArtist,
    int? candidateDurationSec,
    int? candidateDurationMs,
  }) {
    final candMs = candidateDurationMs ??
        (candidateDurationSec != null && candidateDurationSec > 0
            ? candidateDurationSec * 1000
            : 0);
    if (targetDurationMs > 0 && candMs > 0) {
      if ((targetDurationMs - candMs).abs() > 4000) {
        return false;
      }
    }

    final cleanTarget = normalizeLookupTitle(targetTitle);
    final cleanCand = normalizeLookupTitle(candidateTitle);
    final overlap = tokenOverlapRatio(cleanTarget, cleanCand);
    if (overlap < 0.6) {
      return false;
    }

    if (targetArtist.trim().isNotEmpty && candidateArtist.trim().isNotEmpty) {
      if (!artistsMatch(targetArtist, candidateArtist)) {
        return false;
      }
    }
    return true;
  }
}

/// Pure-Dart TTML parser converting `<p begin="..." end="...">...</p>` lines
/// into canonical `[MM:SS.cc]text` LRC format while stripping nested `<span>` tags.
class TtmlParser {
  TtmlParser._();

  static final RegExp _pBlockRegex = RegExp(
    r'<p\b([^>]*)>(.*?)</p>',
    caseSensitive: false,
    dotAll: true,
  );
  static final RegExp _beginAttrRegex = RegExp(
    r'\bbegin\s*=\s*["\x27]([^"\x27]+)["\x27]',
    caseSensitive: false,
  );
  static final RegExp _tagStripRegex = RegExp(r'<[^>]+>', dotAll: true);

  /// Parses TTML XML into synced LRC `[MM:SS.cc]` lines plus plain fallback text.
  static ({String? syncedLrc, String? plainText}) parse(String rawTtml) {
    final trimmed = rawTtml.trim();
    if (trimmed.isEmpty) {
      return (syncedLrc: null, plainText: null);
    }

    final lrcLines = <String>[];
    final plainLines = <String>[];

    for (final match in _pBlockRegex.allMatches(trimmed)) {
      final attrs = match.group(1) ?? '';
      final bodyHtml = match.group(2) ?? '';
      final text = _decodeXmlEntities(
        bodyHtml.replaceAll(_tagStripRegex, ' '),
      ).replaceAll(RegExp(r'\s+'), ' ').trim();
      if (text.isEmpty) continue;

      plainLines.add(text);

      final beginMatch = _beginAttrRegex.firstMatch(attrs);
      final beginStr = beginMatch?.group(1)?.trim();
      if (beginStr != null && beginStr.isNotEmpty) {
        final ms = _parseTimestampMs(beginStr);
        if (ms != null && ms >= 0) {
          lrcLines.add('${_formatLrcTag(ms)}$text');
        }
      }
    }

    return (
      syncedLrc: lrcLines.isNotEmpty ? lrcLines.join('\n') : null,
      plainText: plainLines.isNotEmpty ? plainLines.join('\n') : null,
    );
  }

  static int? _parseTimestampMs(String raw) {
    var value = raw.trim();
    if (value.isEmpty) return null;
    if (value.endsWith('ms')) {
      final ms = double.tryParse(value.substring(0, value.length - 2).trim());
      return ms?.round();
    }
    if (value.endsWith('s')) {
      final sec = double.tryParse(value.substring(0, value.length - 1).trim());
      return sec != null ? (sec * 1000).round() : null;
    }
    final parts = value.split(':');
    if (parts.length == 1) {
      final sec = double.tryParse(parts[0]);
      return sec != null ? (sec * 1000).round() : null;
    }
    if (parts.length == 2) {
      final mins = int.tryParse(parts[0]);
      final secs = double.tryParse(parts[1]);
      if (mins == null || secs == null) return null;
      return ((mins * 60 + secs) * 1000).round();
    }
    if (parts.length == 3) {
      final hours = int.tryParse(parts[0]);
      final mins = int.tryParse(parts[1]);
      final secs = double.tryParse(parts[2]);
      if (hours == null || mins == null || secs == null) return null;
      return (((hours * 3600) + (mins * 60) + secs) * 1000).round();
    }
    return null;
  }

  static String _formatLrcTag(int ms) {
    final safeMs = ms < 0 ? 0 : ms;
    final totalCentis = (safeMs / 10).round();
    final mins = totalCentis ~/ 6000;
    final remCentis = totalCentis % 6000;
    final secs = remCentis ~/ 100;
    final centis = remCentis % 100;
    final mm = mins.toString().padLeft(2, '0');
    final ss = secs.toString().padLeft(2, '0');
    final cc = centis.toString().padLeft(2, '0');
    return '[$mm:$ss.$cc]';
  }

  static String _decodeXmlEntities(String input) {
    return input
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&apos;', "'")
        .replaceAll('&#39;', "'")
        .replaceAll('&nbsp;', ' ');
  }
}

/// Sliding-window token bucket limiting SimpMusic requests to max 25 per 60s.
class SlidingWindowRateLimiter {
  SlidingWindowRateLimiter({
    this.maxRequests = 25,
    this.window = const Duration(seconds: 60),
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final int maxRequests;
  final Duration window;
  final DateTime Function() _clock;
  final Queue<DateTime> _timestamps = Queue<DateTime>();

  /// Attempts to consume 1 token; returns `false` if window capacity is full.
  bool tryAcquire() {
    final now = _clock();
    final cutoff = now.subtract(window);
    while (_timestamps.isNotEmpty && _timestamps.first.isBefore(cutoff)) {
      _timestamps.removeFirst();
    }
    if (_timestamps.length >= maxRequests) {
      return false;
    }
    _timestamps.addLast(now);
    return true;
  }

  void reset() => _timestamps.clear();
}

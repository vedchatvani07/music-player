import '../../data/models/lyric_models.dart';

/// Pure-Dart hook / chorus timestamp detector for MELØ's `Dig` Reels feed.
///
/// Works strictly off already-fetched [LyricsDocument] text (zero ML/ONNX cost,
/// zero network calls). Returns `null` when no synced lyrics exist so callers
/// fall back cleanly to `32%` of full-stream duration (or `0:00` on 30s
/// Deezer previews where full-song timestamps must never drive the clip clock).
abstract final class DigChorusDetector {
  static final RegExp _stripPunctuation = RegExp(r'[^\p{L}\p{M}\p{N}\s]+', unicode: true);
  static final RegExp _multiSpace = RegExp(r'\s+');
  static final RegExp _bracketMeta = RegExp(r'^\[.*\]$');

  /// Normalizes one lyric line for repeated-stanza chorus matching.
  static String _normalizeLine(String raw) {
    final lower = raw.trim().toLowerCase();
    if (lower.isEmpty || _bracketMeta.hasMatch(lower)) return '';
    return lower
        .replaceAll(_stripPunctuation, ' ')
        .replaceAll(_multiSpace, ' ')
        .trim();
  }

  /// Detects the best chorus/hook start timestamp in milliseconds for a full
  /// stream using synced [doc] lines.
  ///
  /// Strategy:
  /// 1. First repeated 2-consecutive-line stanza whose first occurrence sits in
  ///    `12%..72%` of [trackDurationMs] (or `>= 18s` when duration is unknown).
  /// 2. First repeated single line (`>= 3` words) starting after `15s`.
  /// 3. Fallback: first non-empty lyric line at/after `25%` of duration (or
  ///    `20s`), clamped so at least `25s` of runway remains when duration is known.
  static int? detectChorusStartMs(
    LyricsDocument? doc, {
    int trackDurationMs = 0,
  }) {
    if (doc == null || !doc.hasSyncedLyrics || doc.lines.length < 6) {
      return null;
    }

    final usable = <({int startMs, String norm, String raw})>[];
    for (final line in doc.lines) {
      if (line.isGap) continue;
      final norm = _normalizeLine(line.text);
      if (norm.isEmpty) continue;
      usable.add((startMs: line.startMs, norm: norm, raw: line.text.trim()));
    }
    if (usable.length < 6) return null;

    final hasDur = trackDurationMs > 30000;
    final minStartMs = hasDur ? (trackDurationMs * 0.12).round() : 18000;
    final maxStartMs = hasDur
        ? (trackDurationMs * 0.72).round()
        : usable.last.startMs;

    int clampWithRunway(int candidateMs) {
      if (!hasDur) return candidateMs < 0 ? 0 : candidateMs;
      final maxAllowed = trackDurationMs - 25000;
      if (maxAllowed <= 0) return 0;
      return candidateMs.clamp(0, maxAllowed);
    }

    // 1. Sliding window of 2 consecutive lines appearing >= 2 times.
    final pairFirstIndex = <String, List<int>>{};
    for (var i = 0; i < usable.length - 1; i++) {
      final pairKey = '${usable[i].norm}\n${usable[i + 1].norm}';
      if (pairKey.length < 8) continue;
      (pairFirstIndex[pairKey] ??= <int>[]).add(i);
    }
    for (var i = 0; i < usable.length - 1; i++) {
      final startMs = usable[i].startMs;
      if (startMs < minStartMs || startMs > maxStartMs) continue;
      final pairKey = '${usable[i].norm}\n${usable[i + 1].norm}';
      final hits = pairFirstIndex[pairKey];
      if (hits != null && hits.length >= 2) {
        return clampWithRunway(startMs);
      }
    }

    // 2. First single line (>= 3 words) repeated >= 2 times after 15s.
    final singleCounts = <String, int>{};
    for (final item in usable) {
      singleCounts[item.norm] = (singleCounts[item.norm] ?? 0) + 1;
    }
    for (final item in usable) {
      if (item.startMs < 15000) continue;
      if (hasDur && item.startMs > maxStartMs) break;
      final wordCount = item.norm.split(' ').length;
      if (wordCount >= 3 && (singleCounts[item.norm] ?? 0) >= 2) {
        return clampWithRunway(item.startMs);
      }
    }

    // 3. Fallback: first line at/after 25% of track duration (or 20s).
    final fallbackTargetMs = hasDur ? (trackDurationMs * 0.25).round() : 20000;
    for (final item in usable) {
      if (item.startMs >= fallbackTargetMs) {
        return clampWithRunway(item.startMs);
      }
    }
    return clampWithRunway(usable.first.startMs);
  }

  /// Extracts 2–4 crisp chorus lines for Tier 2 unsynced quote cards (plain
  /// lyrics or Deezer 30s previews where full-song LRC timestamps must not run).
  static List<String> extractPlainChorusExcerpt(LyricsDocument? doc) {
    if (doc == null) return const <String>[];

    final rawLines = <String>[];
    final plain = doc.plainLyrics?.trim();
    if (plain != null && plain.isNotEmpty) {
      // Split by blank lines to check repeated stanzas first.
      final stanzaBlocks = plain
          .split(RegExp(r'\r?\n\s*\r?\n'))
          .map(
            (block) => block
                .split(RegExp(r'\r?\n'))
                .map((l) => l.trim())
                .where((l) => l.isNotEmpty && !_bracketMeta.hasMatch(l))
                .toList(growable: false),
          )
          .where((lines) => lines.length >= 2)
          .toList(growable: false);

      if (stanzaBlocks.isNotEmpty) {
        final seen = <String, int>{};
        List<String>? repeated;
        for (final block in stanzaBlocks) {
          final key = block.take(3).map(_normalizeLine).join('|');
          if (key.isEmpty) continue;
          final count = (seen[key] ?? 0) + 1;
          seen[key] = count;
          if (count >= 2 && repeated == null) {
            repeated = block;
          }
        }
        final chosen =
            repeated ??
            (stanzaBlocks.length >= 2 ? stanzaBlocks[1] : stanzaBlocks.first);
        return chosen.take(4).toList(growable: false);
      }

      for (final l in plain.split(RegExp(r'\r?\n'))) {
        final trimmed = l.trim();
        if (trimmed.isNotEmpty && !_bracketMeta.hasMatch(trimmed)) {
          rawLines.add(trimmed);
        }
      }
    } else if (doc.lines.isNotEmpty) {
      for (final l in doc.lines) {
        final trimmed = l.text.trim();
        if (!l.isGap && trimmed.isNotEmpty && !_bracketMeta.hasMatch(trimmed)) {
          rawLines.add(trimmed);
        }
      }
    }

    if (rawLines.isEmpty) return const <String>[];
    if (rawLines.length <= 4) return rawLines;

    // Chunk into 4-line stanzas and prefer a repeated chorus chunk.
    final chunks = <List<String>>[];
    for (var i = 0; i < rawLines.length; i += 4) {
      final end = (i + 4 < rawLines.length) ? i + 4 : rawLines.length;
      if (end - i >= 2) {
        chunks.add(rawLines.sublist(i, end));
      }
    }
    if (chunks.isNotEmpty) {
      final seen = <String, int>{};
      for (final chunk in chunks) {
        final key = chunk.take(2).map(_normalizeLine).join('|');
        if (key.isEmpty) continue;
        final count = (seen[key] ?? 0) + 1;
        seen[key] = count;
        if (count >= 2) return chunk.take(4).toList(growable: false);
      }
      final fallback = chunks.length >= 2 ? chunks[1] : chunks.first;
      return fallback.take(4).toList(growable: false);
    }
    return rawLines.take(4).toList(growable: false);
  }
}

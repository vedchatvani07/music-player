import '../models/lyric_models.dart';

/// Parses standard `[mm:ss.xx]` and enhanced word-synced `<mm:ss.xx>` LRC lyrics,
/// synthesizing smooth proportional word timings when only line timestamps exist.
abstract final class LrcParser {
  static final RegExp _lineTimestampRegex = RegExp(
    r'\[(\d{1,3}):(\d{2})(?:[.:](\d{1,3}))?\]',
  );
  static final RegExp _wordTimestampRegex = RegExp(
    r'<(\d{1,3}):(\d{2})(?:[.:](\d{1,3}))?>',
  );
  static final RegExp _offsetTagRegex = RegExp(
    r'\[offset:\s*([+-]?\d+)\s*\]',
    caseSensitive: false,
  );
  static final RegExp _instrumentalRegex = RegExp(
    r'^\[?\s*(?:instrumental|musical interlude)\s*\]?$|^♪+$',
    caseSensitive: false,
  );

  static LyricsDocument parse({
    required String trackId,
    String? syncedLrc,
    String? plainLyrics,
    bool isInstrumentalFlag = false,
    int trackDurationMs = 0,
  }) {
    if (isInstrumentalFlag) {
      return LyricsDocument(
        trackId: trackId,
        plainLyrics: plainLyrics,
        isInstrumental: true,
        hasSyncedLyrics: false,
      );
    }

    if (syncedLrc == null || syncedLrc.trim().isEmpty) {
      final plainText = plainLyrics?.trim();
      final isInstrPlain =
          plainText != null && _instrumentalRegex.hasMatch(plainText);
      return LyricsDocument(
        trackId: trackId,
        plainLyrics: plainText,
        isInstrumental: isInstrPlain,
        hasSyncedLyrics: false,
      );
    }

    final rawLines = syncedLrc.split(RegExp(r'\r?\n'));
    var offsetMs = 0;
    for (final rawLine in rawLines) {
      final offsetMatch = _offsetTagRegex.firstMatch(rawLine);
      if (offsetMatch != null) {
        offsetMs = int.tryParse(offsetMatch.group(1) ?? '0') ?? 0;
        break;
      }
    }

    final parsedEntries = <_RawSyncedLine>[];
    var explicitInstrumentalMarker = false;

    for (final rawLine in rawLines) {
      final trimmed = rawLine.trim();
      if (trimmed.isEmpty) continue;

      final tagMatches = _lineTimestampRegex.allMatches(trimmed).toList();
      if (tagMatches.isEmpty) {
        // Ignore ID metadata tags like [ar:...], [ti:...], [offset:...]
        continue;
      }

      final afterTags = trimmed.substring(tagMatches.last.end).trim();
      final cleanText = afterTags.replaceAll(_wordTimestampRegex, '').trim();

      if (_instrumentalRegex.hasMatch(cleanText)) {
        explicitInstrumentalMarker = true;
      }

      for (final tag in tagMatches) {
        final tsMs = _timestampToMs(
          tag.group(1)!,
          tag.group(2)!,
          tag.group(3),
          offsetMs: offsetMs,
        );
        parsedEntries.add(
          _RawSyncedLine(
            startMs: tsMs,
            rawBody: afterTags,
            cleanText: cleanText,
          ),
        );
      }
    }

    if (parsedEntries.isEmpty) {
      final fallbackPlain = plainLyrics?.trim();
      return LyricsDocument(
        trackId: trackId,
        plainLyrics: fallbackPlain,
        isInstrumental: explicitInstrumentalMarker ||
            (fallbackPlain != null && _instrumentalRegex.hasMatch(fallbackPlain)),
        hasSyncedLyrics: false,
      );
    }

    parsedEntries.sort((a, b) => a.startMs.compareTo(b.startMs));

    final finalizedLines = <LyricLine>[];
    for (var i = 0; i < parsedEntries.length; i++) {
      final current = parsedEntries[i];
      final nextStart = i + 1 < parsedEntries.length
          ? parsedEntries[i + 1].startMs
          : (trackDurationMs > current.startMs
              ? trackDurationMs
              : current.startMs + 4000);

      final endMs = nextStart > current.startMs
          ? nextStart
          : current.startMs + 2000;

      final words = _extractOrSynthesizeWords(
        rawBody: current.rawBody,
        cleanText: current.cleanText,
        lineStartMs: current.startMs,
        lineEndMs: endMs,
        offsetMs: offsetMs,
      );

      finalizedLines.add(
        LyricLine(
          startMs: current.startMs,
          endMs: endMs,
          text: current.cleanText,
          words: words,
        ),
      );
    }

    final nonEmptyTextLines =
        finalizedLines.where((l) => l.text.isNotEmpty).toList(growable: false);
    final allMarksInstrumental =
        nonEmptyTextLines.isNotEmpty &&
        nonEmptyTextLines.every((l) => _instrumentalRegex.hasMatch(l.text));

    return LyricsDocument(
      trackId: trackId,
      lines: finalizedLines,
      plainLyrics:
          plainLyrics?.trim() ??
          nonEmptyTextLines.map((l) => l.text).join('\n'),
      isInstrumental: explicitInstrumentalMarker && nonEmptyTextLines.length <= 1 ||
          allMarksInstrumental,
      hasSyncedLyrics: true,
    );
  }

  static List<LyricWord> _extractOrSynthesizeWords({
    required String rawBody,
    required String cleanText,
    required int lineStartMs,
    required int lineEndMs,
    required int offsetMs,
  }) {
    if (cleanText.isEmpty) return const [];

    final wordTagMatches = _wordTimestampRegex.allMatches(rawBody).toList();
    if (wordTagMatches.isNotEmpty) {
      final parsed = <_RawWordToken>[];

      // Handle any untagged prefix before the first `<mm:ss.xx>` tag
      final prefix = rawBody.substring(0, wordTagMatches.first.start).trim();
      if (prefix.isNotEmpty) {
        parsed.add(_RawWordToken(text: prefix, startMs: lineStartMs));
      }

      for (var i = 0; i < wordTagMatches.length; i++) {
        final match = wordTagMatches[i];
        final startMs = _timestampToMs(
          match.group(1)!,
          match.group(2)!,
          match.group(3),
          offsetMs: offsetMs,
        );
        final nextStart = i + 1 < wordTagMatches.length
            ? wordTagMatches[i + 1].start
            : rawBody.length;
        final chunk = rawBody.substring(match.end, nextStart).trim();
        if (chunk.isEmpty) continue;

        final splitTokens = chunk.split(RegExp(r'\s+'));
        if (splitTokens.length == 1) {
          parsed.add(_RawWordToken(text: splitTokens.first, startMs: startMs));
        } else {
          // Spread sub-tokens if a single word tag spans multiple words
          for (final token in splitTokens) {
            parsed.add(_RawWordToken(text: token, startMs: startMs));
          }
        }
      }

      if (parsed.isNotEmpty) {
        final words = <LyricWord>[];
        for (var i = 0; i < parsed.length; i++) {
          final item = parsed[i];
          final end = i + 1 < parsed.length
              ? (parsed[i + 1].startMs > item.startMs
                    ? parsed[i + 1].startMs
                    : item.startMs + 120)
              : (lineEndMs > item.startMs ? lineEndMs : item.startMs + 250);
          words.add(
            LyricWord(text: item.text, startMs: item.startMs, endMs: end),
          );
        }
        return words;
      }
    }

    // Proportional word timing interpolation across [lineStartMs, lineEndMs]
    final tokens =
        cleanText.split(RegExp(r'\s+')).where((t) => t.isNotEmpty).toList();
    if (tokens.isEmpty) return const [];

    final totalSpan = (lineEndMs - lineStartMs).clamp(tokens.length * 60, 60000);
    final weights = tokens.map((w) => w.length.clamp(1, 24)).toList();
    final weightSum = weights.fold<int>(0, (sum, w) => sum + w);

    final result = <LyricWord>[];
    var cursor = lineStartMs;
    for (var i = 0; i < tokens.length; i++) {
      final isLast = i == tokens.length - 1;
      final slice = isLast
          ? (lineStartMs + totalSpan - cursor)
          : ((totalSpan * weights[i]) / weightSum).round().clamp(40, totalSpan);
      final wordEnd = (cursor + slice).clamp(cursor + 1, lineStartMs + totalSpan);
      result.add(LyricWord(text: tokens[i], startMs: cursor, endMs: wordEnd));
      cursor = wordEnd;
    }
    return result;
  }

  static int _timestampToMs(
    String minStr,
    String secStr,
    String? fracStr, {
    int offsetMs = 0,
  }) {
    final mins = int.tryParse(minStr) ?? 0;
    final secs = int.tryParse(secStr) ?? 0;
    var millis = 0;
    if (fracStr != null && fracStr.isNotEmpty) {
      if (fracStr.length == 1) {
        millis = (int.tryParse(fracStr) ?? 0) * 100;
      } else if (fracStr.length == 2) {
        millis = (int.tryParse(fracStr) ?? 0) * 10;
      } else {
        millis = int.tryParse(fracStr.substring(0, 3)) ?? 0;
      }
    }
    final raw = mins * 60000 + secs * 1000 + millis - offsetMs;
    return raw < 0 ? 0 : raw;
  }
}

class _RawSyncedLine {
  const _RawSyncedLine({
    required this.startMs,
    required this.rawBody,
    required this.cleanText,
  });

  final int startMs;
  final String rawBody;
  final String cleanText;
}

class _RawWordToken {
  const _RawWordToken({required this.text, required this.startMs});

  final String text;
  final int startMs;
}

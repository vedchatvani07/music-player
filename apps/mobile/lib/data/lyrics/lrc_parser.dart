import '../models/lyric_models.dart';
import '../providers/audio_provider.dart';
import 'ttml_lyrics_parser.dart';

/// Parses standard `[mm:ss.xx]`, enhanced `<mm:ss.xx>` LRC (with `[bg:...]` rows
/// and trailing parenthetical backing vocals), and raw Apple TTML XML into
/// rich word/syllable-timed [LyricsDocument]s.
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
  static final RegExp _backgroundTagRegex = RegExp(
    r'^\s*(?:\[\d{1,3}:\d{2}(?:[.:]\d{1,3})?\]\s*)*\[bg:(.*)\]\s*$',
    caseSensitive: false,
  );
  static final RegExp _instrumentalRegex = RegExp(
    r'^\[?\s*(?:instrumental|musical interlude)\s*\]?$|^♪+$',
    caseSensitive: false,
  );
  static final RegExp _kugouInstrumentalRegex = RegExp(r'纯音乐.*欣赏');

  /// Returns true when [raw] consists solely of KuGou/QQ instrumental stub
  /// notices (`"纯音乐，请欣赏"`).
  static bool isKuGouInstrumentalNotice(String raw) {
    final cleanedLines = raw
        .split(RegExp(r'\r?\n'))
        .map((l) => l.replaceAll(_lineTimestampRegex, '').trim())
        .where((l) => l.isNotEmpty)
        .toList(growable: false);
    return cleanedLines.isNotEmpty &&
        cleanedLines.every((l) => _kugouInstrumentalRegex.hasMatch(l));
  }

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
      final plainText = plainLyrics != null
          ? decodeHtmlEntities(plainLyrics).trim()
          : null;
      final isInstrPlain =
          plainText != null &&
          (_instrumentalRegex.hasMatch(plainText) ||
              isKuGouInstrumentalNotice(plainText));
      return LyricsDocument(
        trackId: trackId,
        plainLyrics: isInstrPlain ? null : plainText,
        isInstrumental: isInstrPlain,
        hasSyncedLyrics: false,
      );
    }

    // Full TTML XML pass (preserves true syllable spans, x-bg, and ttm:agent duets).
    final trimmedSynced = syncedLrc.trim();
    if (trimmedSynced.startsWith('<') &&
        (trimmedSynced.contains('<p ') || trimmedSynced.contains('<tt'))) {
      final ttmlParsed = TtmlLyricsParser.parse(
        trimmedSynced,
        trackDurationMs: trackDurationMs,
      );
      if (ttmlParsed.lines.isNotEmpty) {
        return LyricsDocument(
          trackId: trackId,
          lines: ttmlParsed.lines,
          plainLyrics:
              plainLyrics?.trim() ?? ttmlParsed.plainText,
          hasSyncedLyrics: true,
        );
      }
    }

    if (isKuGouInstrumentalNotice(trimmedSynced)) {
      return LyricsDocument(
        trackId: trackId,
        plainLyrics: plainLyrics,
        isInstrumental: true,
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

      final bgMatch = _backgroundTagRegex.firstMatch(trimmed);
      if (bgMatch != null) {
        final bgBody = bgMatch.group(1)?.trim() ?? '';
        if (bgBody.isNotEmpty && parsedEntries.isNotEmpty) {
          parsedEntries.last.bgRows.add(bgBody);
        }
        continue;
      }

      final tagMatches = _lineTimestampRegex.allMatches(trimmed).toList();
      if (tagMatches.isEmpty) {
        continue;
      }

      final afterTags = trimmed.substring(tagMatches.last.end).trim();
      final cleanText = decodeHtmlEntities(
        afterTags.replaceAll(_wordTimestampRegex, ''),
      ).trim();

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
      final fallbackPlain = plainLyrics != null
          ? decodeHtmlEntities(plainLyrics).trim()
          : null;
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

      // Blank timestamp rows `[mm:ss.xx]` represent explicit instrumental gaps.
      if (current.cleanText.isEmpty) {
        if (nextStart - current.startMs >= TtmlLyricsParser.minGapMs) {
          finalizedLines.add(
            LyricLine(
              startMs: current.startMs,
              endMs: nextStart,
              text: '',
              isGap: true,
            ),
          );
        }
        continue;
      }

      final hasExplicitWordStamps = _wordTimestampRegex.hasMatch(current.rawBody);
      final words = _extractOrSynthesizeWords(
        rawBody: current.rawBody,
        cleanText: current.cleanText,
        lineStartMs: current.startMs,
        lineEndMs: endMs,
        offsetMs: offsetMs,
      );

      final bgFromTags = _parseBackgroundRows(
        current.bgRows,
        fallbackStartMs: current.startMs,
        fallbackEndMs: endMs,
        offsetMs: offsetMs,
      );

      var line = LyricLine(
        startMs: current.startMs,
        endMs: hasExplicitWordStamps && words.isNotEmpty
            ? words.last.endMs
            : endMs,
        text: current.cleanText,
        words: words,
        backgroundLine: bgFromTags,
      );

      if (line.backgroundLine == null) {
        line = _splitTrailingParentheticalBacking(line);
      }

      finalizedLines.add(line);
    }

    final withGaps = TtmlLyricsParser.insertInstrumentalGaps(finalizedLines);

    final nonEmptyTextLines = withGaps
        .where((l) => !l.isGap && l.text.isNotEmpty)
        .toList(growable: false);
    final allMarksInstrumental =
        nonEmptyTextLines.isNotEmpty &&
        nonEmptyTextLines.every((l) => _instrumentalRegex.hasMatch(l.text));

    return LyricsDocument(
      trackId: trackId,
      lines: withGaps,
      plainLyrics:
          plainLyrics?.trim() ??
          nonEmptyTextLines.map((l) => l.text).join('\n'),
      isInstrumental:
          (explicitInstrumentalMarker && nonEmptyTextLines.length <= 1) ||
          allMarksInstrumental,
      hasSyncedLyrics: nonEmptyTextLines.isNotEmpty,
    );
  }

  static LyricLine? _parseBackgroundRows(
    List<String> rows, {
    required int fallbackStartMs,
    required int fallbackEndMs,
    required int offsetMs,
  }) {
    if (rows.isEmpty) return null;
    final parts = <String>[];
    final words = <LyricWord>[];
    for (final raw in rows) {
      final clean = decodeHtmlEntities(
        raw.replaceAll(_wordTimestampRegex, ''),
      ).trim();
      if (clean.isEmpty) continue;
      parts.add(clean);
      final rowWords = _extractOrSynthesizeWords(
        rawBody: raw,
        cleanText: clean,
        lineStartMs: fallbackStartMs,
        lineEndMs: fallbackEndMs,
        offsetMs: offsetMs,
      );
      words.addAll(rowWords);
    }
    if (parts.isEmpty) return null;
    return LyricLine(
      startMs: words.isNotEmpty ? words.first.startMs : fallbackStartMs,
      endMs: words.isNotEmpty ? words.last.endMs : fallbackEndMs,
      text: parts.join(' '),
      words: words,
    );
  }

  static LyricLine _splitTrailingParentheticalBacking(LyricLine line) {
    final text = line.text;
    if (!text.endsWith(')')) return line;
    var depth = 0;
    int? openIdx;
    for (var i = text.length - 1; i >= 0; i--) {
      final ch = text[i];
      if (ch == ')') {
        depth++;
      } else if (ch == '(') {
        depth--;
        if (depth == 0) {
          openIdx = i;
          break;
        }
      }
    }
    if (openIdx == null || openIdx <= 0) return line;
    final lead = text.substring(0, openIdx).trimRight();
    final backing = text.substring(openIdx).trim();
    if (lead.isEmpty ||
        !RegExp(r'[\p{L}\p{N}]', unicode: true).hasMatch(backing)) {
      return line;
    }

    if (line.words.isEmpty) {
      return line.copyWith(
        text: lead,
        backgroundLine: LyricLine(
          startMs: line.startMs,
          endMs: line.endMs,
          text: backing,
        ),
      );
    }

    var cursor = 0;
    int? splitWordIdx;
    for (var i = 0; i < line.words.length; i++) {
      if (cursor == openIdx) {
        splitWordIdx = i;
        break;
      }
      if (cursor > openIdx) break;
      cursor += line.words[i].text.length + 1;
    }
    if (splitWordIdx == null || splitWordIdx <= 0) return line;

    final leadWords = line.words.take(splitWordIdx).toList(growable: false);
    final bgWords = line.words.skip(splitWordIdx).toList(growable: false);
    return line.copyWith(
      text: lead,
      words: leadWords,
      backgroundLine: LyricLine(
        startMs: bgWords.first.startMs,
        endMs: bgWords.last.endMs,
        text: backing,
        words: bgWords,
      ),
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

      final prefix = decodeHtmlEntities(
        rawBody.substring(0, wordTagMatches.first.start),
      ).trim();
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
        final chunk = decodeHtmlEntities(
          rawBody.substring(match.end, nextStart),
        ).trim();
        if (chunk.isEmpty) continue;

        final splitTokens = chunk.split(RegExp(r'\s+'));
        for (final token in splitTokens) {
          if (token.isNotEmpty) {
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
  _RawSyncedLine({
    required this.startMs,
    required this.rawBody,
    required this.cleanText,
  });

  final int startMs;
  final String rawBody;
  final String cleanText;
  final List<String> bgRows = <String>[];
}

class _RawWordToken {
  const _RawWordToken({required this.text, required this.startMs});

  final String text;
  final int startMs;
}

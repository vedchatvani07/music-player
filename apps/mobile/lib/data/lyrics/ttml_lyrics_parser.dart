import '../models/lyric_models.dart';
import '../providers/audio_provider.dart';

/// Clean-room pure-Dart TTML parser supporting:
/// - True syllable gluing (`<span>` elements without separating whitespace glue
///   into a single [LyricWord] with per-syllable [LyricSyllable] spans)
/// - `ttm:role="x-bg"` background vocal separation into [LyricLine.backgroundLine]
/// - Skipping `x-translation` / `x-roman` duplicate annotations
/// - `ttm:agent` alternating duet alignment (flipping if >= 85% right-aligned)
/// - `>= 4000ms` instrumental gap lines (`isGap: true`)
class TtmlLyricsParser {
  TtmlLyricsParser._();

  static const int minGapMs = 4000;
  static const double mostlyRightThreshold = 0.85;

  static final RegExp _agentRegex = RegExp(
    r'<(?:ttm:)?agent\b([^>]*)/?>',
    caseSensitive: false,
  );
  static final RegExp _pTagRegex = RegExp(
    r'<p\b([^>]*)>(.*?)</p>',
    caseSensitive: false,
    dotAll: true,
  );
  static final RegExp _tokenRegex = RegExp(
    r'<(/?)span\b([^>]*)>|([^<]+)',
    caseSensitive: false,
    dotAll: true,
  );

  static ({List<LyricLine> lines, String? plainText}) parse(
    String ttml, {
    int trackDurationMs = 0,
  }) {
    final trimmed = ttml.trim();
    if (trimmed.isEmpty) {
      return (lines: const <LyricLine>[], plainText: null);
    }

    final agentTypes = _extractAgentTypes(trimmed);
    final rawSung = <({LyricLine line, String? agentId})>[];
    final plainLines = <String>[];

    for (final pMatch in _pTagRegex.allMatches(trimmed)) {
      final pAttrs = pMatch.group(1) ?? '';
      final pBody = pMatch.group(2) ?? '';
      final agentId = _attr(pAttrs, 'ttm:agent') ?? _attr(pAttrs, 'agent');
      final pBegin = parseTimestampMs(_attr(pAttrs, 'begin'));
      final pEnd = parseTimestampMs(_attr(pAttrs, 'end'));

      final parsed = _parseParagraphBody(pBody, pBegin: pBegin, pEnd: pEnd);
      if (parsed == null) continue;
      plainLines.add(parsed.text);
      rawSung.add((line: parsed, agentId: agentId));
    }

    if (rawSung.isEmpty) {
      return (lines: const <LyricLine>[], plainText: null);
    }

    rawSung.sort((a, b) => a.line.startMs.compareTo(b.line.startMs));

    final alignments = computeDuetAlignments(
      rawSung.map((e) => e.agentId).toList(growable: false),
      agentTypes,
    );

    final aligned = <LyricLine>[
      for (var i = 0; i < rawSung.length; i++)
        rawSung[i].line.copyWith(alignment: alignments[i]),
    ];

    // Fill missing line-level endMs from next line's start so highlighting stays bounded.
    final bounded = <LyricLine>[];
    for (var i = 0; i < aligned.length; i++) {
      final cur = aligned[i];
      final fallbackEnd = i + 1 < aligned.length
          ? aligned[i + 1].startMs
          : (trackDurationMs > cur.startMs ? trackDurationMs : cur.startMs + 4000);
      final resolvedEnd = cur.endMs > cur.startMs
          ? cur.endMs
          : (fallbackEnd > cur.startMs ? fallbackEnd : cur.startMs + 2000);
      bounded.add(cur.copyWith(endMs: resolvedEnd));
    }

    return (
      lines: insertInstrumentalGaps(bounded),
      plainText: plainLines.isNotEmpty ? plainLines.join('\n') : null,
    );
  }

  static Map<String, String> _extractAgentTypes(String xml) {
    final out = <String, String>{};
    for (final m in _agentRegex.allMatches(xml)) {
      final attrs = m.group(1) ?? '';
      final id = _attr(attrs, 'xml:id') ?? _attr(attrs, 'id');
      final type = _attr(attrs, 'type');
      if (id != null && id.isNotEmpty && type != null && type.isNotEmpty) {
        out[id] = type.toLowerCase();
      }
    }
    return out;
  }

  static LyricLine? _parseParagraphBody(
    String body, {
    required int? pBegin,
    required int? pEnd,
  }) {
    final leadPieces = <_Piece>[];
    final bgPieces = <_Piece>[];

    // Stack of open spans: tracks role (`skip`, `x-bg`, `normal`), begin, end,
    // and whether a child span is timed so nested wrappers yield to leaves.
    final stack = <_SpanFrame>[];
    var skipDepth = 0;
    var bgDepth = 0;

    for (final m in _tokenRegex.allMatches(body)) {
      final isClosing = m.group(1) == '/';
      final attrs = m.group(2);
      final textNode = m.group(3);

      if (textNode != null) {
        if (skipDepth > 0) continue;
        final decoded = decodeHtmlEntities(textNode);
        if (decoded.isEmpty) continue;
        final top = stack.isNotEmpty ? stack.last : null;
        final target = bgDepth > 0 ? bgPieces : leadPieces;
        if (top != null &&
            top.beginMs != null &&
            top.endMs != null &&
            !top.hasNestedSpan) {
          target.add(_TimedPiece(decoded, top.beginMs!, top.endMs!));
        } else {
          target.add(_TextPiece(decoded));
        }
        continue;
      }

      if (!isClosing) {
        final role = (_attr(attrs ?? '', 'ttm:role') ??
                _attr(attrs ?? '', 'role') ??
                '')
            .toLowerCase();
        final isSkip = role == 'x-translation' || role == 'x-roman';
        final isBg = role == 'x-bg';
        final selfClosing = (attrs ?? '').trimRight().endsWith('/');
        if (stack.isNotEmpty) {
          stack.last.hasNestedSpan = true;
        }
        if (isSkip) skipDepth++;
        if (isBg) bgDepth++;
        final frame = _SpanFrame(
          beginMs: parseTimestampMs(_attr(attrs ?? '', 'begin')),
          endMs: parseTimestampMs(_attr(attrs ?? '', 'end')),
          isSkip: isSkip,
          isBg: isBg,
        );
        if (!selfClosing) {
          stack.add(frame);
        } else {
          if (isSkip && skipDepth > 0) skipDepth--;
          if (isBg && bgDepth > 0) bgDepth--;
        }
      } else if (stack.isNotEmpty) {
        final popped = stack.removeLast();
        if (popped.isSkip && skipDepth > 0) skipDepth--;
        if (popped.isBg && bgDepth > 0) bgDepth--;
      }
    }

    final leadWords = _mergePiecesIntoWords(leadPieces);
    final bgWords = _mergePiecesIntoWords(bgPieces);

    LyricLine? bgLine;
    if (bgWords.isNotEmpty) {
      bgLine = LyricLine(
        startMs: bgWords.first.startMs,
        endMs: bgWords.last.endMs,
        text: bgWords.map((w) => w.text).join(' '),
        words: bgWords,
      );
    }

    if (leadWords.isEmpty) {
      final plain = decodeHtmlEntities(
        body.replaceAll(RegExp(r'<[^>]+>', dotAll: true), ' '),
      ).replaceAll(RegExp(r'\s+'), ' ').trim();
      if (plain.isEmpty || pBegin == null) return null;
      return LyricLine(
        startMs: pBegin,
        endMs: (pEnd != null && pEnd > pBegin) ? pEnd : 0,
        text: plain,
        backgroundLine: bgLine,
      );
    }

    final startMs = pBegin != null
        ? (pBegin < leadWords.first.startMs ? pBegin : leadWords.first.startMs)
        : leadWords.first.startMs;
    final wordsEnd = leadWords.last.endMs;
    final resolvedEnd = (pEnd != null && pEnd > wordsEnd) ? pEnd : wordsEnd;

    return LyricLine(
      startMs: startMs,
      endMs: resolvedEnd,
      text: leadWords.map((w) => w.text).join(' '),
      words: leadWords,
      backgroundLine: bgLine,
    );
  }

  /// Glues adjacent syllable spans WITHOUT whitespace between them into a single
  /// [LyricWord] containing per-syllable [LyricSyllable] timings.
  static List<LyricWord> _mergePiecesIntoWords(List<_Piece> pieces) {
    final words = <LyricWord>[];
    final buf = StringBuffer();
    final syllables = <LyricSyllable>[];
    var wordStart = 0;
    var wordEnd = 0;
    var hasTimed = false;

    void flush() {
      final text = buf.toString().trim();
      buf.clear();
      if (text.isNotEmpty && hasTimed) {
        final normSyls = syllables
            .map(
              (s) => LyricSyllable(
                startMs: s.startMs,
                endMs: s.endMs,
                charStart: s.charStart.clamp(0, text.length),
                charEnd: s.charEnd.clamp(0, text.length),
              ),
            )
            .toList(growable: false);
        words.add(
          LyricWord(
            text: text,
            startMs: wordStart,
            endMs: wordEnd > wordStart ? wordEnd : wordStart + 80,
            syllables: normSyls,
          ),
        );
      }
      syllables.clear();
      wordStart = 0;
      wordEnd = 0;
      hasTimed = false;
    }

    for (final piece in pieces) {
      if (piece is _TextPiece) {
        if (piece.text.trim().isEmpty) {
          flush();
        } else if (hasTimed) {
          // Attach trailing punctuation inside the word.
          buf.write(piece.text.trim());
        }
      } else if (piece is _TimedPiece) {
        if (piece.text.trim().isEmpty) continue;
        final startsWithSpace = piece.text.codeUnitAt(0) <= 32;
        final endsWithSpace = piece.text.codeUnitAt(piece.text.length - 1) <= 32;
        if (startsWithSpace) flush();
        if (buf.isEmpty) wordStart = piece.startMs;
        final trimmedPiece = piece.text.trim();
        final from = buf.length;
        buf.write(trimmedPiece);
        syllables.add(
          LyricSyllable(
            startMs: piece.startMs,
            endMs: piece.endMs,
            charStart: from,
            charEnd: buf.length,
          ),
        );
        if (piece.endMs > wordEnd) wordEnd = piece.endMs;
        hasTimed = true;
        if (endsWithSpace) flush();
      }
    }
    flush();
    return words;
  }

  /// Alternates duet alignment when lead vocalist switches, keeping group lines
  /// left-aligned and flipping the whole track if >= 85% landed on the right.
  static List<LyricAlignment> computeDuetAlignments(
    List<String?> singers,
    Map<String, String> agentTypes,
  ) {
    var left = true;
    String? lastVoice;
    var rightward = 0;
    var placed = 0;

    final sides = <LyricAlignment>[];
    for (final singer in singers) {
      if (singer == null || singer.isEmpty) {
        sides.add(LyricAlignment.start);
        continue;
      }
      final type = agentTypes[singer] ??
          switch (singer) {
            'v1000' => 'group',
            'v2000' => 'other',
            _ => 'person',
          };
      placed++;
      if (type == 'group') {
        sides.add(LyricAlignment.start);
        continue;
      }
      if (lastVoice == null) {
        left = type != 'other';
      } else if (singer != lastVoice) {
        left = !left;
      }
      lastVoice = singer;
      if (!left) rightward++;
      sides.add(left ? LyricAlignment.start : LyricAlignment.end);
    }

    if (placed == 0 || (rightward / placed) < mostlyRightThreshold) {
      return sides;
    }
    return [
      for (final side in sides)
        side == LyricAlignment.start ? LyricAlignment.end : LyricAlignment.start,
    ];
  }

  /// Inserts monochrome instrumental break gap lines (`isGap: true`) wherever
  /// silence before the next sung line is at least [minGapMs] (`4000ms`).
  static List<LyricLine> insertInstrumentalGaps(List<LyricLine> lines) {
    if (lines.isEmpty) return lines;
    final out = <LyricLine>[];
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      out.add(line);
      if (i + 1 >= lines.length) continue;
      final next = lines[i + 1];
      if (line.isGap || next.isGap) continue;
      final knownEnd = line.words.isNotEmpty ? line.words.last.endMs : line.endMs;
      final silence = next.startMs - knownEnd;
      if (silence >= minGapMs && knownEnd > line.startMs) {
        out.add(
          LyricLine(
            startMs: knownEnd,
            endMs: next.startMs,
            text: '',
            isGap: true,
          ),
        );
      }
    }
    return out;
  }

  static int? parseTimestampMs(String? raw) {
    final value = raw?.trim();
    if (value == null || value.isEmpty) return null;
    if (value.endsWith('ms')) {
      return double.tryParse(value.substring(0, value.length - 2).trim())
          ?.round();
    }
    final stripped = value.endsWith('s')
        ? value.substring(0, value.length - 1).trim()
        : value;
    final parts = stripped.split(':');
    double? seconds;
    if (parts.length == 1) {
      seconds = double.tryParse(parts[0]);
    } else if (parts.length == 2) {
      final m = double.tryParse(parts[0]);
      final s = double.tryParse(parts[1]);
      if (m != null && s != null) seconds = m * 60 + s;
    } else if (parts.length == 3) {
      final h = double.tryParse(parts[0]);
      final m = double.tryParse(parts[1]);
      final s = double.tryParse(parts[2]);
      if (h != null && m != null && s != null) {
        seconds = h * 3600 + m * 60 + s;
      }
    }
    return seconds != null ? (seconds * 1000).round() : null;
  }

  static String? _attr(String attrs, String name) {
    final escaped = RegExp.escape(name);
    final m = RegExp(
      '(?:^|\\s)$escaped\\s*=\\s*(?:"([^"]*)"|\'([^\']*)\')',
      caseSensitive: false,
    ).firstMatch(attrs);
    return (m?.group(1) ?? m?.group(2))?.trim();
  }
}

sealed class _Piece {}

class _TextPiece extends _Piece {
  _TextPiece(this.text);
  final String text;
}

class _TimedPiece extends _Piece {
  _TimedPiece(this.text, this.startMs, this.endMs);
  final String text;
  final int startMs;
  final int endMs;
}

class _SpanFrame {
  _SpanFrame({
    this.beginMs,
    this.endMs,
    required this.isSkip,
    required this.isBg,
  });

  final int? beginMs;
  final int? endMs;
  final bool isSkip;
  final bool isBg;
  bool hasNestedSpan = false;
}

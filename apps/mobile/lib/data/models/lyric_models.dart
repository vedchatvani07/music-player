import 'package:flutter/foundation.dart';

/// Alignment side of a sung lyric line (supports duet / alternating vocals).
enum LyricAlignment {
  start,
  end;

  static LyricAlignment fromWire(String? raw) {
    return raw?.trim().toLowerCase() == 'end'
        ? LyricAlignment.end
        : LyricAlignment.start;
  }
}

/// Fine-grained syllable timing span inside a [LyricWord].
@immutable
class LyricSyllable {
  const LyricSyllable({
    required this.startMs,
    required this.endMs,
    required this.charStart,
    required this.charEnd,
  });

  final int startMs;
  final int endMs;
  final int charStart;
  final int charEnd;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'startMs': startMs,
    'endMs': endMs,
    'charStart': charStart,
    'charEnd': charEnd,
  };

  factory LyricSyllable.fromJson(Map<String, dynamic> json) {
    return LyricSyllable(
      startMs: (json['startMs'] as num?)?.toInt() ?? 0,
      endMs: (json['endMs'] as num?)?.toInt() ?? 0,
      charStart: (json['charStart'] as num?)?.toInt() ?? 0,
      charEnd: (json['charEnd'] as num?)?.toInt() ?? 0,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is LyricSyllable &&
            runtimeType == other.runtimeType &&
            startMs == other.startMs &&
            endMs == other.endMs &&
            charStart == other.charStart &&
            charEnd == other.charEnd;
  }

  @override
  int get hashCode => Object.hash(startMs, endMs, charStart, charEnd);
}

/// A single word token inside a synced lyric line with millisecond & optional
/// syllable-level timings.
@immutable
class LyricWord {
  const LyricWord({
    required this.text,
    required this.startMs,
    required this.endMs,
    this.syllables = const <LyricSyllable>[],
  });

  final String text;
  final int startMs;
  final int endMs;
  final List<LyricSyllable> syllables;

  LyricWord copyWith({
    String? text,
    int? startMs,
    int? endMs,
    List<LyricSyllable>? syllables,
  }) {
    return LyricWord(
      text: text ?? this.text,
      startMs: startMs ?? this.startMs,
      endMs: endMs ?? this.endMs,
      syllables: syllables ?? this.syllables,
    );
  }

  Map<String, dynamic> toJson() => {
    'text': text,
    'startMs': startMs,
    'endMs': endMs,
    if (syllables.isNotEmpty)
      'syllables': syllables.map((s) => s.toJson()).toList(growable: false),
  };

  factory LyricWord.fromJson(Map<String, dynamic> json) {
    final rawSyl = json['syllables'] as List<dynamic>? ?? const [];
    return LyricWord(
      text: json['text'] as String? ?? '',
      startMs: (json['startMs'] as num?)?.toInt() ?? 0,
      endMs: (json['endMs'] as num?)?.toInt() ?? 0,
      syllables: rawSyl
          .whereType<Map<String, dynamic>>()
          .map(LyricSyllable.fromJson)
          .toList(growable: false),
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is LyricWord &&
            runtimeType == other.runtimeType &&
            text == other.text &&
            startMs == other.startMs &&
            endMs == other.endMs &&
            listEquals(syllables, other.syllables);
  }

  @override
  int get hashCode =>
      Object.hash(text, startMs, endMs, Object.hashAll(syllables));
}

/// A single synchronized lyric line containing interpolated, word, or
/// syllable timings, optional stacked backing vocals, and duet alignment.
@immutable
class LyricLine {
  const LyricLine({
    required this.startMs,
    required this.endMs,
    required this.text,
    this.words = const <LyricWord>[],
    this.backgroundLine,
    this.alignment = LyricAlignment.start,
    this.isGap = false,
  });

  final int startMs;
  final int endMs;
  final String text;
  final List<LyricWord> words;
  final LyricLine? backgroundLine;
  final LyricAlignment alignment;
  final bool isGap;

  LyricLine copyWith({
    int? startMs,
    int? endMs,
    String? text,
    List<LyricWord>? words,
    LyricLine? backgroundLine,
    bool clearBackgroundLine = false,
    LyricAlignment? alignment,
    bool? isGap,
  }) {
    return LyricLine(
      startMs: startMs ?? this.startMs,
      endMs: endMs ?? this.endMs,
      text: text ?? this.text,
      words: words ?? this.words,
      backgroundLine: clearBackgroundLine
          ? null
          : (backgroundLine ?? this.backgroundLine),
      alignment: alignment ?? this.alignment,
      isGap: isGap ?? this.isGap,
    );
  }

  Map<String, dynamic> toJson() => {
    'startMs': startMs,
    'endMs': endMs,
    'text': text,
    'words': words.map((w) => w.toJson()).toList(growable: false),
    if (backgroundLine != null) 'backgroundLine': backgroundLine!.toJson(),
    if (alignment != LyricAlignment.start) 'alignment': alignment.name,
    if (isGap) 'isGap': true,
  };

  factory LyricLine.fromJson(Map<String, dynamic> json) {
    final rawWords = json['words'] as List<dynamic>? ?? const [];
    final rawBg = json['backgroundLine'];
    return LyricLine(
      startMs: (json['startMs'] as num?)?.toInt() ?? 0,
      endMs: (json['endMs'] as num?)?.toInt() ?? 0,
      text: json['text'] as String? ?? '',
      words: rawWords
          .whereType<Map<String, dynamic>>()
          .map(LyricWord.fromJson)
          .toList(growable: false),
      backgroundLine: rawBg is Map<String, dynamic>
          ? LyricLine.fromJson(rawBg)
          : null,
      alignment: LyricAlignment.fromWire(json['alignment'] as String?),
      isGap: json['isGap'] == true,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is LyricLine &&
            runtimeType == other.runtimeType &&
            startMs == other.startMs &&
            endMs == other.endMs &&
            text == other.text &&
            backgroundLine == other.backgroundLine &&
            alignment == other.alignment &&
            isGap == other.isGap &&
            listEquals(words, other.words);
  }

  @override
  int get hashCode => Object.hash(
    startMs,
    endMs,
    text,
    backgroundLine,
    alignment,
    isGap,
    Object.hashAll(words),
  );
}

/// Complete parsed lyrics document persisted in `LyricsCache` and consumed by Phase 3 renderers.
@immutable
class LyricsDocument {
  const LyricsDocument({
    required this.trackId,
    this.lines = const <LyricLine>[],
    this.plainLyrics,
    this.isInstrumental = false,
    this.hasSyncedLyrics = false,
    this.source,
    this.submitterName,
    this.sourceUrl,
    this.etag,
    this.offsetMs = 0,
  });

  final String trackId;
  final List<LyricLine> lines;
  final String? plainLyrics;
  final bool isInstrumental;
  final bool hasSyncedLyrics;
  final String? source;
  final String? submitterName;
  final String? sourceUrl;
  final String? etag;
  final int offsetMs;

  String? get attributionLabel {
    final src = source?.trim();
    if (src == null || src.isEmpty) return null;
    final sub = submitterName?.trim();
    final friendlySource = switch (src.toLowerCase()) {
      'lrclib' => 'LRCLIB',
      'lrc_red' || 'lrcred' => 'LrcRed',
      'binilyrics' => 'BiniLyrics',
      'lyricsplus' => 'LyricsPlus',
      'unison' => 'Unison Community',
      'kugou' => 'KuGou',
      'simpmusic' => 'SimpMusic',
      'youtube_music' => 'YouTube Music',
      'genius' => 'Genius',
      'embedded' => 'Embedded Lyrics',
      _ => src,
    };
    if (sub != null && sub.isNotEmpty) {
      return '$friendlySource · submitted by $sub';
    }
    return friendlySource;
  }

  LyricsDocument copyWith({
    String? trackId,
    List<LyricLine>? lines,
    String? plainLyrics,
    bool clearPlainLyrics = false,
    bool? isInstrumental,
    bool? hasSyncedLyrics,
    String? source,
    String? submitterName,
    String? sourceUrl,
    String? etag,
    int? offsetMs,
  }) {
    return LyricsDocument(
      trackId: trackId ?? this.trackId,
      lines: lines ?? this.lines,
      plainLyrics: clearPlainLyrics ? null : (plainLyrics ?? this.plainLyrics),
      isInstrumental: isInstrumental ?? this.isInstrumental,
      hasSyncedLyrics: hasSyncedLyrics ?? this.hasSyncedLyrics,
      source: source ?? this.source,
      submitterName: submitterName ?? this.submitterName,
      sourceUrl: sourceUrl ?? this.sourceUrl,
      etag: etag ?? this.etag,
      offsetMs: offsetMs ?? this.offsetMs,
    );
  }
}

import 'package:flutter/foundation.dart';

/// A single word token inside a synced lyric line with millisecond timings.
@immutable
class LyricWord {
  const LyricWord({
    required this.text,
    required this.startMs,
    required this.endMs,
  });

  final String text;
  final int startMs;
  final int endMs;

  LyricWord copyWith({
    String? text,
    int? startMs,
    int? endMs,
  }) {
    return LyricWord(
      text: text ?? this.text,
      startMs: startMs ?? this.startMs,
      endMs: endMs ?? this.endMs,
    );
  }

  Map<String, dynamic> toJson() => {
    'text': text,
    'startMs': startMs,
    'endMs': endMs,
  };

  factory LyricWord.fromJson(Map<String, dynamic> json) {
    return LyricWord(
      text: json['text'] as String? ?? '',
      startMs: (json['startMs'] as num?)?.toInt() ?? 0,
      endMs: (json['endMs'] as num?)?.toInt() ?? 0,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is LyricWord &&
            runtimeType == other.runtimeType &&
            text == other.text &&
            startMs == other.startMs &&
            endMs == other.endMs;
  }

  @override
  int get hashCode => Object.hash(text, startMs, endMs);
}

/// A single synchronized lyric line containing interpolated or exact word timings.
@immutable
class LyricLine {
  const LyricLine({
    required this.startMs,
    required this.endMs,
    required this.text,
    this.words = const <LyricWord>[],
  });

  final int startMs;
  final int endMs;
  final String text;
  final List<LyricWord> words;

  LyricLine copyWith({
    int? startMs,
    int? endMs,
    String? text,
    List<LyricWord>? words,
  }) {
    return LyricLine(
      startMs: startMs ?? this.startMs,
      endMs: endMs ?? this.endMs,
      text: text ?? this.text,
      words: words ?? this.words,
    );
  }

  Map<String, dynamic> toJson() => {
    'startMs': startMs,
    'endMs': endMs,
    'text': text,
    'words': words.map((w) => w.toJson()).toList(growable: false),
  };

  factory LyricLine.fromJson(Map<String, dynamic> json) {
    final rawWords = json['words'] as List<dynamic>? ?? const [];
    return LyricLine(
      startMs: (json['startMs'] as num?)?.toInt() ?? 0,
      endMs: (json['endMs'] as num?)?.toInt() ?? 0,
      text: json['text'] as String? ?? '',
      words: rawWords
          .whereType<Map<String, dynamic>>()
          .map(LyricWord.fromJson)
          .toList(growable: false),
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
            listEquals(words, other.words);
  }

  @override
  int get hashCode => Object.hash(startMs, endMs, text, Object.hashAll(words));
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
      'unison' => 'Unison Community',
      'simpmusic' => 'SimpMusic',
      'youtube_music' => 'YouTube Music',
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

import 'package:flutter/foundation.dart';

/// Represents a non-music section returned by SponsorBlock for YouTube tracks.
@immutable
class SponsorSegment {
  const SponsorSegment({
    required this.uuid,
    required this.startMs,
    required this.endMs,
    required this.category,
  });

  final String uuid;
  final int startMs;
  final int endMs;
  final String category;

  int get durationMs => endMs > startMs ? endMs - startMs : 0;

  SponsorSegment copyWith({
    String? uuid,
    int? startMs,
    int? endMs,
    String? category,
  }) {
    return SponsorSegment(
      uuid: uuid ?? this.uuid,
      startMs: startMs ?? this.startMs,
      endMs: endMs ?? this.endMs,
      category: category ?? this.category,
    );
  }

  Map<String, dynamic> toJson() => {
    'uuid': uuid,
    'startMs': startMs,
    'endMs': endMs,
    'category': category,
  };

  factory SponsorSegment.fromJson(Map<String, dynamic> json) {
    // Handles both cached millisecond JSON and raw SponsorBlock second-array JSON.
    final startMsVal = json.containsKey('startMs')
        ? (json['startMs'] as num?)?.toInt() ?? 0
        : (((json['segment'] as List?)?.elementAtOrNull(0) as num?)?.toDouble() ?? 0.0) *
              1000;
    final endMsVal = json.containsKey('endMs')
        ? (json['endMs'] as num?)?.toInt() ?? 0
        : (((json['segment'] as List?)?.elementAtOrNull(1) as num?)?.toDouble() ?? 0.0) *
              1000;

    return SponsorSegment(
      uuid: json['uuid'] as String? ?? json['UUID'] as String? ?? '',
      startMs: startMsVal.round(),
      endMs: endMsVal.round(),
      category: json['category'] as String? ?? 'music_offtopic',
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is SponsorSegment &&
            runtimeType == other.runtimeType &&
            uuid == other.uuid &&
            startMs == other.startMs &&
            endMs == other.endMs &&
            category == other.category;
  }

  @override
  int get hashCode => Object.hash(uuid, startMs, endMs, category);
}

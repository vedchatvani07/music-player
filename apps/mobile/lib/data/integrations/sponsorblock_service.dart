import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';

import '../../core/constants/app_constants.dart';
import '../db/daos/settings_dao.dart';
import '../models/sponsor_segment.dart';

class SponsorSkipDecision {
  const SponsorSkipDecision({
    required this.segment,
    required this.targetPositionMs,
    this.message = AppConstants.copySponsorBlockSkipped,
  });

  final SponsorSegment segment;
  final int targetPositionMs;
  final String message;
}

/// Fetches non-music skip segments from SponsorBlock (14-day Drift cache) and
/// manages throttled runtime skip/undo decisions for YouTube tracks.
class SponsorBlockService {
  SponsorBlockService({
    Dio? dio,
    required this._settingsDao,
  }) : _dio =
           dio ??
           Dio(
             BaseOptions(
               connectTimeout: AppConstants.sponsorBlockTimeout,
               receiveTimeout: AppConstants.sponsorBlockTimeout,
               sendTimeout: AppConstants.sponsorBlockTimeout,
             ),
           );

  static const String _skipSegmentsUrl =
      'https://sponsor.ajay.app/api/skipSegments';
  static const String _categoriesParam =
      '["music_offtopic","intro","outro","sponsor"]';
  static const int positionPollIntervalMs = 250;

  final Dio _dio;
  final SettingsDao _settingsDao;

  String? _activeTrackId;
  List<SponsorSegment> _activeSegments = const [];
  final Set<String> _skippedUuids = {};
  final Set<String> _ignoredUuids = {};
  int _lastEvalClockMs = -1000;

  final StreamController<SponsorSkipDecision> _skipEventsController =
      StreamController<SponsorSkipDecision>.broadcast();

  Stream<SponsorSkipDecision> get skipEvents => _skipEventsController.stream;

  String? get activeTrackId => _activeTrackId;

  /// Fetches SponsorBlock segments (cache-first with 14-day TTL, 3s timeout).
  Future<List<SponsorSegment>> fetchSegments(
    String youtubeId, {
    CancelToken? cancelToken,
  }) async {
    final cleanId = youtubeId.trim();
    if (cleanId.isEmpty) return const [];

    final enabled = await _settingsDao.getBoolSetting(
      AppConstants.settingSponsorBlockEnabled,
      defaultValue: false,
    );
    if (!enabled) return const [];

    final cached = await _settingsDao.getValidSponsorBlockCache(cleanId);
    if (cached != null) {
      return _decodeSegments(cached.segmentsJson);
    }

    if (cancelToken?.isCancelled ?? false) return const [];

    try {
      final resp = await _dio
          .get<dynamic>(
            _skipSegmentsUrl,
            cancelToken: cancelToken,
            queryParameters: {
              'videoID': cleanId,
              'categories': _categoriesParam,
            },
            options: Options(
              sendTimeout: AppConstants.sponsorBlockTimeout,
              receiveTimeout: AppConstants.sponsorBlockTimeout,
            ),
          )
          .timeout(AppConstants.sponsorBlockTimeout);

      final rawList = resp.data;
      final parsed = <SponsorSegment>[];
      if (rawList is List) {
        for (final item in rawList) {
          if (item is Map) {
            final seg = SponsorSegment.fromJson(item.cast<String, dynamic>());
            if (seg.uuid.isNotEmpty && seg.endMs > seg.startMs) {
              parsed.add(seg);
            }
          }
        }
      }

      await _settingsDao.saveSponsorBlockCache(
        youtubeId: cleanId,
        segmentsJson: jsonEncode(
          parsed.map((s) => s.toJson()).toList(growable: false),
        ),
      );
      return parsed;
    } on DioException catch (e) {
      // HTTP 404 on SponsorBlock means clean track with zero segments: cache `[]`
      if (e.response?.statusCode == 404) {
        await _settingsDao.saveSponsorBlockCache(
          youtubeId: cleanId,
          segmentsJson: '[]',
        );
      }
      return const [];
    } catch (_) {
      return const [];
    }
  }

  /// Resets session state when starting playback of a new track.
  void resetSession({
    String? trackId,
    List<SponsorSegment> segments = const [],
  }) {
    _activeTrackId = trackId;
    _activeSegments = List<SponsorSegment>.unmodifiable(segments);
    _skippedUuids.clear();
    _ignoredUuids.clear();
    _lastEvalClockMs = -1000;
  }

  /// Evaluates [positionMs] respecting a 250ms poll throttle when wired to
  /// high-frequency position streams.
  SponsorSkipDecision? evaluatePositionThrottled(
    int positionMs, {
    int? clockMs,
  }) {
    final now = clockMs ?? DateTime.now().millisecondsSinceEpoch;
    if (now - _lastEvalClockMs < positionPollIntervalMs) {
      return null;
    }
    _lastEvalClockMs = now;
    return evaluatePosition(positionMs);
  }

  /// Checks if [positionMs] lies inside any unskipped, non-ignored segment
  /// `[startMs, endMs - 500ms)`.
  SponsorSkipDecision? evaluatePosition(int positionMs) {
    for (final seg in _activeSegments) {
      if (_skippedUuids.contains(seg.uuid) || _ignoredUuids.contains(seg.uuid)) {
        continue;
      }
      if (positionMs >= seg.startMs && positionMs < (seg.endMs - 500)) {
        _skippedUuids.add(seg.uuid);
        final decision = SponsorSkipDecision(
          segment: seg,
          targetPositionMs: seg.endMs,
        );
        if (!_skipEventsController.isClosed) {
          _skipEventsController.add(decision);
        }
        return decision;
      }
    }
    return null;
  }

  /// Undoes a skip by permanently ignoring [uuid] for this track playback session
  /// and returning the segment's original `startMs` seek target.
  int? undoSkip(String uuid) {
    _ignoredUuids.add(uuid);
    for (final seg in _activeSegments) {
      if (seg.uuid == uuid) {
        return seg.startMs;
      }
    }
    return null;
  }

  List<SponsorSegment> _decodeSegments(String rawJson) {
    try {
      final decoded = jsonDecode(rawJson);
      if (decoded is! List) return const [];
      return decoded
          .whereType<Map>()
          .map((m) => SponsorSegment.fromJson(m.cast<String, dynamic>()))
          .where((s) => s.uuid.isNotEmpty && s.endMs > s.startMs)
          .toList(growable: false);
    } catch (_) {
      return const [];
    }
  }

  Future<void> dispose() => _skipEventsController.close();
}

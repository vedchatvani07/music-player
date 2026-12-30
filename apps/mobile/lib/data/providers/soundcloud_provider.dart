import 'package:dio/dio.dart';

import '../db/daos/settings_dao.dart';
import '../models/track.dart';
import 'audio_provider.dart';

/// Pure Dart SoundCloud search and progressive/HLS stream resolver with 401 refresh.
class SoundCloudProvider implements AudioSourceProvider {
  SoundCloudProvider({
    Dio? dio,
    this._settingsDao,
  }) : _hasExplicitDio = dio != null,
       _dio = dio ?? _createDio();

  static Dio _createDio() => Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 6),
      receiveTimeout: const Duration(seconds: 6),
    ),
  );

  static const String _clientIdSettingKey = 'soundcloud_client_id';
  static const String _apiV2Base = 'https://api-v2.soundcloud.com';
  static const String _fallbackClientId = 'bTq6h4Vf061Wb6vjR8kY6lW1tZ5r5A5Y';
  static const String _userAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.0.0 Safari/537.36';
  static final RegExp _clientIdRegex = RegExp(
    r'''client_id[:=]["']([a-zA-Z0-9]{32})["']''',
  );
  static final RegExp _scriptRegex = RegExp(
    r'''src=["'](https://a-v2\.sndcdn\.com/assets/[^"']+\.js)["']''',
  );

  final bool _hasExplicitDio;
  Dio _dio;
  final SettingsDao? _settingsDao;
  String? _cachedClientId;

  /// Drops dead keep-alive sockets and clears cached session state.
  void resetNetworkTransport() {
    if (!_hasExplicitDio) {
      try {
        _dio.close(force: true);
      } catch (_) {}
      _dio = _createDio();
    }
    _cachedClientId = null;
  }

  /// SoundCloud has no provider-wide cooldown; clears cached client id.
  void clearCooldowns() {
    _cachedClientId = null;
  }

  @override
  String get sourceKey => 'soundcloud';

  @override
  Future<List<Track>> search(
    String query, {
    int limit = 20,
    CancelToken? cancelToken,
  }) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return const [];

    var clientId = await _getClientId(cancelToken: cancelToken);
    if (clientId == null) return const [];

    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        final response = await _dio.get<Map<String, dynamic>>(
          '$_apiV2Base/search/tracks',
          cancelToken: cancelToken,
          queryParameters: {
            'q': trimmed,
            'limit': limit,
            'client_id': clientId,
          },
          options: Options(headers: const {'User-Agent': _userAgent}),
        );
        final collection =
            response.data?['collection'] as List<dynamic>? ?? const [];
        final tracks = <Track>[];
        for (final item in collection) {
          if (item is! Map<String, dynamic>) continue;
          // Desktop Guard 1: Reject SoundCloud Go+ 30-second SNIP previews
          final policy = (item['policy'] as String? ?? '').toUpperCase();
          if (policy == 'SNIP') continue;
          final track = _parseTrack(item);
          if (track != null) tracks.add(track);
          if (tracks.length >= limit) break;
        }
        return tracks;
      } on DioException catch (e) {
        if (e.response?.statusCode == 401 && attempt == 0) {
          clientId = await _refreshClientId(cancelToken: cancelToken);
          if (clientId == null) return const [];
          continue;
        }
        return const [];
      } catch (_) {
        return const [];
      }
    }
    return const [];
  }

  @override
  Future<ResolvedStream?> resolveStream(
    Track track, {
    required AudioQualityPreset quality,
    CancelToken? cancelToken,
  }) async {
    final trackId = track.sourceId.trim();
    if (trackId.isEmpty) return null;

    var clientId = await _getClientId(cancelToken: cancelToken);
    if (clientId == null) return null;

    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        final response = await _dio.get<Map<String, dynamic>>(
          '$_apiV2Base/tracks/$trackId',
          cancelToken: cancelToken,
          queryParameters: {'client_id': clientId},
          options: Options(headers: const {'User-Agent': _userAgent}),
        );
        final trackJson = response.data;
        if (trackJson == null) return null;

        final policy = (trackJson['policy'] as String? ?? '').toUpperCase();
        if (policy == 'SNIP') return null;

        final transcodings =
            ((trackJson['media'] as Map<String, dynamic>?)?['transcodings']
                as List<dynamic>?) ??
            const [];
        final chosen = _pickTranscoding(transcodings);
        if (chosen == null) return null;

        final transcodingUrl = chosen['url'] as String?;
        if (transcodingUrl == null || transcodingUrl.isEmpty) return null;

        final streamResp = await _dio.get<Map<String, dynamic>>(
          transcodingUrl,
          cancelToken: cancelToken,
          queryParameters: {'client_id': clientId},
          options: Options(headers: const {'User-Agent': _userAgent}),
        );
        final signedUrl = (streamResp.data?['url'] as String? ?? '').trim();
        // Desktop Guard 3: Reject signed URLs pointing to preview-media
        if (signedUrl.isEmpty || signedUrl.contains('preview-media')) {
          return null;
        }

        final mime =
            ((chosen['format'] as Map<String, dynamic>?)?['mime_type']
                    as String? ??
                '')
                .toLowerCase();
        final format = mime.contains('ogg') ? 'ogg' : 'mp3';

        return ResolvedStream(
          uri: signedUrl,
          isLocal: false,
          format: format,
          bitrateKbps: format == 'ogg' ? 160 : 128,
          headers: const {'User-Agent': _userAgent},
          source: sourceKey,
        );
      } on DioException catch (e) {
        if (e.response?.statusCode == 401 && attempt == 0) {
          clientId = await _refreshClientId(cancelToken: cancelToken);
          if (clientId == null) return null;
          continue;
        }
        return null;
      } catch (_) {
        return null;
      }
    }
    return null;
  }

  Map<String, dynamic>? _pickTranscoding(List<dynamic> transcodings) {
    Map<String, dynamic>? progressiveOgg;
    Map<String, dynamic>? progressiveMp3;
    Map<String, dynamic>? hlsFallback;

    for (final item in transcodings) {
      if (item is! Map<String, dynamic>) continue;
      // Desktop Guard 2: Reject preview / snippet transcodings
      final preset = (item['preset'] as String? ?? '').toLowerCase();
      final rawUrl = (item['url'] as String? ?? '').toLowerCase();
      if (preset.contains('preview') || rawUrl.contains('preview-media')) {
        continue;
      }
      final fmt = item['format'] as Map<String, dynamic>?;
      final protocol = (fmt?['protocol'] as String? ?? '').toLowerCase();
      final mime = (fmt?['mime_type'] as String? ?? '').toLowerCase();
      if (protocol == 'progressive') {
        if (mime.contains('ogg')) {
          progressiveOgg ??= item;
        } else {
          progressiveMp3 ??= item;
        }
      } else if (protocol == 'hls') {
        hlsFallback ??= item;
      }
    }
    return progressiveMp3 ?? progressiveOgg ?? hlsFallback;
  }

  Track? _parseTrack(Map<String, dynamic> item) {
    final id = item['id'];
    final title = (item['title'] as String? ?? '').trim();
    if (id == null || title.isEmpty) return null;

    final user = item['user'] as Map<String, dynamic>?;
    final artist = (user?['username'] as String? ?? 'Unknown Artist').trim();
    final durationMs = (item['duration'] as num?)?.toInt() ?? 0;
    final rawArtwork = (item['artwork_url'] as String?) ??
        (user?['avatar_url'] as String?);
    final artworkUrl = rawArtwork?.replaceAll('-large.', '-t500x500.');

    return Track(
      id: 'sc:$id',
      title: decodeHtmlEntities(title),
      artist: decodeHtmlEntities(artist),
      durationMs: durationMs,
      artworkUrl: artworkUrl,
      source: sourceKey,
      sourceId: '$id',
    );
  }

  Future<String?> _getClientId({CancelToken? cancelToken}) async {
    if (_cachedClientId != null && _cachedClientId!.isNotEmpty) {
      return _cachedClientId;
    }
    final stored = await _settingsDao?.getSetting(_clientIdSettingKey);
    if (stored != null && stored.trim().length == 32) {
      _cachedClientId = stored.trim();
      return _cachedClientId;
    }
    return _refreshClientId(cancelToken: cancelToken);
  }

  Future<String?> _refreshClientId({CancelToken? cancelToken}) async {
    _cachedClientId = null;
    try {
      final pageResp = await _dio.get<String>(
        'https://soundcloud.com',
        cancelToken: cancelToken,
        options: Options(responseType: ResponseType.plain),
      );
      final html = pageResp.data;
      if (html == null || html.isEmpty) return null;

      final scripts = _scriptRegex
          .allMatches(html)
          .map((m) => m.group(1)!)
          .toList(growable: false);

      // SoundCloud embeds client_id in later app bundles
      for (final scriptUrl in scripts.reversed.take(8)) {
        if (cancelToken?.isCancelled ?? false) return null;
        try {
          final jsResp = await _dio.get<String>(
            scriptUrl,
            cancelToken: cancelToken,
            options: Options(responseType: ResponseType.plain),
          );
          final jsBody = jsResp.data;
          if (jsBody == null) continue;
          final match = _clientIdRegex.firstMatch(jsBody);
          if (match != null) {
            final found = match.group(1)!;
            _cachedClientId = found;
            await _settingsDao?.setSetting(_clientIdSettingKey, found);
            return found;
          }
        } catch (_) {
          continue;
        }
      }
      return _fallbackClientId;
    } catch (_) {
      return _fallbackClientId;
    }
  }
}

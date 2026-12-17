import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../../core/constants/app_constants.dart';
import '../models/track.dart';
import 'audio_provider.dart';

typedef InnerTubeByteProbe = Future<bool> Function(
  String url,
  Map<String, String> headers,
  CancelToken? cancelToken,
);

/// Pure Dart YouTube InnerTube music search and audio-only stream resolver.
class InnerTubeProvider implements AudioSourceProvider {
  InnerTubeProvider({
    Dio? dio,
    Dio? probeDio,
    bool verifyStreamBytes = true,
    bool? fetchVisitorData,
    InnerTubeByteProbe? byteProbe,
  }) : _dio =
           dio ??
           Dio(
             BaseOptions(
               connectTimeout: AppConstants.defaultNetworkTimeout,
               receiveTimeout: AppConstants.defaultNetworkTimeout,
             ),
           ),
       _customProbeDio = probeDio,
       _byteVerificationEnabled = verifyStreamBytes,
       _fetchVisitorData = fetchVisitorData ?? (dio == null),
       _customByteProbe = byteProbe;

  static const String _searchUrl =
      'https://music.youtube.com/youtubei/v1/search';
  static const String _nextUrl =
      'https://music.youtube.com/youtubei/v1/next';
  static const String _browseUrl =
      'https://music.youtube.com/youtubei/v1/browse';
  static const String _playerUrl =
      'https://www.youtube.com/youtubei/v1/player?prettyPrint=false';
  static const String _visitorIdUrl =
      'https://www.youtube.com/youtubei/v1/visitor_id?prettyPrint=false';
  static const String _songsFilterParams =
      'Eg-KAQwIARAAGAAgACgAMABqChAEEAMQCRAFEAo=';
  static const Duration _visitorDataTtl = Duration(minutes: 30);
  static const Duration _perClientTimeout = Duration(milliseconds: 3000);
  static const Duration _byteProbeTimeout = Duration(milliseconds: 2000);
  static const int _maxTrackDurationMs = 900 * 1000;
  static const List<String> _versionAllowKeywords = [
    'cover',
    'remix',
    'lofi',
    'lo-fi',
    'unplugged',
  ];

  final Dio _dio;
  final Dio? _customProbeDio;
  final bool _byteVerificationEnabled;
  final bool _fetchVisitorData;
  final InnerTubeByteProbe? _customByteProbe;

  String? _lastWorkingClientName;
  String? _cachedVisitorData;
  DateTime? _visitorDataFetchedAt;

  /// Name of the most recently verified InnerTube client (for sticky priority).
  String? get lastWorkingClientName => _lastWorkingClientName;

  @override
  String get sourceKey => 'youtube';

  @override
  Future<List<Track>> search(
    String query, {
    int limit = 20,
    CancelToken? cancelToken,
  }) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return const [];

    final qLower = trimmed.toLowerCase();
    final allowsUgc = _versionAllowKeywords.any(qLower.contains);

    final filtered = await _executeSearchRequest(
      trimmed,
      limit: limit,
      params: _songsFilterParams,
      allowsUgc: allowsUgc,
      cancelToken: cancelToken,
    );
    if (filtered.isNotEmpty || (cancelToken?.isCancelled ?? false)) {
      return filtered;
    }

    // Fallback to unfiltered Music search if Songs-tab filter returned nothing.
    return _executeSearchRequest(
      trimmed,
      limit: limit,
      params: null,
      allowsUgc: true,
      cancelToken: cancelToken,
    );
  }

  /// Searches YouTube Music's `Songs` tab (`ATV` studio tracks only) and
  /// automatically falls back to an unfiltered non-UGC query if YouTube
  /// Music returns fewer than 3 tracks for a niche or regional query.
  Future<List<Track>> searchStudioAudio(
    String query, {
    int limit = 10,
    CancelToken? cancelToken,
  }) => searchStudioAudioRegional(
    query,
    limit: limit,
    cancelToken: cancelToken,
  );

  /// Region-scoped studio audio search allowing per-request `gl` / `hl`
  /// without mutating shared client state.
  Future<List<Track>> searchStudioAudioRegional(
    String query, {
    int limit = 10,
    CancelToken? cancelToken,
    String gl = 'US',
    String hl = 'en',
  }) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return const [];
    final filtered = await _executeSearchRequest(
      trimmed,
      limit: limit,
      params: _songsFilterParams,
      allowsUgc: false,
      cancelToken: cancelToken,
      gl: gl,
      hl: hl,
    );
    if (filtered.length >= 3 || (cancelToken?.isCancelled ?? false)) {
      return filtered;
    }
    final unfiltered = await _executeSearchRequest(
      trimmed,
      limit: limit,
      params: null,
      allowsUgc: false,
      cancelToken: cancelToken,
      gl: gl,
      hl: hl,
    );
    if (filtered.isEmpty) return unfiltered;
    final merged = <Track>[...filtered];
    final seenIds = {
      for (final t in filtered) t.sourceId.isNotEmpty ? t.sourceId : t.id,
    };
    for (final track in unfiltered) {
      if (merged.length >= limit) break;
      final key = track.sourceId.isNotEmpty ? track.sourceId : track.id;
      if (seenIds.add(key)) {
        merged.add(track);
      }
    }
    return merged;
  }

  Future<List<Track>> _executeSearchRequest(
    String query, {
    required int limit,
    required String? params,
    required bool allowsUgc,
    CancelToken? cancelToken,
    String gl = 'US',
    String hl = 'en',
  }) async {
    try {
      final response = await _dio.post<Map<String, dynamic>>(
        _searchUrl,
        cancelToken: cancelToken,
        options: Options(
          sendTimeout: const Duration(seconds: 6),
          receiveTimeout: const Duration(seconds: 6),
          headers: const {
            'Content-Type': 'application/json',
            'Origin': 'https://music.youtube.com',
            'Referer': 'https://music.youtube.com/',
            'User-Agent':
                'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
            'X-YouTube-Client-Name': '67',
            'X-YouTube-Client-Version': '1.20250101.01.00',
          },
        ),
        data: {
          'context': {
            'client': {
              'clientName': 'WEB_REMIX',
              'clientVersion': '1.20250101.01.00',
              'hl': hl,
              'gl': gl,
            },
          },
          'query': query,
          'params': ?params,
        },
      );

      final root = response.data;
      if (root == null) return const [];

      final results = <Track>[];
      final seenVideoIds = <String>{};
      _collectMusicItems(
        root,
        results,
        seenVideoIds,
        limit,
        allowsUgc: allowsUgc,
      );
      return results;
    } on DioException {
      return const [];
    } catch (_) {
      return const [];
    }
  }

  @override
  Future<ResolvedStream?> resolveStream(
    Track track, {
    required AudioQualityPreset quality,
    CancelToken? cancelToken,
  }) async {
    final videoId = track.sourceId.trim();
    if (videoId.isEmpty) return null;

    // Match Desktop providers.json order so verified working clients run first.
    const baseClients = <_PlayerClientContext>[
      _PlayerClientContext(
        clientId: '101',
        clientName: 'VISIONOS',
        clientVersion: '0.1',
        userAgent:
            'Mozilla/5.0 (VisionOS; Vision; Apple Vision Pro) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/1.0 Mobile/21N307 Safari/604.1',
        deviceMake: 'Apple',
        deviceModel: 'Apple Vision Pro',
        osName: 'visionOS',
        osVersion: '1.0',
      ),
      _PlayerClientContext(
        clientId: '5',
        clientName: 'IOS',
        clientVersion: '20.10.4',
        userAgent:
            'com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iPhone OS 18_3_2 like Mac OS X; en_US)',
        osName: 'iPhone',
        osVersion: '18.3.2.22D82',
        deviceMake: 'Apple',
        deviceModel: 'iPhone16,2',
      ),
      _PlayerClientContext(
        clientId: '85',
        clientName: 'TVHTML5_SIMPLY_EMBEDDED_PLAYER',
        clientVersion: '2.0',
        userAgent:
            'Mozilla/5.0 (PlayStation 4 5.05) AppleWebKit/601.2 (KHTML, like Gecko)',
        osName: 'PlayStation',
        osVersion: '5.05',
        embedUrl: 'https://www.youtube.com/',
      ),
      _PlayerClientContext(
        clientId: '28',
        clientName: 'ANDROID_VR',
        clientVersion: '1.61.48',
        userAgent:
            'com.google.android.apps.youtube.vr.oculus/1.61.48 (Linux; U; Android 12L; Quest 3 Build/SQ3A.220605.009.A1)',
        androidSdkVersion: 32,
        deviceMake: 'Oculus',
        deviceModel: 'Quest 3',
        osName: 'Android',
        osVersion: '12L',
      ),
      _PlayerClientContext(
        clientId: '21',
        clientName: 'ANDROID_MUSIC',
        clientVersion: '7.29.52',
        userAgent:
            'com.google.android.apps.youtube.music/7.29.52 (Linux; U; Android 13; en_US) gzip',
        androidSdkVersion: 33,
        osName: 'Android',
        osVersion: '13',
      ),
    ];

    final stickyName = _lastWorkingClientName;
    final orderedClients = stickyName == null
        ? baseClients
        : <_PlayerClientContext>[
            ...baseClients.where((c) => c.clientName == stickyName),
            ...baseClients.where((c) => c.clientName != stickyName),
          ];

    final visitorData = await _getVisitorData(cancelToken: cancelToken);

    for (final client in orderedClients) {
      if (cancelToken?.isCancelled ?? false) return null;
      final stream = await _requestPlayerFormats(
        videoId: videoId,
        quality: quality,
        client: client,
        visitorData: visitorData,
        cancelToken: cancelToken,
      );
      if (stream != null) {
        _lastWorkingClientName = client.clientName;
        return stream;
      }
    }

    // If stale visitorData caused a 403 across clients, clear it and try once more without visitorData.
    if (visitorData != null && visitorData.isNotEmpty) {
      _cachedVisitorData = null;
      _visitorDataFetchedAt = null;
      for (final client in orderedClients) {
        if (cancelToken?.isCancelled ?? false) return null;
        final stream = await _requestPlayerFormats(
          videoId: videoId,
          quality: quality,
          client: client,
          visitorData: null,
          cancelToken: cancelToken,
        );
        if (stream != null) {
          _lastWorkingClientName = client.clientName;
          return stream;
        }
      }
    }

    return null;
  }

  Future<String?> _getVisitorData({CancelToken? cancelToken}) async {
    if (!_fetchVisitorData) return null;
    final cached = _cachedVisitorData;
    final fetchedAt = _visitorDataFetchedAt;
    if (cached != null &&
        fetchedAt != null &&
        DateTime.now().difference(fetchedAt) < _visitorDataTtl) {
      return cached;
    }

    try {
      final response = await _dio
          .post<Map<String, dynamic>>(
            _visitorIdUrl,
            cancelToken: cancelToken,
            options: Options(
              sendTimeout: _byteProbeTimeout,
              receiveTimeout: _byteProbeTimeout,
              headers: const {
                'Content-Type': 'application/json',
                'User-Agent':
                    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
              },
            ),
            data: const {
              'context': {
                'client': {
                  'clientName': 'WEB',
                  'clientVersion': '2.20240101.00.00',
                  'hl': 'en',
                  'gl': 'US',
                },
              },
            },
          )
          .timeout(_byteProbeTimeout);

      final responseContext =
          response.data?['responseContext'] as Map<String, dynamic>?;
      final token = (responseContext?['visitorData'] as String?)?.trim();
      if (token != null && token.isNotEmpty) {
        _cachedVisitorData = token;
        _visitorDataFetchedAt = DateTime.now();
        return token;
      }
    } catch (_) {
      // Anonymous visitorData is best-effort; remaining clients handle fallback cleanly.
    }
    return null;
  }

  Future<ResolvedStream?> _requestPlayerFormats({
    required String videoId,
    required AudioQualityPreset quality,
    required _PlayerClientContext client,
    String? visitorData,
    CancelToken? cancelToken,
  }) async {
    try {
      final headers = <String, String>{
        'Content-Type': 'application/json',
        'User-Agent': client.userAgent,
        'X-YouTube-Client-Name': client.clientId,
        'X-YouTube-Client-Version': client.clientVersion,
        'Origin': 'https://www.youtube.com',
      };
      if (visitorData != null && visitorData.isNotEmpty) {
        headers['X-Goog-Visitor-Id'] = visitorData;
      }

      final response = await _dio
          .post<Map<String, dynamic>>(
            _playerUrl,
            cancelToken: cancelToken,
            options: Options(
              headers: headers,
              sendTimeout: _perClientTimeout,
              receiveTimeout: _perClientTimeout,
            ),
            data: {
          'videoId': videoId,
          'contentCheckOk': true,
          'racyCheckOk': true,
          'playbackContext': {
            'contentPlaybackContext': {'signatureTimestamp': 19800},
          },
          'context': {
            'client': {
              'clientName': client.clientName,
              'clientVersion': client.clientVersion,
              'hl': 'en',
              'gl': 'US',
              if (visitorData != null && visitorData.isNotEmpty)
                'visitorData': visitorData,
              if (client.androidSdkVersion != null)
                'androidSdkVersion': client.androidSdkVersion,
              'osName': client.osName,
              'osVersion': client.osVersion,
              if (client.deviceMake != null) 'deviceMake': client.deviceMake,
              if (client.deviceModel != null) 'deviceModel': client.deviceModel,
            },
            if (client.embedUrl != null)
              'thirdParty': {'embedUrl': client.embedUrl},
          },
        },
      ).timeout(_perClientTimeout);

      final data = response.data;
      if (data == null) return null;

      final playabilityStatus =
          (data['playabilityStatus'] as Map<String, dynamic>?)?['status']
              as String?;
      if (playabilityStatus != null && playabilityStatus != 'OK') {
        return null;
      }

      final streamingData = data['streamingData'] as Map<String, dynamic>?;
      final rawAdaptive = streamingData?['adaptiveFormats'] as List<dynamic>?;
      final rawFormats =
          (rawAdaptive != null && rawAdaptive.isNotEmpty)
              ? rawAdaptive
              : (streamingData?['formats'] as List<dynamic>?);
      if (rawFormats == null || rawFormats.isEmpty) return null;

      final audioFormats = <_AdaptiveAudioFormat>[];
      for (final item in rawFormats) {
        if (item is! Map<String, dynamic>) continue;
        final mime = (item['mimeType'] as String? ?? '').toLowerCase();
        final url = (item['url'] as String? ?? '').trim();
        if (url.isEmpty) continue;
        final isAudio =
            mime.startsWith('audio/') || item['audioQuality'] != null;
        if (!isAudio && rawAdaptive != null && rawAdaptive.isNotEmpty) {
          continue;
        }

        final itag = (item['itag'] as num?)?.toInt() ?? 0;
        final bitrate = (item['bitrate'] as num?)?.toInt() ?? 0;
        audioFormats.add(
          _AdaptiveAudioFormat(
            itag: itag,
            url: url,
            mimeType: mime,
            bitrate: bitrate,
          ),
        );
      }

      if (audioFormats.isEmpty) return null;

      final orderedFormats = _orderFormats(audioFormats, quality);
      for (final selected in orderedFormats) {
        if (cancelToken?.isCancelled ?? false) return null;

        final streamHeaders = <String, String>{'User-Agent': client.userAgent};
        if (_byteVerificationEnabled && _isGoogleVideoUrl(selected.url)) {
          final verified = await _verifyAudioBytes(
            url: selected.url,
            headers: streamHeaders,
            clientName: client.clientName,
            itag: selected.itag,
            cancelToken: cancelToken,
          );
          if (!verified) {
            continue;
          }
        }

        final formatExt =
            selected.mimeType.contains('webm') ||
                    selected.mimeType.contains('opus')
                ? 'opus'
                : 'm4a';
        final expiresAt = parseExpiryFromStreamUrl(selected.url);

        return ResolvedStream(
          uri: selected.url,
          isLocal: false,
          format: formatExt,
          bitrateKbps: (selected.bitrate / 1000).round().clamp(32, 512),
          expiresAt: expiresAt,
          headers: streamHeaders,
          source: sourceKey,
        );
      }

      return null;
    } on DioException {
      return null;
    } catch (_) {
      return null;
    }
  }

  bool _isGoogleVideoUrl(String url) {
    final host = Uri.tryParse(url)?.host.toLowerCase() ?? '';
    return host.contains('googlevideo.com');
  }

  Future<bool> _verifyAudioBytes({
    required String url,
    required Map<String, String> headers,
    required String clientName,
    required int itag,
    CancelToken? cancelToken,
  }) async {
    final customProbe = _customByteProbe;
    if (customProbe != null) {
      return customProbe(url, headers, cancelToken);
    }

    final dio = _customProbeDio ?? _dio;
    try {
      final probeHeaders = Map<String, String>.from(headers)
        ..['Range'] = 'bytes=0-1023';
      final response = await dio
          .get<ResponseBody>(
            url,
            cancelToken: cancelToken,
            options: Options(
              responseType: ResponseType.stream,
              headers: probeHeaders,
              followRedirects: true,
              sendTimeout: _byteProbeTimeout,
              receiveTimeout: _byteProbeTimeout,
              validateStatus: (status) => status != null && status < 500,
            ),
          )
          .timeout(_byteProbeTimeout);

      try {
        final sub = response.data?.stream.listen((_) {});
        await sub?.cancel();
      } catch (_) {}

      final code = response.statusCode ?? 0;
      final ok = code == 200 || code == 206;
      if (!ok && kDebugMode) {
        debugPrint(
          '[InnerTube] Byte probe rejected client=$clientName itag=$itag status=$code',
        );
      }
      return ok;
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) rethrow;
      if (kDebugMode) {
        debugPrint(
          '[InnerTube] Byte probe failed client=$clientName itag=$itag status=${e.response?.statusCode} error=$e',
        );
      }
      return false;
    } catch (e) {
      if (kDebugMode) {
        debugPrint(
          '[InnerTube] Byte probe error client=$clientName itag=$itag error=$e',
        );
      }
      return false;
    }
  }

  List<_AdaptiveAudioFormat> _orderFormats(
    List<_AdaptiveAudioFormat> formats,
    AudioQualityPreset quality,
  ) {
    final preferredItags = switch (quality) {
      AudioQualityPreset.lossless || AudioQualityPreset.high => const [
        140,
        251,
        250,
        249,
        139,
      ],
      AudioQualityPreset.balanced => const [140, 251, 250, 249, 139],
      AudioQualityPreset.dataSaver => const [139, 140, 250, 249, 251],
    };

    final ordered = <_AdaptiveAudioFormat>[];
    final usedIndices = <int>{};

    for (final itag in preferredItags) {
      for (var i = 0; i < formats.length; i++) {
        if (!usedIndices.contains(i) && formats[i].itag == itag) {
          usedIndices.add(i);
          ordered.add(formats[i]);
        }
      }
    }

    final remaining = <_AdaptiveAudioFormat>[
      for (var i = 0; i < formats.length; i++)
        if (!usedIndices.contains(i)) formats[i],
    ]..sort((a, b) => a.bitrate.compareTo(b.bitrate));

    if (quality == AudioQualityPreset.dataSaver) {
      ordered.addAll(remaining);
    } else {
      ordered.addAll(remaining.reversed);
    }
    return ordered;
  }

  /// Extracts `expire=<unixSeconds>` query parameter if present on the stream URL.
  static DateTime? parseExpiryFromStreamUrl(String streamUrl) {
    final uri = Uri.tryParse(streamUrl);
    final raw = uri?.queryParameters['expire'];
    if (raw == null || raw.isEmpty) return null;
    final seconds = int.tryParse(raw);
    if (seconds == null || seconds <= 0) return null;
    return DateTime.fromMillisecondsSinceEpoch(seconds * 1000, isUtc: true);
  }

  void _collectMusicItems(
    dynamic node,
    List<Track> out,
    Set<String> seenIds,
    int limit, {
    required bool allowsUgc,
  }) {
    if (out.length >= limit || node == null) return;
    if (node is List) {
      for (final item in node) {
        _collectMusicItems(
          item,
          out,
          seenIds,
          limit,
          allowsUgc: allowsUgc,
        );
        if (out.length >= limit) return;
      }
      return;
    }
    if (node is! Map<String, dynamic>) return;

    final renderer = node['musicResponsiveListItemRenderer'];
    if (renderer is Map<String, dynamic>) {
      final parsed = _parseListItemRenderer(renderer, allowsUgc: allowsUgc);
      if (parsed != null && seenIds.add(parsed.sourceId)) {
        out.add(parsed);
        if (out.length >= limit) return;
      }
    }

    for (final value in node.values) {
      _collectMusicItems(value, out, seenIds, limit, allowsUgc: allowsUgc);
      if (out.length >= limit) return;
    }
  }

  Track? _parseListItemRenderer(
    Map<String, dynamic> renderer, {
    required bool allowsUgc,
  }) {
    final overlayWatchEndpoint =
        (((renderer['overlay'] as Map<String, dynamic>?)?[
                    'musicItemThumbnailOverlayRenderer']
                as Map<String, dynamic>?)?['content']
            as Map<String, dynamic>?)?['musicPlayButtonRenderer']?[
            'playNavigationEndpoint']?['watchEndpoint'] as Map<String, dynamic>?;
    final videoId =
        (renderer['playlistItemData'] as Map<String, dynamic>?)?['videoId']
            as String? ??
        overlayWatchEndpoint?['videoId'] as String?;

    if (videoId == null || videoId.trim().isEmpty) return null;

    final musicVideoType =
        ((overlayWatchEndpoint?['watchEndpointMusicSupportedConfigs']
                    as Map<String, dynamic>?)?['watchEndpointMusicConfig']
                as Map<String, dynamic>?)?['musicVideoType']
            as String?;
    if (!allowsUgc && musicVideoType == 'MUSIC_VIDEO_TYPE_UGC') {
      return null;
    }

    final flexColumns = renderer['flexColumns'] as List<dynamic>? ?? const [];
    final title = _extractColumnText(flexColumns.elementAtOrNull(0));
    if (title.isEmpty) return null;

    final metaRuns = _extractColumnRuns(flexColumns.elementAtOrNull(1));
    var artist = '';
    String? album;
    var durationMs = 0;

    for (final run in metaRuns) {
      final text = (run['text'] as String? ?? '').trim();
      if (text.isEmpty || text == '•' || text == '&') continue;
      if (text.toLowerCase() == 'song' || text.toLowerCase() == 'video') {
        continue;
      }
      final parsedDuration = _parseDurationTextMs(text);
      if (parsedDuration != null) {
        durationMs = parsedDuration;
        continue;
      }
      final pageType =
          (((run['navigationEndpoint'] as Map<String, dynamic>?)?[
                      'browseEndpoint']
                  as Map<String, dynamic>?)?['browseEndpointContextSupportedConfigs']
              as Map<String, dynamic>?)?['browseEndpointContextMusicConfig']?[
              'pageType'] as String?;
      if (pageType == 'MUSIC_PAGE_TYPE_ALBUM') {
        album ??= text;
      } else if (artist.isEmpty) {
        artist = text;
      } else if (album == null && !text.contains('views') && !text.contains('plays')) {
        album = text;
      }
    }

    if (durationMs == 0) {
      final fixedColumns = renderer['fixedColumns'] as List<dynamic>? ?? const [];
      for (final col in fixedColumns.whereType<Map<String, dynamic>>()) {
        final fixedRuns =
            ((col['musicResponsiveListItemFixedColumnRenderer']
                    as Map<String, dynamic>?)?['text']
                as Map<String, dynamic>?)?['runs'] as List<dynamic>? ??
            const [];
        final fixedText = fixedRuns
            .whereType<Map<String, dynamic>>()
            .map((r) => r['text'] as String? ?? '')
            .join()
            .trim();
        final parsed = _parseDurationTextMs(fixedText);
        if (parsed != null) {
          durationMs = parsed;
          break;
        }
      }
    }

    if (artist.isEmpty) artist = 'Unknown Artist';

    final thumbs =
        (((renderer['thumbnail'] as Map<String, dynamic>?)?[
                    'musicThumbnailRenderer']
                as Map<String, dynamic>?)?['thumbnail']
            as Map<String, dynamic>?)?['thumbnails'] as List<dynamic>? ??
        (((renderer['thumbnailRenderer'] as Map<String, dynamic>?)?[
                    'musicThumbnailRenderer']
                as Map<String, dynamic>?)?['thumbnail']
            as Map<String, dynamic>?)?['thumbnails'] as List<dynamic>? ??
        ((renderer['thumbnail'] as Map<String, dynamic>?)?['thumbnails']
            as List<dynamic>?);
    String? rawThumb;
    if (thumbs != null && thumbs.isNotEmpty) {
      rawThumb = (thumbs.last as Map<String, dynamic>?)?['url'] as String?;
    }
    final artworkUrl = rawThumb != null ? _upgradeArtworkUrl(rawThumb) : null;

    if (durationMs > _maxTrackDurationMs) return null;

    return Track(
      id: 'yt:$videoId',
      title: title,
      artist: artist,
      album: album,
      durationMs: durationMs,
      artworkUrl: artworkUrl,
      source: sourceKey,
      sourceId: videoId,
    );
  }

  String _extractColumnText(dynamic col) {
    final runs = _extractColumnRuns(col);
    return runs.map((r) => r['text'] as String? ?? '').join().trim();
  }

  List<Map<String, dynamic>> _extractColumnRuns(dynamic col) {
    if (col is! Map<String, dynamic>) return const [];
    final renderer = col['musicResponsiveListItemFlexColumnRenderer'];
    if (renderer is! Map<String, dynamic>) return const [];
    final runs = (renderer['text'] as Map<String, dynamic>?)?['runs'];
    if (runs is! List) return const [];
    return runs.whereType<Map<String, dynamic>>().toList(growable: false);
  }

  static int? _parseDurationTextMs(String text) {
    final match = RegExp(r'^(\d{1,2}):(\d{2})(?::(\d{2}))?$').firstMatch(text);
    if (match == null) return null;
    final a = int.parse(match.group(1)!);
    final b = int.parse(match.group(2)!);
    final c = match.group(3) != null ? int.parse(match.group(3)!) : null;
    final totalSeconds = c != null ? (a * 3600 + b * 60 + c) : (a * 60 + b);
    return totalSeconds * 1000;
  }

  static final RegExp _bareVideoIdRegex = RegExp(r'^[a-zA-Z0-9_-]{11}$');
  static final RegExp _nonYtSourcePrefixRegex = RegExp(
    r'^(?:js|dz|sc|sp|it|local|addon):',
    caseSensitive: false,
  );

  /// Strips YouTube source prefixes (`yt:`, `ytm:`, `yt-`, `youtube:`) and
  /// watch/short URLs, returning the clean video ID string (or `null` if empty
  /// or prefixed with a non-YouTube provider like `js:`).
  static String? stripSourcePrefix(String? raw) {
    if (raw == null) return null;
    var candidate = raw.trim();
    if (candidate.isEmpty) return null;
    if (_nonYtSourcePrefixRegex.hasMatch(candidate)) return null;
    for (final prefix in const ['ytm:', 'yt:', 'yt-', 'youtube:']) {
      if (candidate.toLowerCase().startsWith(prefix)) {
        candidate = candidate.substring(prefix.length).trim();
      }
    }
    final uri = Uri.tryParse(candidate);
    if (uri != null && uri.hasScheme) {
      final vParam = uri.queryParameters['v']?.trim();
      if (vParam != null && vParam.isNotEmpty) {
        return vParam;
      }
      if (uri.pathSegments.isNotEmpty) {
        final lastSeg = uri.pathSegments.last.trim();
        if (lastSeg.isNotEmpty) return lastSeg;
      }
    }
    return candidate.isEmpty ? null : candidate;
  }

  /// Extracts a strictly valid 11-character bare YouTube video ID from prefixed
  /// IDs (`yt:abc...`, `ytm:abc...`) or watch/short URLs.
  static String? extractBareVideoId(String? raw) {
    final cleaned = stripSourcePrefix(raw);
    if (cleaned == null) return null;
    return _bareVideoIdRegex.hasMatch(cleaned) ? cleaned : null;
  }

  /// Fetches unauthenticated YouTube Music Song / Album Radio tracks via
  /// `youtubei/v1/next` (`RDAMVM<videoId>` or continuation token).
  Future<({List<Track> tracks, String? continuationToken})> fetchRadioMix({
    required String videoId,
    String? playlistId,
    String? continuation,
    CancelToken? cancelToken,
  }) async {
    final cleanVideoId = stripSourcePrefix(videoId) ?? '';
    final cleanContinuation = continuation?.trim() ?? '';
    if (cleanVideoId.isEmpty && cleanContinuation.isEmpty) {
      return (tracks: const <Track>[], continuationToken: null);
    }

    var normalizedPlaylistId = playlistId?.trim() ?? '';
    if (normalizedPlaylistId.startsWith('RDAMVM')) {
      final plVideo = stripSourcePrefix(normalizedPlaylistId.substring(6));
      normalizedPlaylistId = plVideo != null ? 'RDAMVM$plVideo' : '';
    }
    if (normalizedPlaylistId.isEmpty && cleanVideoId.isNotEmpty) {
      normalizedPlaylistId = 'RDAMVM$cleanVideoId';
    }

    try {
      final body = <String, dynamic>{
        'context': {
          'client': {
            'clientName': 'WEB_REMIX',
            'clientVersion': '1.20250101.01.00',
            'hl': 'en',
            'gl': 'US',
          },
        },
        if (cleanContinuation.isNotEmpty)
          'continuation': cleanContinuation
        else ...{
          'videoId': cleanVideoId,
          'playlistId': normalizedPlaylistId,
          'isAudioOnly': true,
          'enablePersistentPlaylistPanel': true,
          'tunerSettingValue': 'AUTOMIX_SETTING_NORMAL',
        },
      };

      final response = await _dio.post<Map<String, dynamic>>(
        _nextUrl,
        cancelToken: cancelToken,
        options: Options(
          headers: const {
            'Content-Type': 'application/json',
            'Origin': 'https://music.youtube.com',
            'Referer': 'https://music.youtube.com/',
            'User-Agent':
                'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
            'X-YouTube-Client-Name': '67',
            'X-YouTube-Client-Version': '1.20250101.01.00',
          },
        ),
        data: body,
      );

      final root = response.data;
      if (root == null) {
        return (tracks: const <Track>[], continuationToken: null);
      }

      final tracks = <Track>[];
      final seenIds = <String>{};
      String? nextContinuation;

      void walkPanel(dynamic node) {
        if (node is List) {
          for (final item in node) {
            walkPanel(item);
          }
          return;
        }
        if (node is! Map<String, dynamic>) return;

        final panelVideo = node['playlistPanelVideoRenderer'];
        if (panelVideo is Map<String, dynamic>) {
          final parsed = _parsePlaylistPanelVideo(panelVideo);
          if (parsed != null && seenIds.add(parsed.id)) {
            tracks.add(parsed);
          }
        }

        final nextRadio = node['nextRadioContinuationData'];
        if (nextRadio is Map<String, dynamic>) {
          final tok = nextRadio['continuation'] as String?;
          if (tok != null && tok.isNotEmpty) nextContinuation ??= tok;
        }
        final nextCont = node['nextContinuationData'];
        if (nextCont is Map<String, dynamic>) {
          final tok = nextCont['continuation'] as String?;
          if (tok != null && tok.isNotEmpty) nextContinuation ??= tok;
        }
        final contCmd = node['continuationCommand'];
        if (contCmd is Map<String, dynamic>) {
          final tok = contCmd['token'] as String?;
          if (tok != null && tok.isNotEmpty) nextContinuation ??= tok;
        }

        for (final val in node.values) {
          if (val is Map<String, dynamic> || val is List) {
            walkPanel(val);
          }
        }
      }

      walkPanel(root);
      return (tracks: tracks, continuationToken: nextContinuation);
    } on DioException {
      return (tracks: const <Track>[], continuationToken: null);
    } catch (_) {
      return (tracks: const <Track>[], continuationToken: null);
    }
  }

  /// Tier 4 Lyrics Waterfall: queries YouTube Music `next` for an `MPLYt_...`
  /// lyrics browseId and then fetches `browse` for timed (`timedLyricsModel`)
  /// or plain (`musicDescriptionShelfRenderer`) lyrics.
  Future<({String? syncedLrc, String? plainLyrics, String? submitterName})?>
  fetchNativeLyrics(String videoId, {CancelToken? cancelToken}) async {
    final cleanVideoId = stripSourcePrefix(videoId);
    if (cleanVideoId == null || cleanVideoId.isEmpty) return null;

    const webRemixHeaders = <String, String>{
      'Content-Type': 'application/json',
      'Origin': 'https://music.youtube.com',
      'Referer': 'https://music.youtube.com/',
      'User-Agent':
          'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
      'X-YouTube-Client-Name': '67',
      'X-YouTube-Client-Version': '1.20250101.01.00',
    };
    const webRemixClient = <String, dynamic>{
      'clientName': 'WEB_REMIX',
      'clientVersion': '1.20250101.01.00',
      'hl': 'en',
      'gl': 'US',
    };

    try {
      final nextRes = await _dio
          .post<Map<String, dynamic>>(
            _nextUrl,
            cancelToken: cancelToken,
            options: Options(
              headers: webRemixHeaders,
              sendTimeout: const Duration(milliseconds: 4000),
              receiveTimeout: const Duration(milliseconds: 4000),
            ),
            data: <String, dynamic>{
              'context': {'client': webRemixClient},
              'videoId': cleanVideoId,
              'isAudioOnly': true,
            },
          )
          .timeout(const Duration(milliseconds: 4200));

      final nextRoot = nextRes.data;
      if (nextRoot == null) return null;

      String? browseId;
      void findLyricsBrowseId(dynamic node) {
        if (browseId != null) return;
        if (node is List) {
          for (final item in node) {
            findLyricsBrowseId(item);
            if (browseId != null) return;
          }
          return;
        }
        if (node is! Map<String, dynamic>) return;
        final rawId = node['browseId']?.toString();
        if (rawId != null && rawId.startsWith('MPLYt_')) {
          browseId = rawId;
          return;
        }
        for (final val in node.values) {
          if (val is Map<String, dynamic> || val is List) {
            findLyricsBrowseId(val);
            if (browseId != null) return;
          }
        }
      }

      findLyricsBrowseId(nextRoot);
      final targetBrowseId = browseId;
      if (targetBrowseId == null || targetBrowseId.isEmpty) return null;

      final browseRes = await _dio
          .post<Map<String, dynamic>>(
            _browseUrl,
            cancelToken: cancelToken,
            options: Options(
              headers: webRemixHeaders,
              sendTimeout: const Duration(milliseconds: 4000),
              receiveTimeout: const Duration(milliseconds: 4000),
            ),
            data: <String, dynamic>{
              'context': {'client': webRemixClient},
              'browseId': targetBrowseId,
            },
          )
          .timeout(const Duration(milliseconds: 4200));

      final browseRoot = browseRes.data;
      if (browseRoot == null) return null;

      final timedLrc = <String>[];
      String? plainDescription;
      String? footerSource;

      String formatLrcMs(int ms) {
        final safe = ms < 0 ? 0 : ms;
        final centis = (safe / 10).round();
        final mm = (centis ~/ 6000).toString().padLeft(2, '0');
        final ss = ((centis % 6000) ~/ 100).toString().padLeft(2, '0');
        final cc = (centis % 100).toString().padLeft(2, '0');
        return '[$mm:$ss.$cc]';
      }

      String runsText(dynamic obj) {
        if (obj is! Map<String, dynamic>) return '';
        final runs = obj['runs'];
        if (runs is! List) return '';
        return runs
            .whereType<Map<String, dynamic>>()
            .map((r) => r['text']?.toString() ?? '')
            .join()
            .trim();
      }

      void walkBrowse(dynamic node) {
        if (node is List) {
          for (final item in node) {
            walkBrowse(item);
          }
          return;
        }
        if (node is! Map<String, dynamic>) return;

        final timedData = node['timedLyricsData'];
        if (timedData is List && timedLrc.isEmpty) {
          for (final entry in timedData) {
            if (entry is! Map<String, dynamic>) continue;
            final line = (entry['lyricLine'] ?? '').toString().trim();
            final cue = entry['cueRange'] as Map<String, dynamic>?;
            final startMs =
                int.tryParse(cue?['startTimeMilliseconds']?.toString() ?? '');
            if (line.isNotEmpty && startMs != null && startMs >= 0) {
              timedLrc.add('${formatLrcMs(startMs)}$line');
            }
          }
        }

        final descShelf = node['musicDescriptionShelfRenderer'];
        if (descShelf is Map<String, dynamic>) {
          final text = runsText(descShelf['description']);
          if (text.isNotEmpty && (plainDescription == null || plainDescription!.isEmpty)) {
            plainDescription = text;
          }
          final footer = runsText(descShelf['footer']);
          if (footer.isNotEmpty && footer.toLowerCase().contains('source:')) {
            footerSource = footer.replaceFirst(RegExp(r'^Source:\s*', caseSensitive: false), '').trim();
          }
        }

        final sourceText = node['sourceMessage'] ?? node['footer'];
        if (sourceText is Map<String, dynamic> && footerSource == null) {
          final text = runsText(sourceText);
          if (text.isNotEmpty && text.toLowerCase().contains('source:')) {
            footerSource = text.replaceFirst(RegExp(r'^Source:\s*', caseSensitive: false), '').trim();
          }
        }

        for (final val in node.values) {
          if (val is Map<String, dynamic> || val is List) {
            walkBrowse(val);
          }
        }
      }

      walkBrowse(browseRoot);
      if (timedLrc.isNotEmpty) {
        final plainFromTimed = timedLrc
            .map((l) => l.replaceFirst(RegExp(r'^\[\d+:\d+\.\d+\]'), '').trim())
            .where((l) => l.isNotEmpty)
            .join('\n');
        return (
          syncedLrc: timedLrc.join('\n'),
          plainLyrics: plainDescription ?? (plainFromTimed.isEmpty ? null : plainFromTimed),
          submitterName: footerSource,
        );
      }
      if (plainDescription != null && plainDescription!.trim().isNotEmpty) {
        return (
          syncedLrc: null,
          plainLyrics: plainDescription!.trim(),
          submitterName: footerSource,
        );
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  Track? _parsePlaylistPanelVideo(Map<String, dynamic> renderer) {
    final videoId = renderer['videoId'] as String?;
    if (videoId == null || videoId.isEmpty) return null;

    final watchEndpoint =
        (renderer['navigationEndpoint'] as Map<String, dynamic>?)?[
                'watchEndpoint']
            as Map<String, dynamic>?;
    final musicVideoType =
        ((watchEndpoint?['watchEndpointMusicSupportedConfigs']
                    as Map<String, dynamic>?)?['watchEndpointMusicConfig']
                as Map<String, dynamic>?)?['musicVideoType']
            as String?;
    // Strictly reject UGC, OMV music videos, and privately owned uploads in Radio.
    if (musicVideoType != null && musicVideoType != 'MUSIC_VIDEO_TYPE_ATV') {
      return null;
    }

    String extractRunsText(dynamic obj) {
      if (obj is! Map<String, dynamic>) return '';
      final runs = obj['runs'];
      if (runs is! List) return '';
      return runs
          .whereType<Map<String, dynamic>>()
          .map((r) => r['text'] as String? ?? '')
          .join()
          .trim();
    }

    final title = extractRunsText(renderer['title']);
    if (title.isEmpty) return null;

    var artist = extractRunsText(renderer['longBylineText']);
    if (artist.isEmpty) {
      artist = extractRunsText(renderer['shortBylineText']);
    }
    if (artist.contains(' • ')) {
      artist = artist.split(' • ').first.trim();
    }
    if (artist.isEmpty) artist = 'Unknown Artist';

    final lengthStr = extractRunsText(renderer['lengthText']);
    final durationMs = _parseDurationTextMs(lengthStr) ?? 0;

    String? artworkUrl;
    var hasVideoFrameThumb = false;
    final thumbs =
        (renderer['thumbnail'] as Map<String, dynamic>?)?['thumbnails'];
    if (thumbs is List && thumbs.isNotEmpty) {
      final last = thumbs.last;
      if (last is Map<String, dynamic>) {
        final rawUrl = last['url'] as String?;
        if (rawUrl != null && rawUrl.isNotEmpty) {
          final lower = rawUrl.toLowerCase();
          if (lower.contains('ytimg.com') || lower.contains('img.youtube.com')) {
            hasVideoFrameThumb = true;
          } else {
            artworkUrl = _upgradeArtworkUrl(rawUrl);
          }
        }
      }
    }
    if (musicVideoType == null && hasVideoFrameThumb) {
      return null;
    }

    return Track(
      id: 'yt:$videoId',
      title: title,
      artist: artist,
      durationMs: durationMs,
      artworkUrl: artworkUrl,
      source: sourceKey,
      sourceId: videoId,
    );
  }

  static String _upgradeArtworkUrl(String url) {
    var normalized = url.trim();
    if (normalized.startsWith('//')) {
      normalized = 'https:$normalized';
    }
    if (normalized.contains('googleusercontent.com') ||
        normalized.contains('ggpht.com')) {
      normalized = normalized
          .replaceAll(RegExp(r'=w\d+-h\d+[^&\s]*'), '=w544-h544-l90-rj')
          .replaceAll(RegExp(r'=s\d+[^&\s]*'), '=s544-c');
    }
    return normalized;
  }
}

class _PlayerClientContext {
  const _PlayerClientContext({
    required this.clientId,
    required this.clientName,
    required this.clientVersion,
    required this.userAgent,
    required this.osName,
    required this.osVersion,
    this.androidSdkVersion,
    this.deviceMake,
    this.deviceModel,
    this.embedUrl,
  });

  final String clientId;
  final String clientName;
  final String clientVersion;
  final String userAgent;
  final String osName;
  final String osVersion;
  final int? androidSdkVersion;
  final String? deviceMake;
  final String? deviceModel;
  final String? embedUrl;
}

class _AdaptiveAudioFormat {
  const _AdaptiveAudioFormat({
    required this.itag,
    required this.url,
    required this.mimeType,
    required this.bitrate,
  });

  final int itag;
  final String url;
  final String mimeType;
  final int bitrate;
}

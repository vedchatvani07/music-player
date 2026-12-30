import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Result of one local WebView BotGuard/WebPO attestation.
class PoTokenResult {
  const PoTokenResult({
    required this.integrityToken,
    required this.gvsPoToken,
    required this.contentPoToken,
    required this.visitorData,
    required this.expiresAtMs,
  });

  final String integrityToken;
  final String gvsPoToken;
  final String contentPoToken;
  final String visitorData;
  final int expiresAtMs;

  bool get isValid =>
      gvsPoToken.trim().isNotEmpty &&
      expiresAtMs > DateTime.now().millisecondsSinceEpoch;

  factory PoTokenResult.fromMap(
    Map<dynamic, dynamic> raw, {
    required String fallbackVisitorData,
    required int nowMs,
    required Duration ttl,
  }) {
    final integrity = (raw['integrityToken'] ?? '').toString().trim();
    final gvs = (raw['gvsPoToken'] ?? '').toString().trim();
    final content = (raw['contentPoToken'] ?? '').toString().trim();
    final visitor = (raw['visitorData'] ?? '').toString().trim();
    final expires =
        (raw['expiresAtMs'] as num?)?.toInt() ??
        nowMs + ttl.inMilliseconds;
    return PoTokenResult(
      integrityToken: integrity,
      gvsPoToken: gvs,
      contentPoToken: content,
      visitorData: visitor.isEmpty ? fallbackVisitorData : visitor,
      expiresAtMs: expires > nowMs ? expires : nowMs + ttl.inMilliseconds,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'integrityToken': integrityToken,
    'gvsPoToken': gvsPoToken,
    'contentPoToken': contentPoToken,
    'visitorData': visitorData,
    'expiresAtMs': expiresAtMs,
  };

  factory PoTokenResult.fromJson(Map<String, dynamic> json) => PoTokenResult(
    integrityToken: json['integrityToken'] as String? ?? '',
    gvsPoToken: json['gvsPoToken'] as String? ?? '',
    contentPoToken: json['contentPoToken'] as String? ?? '',
    visitorData: json['visitorData'] as String? ?? '',
    expiresAtMs: (json['expiresAtMs'] as num?)?.toInt() ?? 0,
  );
}

typedef NativePoTokenInvoker =
    Future<Map<dynamic, dynamic>?> Function(
      String visitorData,
      String videoId,
      Duration timeout,
    );

/// In-memory + local storage PO token cache backed by a one-shot hidden
/// Android WebView. The WebView is created only on demand, destroyed right
/// after minting, and never keeps a background server alive.
class PoTokenService {
  PoTokenService({
    NativePoTokenInvoker? nativeInvoker,
    Future<SharedPreferences> Function()? sharedPreferencesFactory,
    DateTime Function()? clock,
    this.tokenTtl = const Duration(hours: 6),
    this.mintTimeout = const Duration(milliseconds: 1500),
    this.backgroundMintTimeout = const Duration(seconds: 8),
  }) : _nativeInvoker = nativeInvoker ?? _defaultNativeInvoker,
       _prefsFactory =
           sharedPreferencesFactory ?? SharedPreferences.getInstance,
       _clock = clock ?? DateTime.now;

  static const String channelName = 'com.melo/po_token';
  static const String prefsKey = 'melo_po_token_session_v1';
  static const MethodChannel _channel = MethodChannel(channelName);

  /// Performs one local attestation and returns the token map.
  /// Always resolves within [mintTimeout] and returns `null` on any failure.
  static Future<Map<dynamic, dynamic>?> _defaultNativeInvoker(
    String visitorData,
    String videoId,
    Duration timeout,
  ) async {
    try {
      final result = await _channel
          .invokeMethod<Map<dynamic, dynamic>>('mintToken', <String, dynamic>{
            'visitorData': visitorData,
            'videoId': videoId,
          })
          .timeout(timeout);
      if (result == null) return null;
      return Map<dynamic, dynamic>.from(result);
    } catch (_) {
      return null;
    }
  }

  final NativePoTokenInvoker _nativeInvoker;
  final Future<SharedPreferences> Function() _prefsFactory;
  final DateTime Function() _clock;
  final Duration tokenTtl;
  final Duration mintTimeout;
  final Duration backgroundMintTimeout;

  PoTokenResult? _memoryCache;

  /// Returns a valid cached token or null when absent/expired.
  Future<PoTokenResult?> getCachedToken() async {
    final now = _clock().millisecondsSinceEpoch;
    final mem = _memoryCache;
    if (mem != null && mem.gvsPoToken.isNotEmpty && mem.expiresAtMs > now) {
      return mem;
    }
    try {
      final prefs = await _prefsFactory();
      final raw = prefs.getString(prefsKey);
      if (raw == null || raw.isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      final parsed = PoTokenResult.fromJson(decoded.cast<String, dynamic>());
      if (parsed.gvsPoToken.isEmpty || parsed.expiresAtMs <= now) return null;
      _memoryCache = parsed;
      return parsed;
    } catch (_) {
      return null;
    }
  }

  /// Mints a fresh PO token for [videoId] and caches the session GVS token.
  Future<PoTokenResult?> mintToken({
    required String visitorData,
    required String videoId,
  }) async {
    try {
      final map = await _nativeInvoker(
        visitorData,
        videoId,
        backgroundMintTimeout,
      );
      if (map == null) return null;
      final now = _clock().millisecondsSinceEpoch;
      final result = PoTokenResult.fromMap(
        map,
        fallbackVisitorData: visitorData,
        nowMs: now,
        ttl: tokenTtl,
      );
      if (result.gvsPoToken.isEmpty) return null;
      await _store(result);
      return result;
    } catch (_) {
      return null;
    }
  }

  /// Gets a cached session token or mints one on demand. Never throws.
  Future<String?> getOrMintGvsToken({
    required String visitorData,
    required String videoId,
  }) async {
    final result = await getOrMintTokenResult(
      visitorData: visitorData,
      videoId: videoId,
    );
    return result?.gvsPoToken;
  }

  Future<PoTokenResult?>? _inFlightMint;
  /// Gets cached or freshly minted full [PoTokenResult] (including both
  /// session `gvsPoToken` and per-video `contentPoToken`). On a cold miss,
  /// warms in the background after `mintTimeout` so fast non-PO clients are
  /// never blocked. Never throws.
  Future<PoTokenResult?> getOrMintTokenResult({
    required String visitorData,
    required String videoId,
  }) async {
    final cached = await getCachedToken();
    if (cached != null) return cached;
    final mintFuture = _inFlightMint ??= mintToken(
      visitorData: visitorData,
      videoId: videoId,
    ).whenComplete(() {
      _inFlightMint = null;
    });
    try {
      return await mintFuture.timeout(mintTimeout);
    } catch (_) {
      unawaited(mintFuture.catchError((_) => null));
      return null;
    }
  }

  Future<void> _store(PoTokenResult result) async {
    _memoryCache = result;
    try {
      final prefs = await _prefsFactory();
      await prefs.setString(prefsKey, jsonEncode(result.toJson()));
    } catch (_) {}
  }

  Future<void> clearCache() async {
    _memoryCache = null;
    try {
      final prefs = await _prefsFactory();
      await prefs.remove(prefsKey);
    } catch (_) {}
  }
}

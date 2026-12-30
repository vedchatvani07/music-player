import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Persisted per-network IPv4 fallback memory (clean-room Dart equivalent of
/// network-scoped IPv6-refusal recovery).
///
/// Tracks up to [maxNetworks] (`16`) recent network signatures that returned
/// HTTP `403`/`404`/`410` on dual-stack/IPv6 connections, remembers IPv4-only
/// affinity locally in `SharedPreferences` (zero cloud writes), and retries
/// dual-stack every [trialCooldown] (`30 min`).
class Ipv4NetworkMemory {
  Ipv4NetworkMemory({
    Future<String?> Function()? networkSignatureResolver,
    Future<SharedPreferences> Function()? prefsFactory,
    DateTime Function()? clock,
    this.maxNetworks = 16,
    this.trialCooldown = const Duration(minutes: 30),
  }) : _signatureResolver =
           networkSignatureResolver ?? _defaultNetworkSignatureResolver,
       _prefsFactory = prefsFactory ?? SharedPreferences.getInstance,
       _clock = clock ?? DateTime.now;

  static const MethodChannel _systemChannel = MethodChannel(
    'com.melo.mobile/system',
  );
  static const String prefsKey = 'melo_yt_ipv4_networks_v1';

  final Future<String?> Function() _signatureResolver;
  final Future<SharedPreferences> Function() _prefsFactory;
  final DateTime Function() _clock;
  final int maxNetworks;
  final Duration trialCooldown;

  bool _loaded = false;
  final Map<String, int> _ipv4Networks = <String, int>{};

  static Future<String?> _defaultNetworkSignatureResolver() async {
    if (!Platform.isAndroid) return null;
    try {
      final sig = await _systemChannel
          .invokeMethod<String>('getNetworkSignature')
          .timeout(const Duration(milliseconds: 800));
      final clean = sig?.trim();
      return (clean == null || clean.isEmpty) ? null : clean;
    } catch (_) {
      return null;
    }
  }

  Future<void> _ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final prefs = await _prefsFactory();
      final raw = prefs.getString(prefsKey);
      if (raw == null || raw.trim().isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        for (final entry in decoded.entries) {
          final key = entry.key.toString().trim();
          final ts = (entry.value as num?)?.toInt();
          if (key.isNotEmpty && ts != null) {
            _ipv4Networks[key] = ts;
          }
        }
      }
    } catch (_) {}
  }

  Future<void> _persist() async {
    try {
      final prefs = await _prefsFactory();
      await prefs.setString(prefsKey, jsonEncode(_ipv4Networks));
    } catch (_) {}
  }

  Future<String?> currentSignature() async {
    try {
      return await _signatureResolver();
    } catch (_) {
      return null;
    }
  }

  /// Returns true when the current network should prefer IPv4 immediately.
  Future<bool> shouldPreferIpv4() async {
    await _ensureLoaded();
    final sig = await currentSignature();
    if (sig == null) return false;
    final recordedMs = _ipv4Networks[sig];
    if (recordedMs == null) return false;
    final nowMs = _clock().millisecondsSinceEpoch;
    if (nowMs - recordedMs >= trialCooldown.inMilliseconds) {
      // Trial cooldown elapsed: allow one dual-stack attempt again.
      _ipv4Networks.remove(sig);
      unawaited(_persist());
      return false;
    }
    return true;
  }

  /// Records that YouTube streams/requests on the current network were refused
  /// (`403`/`404`/`410`) and IPv4 fallback should be used for [trialCooldown].
  Future<void> markCurrentNetworkIpv4() async {
    await _ensureLoaded();
    final sig = await currentSignature();
    if (sig == null) return;
    final nowMs = _clock().millisecondsSinceEpoch;
    _ipv4Networks.remove(sig);
    _ipv4Networks[sig] = nowMs;
    while (_ipv4Networks.length > maxNetworks) {
      _ipv4Networks.remove(_ipv4Networks.keys.first);
    }
    await _persist();
  }

  /// Builds an isolated [Dio] instance that connects to resolved IPv4
  /// (`InternetAddressType.IPv4`) addresses while keeping original TLS SNI &
  /// `Host` semantics clean via `Socket` override inside `HttpClient`.
  static Dio createForcedIpv4Dio({
    Duration connectTimeout = const Duration(seconds: 8),
    Duration receiveTimeout = const Duration(seconds: 8),
  }) {
    final dio = Dio(
      BaseOptions(
        connectTimeout: connectTimeout,
        receiveTimeout: receiveTimeout,
      ),
    );
    dio.httpClientAdapter = IOHttpClientAdapter(
      createHttpClient: () {
        final client = HttpClient();
        client.connectionFactory = (Uri uri, String? proxyHost, int? proxyPort) async {
          final targetHost = proxyHost ?? uri.host;
          final targetPort =
              proxyPort ??
              (uri.hasPort ? uri.port : (uri.scheme == 'https' ? 443 : 80));
          final ipv4Addrs = await InternetAddress.lookup(
            targetHost,
            type: InternetAddressType.IPv4,
          );
          if (ipv4Addrs.isEmpty) {
            return Socket.startConnect(targetHost, targetPort);
          }
          final chosen = ipv4Addrs.first;
          return Socket.startConnect(chosen, targetPort);
        };
        return client;
      },
    );
    return dio;
  }
}

import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

import 'melo_vault_crypto.dart';

typedef VaultFileResolver = Future<File?> Function(String trackId);

/// Ephemeral `127.0.0.1` loopback HTTP server streaming AES-256-CTR encrypted
/// `.melo` vault files to `ExoPlayer` with full `HTTP 206 Partial Content`
/// byte-range support and per-session random bearer token validation.
class MeloVaultServer {
  MeloVaultServer({
    required this._crypto,
    required this._resolveVaultFile,
  });

  final MeloVaultCrypto _crypto;
  final VaultFileResolver _resolveVaultFile;

  HttpServer? _server;
  String? _sessionToken;
  Future<void>? _startFuture;

  bool get isRunning => _server != null;
  int? get port => _server?.port;
  String? get sessionToken => _sessionToken;

  Future<void> start() {
    if (_server != null) return Future.value();
    return _startFuture ??= _doStart();
  }

  Future<void> _doStart() async {
    try {
      _sessionToken ??= _generateSessionToken();
      _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      _server!.listen(_handleRequest, onError: (_) {});
      if (kDebugMode) {
        debugPrint(
          '[MeloVaultServer] Listening on 127.0.0.1:${_server!.port}',
        );
      }
    } finally {
      _startFuture = null;
    }
  }

  Future<void> stop() async {
    final srv = _server;
    _server = null;
    if (srv != null) {
      await srv.close(force: true);
    }
  }

  /// Ensures the server is running and builds the authenticated loopback URI
  /// for [trackId].
  Future<Uri> ensureTrackStreamUri(String trackId) async {
    await start();
    return buildStreamUri(trackId);
  }

  Uri buildStreamUri(String trackId) {
    final srv = _server;
    final tok = _sessionToken;
    if (srv == null || tok == null) {
      throw StateError('MeloVaultServer must be started before building URIs');
    }
    return Uri(
      scheme: 'http',
      host: '127.0.0.1',
      port: srv.port,
      pathSegments: ['vault', trackId],
      queryParameters: {'token': tok},
    );
  }

  static String mimeTypeForFormat(String format) {
    return switch (format.trim().toLowerCase()) {
      'opus' || 'ogg' => 'audio/ogg',
      'm4a' || 'aac' || 'mp4' => 'audio/mp4',
      'mp3' => 'audio/mpeg',
      'flac' => 'audio/flac',
      'wav' => 'audio/wav',
      _ => 'application/octet-stream',
    };
  }

  Future<void> _handleRequest(HttpRequest request) async {
    final response = request.response;
    try {
      if (request.method != 'GET' && request.method != 'HEAD') {
        response.statusCode = HttpStatus.methodNotAllowed;
        await response.close();
        return;
      }

      final token = request.uri.queryParameters['token'];
      if (token == null || token.isEmpty || token != _sessionToken) {
        response.statusCode = HttpStatus.forbidden;
        await response.close();
        return;
      }

      final segments = request.uri.pathSegments;
      if (segments.length != 2 || segments.first != 'vault') {
        response.statusCode = HttpStatus.notFound;
        await response.close();
        return;
      }

      final trackId = Uri.decodeComponent(segments[1]);
      final file = await _resolveVaultFile(trackId);
      if (file == null || !await file.exists()) {
        response.statusCode = HttpStatus.notFound;
        await response.close();
        return;
      }

      final header = await MeloVaultCrypto.readHeader(file);
      if (header == null) {
        response.statusCode = HttpStatus.notFound;
        await response.close();
        return;
      }

      final total = header.payloadLength;
      response.headers.set('Accept-Ranges', 'bytes');
      response.headers.set('Cache-Control', 'no-store');
      response.headers.set(
        HttpHeaders.contentTypeHeader,
        mimeTypeForFormat(header.format),
      );

      final rangeHeader = request.headers.value(HttpHeaders.rangeHeader);
      if (rangeHeader != null && rangeHeader.trim().isNotEmpty) {
        final parsed = _parseByteRange(rangeHeader, total);
        if (parsed == null) {
          response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
          response.headers.set('Content-Range', 'bytes */$total');
          await response.close();
          return;
        }

        final (start, end) = parsed;
        final length = end - start + 1;
        response.statusCode = HttpStatus.partialContent;
        response.headers.set('Content-Range', 'bytes $start-$end/$total');
        response.headers.contentLength = length;

        if (request.method == 'HEAD') {
          await response.close();
          return;
        }

        await for (final chunk in _crypto.decryptRangeStream(
          file,
          header,
          start,
          end,
        )) {
          response.add(chunk);
        }
        await response.flush();
        await response.close();
        return;
      }

      response.statusCode = HttpStatus.ok;
      response.headers.contentLength = total;

      if (request.method == 'HEAD' || total == 0) {
        await response.close();
        return;
      }

      await for (final chunk in _crypto.decryptRangeStream(
        file,
        header,
        0,
        total - 1,
      )) {
        response.add(chunk);
      }
      await response.flush();
      await response.close();
    } catch (_) {
      try {
        response.statusCode = HttpStatus.internalServerError;
        await response.close();
      } catch (_) {}
    }
  }

  static (int, int)? _parseByteRange(String rawHeader, int totalLength) {
    if (totalLength <= 0) return null;
    final trimmed = rawHeader.trim().toLowerCase();
    if (!trimmed.startsWith('bytes=')) return null;
    final spec = trimmed.substring(6).split(',').first.trim();
    final dashIdx = spec.indexOf('-');
    if (dashIdx == -1) return null;

    final left = spec.substring(0, dashIdx).trim();
    final right = spec.substring(dashIdx + 1).trim();

    if (left.isEmpty) {
      final suffix = int.tryParse(right);
      if (suffix == null || suffix <= 0) return null;
      final start = (totalLength - suffix).clamp(0, totalLength - 1);
      return (start, totalLength - 1);
    }

    final start = int.tryParse(left);
    if (start == null || start < 0 || start >= totalLength) return null;

    final end = right.isEmpty
        ? totalLength - 1
        : min(int.tryParse(right) ?? (totalLength - 1), totalLength - 1);
    if (end < start) return null;
    return (start, end);
  }

  static String _generateSessionToken() {
    final rng = Random.secure();
    final bytes = List<int>.generate(24, (_) => rng.nextInt(256));
    return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }
}

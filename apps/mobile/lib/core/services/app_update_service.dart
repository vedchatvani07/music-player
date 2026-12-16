import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../theme/oled_tokens.dart';
import '../../theme/oled_theme.dart';

class AppUpdateRelease {
  const AppUpdateRelease({
    required this.version,
    required this.tagName,
    required this.apkUrl,
    this.releaseNotes = '',
    this.assetSizeBytes,
  });

  final String version;
  final String tagName;
  final String apkUrl;
  final String releaseNotes;
  final int? assetSizeBytes;
}

class AppUpdateService {
  AppUpdateService({Dio? dio})
    : _dio =
          dio ??
          Dio(
            BaseOptions(
              connectTimeout: const Duration(seconds: 15),
              receiveTimeout: const Duration(seconds: 15),
            ),
          );

  static const String currentVersion = '1.0.0';
  static const String githubLatestReleaseUrl =
      'https://api.github.com/repos/vedchatvani07/music-player/releases/latest';
  static const String _lastCheckPrefKey = 'melo_last_update_check_ms';
  static const Duration _backgroundThrottle = Duration(hours: 24);
  static const MethodChannel _updaterChannel = MethodChannel(
    'com.melo.mobile/updater',
  );

  final Dio _dio;

  static int compareVersions(String a, String b) {
    List<int> parse(String v) => v
        .trim()
        .replaceFirst(RegExp(r'^v', caseSensitive: false), '')
        .split('+')
        .first
        .split('-')
        .first
        .split('.')
        .map((part) => int.tryParse(part.trim()) ?? 0)
        .toList(growable: false);
    final pa = parse(a);
    final pb = parse(b);
    final maxLen = pa.length > pb.length ? pa.length : pb.length;
    for (var i = 0; i < maxLen; i++) {
      final va = i < pa.length ? pa[i] : 0;
      final vb = i < pb.length ? pb[i] : 0;
      if (va != vb) return va.compareTo(vb);
    }
    return 0;
  }

  Future<AppUpdateRelease?> checkForUpdate({bool manual = false}) async {
    final prefs = await SharedPreferences.getInstance();
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    if (!manual) {
      final lastCheck = prefs.getInt(_lastCheckPrefKey) ?? 0;
      if (lastCheck > 0 &&
          nowMs - lastCheck < _backgroundThrottle.inMilliseconds) {
        return null;
      }
    }
    await prefs.setInt(_lastCheckPrefKey, nowMs);

    final res = await _dio.get<Map<String, dynamic>>(
      githubLatestReleaseUrl,
      options: Options(
        headers: const {'Accept': 'application/vnd.github+json'},
        validateStatus: (s) => s != null && s < 500,
      ),
    );
    if (res.statusCode != 200 || res.data == null) return null;

    final data = res.data!;
    final tagName = (data['tag_name'] ?? '').toString().trim();
    if (tagName.isEmpty) return null;
    final cleanRemote = tagName.replaceFirst(
      RegExp(r'^v', caseSensitive: false),
      '',
    );
    if (compareVersions(cleanRemote, currentVersion) <= 0) {
      return null;
    }

    final assets = data['assets'] as List<dynamic>? ?? const [];
    Map<String, dynamic>? apkAsset;
    for (final raw in assets) {
      if (raw is! Map) continue;
      final a = raw.cast<String, dynamic>();
      final name = (a['name'] ?? '').toString().toLowerCase();
      if (name == 'app-release.apk' || name.endsWith('.apk')) {
        apkAsset = a;
        if (name == 'app-release.apk') break;
      }
    }
    final apkUrl = (apkAsset?['browser_download_url'] ?? '').toString().trim();
    if (apkUrl.isEmpty) return null;

    return AppUpdateRelease(
      version: cleanRemote,
      tagName: tagName,
      apkUrl: apkUrl,
      releaseNotes: (data['body'] ?? '').toString().trim(),
      assetSizeBytes: (apkAsset?['size'] as num?)?.toInt(),
    );
  }

  Future<bool> canRequestPackageInstalls() async {
    if (!Platform.isAndroid) return true;
    try {
      return await _updaterChannel.invokeMethod<bool>(
            'canRequestPackageInstalls',
          ) ??
          true;
    } catch (_) {
      return true;
    }
  }

  Future<void> openInstallPermissionSettings() async {
    if (!Platform.isAndroid) return;
    try {
      await _updaterChannel.invokeMethod<bool>('openInstallPermissionSettings');
    } catch (_) {}
  }

  Future<String> downloadAndInstallApk(
    AppUpdateRelease release, {
    required void Function(double? progress) onProgress,
    CancelToken? cancelToken,
  }) async {
    final cacheDir = await getTemporaryDirectory();
    final updatesDir = Directory(p.join(cacheDir.path, 'updates'));
    if (!await updatesDir.exists()) {
      await updatesDir.create(recursive: true);
    }
    final targetPath = p.join(updatesDir.path, 'melo-${release.version}.apk');
    final targetFile = File(targetPath);
    if (await targetFile.exists()) {
      await targetFile.delete();
    }

    await _dio.download(
      release.apkUrl,
      targetPath,
      cancelToken: cancelToken,
      onReceiveProgress: (received, total) {
        final denom = total > 0 ? total : (release.assetSizeBytes ?? 0);
        if (denom > 0) {
          onProgress((received / denom).clamp(0.0, 1.0));
        } else {
          onProgress(null);
        }
      },
    );

    if (Platform.isAndroid) {
      await _updaterChannel.invokeMethod<bool>('installApk', <String, dynamic>{
        'path': targetPath,
      });
    }
    return targetPath;
  }
}

Future<void> showMobileUpdateSheet(
  BuildContext context,
  AppUpdateService service,
  AppUpdateRelease release,
) {
  return showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (ctx) => _MobileUpdateSheet(service: service, release: release),
  );
}

class _MobileUpdateSheet extends StatefulWidget {
  const _MobileUpdateSheet({required this.service, required this.release});

  final AppUpdateService service;
  final AppUpdateRelease release;

  @override
  State<_MobileUpdateSheet> createState() => _MobileUpdateSheetState();
}

class _MobileUpdateSheetState extends State<_MobileUpdateSheet> {
  bool _downloading = false;
  bool _needsPermission = false;
  double? _progress;
  String? _error;
  CancelToken? _cancelToken;

  @override
  void dispose() {
    _cancelToken?.cancel();
    super.dispose();
  }

  Future<void> _startDownloadAndInstall() async {
    if (_downloading) return;
    setState(() {
      _error = null;
      _needsPermission = false;
    });

    final allowed = await widget.service.canRequestPackageInstalls();
    if (!allowed) {
      if (!mounted) return;
      setState(() {
        _needsPermission = true;
        _error =
            'Allow MELØ to install app updates in Android Settings, then tap Update Now again.';
      });
      return;
    }

    final token = CancelToken();
    _cancelToken = token;
    setState(() {
      _downloading = true;
      _progress = 0.0;
    });

    try {
      await widget.service.downloadAndInstallApk(
        widget.release,
        cancelToken: token,
        onProgress: (p) {
          if (!mounted) return;
          setState(() => _progress = p);
        },
      );
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _downloading = false;
        _error = 'Could not download update. Please check your connection and try again.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final pct = _progress != null ? '${(_progress! * 100).round()}%' : null;
    return Container(
      decoration: BoxDecoration(
        color: OledTokens.obsidianSurface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        border: Border(top: BorderSide(color: OledTheme.hairlineColor)),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
          child: Material(
            type: MaterialType.transparency,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'MELØ v${widget.release.version} Available',
                  style: OledTokens.sectionHeader.copyWith(fontSize: 19),
                ),
                const SizedBox(height: 6),
                Text(
                  widget.release.releaseNotes.isNotEmpty
                      ? widget.release.releaseNotes
                      : 'A newer version of MELØ is ready to download and install.',
                  maxLines: 6,
                  overflow: TextOverflow.ellipsis,
                  style: OledTokens.trackSubtitle,
                ),
                if (_downloading) ...[
                  const SizedBox(height: 16),
                  LinearProgressIndicator(
                    value: _progress,
                    backgroundColor: Colors.white.withValues(alpha: 0.10),
                    valueColor: const AlwaysStoppedAnimation<Color>(Colors.white),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    pct != null ? 'Downloading update... $pct' : 'Downloading update...',
                    style: OledTokens.microLabel,
                  ),
                ],
                if (_error != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    _error!,
                    style: OledTokens.microLabel.copyWith(
                      color: OledTokens.spiderManRed,
                    ),
                  ),
                ],
                const SizedBox(height: 18),
                if (_needsPermission)
                  OutlinedButton(
                    onPressed: () {
                      unawaited(widget.service.openInstallPermissionSettings());
                    },
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.white,
                      side: BorderSide(color: OledTheme.hairlineColor),
                      padding: const EdgeInsets.symmetric(vertical: 13),
                    ),
                    child: const Text('Open Install Permission Settings'),
                  ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: _downloading
                            ? () {
                                _cancelToken?.cancel();
                                Navigator.of(context).pop();
                              }
                            : () => Navigator.of(context).pop(),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: OledTokens.textSecondary,
                          side: BorderSide(color: OledTheme.hairlineColor),
                          padding: const EdgeInsets.symmetric(vertical: 13),
                        ),
                        child: const Text('Later'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: FilledButton(
                        onPressed: _downloading ? null : _startDownloadAndInstall,
                        style: FilledButton.styleFrom(
                          backgroundColor: Colors.white,
                          foregroundColor: OledTokens.oledBlack,
                          padding: const EdgeInsets.symmetric(vertical: 13),
                        ),
                        child: Text(_downloading ? 'Downloading...' : 'Update Now'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

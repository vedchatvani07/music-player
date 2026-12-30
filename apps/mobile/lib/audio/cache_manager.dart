import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../core/audio/audio_source_preference.dart';
import '../core/constants/app_constants.dart';
import '../core/system/offline_mode_controller.dart';
import '../core/utils/formatters.dart';
import '../data/db/daos/downloads_dao.dart';
import '../data/db/daos/settings_dao.dart';
import '../data/db/daos/tracks_dao.dart';
import '../data/lyrics/lrclib_service.dart';
import '../data/models/download_item.dart';
import '../data/models/track.dart';
import '../data/providers/audio_provider.dart';
import '../data/providers/ipv4_network_memory.dart';
import '../data/vault/melo_vault_crypto.dart';
import '../widgets/track_artwork.dart';

typedef DownloadStreamResolver = Future<ResolvedStream?> Function(
  Track track, {
  AudioQualityPreset? qualityOverride,
  bool forceRefresh,
  Set<String> excludedSources,
  CancelToken? cancelToken,
});

typedef DownloadStreamResolverWithSource = Future<ResolvedStream?> Function(
  Track track, {
  AudioQualityPreset? qualityOverride,
  AudioSourcePreference? sourceOverride,
  bool forceRefresh,
  Set<String> excludedSources,
  CancelToken? cancelToken,
});

/// Single reconciled snapshot of permanent downloads in `downloads_vault` /
/// `downloads/` + `covers/` shared across Settings & Library so counts and byte
/// totals are always 100% identical everywhere.
@immutable
class DownloadsStorageSummary {
  const DownloadsStorageSummary({
    this.count = 0,
    this.totalBytes = 0,
    this.downloadedTrackIds = const <String>{},
    this.localAudioPaths = const <String, String>{},
    this.localCoverPaths = const <String, String>{},
  });

  final int count;
  final int totalBytes;
  final Set<String> downloadedTrackIds;
  final Map<String, String> localAudioPaths;
  final Map<String, String> localCoverPaths;
}

typedef DirectoryProvider = Future<Directory> Function();
typedef FreeSpaceBytesProvider = Future<int?> Function();

class DownloadEnqueueResult {
  const DownloadEnqueueResult({
    required this.accepted,
    this.alreadyCompleted = false,
    this.movedFromCache = false,
    this.notice,
  });

  final bool accepted;
  final bool alreadyCompleted;
  final bool movedFromCache;
  final String? notice;
}

@immutable
class SolsticeFetchTelemetry {
  const SolsticeFetchTelemetry({
    required this.origin,
    required this.hostTag,
    this.chunks = 0,
    this.bytes = 0,
    this.downloadMs = 0,
    this.httpStatus,
    this.failureReason,
    this.inFlight = false,
  });

  /// `'offline'` | `'cache'` | `'online'`
  final String origin;
  final String hostTag;
  final int chunks;
  final int bytes;
  final int downloadMs;
  final int? httpStatus;
  final String? failureReason;
  final bool inFlight;

  String formatCompact() {
    final parts = <String>[hostTag];
    if (inFlight) parts.add('in_flight');
    if (chunks > 0) parts.add('chunks=$chunks');
    if (bytes > 0) {
      final mb = (bytes / (1024 * 1024)).toStringAsFixed(1);
      parts.add('${mb}MB');
    }
    if (httpStatus != null) parts.add('http=$httpStatus');
    if (failureReason != null && failureReason!.isNotEmpty) {
      parts.add(failureReason!);
    }
    if (downloadMs > 0 || origin == 'online') parts.add('${downloadMs}ms');
    return '$origin(${parts.join(',')})';
  }
}

class SolsticeResolvedAudio {
  const SolsticeResolvedAudio({
    required this.filePath,
    this.deleteAfterDecode = false,
    this.isHeadOnly = false,
    this.telemetry,
  });

  final String filePath;
  final bool deleteAfterDecode;
  final bool isHeadOnly;
  final SolsticeFetchTelemetry? telemetry;
}

class _QueuedDownloadJob {
  _QueuedDownloadJob({
    required this.track,
    this.quality,
    this.preferredSource,
    this.preferredStream,
  });

  final Track track;
  final AudioQualityPreset? quality;
  final AudioSourcePreference? preferredSource;
  final ResolvedStream? preferredStream;
}

/// Custom Two-Tier Offline Storage Manager backed by `dio` + Drift SQLite:
/// - **Tier 1 (`stream_cache/`):** Automatic LRU cache with active/next track protection
/// - **Tier 2 (`downloads/`):** Permanent offline vault with cache-to-download zero-redownload move,
///   max 2 concurrent workers, HTTP Range resume, artwork & lyrics bundling, and 200 MB storage guard.
class CacheManager implements StreamCacheLookup {
  CacheManager({
    required this._dio,
    required this._downloadsDao,
    required this._tracksDao,
    required this._settingsDao,
    required this._lrclibService,
    required this._resolveForDownload,
    this._resolveForDownloadWithSource,
    this._onAddonUnavailable,
    DirectoryProvider? tempDirProvider,
    DirectoryProvider? docsDirProvider,
    DirectoryProvider? legacyTempDirProvider,
    this._freeSpaceBytesProvider,
    this._vaultCrypto,
    Ipv4NetworkMemory? ipv4Memory,
    Duration solsticeIdleStallTimeout = const Duration(seconds: 8),
    bool Function()? isOfflineMode,
  }) : _customCacheRootProvider = tempDirProvider,
       _legacyTempDirProvider = legacyTempDirProvider ?? getTemporaryDirectory,
       _docsDirProvider = docsDirProvider ?? getApplicationDocumentsDirectory,
       _ipv4Memory = ipv4Memory ?? Ipv4NetworkMemory(),
       // ignore: prefer_initializing_formals
       _solsticeIdleStallTimeout = solsticeIdleStallTimeout,
       _isOfflineMode = isOfflineMode ?? (() => OfflineGuard.isActive);

  static const MethodChannel _systemChannel = MethodChannel(
    'com.melo.mobile/system',
  );
  static const String solsticeScratchDirName = 'solstice_scratch';
  static const int solsticeMaxScratchBytes = 18 * 1024 * 1024;
  static const int _solsticeYoutubeChunkBytes = 1572864; // 1.5 MiB
  static const int _solsticeMaxScratchFiles = 2;
  static const int _headSpanProtectionBytes = 4 * 1024 * 1024;
  static const int _headBudgetBytes = 48 * 1024 * 1024;
  int _solsticeTempSeq = 0;

  final Dio _dio;
  final Ipv4NetworkMemory _ipv4Memory;
  final Duration _solsticeIdleStallTimeout;
  final bool Function() _isOfflineMode;
  Dio? _forcedIpv4Dio;
  final DownloadsDao _downloadsDao;
  final TracksDao _tracksDao;
  final SettingsDao _settingsDao;
  final LrclibService _lrclibService;
  final DownloadStreamResolver _resolveForDownload;
  final DownloadStreamResolverWithSource? _resolveForDownloadWithSource;
  final VoidCallback? _onAddonUnavailable;
  final DirectoryProvider? _customCacheRootProvider;
  final DirectoryProvider _legacyTempDirProvider;
  final DirectoryProvider _docsDirProvider;
  final FreeSpaceBytesProvider? _freeSpaceBytesProvider;
  final MeloVaultCrypto? _vaultCrypto;
  bool _migratedLegacyCacheDir = false;

  String? _activeTrackId;
  String? _nextTrackId;

  // Logical LRU timestamps so eviction ordering is exact even when OS filesystem
  // timestamp granularity is coarse (or on read-heavy workloads).
  final Map<String, DateTime> _lruAccessTimes = {};

  final Map<String, CancelToken> _activeCacheTokens = {};
  final Set<String> _activePrefetches = {};
  final StreamController<String> _noticeController =
      StreamController<String>.broadcast();

  Stream<String> get noticeStream => _noticeController.stream;

  Future<void> dispose() async {
    _forcedIpv4Dio?.close(force: true);
    _forcedIpv4Dio = null;
    for (final n in _trackProgressNotifiers.values) {
      n.dispose();
    }
    _trackProgressNotifiers.clear();
    await _noticeController.close();
  }

  final Queue<_QueuedDownloadJob> _downloadQueue = Queue<_QueuedDownloadJob>();
  final Map<String, _QueuedDownloadJob> _pausedOrQueuedJobs = {};
  final Map<String, CancelToken> _activeDownloadTokens = {};
  final Set<String> _activeDownloadIds = {};
  final Set<String> _pausedDownloadIds = {};
  final List<Completer<void>> _idleWaiters = [];
  final Map<String, ValueNotifier<DownloadItem?>> _trackProgressNotifiers = {};
  final Map<String, String> _localCoverPathIndex = {};
  bool _backfillRanThisSession = false;

  /// Granular per-track download progress notifier so downloading Track #1 of
  /// a 120-song playlist rebuilds ONLY Track #1's trailing status widget.
  ValueNotifier<DownloadItem?> progressNotifierFor(String trackId) {
    return _trackProgressNotifiers.putIfAbsent(
      trackId,
      () => ValueNotifier<DownloadItem?>(null),
    );
  }

  void _emitTrackDownloadState(DownloadItem? item, String trackId) {
    final notifier = _trackProgressNotifiers[trackId];
    if (notifier != null) {
      notifier.value = item;
    }
  }

  /// Synchronous zero-I/O lookup for offline cover art paths.
  String? lookupLocalCoverPath(String? trackId) {
    if (trackId == null || trackId.isEmpty) return null;
    return _localCoverPathIndex[trackId] ?? LocalArtworkIndex.lookup(trackId);
  }

  static const Set<String> _audioExts = {
    'm4a',
    'opus',
    'mp3',
    'flac',
    'ogg',
    'wav',
    'webm',
    'aac',
  };

  // ── Directory Helpers ──────────────────────────────────────────────────────

  Future<Directory> _resolveStreamCacheRoot() async {
    if (_customCacheRootProvider != null) {
      return _customCacheRootProvider();
    }
    if (!kIsWeb && Platform.isAndroid) {
      try {
        final rawPath = await _systemChannel
            .invokeMethod<String>('getNoBackupFilesDir')
            .timeout(const Duration(milliseconds: 800));
        final clean = rawPath?.trim();
        if (clean != null && clean.isNotEmpty) {
          return Directory(clean);
        }
      } catch (_) {}
    }
    try {
      return await getApplicationSupportDirectory();
    } catch (_) {
      return _legacyTempDirProvider();
    }
  }

  Future<void> _migrateLegacyTempCacheIfNeeded(Directory targetDir) async {
    if (_migratedLegacyCacheDir || _customCacheRootProvider != null) {
      return;
    }
    _migratedLegacyCacheDir = true;
    try {
      final legacyRoot = await _legacyTempDirProvider();
      final legacyDir = Directory(
        p.join(legacyRoot.path, AppConstants.streamCacheDirName),
      );
      if (p.equals(legacyDir.path, targetDir.path) ||
          !await legacyDir.exists()) {
        return;
      }
      await for (final entity in legacyDir.list(followLinks: false)) {
        final base = p.basename(entity.path);
        if (entity is File && !base.endsWith('.part')) {
          final dest = File(p.join(targetDir.path, base));
          if (!await dest.exists()) {
            try {
              await entity.rename(dest.path);
            } catch (_) {
              await entity.copy(dest.path);
              await _safeDelete(entity);
            }
          }
        } else if (entity is Directory && base == 'artwork') {
          final destArtDir = Directory(p.join(targetDir.path, 'artwork'));
          if (!await destArtDir.exists()) {
            await destArtDir.create(recursive: true);
          }
          await for (final art in entity.list(followLinks: false)) {
            if (art is File) {
              final artDest = File(
                p.join(destArtDir.path, p.basename(art.path)),
              );
              if (!await artDest.exists()) {
                try {
                  await art.rename(artDest.path);
                } catch (_) {
                  await art.copy(artDest.path);
                  await _safeDelete(art);
                }
              }
            }
          }
        }
      }
    } catch (_) {}
  }

  Future<Directory> getStreamCacheDir() async {
    final root = await _resolveStreamCacheRoot();
    final dir = Directory(p.join(root.path, AppConstants.streamCacheDirName));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    await _migrateLegacyTempCacheIfNeeded(dir);
    return dir;
  }

  Future<Directory> getStreamCacheArtworkDir() async {
    final cacheDir = await getStreamCacheDir();
    final dir = Directory(p.join(cacheDir.path, 'artwork'));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  Future<Directory> getDownloadsAudioDir() async {
    final docs = await _docsDirProvider();
    final dir = Directory(
      p.join(
        docs.path,
        AppConstants.downloadsDirName,
        AppConstants.downloadsAudioSubdir,
      ),
    );
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  Future<Directory> getDownloadsArtworkDir() async {
    final docs = await _docsDirProvider();
    final dir = Directory(
      p.join(
        docs.path,
        AppConstants.downloadsDirName,
        AppConstants.downloadsArtworkSubdir,
      ),
    );
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  /// Dedicated offline cover directory (`<downloads>/covers/`) saved alongside
  /// every downloaded song so cover art works 100% offline.
  Future<Directory> getDownloadsCoversDir() async {
    final docs = await _docsDirProvider();
    final dir = Directory(
      p.join(docs.path, AppConstants.downloadsDirName, 'covers'),
    );
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  Future<Directory> getDownloadsLyricsDir() async {
    final docs = await _docsDirProvider();
    final dir = Directory(
      p.join(
        docs.path,
        AppConstants.downloadsDirName,
        AppConstants.downloadsLyricsSubdir,
      ),
    );
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  Future<Directory> getMeloVaultDir() async {
    final docs = await _docsDirProvider();
    final dir = Directory(p.join(docs.path, AppConstants.meloVaultDirName));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  static const String libraryManifestFileName = 'melo_library_manifest.json';

  /// Sidecar manifest stored next to downloads (`downloads/melo_library_manifest.json`).
  Future<File> getLibraryManifestFile() async {
    final docs = await _docsDirProvider();
    final root = Directory(p.join(docs.path, AppConstants.downloadsDirName));
    if (!await root.exists()) await root.create(recursive: true);
    return File(p.join(root.path, libraryManifestFileName));
  }

  Future<Map<String, dynamic>> readLibraryManifest() async {
    try {
      final file = await getLibraryManifestFile();
      if (!await file.exists()) return <String, dynamic>{};
      final raw = await file.readAsString();
      if (raw.trim().isEmpty) return <String, dynamic>{};
      final decoded = jsonDecode(raw);
      if (decoded is Map) return decoded.cast<String, dynamic>();
    } catch (_) {}
    return <String, dynamic>{};
  }

  Future<void> _writeLibraryManifest(Map<String, dynamic> manifest) async {
    try {
      final file = await getLibraryManifestFile();
      await file.writeAsString(jsonEncode(manifest), flush: true);
    } catch (_) {}
  }

  static String? _videoIdForTrack(Track track) {
    final raw = track.sourceId.trim().isNotEmpty
        ? track.sourceId.trim()
        : (track.id.contains(':')
              ? track.id.split(':').last.trim()
              : track.id.trim());
    return RegExp(r'^[A-Za-z0-9_-]{6,32}$').hasMatch(raw) ? raw : null;
  }

  Future<void> _upsertLibraryManifestEntry({
    required Track track,
    required String filename,
    required String codec,
  }) async {
    final id = _videoIdForTrack(track) ?? track.id;
    final manifest = await readLibraryManifest();
    final existing = manifest[id];
    int? existingAddedAt;
    if (existing is Map && existing['addedAtMs'] is num) {
      existingAddedAt = (existing['addedAtMs'] as num).toInt();
    }
    manifest[id] = <String, dynamic>{
      'id': id,
      'title': track.title,
      'artist': track.artist,
      'album': track.album,
      'durationMs': track.durationMs,
      'artworkUrl': track.artworkUrl,
      'releaseYear': track.releaseYear,
      'codec': codec,
      'filename': filename,
      'addedAtMs': existingAddedAt ?? DateTime.now().millisecondsSinceEpoch,
    };
    await _writeLibraryManifest(manifest);
  }

  Future<void> _removeLibraryManifestEntry(String trackId) async {
    final manifest = await readLibraryManifest();
    final clean = trackId.trim();
    final bare = clean.contains(':') ? clean.split(':').last.trim() : clean;
    var changed = false;
    for (final key in manifest.keys.toList()) {
      final entry = manifest[key];
      final entryId = entry is Map ? (entry['id']?.toString() ?? key) : key;
      if (key == clean || key == bare || entryId == clean || entryId == bare) {
        manifest.remove(key);
        changed = true;
      }
    }
    if (changed) await _writeLibraryManifest(manifest);
  }

  Future<bool> isEncryptDownloadsEnabled() {
    return _settingsDao.getBoolSetting(
      AppConstants.settingEncryptDownloads,
      defaultValue: true,
    );
  }

  Future<void> setEncryptDownloadsEnabled(bool enabled) {
    return _settingsDao.setBoolSetting(
      AppConstants.settingEncryptDownloads,
      enabled,
    );
  }

  /// Resolves the encrypted `.melo` container for [trackId] if present.
  Future<File?> findVaultFileForTrack(String trackId) async {
    final dl = await _downloadsDao.getCompletedDownload(trackId);
    if (dl != null && dl.filePath.isNotEmpty) {
      final f = File(dl.filePath);
      if (await f.exists() &&
          (dl.filePath.toLowerCase().endsWith('.melo') ||
              await MeloVaultCrypto.isMeloFile(f))) {
        return f;
      }
    }
    final stem = MeloFormatters.sanitizeFileName(trackId);
    final vaultDir = await getMeloVaultDir();
    final candidate = File(p.join(vaultDir.path, '$stem.melo'));
    if (await candidate.exists()) return candidate;
    return null;
  }

  /// Resolves the temporary 0-MB self-cleaning scratchpad folder used exclusively
  /// for Solstice `.melo` decryption and transient remote audio analysis.
  /// Recreated lazily on demand so OS cache wipes never wedge Solstice.
  Future<Directory> getSolsticeScratchDir({bool create = true}) async {
    final customRoot = _customCacheRootProvider;
    final root = customRoot != null
        ? await customRoot()
        : await _legacyTempDirProvider();
    final dir = Directory(p.join(root.path, solsticeScratchDirName));
    if (create && !await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  /// Removes any orphaned temporary Solstice analysis files on startup or
  /// mode switch so disk usage stays at 0 MB at rest.
  Future<void> sweepSolsticeScratchpad() async {
    try {
      final dir = await getSolsticeScratchDir(create: false);
      if (await dir.exists()) {
        await for (final entity in dir.list(followLinks: false)) {
          if (entity is File) {
            await _safeDelete(entity);
          } else if (entity is Directory) {
            try {
              await entity.delete(recursive: true);
            } catch (_) {}
          }
        }
      }
    } catch (_) {}

    // Also sweep legacy `stream_cache/solstice_tmp` leftovers from earlier builds.
    try {
      final cacheRoot = await _resolveStreamCacheRoot();
      final legacyTmp = Directory(
        p.join(cacheRoot.path, AppConstants.streamCacheDirName, 'solstice_tmp'),
      );
      if (await legacyTmp.exists()) {
        await legacyTmp.delete(recursive: true);
      }
    } catch (_) {}
  }

  Future<void> _enforceSolsticeScratchCap(Directory dir) async {
    try {
      if (!await dir.exists()) return;
      final files = <({File file, DateTime modified})>[];
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is! File) continue;
        try {
          final stat = await entity.stat();
          files.add((file: entity, modified: stat.modified));
        } catch (_) {
          files.add((
            file: entity,
            modified: DateTime.fromMillisecondsSinceEpoch(0),
          ));
        }
      }
      if (files.length < _solsticeMaxScratchFiles) return;
      files.sort((a, b) => a.modified.compareTo(b.modified));
      final toRemove = files.length - (_solsticeMaxScratchFiles - 1);
      for (var i = 0; i < toRemove && i < files.length; i++) {
        await _safeDelete(files[i].file);
      }
    } catch (_) {}
  }

  Future<File> _allocateSolsticeScratchFile(
    Track track, {
    required String ext,
    required String role,
  }) async {
    final scratchDir = await getSolsticeScratchDir(create: true);
    await scratchDir.create(recursive: true);
    await _enforceSolsticeScratchCap(scratchDir);
    final rawSafeId = track.id.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
    final safeId = rawSafeId.isEmpty
        ? 'track'
        : (rawSafeId.length > 64 ? rawSafeId.substring(0, 64) : rawSafeId);
    final rawSafeRole = role.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
    final safeRole = rawSafeRole.isEmpty ? 'cur' : rawSafeRole;
    final seq = ++_solsticeTempSeq;
    final safeExt = _sanitizeExtension(ext);
    return File(
      p.join(scratchDir.path, '${safeId}_${seq}_$safeRole.$safeExt'),
    );
  }

  Future<SolsticeResolvedAudio?> _maybeDecryptOrDirectForSolstice(
    Track track,
    File file, {
    required String role,
    required String origin,
  }) async {
    if (!await file.exists() || await file.length() <= 0) return null;
    final sw = Stopwatch()..start();
    final isVault =
        file.path.toLowerCase().endsWith('.melo') ||
        await MeloVaultCrypto.isMeloFile(file);
    if (!isVault) {
      final size = await file.length();
      return SolsticeResolvedAudio(
        filePath: file.path,
        telemetry: SolsticeFetchTelemetry(
          origin: origin,
          hostTag: p.extension(file.path).replaceFirst('.', '').toLowerCase(),
          bytes: size,
          downloadMs: sw.elapsedMilliseconds,
        ),
      );
    }
    final crypto = _vaultCrypto;
    if (crypto == null) return null;
    final header = await MeloVaultCrypto.readHeader(file);
    if (header == null) return null;
    final tmpFile = await _allocateSolsticeScratchFile(
      track,
      ext: header.format,
      role: '${role}_dec',
    );
    try {
      await crypto.decryptMeloToFile(file, tmpFile);
      if (await tmpFile.exists()) {
        final size = await tmpFile.length();
        if (size > 0) {
          return SolsticeResolvedAudio(
            filePath: tmpFile.path,
            deleteAfterDecode: true,
            telemetry: SolsticeFetchTelemetry(
              origin: 'offline',
              hostTag: 'melo',
              bytes: size,
              downloadMs: sw.elapsedMilliseconds,
            ),
          );
        }
      }
    } catch (_) {
      await _safeDelete(tmpFile);
    }
    return null;
  }

  Future<File?> _scanDownloadsAndVaultByTrack(Track track) async {
    final exactStem = MeloFormatters.sanitizeFileName(track.id);
    final cleanSourceId = track.sourceId.trim();
    final bracketVideoId = cleanSourceId.isNotEmpty ? '[$cleanSourceId]' : '';
    final sanitizedSourceId = cleanSourceId.isNotEmpty
        ? MeloFormatters.sanitizeFileName(cleanSourceId)
        : '';

    String? manifestFilename;
    try {
      final manifest = await readLibraryManifest();
      final byId = manifest[track.id] ?? manifest[cleanSourceId];
      if (byId is Map && byId['filename'] != null) {
        manifestFilename = byId['filename'].toString().trim();
      } else {
        for (final entry in manifest.values) {
          if (entry is! Map) continue;
          final eid = entry['id']?.toString() ?? '';
          final esid = entry['sourceId']?.toString() ?? '';
          if (eid == track.id ||
              (cleanSourceId.isNotEmpty && esid == cleanSourceId)) {
            final fn = entry['filename']?.toString().trim();
            if (fn != null && fn.isNotEmpty) {
              manifestFilename = fn;
              break;
            }
          }
        }
      }
    } catch (_) {}

    Future<File?> scanDir(Directory dir, {required bool allowMelo}) async {
      if (!await dir.exists()) return null;
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is! File) continue;
        final name = p.basename(entity.path);
        if (name.endsWith('.part')) continue;
        final base = p.basenameWithoutExtension(name);
        final ext = p.extension(name).replaceFirst('.', '').toLowerCase();
        if (allowMelo && ext != 'melo' && !_audioExts.contains(ext)) continue;
        if (!allowMelo && !_audioExts.contains(ext)) continue;
        if (manifestFilename != null && name == manifestFilename) {
          return entity;
        }
        if (base == exactStem ||
            (sanitizedSourceId.isNotEmpty && base == sanitizedSourceId) ||
            (bracketVideoId.isNotEmpty && base.contains(bracketVideoId)) ||
            (cleanSourceId.length >= 6 && base.contains(cleanSourceId))) {
          return entity;
        }
      }
      return null;
    }

    try {
      final vaultDir = await getMeloVaultDir();
      final hit = await scanDir(vaultDir, allowMelo: true);
      if (hit != null && await hit.exists() && await hit.length() > 0) {
        return hit;
      }
    } catch (_) {}

    try {
      final dlDir = await getDownloadsAudioDir();
      final hit = await scanDir(dlDir, allowMelo: true);
      if (hit != null && await hit.exists() && await hit.length() > 0) {
        return hit;
      }
    } catch (_) {}

    return null;
  }

  String _resolveScratchExtension(ResolvedStream stream) {
    final uri = Uri.tryParse(stream.uri);
    final mime = (uri?.queryParameters['mime'] ?? '').toLowerCase();
    final itag = (uri?.queryParameters['itag'] ?? '').trim();
    final fmt = stream.format.trim().toLowerCase().replaceAll('.', '');
    if (mime.contains('webm') || fmt == 'webm') return 'webm';
    if (mime.contains('ogg') || fmt == 'ogg') return 'ogg';
    if (fmt == 'opus' || itag == '251' || itag == '250' || itag == '249') {
      // YouTube Opus payloads use WebM containers; Android MediaExtractor sniffs `.webm` reliably.
      final urlExt = p.extension(uri?.path ?? '').toLowerCase();
      if (urlExt == '.ogg' || urlExt == '.oga') return 'ogg';
      return 'webm';
    }
    if (mime.contains('mp4') || mime.contains('m4a') || fmt == 'm4a') {
      return 'm4a';
    }
    if (mime.contains('mpeg') || fmt == 'mp3') return 'mp3';
    if (mime.contains('flac') || fmt == 'flac') return 'flac';
    if (_audioExts.contains(fmt)) return fmt;
    return 'm4a';
  }

  String _solsticeHostTag(ResolvedStream stream) {
    final host = Uri.tryParse(stream.uri)?.host.toLowerCase() ?? '';
    if (host.contains('googlevideo.com')) return 'googlevideo';
    if (host.isNotEmpty) {
      final clean = host.split('.').where((s) => s.isNotEmpty).toList();
      if (clean.length >= 2) {
        return clean[clean.length - 2];
      }
      return host;
    }
    return stream.source.trim().isEmpty ? 'online' : stream.source.trim();
  }

  Dio _selectSolsticeDio({required bool forceIpv4}) {
    if (forceIpv4 && _dio.httpClientAdapter is IOHttpClientAdapter) {
      return _forcedIpv4Dio ??= Ipv4NetworkMemory.createForcedIpv4Dio(
        connectTimeout: const Duration(seconds: 6),
        receiveTimeout: const Duration(seconds: 8),
      );
    }
    return _dio;
  }

  String _stripRangeQueryPreservingEncoding(String rawUrl) {
    final hashIdx = rawUrl.indexOf('#');
    final base = hashIdx >= 0 ? rawUrl.substring(0, hashIdx) : rawUrl;
    final fragment = hashIdx >= 0 ? rawUrl.substring(hashIdx) : '';
    final cleaned = base
        .replaceAllMapped(
          RegExp(r'([?&])range=[^&]*&?'),
          (m) => m.group(1) ?? '',
        )
        .replaceAll(RegExp(r'[?&]$'), '');
    return '$cleaned$fragment';
  }

  String _appendRangeQueryPreservingEncoding(
    String cleanRawUrl,
    int start,
    int end,
  ) {
    final hashIdx = cleanRawUrl.indexOf('#');
    final base = hashIdx >= 0 ? cleanRawUrl.substring(0, hashIdx) : cleanRawUrl;
    final fragment = hashIdx >= 0 ? cleanRawUrl.substring(hashIdx) : '';
    final sep = base.contains('?') ? '&' : '?';
    return '$base${sep}range=$start-$end$fragment';
  }

  Dio _createSolsticeShortLivedDio({required bool forceIpv4}) {
    if (forceIpv4 && _dio.httpClientAdapter is IOHttpClientAdapter) {
      return Ipv4NetworkMemory.createForcedIpv4Dio(
        connectTimeout: const Duration(seconds: 5),
        receiveTimeout: const Duration(seconds: 8),
      );
    }
    return Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 5),
        receiveTimeout: const Duration(seconds: 8),
      ),
    );
  }

  Map<String, String> _sanitizeSolsticeHeaders(
    Map<String, String> raw, {
    bool stripRange = false,
    bool forceCloseConnection = false,
  }) {
    final out = <String, String>{};
    for (final entry in raw.entries) {
      final k = entry.key.replaceAll(RegExp(r'[\x00-\x1F\x7F]'), '').trim();
      if (k.isEmpty) continue;
      if (stripRange && k.toLowerCase() == 'range') continue;
      if (forceCloseConnection && k.toLowerCase() == 'connection') continue;
      final v = entry.value.replaceAll(RegExp(r'[\x00-\x1F\x7F]'), '').trim();
      if (v.isEmpty) continue;
      out[k] = v;
    }
    if (forceCloseConnection) {
      out['Connection'] = 'close';
    }
    return out;
  }

  String _formatSolsticeExceptionReason(Object error, {int? httpStatus}) {
    String cleanToken(String raw, {int maxLen = 36}) {
      final ascii = raw
          .trim()
          .replaceAll(RegExp(r'\s+'), '_')
          .replaceAll(RegExp(r'[^a-zA-Z0-9_.:/-]'), '');
      if (ascii.isEmpty) return '';
      return ascii.length <= maxLen ? ascii : ascii.substring(0, maxLen);
    }

    if (error is DioException) {
      final status = error.response?.statusCode ?? httpStatus;
      final kind = error.type.name;
      if (status != null) {
        return 'DOWNLOAD_ERR(Dio:$kind:$status)';
      }
      final inner = error.error ?? error.message ?? '';
      final detail = cleanToken('$inner', maxLen: 34);
      final tag = detail.isEmpty ? 'Dio:$kind' : 'Dio:$kind:$detail';
      return 'DOWNLOAD_ERR(${cleanToken(tag, maxLen: 48)})';
    }
    if (error is PathNotFoundException) {
      final base = cleanToken(p.basename(error.path ?? ''), maxLen: 24);
      final tag = base.isEmpty ? 'PathNotFound' : 'PathNotFound:$base';
      return 'DOWNLOAD_ERR($tag)';
    }
    if (error is FileSystemException) {
      final detail = cleanToken(error.message, maxLen: 28);
      final tag = detail.isEmpty ? 'FS' : 'FS:$detail';
      return 'DOWNLOAD_ERR($tag)';
    }
    if (error is SocketException) {
      final detail = cleanToken(error.message, maxLen: 30);
      final tag = detail.isEmpty ? 'Socket' : 'Socket:$detail';
      return 'DOWNLOAD_ERR($tag)';
    }
    final typeName = cleanToken('${error.runtimeType}', maxLen: 18);
    final msg = cleanToken('$error', maxLen: 26);
    final combined = msg.isEmpty ? typeName : '$typeName:$msg';
    return 'DOWNLOAD_ERR(${cleanToken(combined, maxLen: 48)})';
  }

  /// Returns true when [track] has a complete locally readable file on disk
  /// (`track.localPath`, permanent `.melo`/audio download, or complete `stream_cache/`)
  /// so Solstice or playback consumes 0 bytes of mobile data.
  Future<bool> hasLocalSolsticeAudio(
    Track track, {
    ResolvedStream? stream,
  }) async {
    final rawPath = track.localPath?.trim();
    if (rawPath != null && rawPath.isNotEmpty) {
      final direct = File(rawPath);
      if (await direct.exists() && await direct.length() > 0) {
        return true;
      }
    }
    final cachedDownloadOrStream = await getCachedFile(track.id);
    if (cachedDownloadOrStream != null &&
        await cachedDownloadOrStream.exists() &&
        await cachedDownloadOrStream.length() > 0) {
      return true;
    }
    final scannedDownload = await _scanDownloadsAndVaultByTrack(track);
    if (scannedDownload != null &&
        await scannedDownload.exists() &&
        await scannedDownload.length() > 0) {
      return true;
    }
    if (stream != null &&
        stream.isLocal &&
        !stream.uri.startsWith('http://127.0.0.1') &&
        !stream.uri.startsWith('http://localhost')) {
      final stripped = stream.uri.startsWith('file://')
          ? (Uri.tryParse(stream.uri)?.toFilePath() ?? stream.uri.substring(7))
          : stream.uri;
      final f = File(stripped);
      if (await f.exists() && await f.length() > 0) {
        return true;
      }
    }
    return false;
  }

  /// Resolves a readable plaintext local audio file path for Solstice analysis.
  /// - Plain local / Tier 1 cached / unencrypted downloads return directly (`deleteAfterDecode: false`).
  /// - Encrypted `.melo` vault downloads are decrypted cleanly to `solstice_scratch/`
  ///   (`deleteAfterDecode: true`) so `MediaExtractor` never receives raw ciphertext.
  /// - When [allowScratchpadDownload] is true and the track is online, downloads the
  ///   container into `solstice_scratch/` (<= 18 MiB) without touching persistent `stream_cache/`.
  Future<SolsticeResolvedAudio?> resolveAudioForSolstice(
    Track track, {
    ResolvedStream? stream,
    String role = 'track',
    bool allowScratchpadDownload = false,
    Duration wallClockDeadline = const Duration(seconds: 12),
    void Function(SolsticeFetchTelemetry telemetry)? onFetchTelemetry,
    CancelToken? cancelToken,
  }) async {
    if (cancelToken?.isCancelled ?? false) return null;

    // 1. Direct Track.localPath (supports plain local files AND `.melo` paths).
    final rawPath = track.localPath?.trim();
    if (rawPath != null && rawPath.isNotEmpty) {
      final direct = File(rawPath);
      final resolved = await _maybeDecryptOrDirectForSolstice(
        track,
        direct,
        role: role,
        origin: 'offline',
      );
      if (resolved != null) {
        if (resolved.telemetry != null) {
          onFetchTelemetry?.call(resolved.telemetry!);
        }
        return resolved;
      }
    }

    if (cancelToken?.isCancelled ?? false) return null;

    // 2. Downloads DB -> Vault -> stream_cache -> Downloads folder scan fallback.
    final cachedDownloadOrStream = await getCachedFile(track.id);
    if (cachedDownloadOrStream != null) {
      final cacheDir = await getStreamCacheDir();
      final isCacheTier1 =
          p.isWithin(cacheDir.path, cachedDownloadOrStream.path);
      final resolved = await _maybeDecryptOrDirectForSolstice(
        track,
        cachedDownloadOrStream,
        role: role,
        origin: isCacheTier1 ? 'cache' : 'offline',
      );
      if (resolved != null) {
        if (resolved.telemetry != null) {
          onFetchTelemetry?.call(resolved.telemetry!);
        }
        return resolved;
      }
    }

    final scannedDownload = await _scanDownloadsAndVaultByTrack(track);
    if (scannedDownload != null) {
      final resolved = await _maybeDecryptOrDirectForSolstice(
        track,
        scannedDownload,
        role: role,
        origin: 'offline',
      );
      if (resolved != null) {
        if (resolved.telemetry != null) {
          onFetchTelemetry?.call(resolved.telemetry!);
        }
        return resolved;
      }
    }

    if (cancelToken?.isCancelled ?? false) return null;

    // 3. Direct local ResolvedStream URI (ignoring loopback 127.0.0.1 vault URL).
    if (stream != null &&
        stream.isLocal &&
        !stream.uri.startsWith('http://127.0.0.1') &&
        !stream.uri.startsWith('http://localhost')) {
      final stripped = stream.uri.startsWith('file://')
          ? (Uri.tryParse(stream.uri)?.toFilePath() ?? stream.uri.substring(7))
          : stream.uri;
      final f = File(stripped);
      final resolved = await _maybeDecryptOrDirectForSolstice(
        track,
        f,
        role: role,
        origin: 'offline',
      );
      if (resolved != null) {
        if (resolved.telemetry != null) {
          onFetchTelemetry?.call(resolved.telemetry!);
        }
        return resolved;
      }
    }

    if (!allowScratchpadDownload ||
        _isOfflineMode() ||
        (cancelToken?.isCancelled ?? false)) {
      return null;
    }

    return _downloadToSolsticeScratchpad(
      track,
      stream: stream,
      role: role,
      wallClockDeadline: wallClockDeadline,
      onFetchTelemetry: onFetchTelemetry,
      cancelToken: cancelToken,
    );
  }

  Future<SolsticeResolvedAudio?> _downloadToSolsticeScratchpad(
    Track track, {
    ResolvedStream? stream,
    required String role,
    Duration wallClockDeadline = const Duration(seconds: 22),
    void Function(SolsticeFetchTelemetry telemetry)? onFetchTelemetry,
    CancelToken? cancelToken,
  }) async {
    if (cancelToken?.isCancelled ?? false) return null;

    final sw = Stopwatch()..start();
    final safeDeadline = Duration(
      milliseconds: wallClockDeadline.inMilliseconds.clamp(4000, 22000),
    );
    final jobToken = CancelToken();
    var timedOut = false;

    final callerCancelFuture = cancelToken?.whenCancel.then<void>(
      (err) {
        if (!jobToken.isCancelled) {
          jobToken.cancel(err);
        }
      },
      onError: (_) {},
    );
    if (callerCancelFuture != null) {
      unawaited(callerCancelFuture);
    }

    final deadlineTimer = Timer(safeDeadline, () {
      timedOut = true;
      if (!jobToken.isCancelled) {
        jobToken.cancel(
          'Solstice download deadline (${safeDeadline.inMilliseconds}ms)',
        );
      }
    });

    SolsticeFetchTelemetry failTelemetry(
      String hostTag, {
      int chunks = 0,
      int bytes = 0,
      int? httpStatus,
      required String reason,
    }) {
      final t = SolsticeFetchTelemetry(
        origin: 'online',
        hostTag: hostTag,
        chunks: chunks,
        bytes: bytes,
        downloadMs: sw.elapsedMilliseconds,
        httpStatus: httpStatus,
        failureReason: reason,
      );
      onFetchTelemetry?.call(t);
      return t;
    }

    void emitProgressTelemetry(
      String hostTag, {
      required int chunks,
      required int bytes,
      int? httpStatus,
    }) {
      onFetchTelemetry?.call(
        SolsticeFetchTelemetry(
          origin: 'online',
          hostTag: hostTag,
          chunks: chunks,
          bytes: bytes,
          downloadMs: sw.elapsedMilliseconds,
          httpStatus: httpStatus,
          inFlight: true,
        ),
      );
    }

    try {
      var remoteStream =
          (stream != null && !stream.isLocal && stream.uri.startsWith('http'))
              ? stream
              : await _resolveForDownload(
                  track,
                  forceRefresh: false,
                  excludedSources: const <String>{},
                  cancelToken: jobToken,
                );
      if (jobToken.isCancelled) {
        failTelemetry(
          'resolve',
          reason: timedOut ? 'DL_TIMEOUT' : 'CANCELLED',
        );
        return null;
      }
      if (remoteStream == null ||
          remoteStream.isLocal ||
          !remoteStream.uri.startsWith('http')) {
        failTelemetry('resolve', reason: 'NO_STREAM');
        return null;
      }

      var preferIpv4 = false;
      try {
        preferIpv4 = await _ipv4Memory.shouldPreferIpv4();
      } catch (_) {}

      for (var refreshAttempt = 0; refreshAttempt < 2; refreshAttempt++) {
        if (jobToken.isCancelled) break;
        final activeStream = remoteStream!;
        final hostTag = _solsticeHostTag(activeStream);
        final uri = Uri.tryParse(activeStream.uri);
        final rawClenHint =
            activeStream.contentLengthBytes ??
            int.tryParse(uri?.queryParameters['clen'] ?? '');
        // Treat <= 0 content length strictly as unknown (`null`), never 0-byte EOF!
        final clenHint =
            (rawClenHint != null && rawClenHint > 0) ? rawClenHint : null;
        if (clenHint != null && clenHint > solsticeMaxScratchBytes) {
          failTelemetry(hostTag, reason: 'TOO_LARGE');
          return null;
        }

        emitProgressTelemetry(
          hostTag,
          chunks: 0,
          bytes: 0,
        );

        final isGoogleVideo = _isYouTubeAudioStream(
          activeStream.uri,
          activeStream.source,
        );
        final activeDio = _selectSolsticeDio(forceIpv4: preferIpv4);
        final ext = _resolveScratchExtension(activeStream);
        var tmpFile = await _allocateSolsticeScratchFile(
          track,
          ext: ext,
          role: role,
        );

        var attemptResult = isGoogleVideo
            ? await _fetchGoogleVideoScratchpad(
                dio: activeDio,
                stream: activeStream,
                tmpFile: tmpFile,
                initialTotalBytes: clenHint,
                cancelToken: jobToken,
                onProgress: (chunks, bytes, status) => emitProgressTelemetry(
                  hostTag,
                  chunks: chunks,
                  bytes: bytes,
                  httpStatus: status,
                ),
              )
            : await _fetchDirectScratchpad(
                dio: activeDio,
                stream: activeStream,
                tmpFile: tmpFile,
                cancelToken: jobToken,
                onProgress: (chunks, bytes, status) => emitProgressTelemetry(
                  hostTag,
                  chunks: chunks,
                  bytes: bytes,
                  httpStatus: status,
                ),
              );

        // If any transport/connection error occurred with 0 bytes (dead NAT
        // socket, closed shared/ipv4 adapter, or IPv4-unreachable on IPv6-only
        // 5G+ carriers), reset `_forcedIpv4Dio` and retry ONCE using a fresh
        // isolated dual-stack Dio with `Connection: close`.
        if (!attemptResult.success &&
            !jobToken.isCancelled &&
            attemptResult.httpStatus == null &&
            attemptResult.bytes == 0 &&
            attemptResult.reason != 'STALL_TIMEOUT') {
          try {
            _forcedIpv4Dio?.close(force: true);
          } catch (_) {}
          _forcedIpv4Dio = null;
          preferIpv4 = false;
          await _safeDelete(tmpFile);
          tmpFile = await _allocateSolsticeScratchFile(
            track,
            ext: ext,
            role: '${role}_ds',
          );
          final freshStream = ResolvedStream(
            uri: activeStream.uri,
            source: activeStream.source,
            format: activeStream.format,
            bitrateKbps: activeStream.bitrateKbps,
            isLocal: activeStream.isLocal,
            headers: _sanitizeSolsticeHeaders(
              activeStream.headers,
              forceCloseConnection: true,
            ),
          );
          final isolatedDio = _createSolsticeShortLivedDio(forceIpv4: false);
          try {
            attemptResult = isGoogleVideo
                ? await _fetchGoogleVideoScratchpad(
                    dio: isolatedDio,
                    stream: freshStream,
                    tmpFile: tmpFile,
                    initialTotalBytes: clenHint,
                    cancelToken: jobToken,
                    onProgress: (chunks, bytes, status) => emitProgressTelemetry(
                      hostTag,
                      chunks: chunks,
                      bytes: bytes,
                      httpStatus: status,
                    ),
                  )
                : await _fetchDirectScratchpad(
                    dio: isolatedDio,
                    stream: freshStream,
                    tmpFile: tmpFile,
                    cancelToken: jobToken,
                    onProgress: (chunks, bytes, status) => emitProgressTelemetry(
                      hostTag,
                      chunks: chunks,
                      bytes: bytes,
                      httpStatus: status,
                    ),
                  );
          } finally {
            try {
              isolatedDio.close(force: true);
            } catch (_) {}
          }
        }

        // If YouTube rejected or returned 0/tiny bytes on the very first &range=
        // chunk (e.g. 400, 0-byte, or non-HTTP transport error), fall back once
        // to direct stream. Leave 403/410 to URL refresh + IPv4 recovery first.
        if (!attemptResult.success &&
            isGoogleVideo &&
            !jobToken.isCancelled &&
            attemptResult.bytes == 0 &&
            (attemptResult.httpStatus == 400 ||
                attemptResult.httpStatus == null ||
                attemptResult.reason == 'TOO_SMALL' ||
                attemptResult.reason == 'EMPTY_BODY') &&
            attemptResult.reason != 'STALL_TIMEOUT') {
          await _safeDelete(tmpFile);
          tmpFile = await _allocateSolsticeScratchFile(
            track,
            ext: ext,
            role: '${role}_direct',
          );
          attemptResult = await _fetchDirectScratchpad(
            dio: _selectSolsticeDio(forceIpv4: preferIpv4),
            stream: activeStream,
            tmpFile: tmpFile,
            cancelToken: jobToken,
            onProgress: (chunks, bytes, status) => emitProgressTelemetry(
              hostTag,
              chunks: chunks,
              bytes: bytes,
              httpStatus: status,
            ),
          );
        }

        if (attemptResult.success) {
          final t = SolsticeFetchTelemetry(
            origin: 'online',
            hostTag: hostTag,
            chunks: attemptResult.chunks,
            bytes: attemptResult.bytes,
            downloadMs: sw.elapsedMilliseconds,
            httpStatus: attemptResult.httpStatus ?? 200,
          );
          onFetchTelemetry?.call(t);
          return SolsticeResolvedAudio(
            filePath: tmpFile.path,
            deleteAfterDecode: true,
            isHeadOnly: false,
            telemetry: t,
          );
        }

        await _safeDelete(tmpFile);
        final status = attemptResult.httpStatus;
        final isAuthOrGone = status == 403 || status == 404 || status == 410;
        if (isAuthOrGone) {
          unawaited(_ipv4Memory.markCurrentNetworkIpv4());
          preferIpv4 = true;
        }

        final remainingMs =
            safeDeadline.inMilliseconds - sw.elapsedMilliseconds;
        final isTransportZeroByte =
            attemptResult.httpStatus == null &&
            attemptResult.bytes == 0 &&
            attemptResult.reason != 'STALL_TIMEOUT';
        if (refreshAttempt == 0 &&
            !jobToken.isCancelled &&
            (isAuthOrGone || isTransportZeroByte) &&
            remainingMs >= 4000) {
          final refreshed = await _resolveForDownload(
            track,
            forceRefresh: true,
            excludedSources: const <String>{},
            cancelToken: jobToken,
          );
          if (refreshed != null &&
              !refreshed.isLocal &&
              refreshed.uri.startsWith('http')) {
            remoteStream = refreshed;
            continue;
          }
        }

        final reason = attemptResult.reason == 'STALL_TIMEOUT'
            ? 'STALL_TIMEOUT'
            : (timedOut
                  ? 'DL_TIMEOUT'
                  : (attemptResult.reason ??
                        (status != null ? 'DOWNLOAD_$status' : 'DOWNLOAD_ERR')));
        failTelemetry(
          hostTag,
          chunks: attemptResult.chunks,
          bytes: attemptResult.bytes,
          httpStatus: status,
          reason: reason,
        );
        return null;
      }

      return null;
    } finally {
      deadlineTimer.cancel();
    }
  }

  Future<
    ({bool success, int chunks, int bytes, int? httpStatus, String? reason})
  >
  _fetchGoogleVideoScratchpad({
    required Dio dio,
    required ResolvedStream stream,
    required File tmpFile,
    required int? initialTotalBytes,
    required CancelToken cancelToken,
    void Function(int chunks, int bytes, int? status)? onProgress,
  }) async {
    final parsed = Uri.tryParse(stream.uri);
    if (parsed == null || !parsed.hasScheme || parsed.host.isEmpty) {
      return (
        success: false,
        chunks: 0,
        bytes: 0,
        httpStatus: null,
        reason: 'BAD_URL',
      );
    }
    final cleanRawUrl = _stripRangeQueryPreservingEncoding(stream.uri);
    final reqHeaders = _sanitizeSolsticeHeaders(
      stream.headers,
      stripRange: true,
    );

    IOSink? sink;
    var writtenBytes = 0;
    var chunkCount = 0;
    int? lastHttpStatus;
    int? knownTotal =
        (initialTotalBytes != null && initialTotalBytes > 0)
            ? initialTotalBytes
            : null;
    var stalled = false;
    final attemptToken = CancelToken();
    final linkFuture = cancelToken.whenCancel.then<void>(
      (err) {
        if (!attemptToken.isCancelled) {
          attemptToken.cancel(err);
        }
      },
      onError: (_) {},
    );
    unawaited(linkFuture);

    Timer? stallTimer;
    void armStallTimer() {
      stallTimer?.cancel();
      stallTimer = Timer(_solsticeIdleStallTimeout, () {
        stalled = true;
        if (!attemptToken.isCancelled) {
          attemptToken.cancel('STALL_TIMEOUT');
        }
      });
    }

    try {
      await tmpFile.parent.create(recursive: true);
      sink = tmpFile.openWrite();
      while (!attemptToken.isCancelled) {
        if (knownTotal != null &&
            knownTotal > 0 &&
            writtenBytes >= knownTotal) {
          break;
        }
        final start = writtenBytes;
        final desiredEnd = (knownTotal != null && knownTotal > 0)
            ? math.min(start + _solsticeYoutubeChunkBytes - 1, knownTotal - 1)
            : start + _solsticeYoutubeChunkBytes - 1;
        final expectedChunkLen = desiredEnd - start + 1;
        final chunkUrl = _appendRangeQueryPreservingEncoding(
          cleanRawUrl,
          start,
          desiredEnd,
        );

        armStallTimer();
        final resp = await dio.get<ResponseBody>(
          chunkUrl,
          cancelToken: attemptToken,
          options: Options(
            headers: reqHeaders,
            responseType: ResponseType.stream,
            followRedirects: true,
            maxRedirects: 5,
            receiveTimeout: _solsticeIdleStallTimeout,
            validateStatus: (s) => s != null && s < 500,
          ),
        );
        final code = resp.statusCode ?? 0;
        // Normal EOF when server returns 416 Range Not Satisfiable after >= 1 valid chunk.
        if (code == 416 && chunkCount >= 1 && writtenBytes >= 16384) {
          try {
            await resp.data?.stream.drain<void>();
          } catch (_) {}
          break;
        }
        lastHttpStatus = resp.statusCode;
        if (code != 200 && code != 206) {
          try {
            await resp.data?.stream.drain<void>();
          } catch (_) {}
          return (
            success: false,
            chunks: chunkCount,
            bytes: writtenBytes,
            httpStatus: code == 0 ? null : code,
            reason: stalled ? 'STALL_TIMEOUT' : 'DOWNLOAD_$code',
          );
        }

        final contentRange = resp.headers.value('content-range') ?? '';
        final rangeMatch = _contentRangeTotalRegex.firstMatch(contentRange);
        final rangeTotal = int.tryParse(rangeMatch?.group(1) ?? '');
        if (rangeTotal != null && rangeTotal > 0) {
          knownTotal = rangeTotal;
        }
        if (knownTotal != null && knownTotal > solsticeMaxScratchBytes) {
          try {
            await resp.data?.stream.drain<void>();
          } catch (_) {}
          return (
            success: false,
            chunks: chunkCount,
            bytes: writtenBytes,
            httpStatus: code,
            reason: 'TOO_LARGE',
          );
        }

        final contentLenHeader = int.tryParse(
          resp.headers.value(Headers.contentLengthHeader) ?? '',
        );
        if (knownTotal == null &&
            contentLenHeader != null &&
            contentLenHeader > solsticeMaxScratchBytes) {
          try {
            await resp.data?.stream.drain<void>();
          } catch (_) {}
          return (
            success: false,
            chunks: chunkCount,
            bytes: writtenBytes,
            httpStatus: code,
            reason: 'TOO_LARGE',
          );
        }

        final body = resp.data;
        if (body == null) {
          return (
            success: false,
            chunks: chunkCount,
            bytes: writtenBytes,
            httpStatus: code,
            reason: 'EMPTY_BODY',
          );
        }

        var chunkBytes = 0;
        var incremented = false;
        await for (final packet in body.stream) {
          if (attemptToken.isCancelled) {
            return (
              success: false,
              chunks: chunkCount,
              bytes: writtenBytes,
              httpStatus: lastHttpStatus,
              reason: stalled ? 'STALL_TIMEOUT' : 'CANCELLED',
            );
          }
          if (packet.isEmpty) continue;
          armStallTimer();
          if (!incremented) {
            chunkCount++;
            incremented = true;
          }
          writtenBytes += packet.length;
          chunkBytes += packet.length;
          if (writtenBytes > solsticeMaxScratchBytes) {
            return (
              success: false,
              chunks: chunkCount,
              bytes: writtenBytes,
              httpStatus: lastHttpStatus,
              reason: 'TOO_LARGE',
            );
          }
          sink.add(packet);
        }
        stallTimer?.cancel();
        onProgress?.call(chunkCount, writtenBytes, lastHttpStatus);

        if (chunkBytes == 0) {
          if (chunkCount >= 1 && writtenBytes >= 16384) {
            knownTotal ??= writtenBytes;
            break;
          }
          return (
            success: false,
            chunks: chunkCount,
            bytes: writtenBytes,
            httpStatus: lastHttpStatus,
            reason: 'TOO_SMALL',
          );
        }
        if (knownTotal == null && chunkBytes < expectedChunkLen) {
          // Short final chunk on HTTP 200/206 without Content-Range marks true EOF!
          knownTotal = writtenBytes;
          break;
        }
      }

      await sink.flush();
      await sink.close();
      sink = null;

      if (attemptToken.isCancelled || writtenBytes < 16384) {
        return (
          success: false,
          chunks: chunkCount,
          bytes: writtenBytes,
          httpStatus: lastHttpStatus,
          reason: stalled
              ? 'STALL_TIMEOUT'
              : (attemptToken.isCancelled ? 'CANCELLED' : 'TOO_SMALL'),
        );
      }

      return (
        success: true,
        chunks: chunkCount,
        bytes: writtenBytes,
        httpStatus: lastHttpStatus,
        reason: null,
      );
    } on DioException catch (e) {
      final status = e.response?.statusCode ?? lastHttpStatus;
      return (
        success: false,
        chunks: chunkCount,
        bytes: writtenBytes,
        httpStatus: status,
        reason: stalled
            ? 'STALL_TIMEOUT'
            : (CancelToken.isCancel(e)
                  ? 'CANCELLED'
                  : (status != null
                        ? 'DOWNLOAD_$status'
                        : _formatSolsticeExceptionReason(
                            e,
                            httpStatus: status,
                          ))),
      );
    } catch (e) {
      return (
        success: false,
        chunks: chunkCount,
        bytes: writtenBytes,
        httpStatus: lastHttpStatus,
        reason: stalled
            ? 'STALL_TIMEOUT'
            : _formatSolsticeExceptionReason(e, httpStatus: lastHttpStatus),
      );
    } finally {
      stallTimer?.cancel();
      try {
        await sink?.close();
      } catch (_) {}
    }
  }

  Future<
    ({bool success, int chunks, int bytes, int? httpStatus, String? reason})
  >
  _fetchDirectScratchpad({
    required Dio dio,
    required ResolvedStream stream,
    required File tmpFile,
    required CancelToken cancelToken,
    void Function(int chunks, int bytes, int? status)? onProgress,
  }) async {
    IOSink? sink;
    var writtenBytes = 0;
    int? httpStatus;
    var stalled = false;
    final attemptToken = CancelToken();
    final linkFuture = cancelToken.whenCancel.then<void>(
      (err) {
        if (!attemptToken.isCancelled) {
          attemptToken.cancel(err);
        }
      },
      onError: (_) {},
    );
    unawaited(linkFuture);

    Timer? stallTimer;
    void armStallTimer() {
      stallTimer?.cancel();
      stallTimer = Timer(_solsticeIdleStallTimeout, () {
        stalled = true;
        if (!attemptToken.isCancelled) {
          attemptToken.cancel('STALL_TIMEOUT');
        }
      });
    }

    try {
      await tmpFile.parent.create(recursive: true);
      armStallTimer();
      final reqHeaders = _sanitizeSolsticeHeaders(stream.headers);
      final resp = await dio.get<ResponseBody>(
        stream.uri,
        cancelToken: attemptToken,
        options: Options(
          headers: reqHeaders,
          responseType: ResponseType.stream,
          followRedirects: true,
          maxRedirects: 5,
          receiveTimeout: _solsticeIdleStallTimeout,
          validateStatus: (s) => s != null && s < 500,
        ),
      );
      httpStatus = resp.statusCode;
      final code = resp.statusCode ?? 0;
      if (code < 200 || code >= 300) {
        try {
          await resp.data?.stream.drain<void>();
        } catch (_) {}
        return (
          success: false,
          chunks: 0,
          bytes: 0,
          httpStatus: code == 0 ? null : code,
          reason: stalled ? 'STALL_TIMEOUT' : 'DOWNLOAD_$code',
        );
      }

      final contentLength = int.tryParse(
        resp.headers.value(Headers.contentLengthHeader) ?? '',
      );
      if (contentLength != null && contentLength > solsticeMaxScratchBytes) {
        try {
          await resp.data?.stream.drain<void>();
        } catch (_) {}
        return (
          success: false,
          chunks: 0,
          bytes: 0,
          httpStatus: code,
          reason: 'TOO_LARGE',
        );
      }

      final body = resp.data;
      if (body == null) {
        return (
          success: false,
          chunks: 0,
          bytes: 0,
          httpStatus: code,
          reason: 'EMPTY_BODY',
        );
      }

      final activeSink = tmpFile.openWrite();
      sink = activeSink;
      var lastReportedBytes = 0;
      await for (final chunk in body.stream) {
        if (attemptToken.isCancelled) {
          await activeSink.close();
          sink = null;
          return (
            success: false,
            chunks: 1,
            bytes: writtenBytes,
            httpStatus: httpStatus,
            reason: stalled ? 'STALL_TIMEOUT' : 'CANCELLED',
          );
        }
        if (chunk.isEmpty) continue;
        armStallTimer();
        writtenBytes += chunk.length;
        if (writtenBytes > solsticeMaxScratchBytes) {
          await activeSink.close();
          sink = null;
          return (
            success: false,
            chunks: 1,
            bytes: writtenBytes,
            httpStatus: httpStatus,
            reason: 'TOO_LARGE',
          );
        }
        activeSink.add(chunk);
        if (writtenBytes - lastReportedBytes >= 512 * 1024) {
          lastReportedBytes = writtenBytes;
          onProgress?.call(1, writtenBytes, httpStatus);
        }
      }
      stallTimer?.cancel();
      onProgress?.call(1, writtenBytes, httpStatus);
      await activeSink.flush();
      await activeSink.close();
      sink = null;

      if (attemptToken.isCancelled || writtenBytes < 16384) {
        return (
          success: false,
          chunks: writtenBytes > 0 ? 1 : 0,
          bytes: writtenBytes,
          httpStatus: httpStatus,
          reason: stalled
              ? 'STALL_TIMEOUT'
              : (attemptToken.isCancelled ? 'CANCELLED' : 'TOO_SMALL'),
        );
      }

      return (
        success: true,
        chunks: 1,
        bytes: writtenBytes,
        httpStatus: httpStatus,
        reason: null,
      );
    } on DioException catch (e) {
      final status = e.response?.statusCode ?? httpStatus;
      return (
        success: false,
        chunks: writtenBytes > 0 ? 1 : 0,
        bytes: writtenBytes,
        httpStatus: status,
        reason: stalled
            ? 'STALL_TIMEOUT'
            : (CancelToken.isCancel(e)
                  ? 'CANCELLED'
                  : (status != null
                        ? 'DOWNLOAD_$status'
                        : _formatSolsticeExceptionReason(
                            e,
                            httpStatus: status,
                          ))),
      );
    } catch (e) {
      return (
        success: false,
        chunks: writtenBytes > 0 ? 1 : 0,
        bytes: writtenBytes,
        httpStatus: httpStatus,
        reason: stalled
            ? 'STALL_TIMEOUT'
            : _formatSolsticeExceptionReason(e, httpStatus: httpStatus),
      );
    } finally {
      stallTimer?.cancel();
      try {
        await sink?.close();
      } catch (_) {}
    }
  }

  /// Ensures full local or transient 0-MB scratchpad audio is available for
  /// Solstice transition analysis (even when Audio Cache is disabled).
  Future<SolsticeResolvedAudio?> ensureHeadAudioForSolstice(
    Track track, {
    ResolvedStream? stream,
    Duration wallClockDeadline = const Duration(seconds: 12),
    void Function(SolsticeFetchTelemetry telemetry)? onFetchTelemetry,
    CancelToken? cancelToken,
    int maxHeadBytes = solsticeMaxScratchBytes,
  }) async {
    return resolveAudioForSolstice(
      track,
      stream: stream,
      role: 'next',
      allowScratchpadDownload: true,
      wallClockDeadline: wallClockDeadline,
      onFetchTelemetry: onFetchTelemetry,
      cancelToken: cancelToken,
    );
  }

  /// Resolves any permanent offline file (plain or `.melo`) or cached stream file
  /// for [trackId] by checking the stored DB download path first.
  Future<File?> getCachedFile(String trackId) async {
    final dl = await _downloadsDao.getCompletedDownload(trackId);
    if (dl != null && dl.filePath.isNotEmpty) {
      final file = File(dl.filePath);
      if (await file.exists() && await file.length() > 0) {
        return file;
      }
    }
    final vaultFile = await findVaultFileForTrack(trackId);
    if (vaultFile != null && await vaultFile.exists()) {
      return vaultFile;
    }
    return _findCachedAudioFile(trackId);
  }

  void setProtectedTracks({String? activeTrackId, String? nextTrackId}) {
    _activeTrackId = activeTrackId;
    _nextTrackId = nextTrackId;
  }

  void markCacheAccessed(String trackId) {
    final stem = MeloFormatters.sanitizeFileName(trackId);
    _lruAccessTimes[stem] = DateTime.now();
  }

  // ── Tier 1: StreamCacheLookup & Auto-Cache / Prefetch ──────────────────────

  Future<File?> _findCachedAudioFile(String trackId) async {
    final stem = MeloFormatters.sanitizeFileName(trackId);
    final cacheDir = await getStreamCacheDir();
    if (!await cacheDir.exists()) return null;

    try {
      await for (final entity in cacheDir.list(followLinks: false)) {
        if (entity is! File) continue;
        final name = p.basename(entity.path);
        if (name.endsWith('.part')) continue;
        final base = p.basenameWithoutExtension(name);
        final ext = p.extension(name).replaceFirst('.', '').toLowerCase();
        if (base == stem && _audioExts.contains(ext)) {
          return entity;
        }
      }
    } catch (_) {
      return null;
    }
    return null;
  }

  @override
  Future<ResolvedStream?> getCachedStream(String trackId) async {
    final file = await _findCachedAudioFile(trackId);
    if (file == null || !await file.exists()) return null;
    final len = await file.length();
    if (len <= 0) return null;

    markCacheAccessed(trackId);
    try {
      await file.setLastModified(DateTime.now());
    } catch (_) {}

    final ext = p.extension(file.path).replaceFirst('.', '').toLowerCase();
    return ResolvedStream(
      uri: file.path,
      isLocal: true,
      format: ext.isEmpty ? 'm4a' : ext,
      bitrateKbps: 160,
      source: 'cache',
      resolvedFromTier: 'tier1_cache',
    );
  }

  Future<String?> getCachedArtworkPath(String trackId) async {
    final indexed = lookupLocalCoverPath(trackId);
    if (indexed != null && indexed.isNotEmpty) {
      final f = File(indexed);
      if (await f.exists() && await f.length() > 0) {
        return indexed;
      }
    }
    final stem = MeloFormatters.sanitizeFileName(trackId);
    final coversDir = await getDownloadsCoversDir();
    final coverFile = File(p.join(coversDir.path, '$stem.jpg'));
    if (await coverFile.exists() && await coverFile.length() > 0) {
      _localCoverPathIndex[trackId] = coverFile.path;
      LocalArtworkIndex.put(trackId, coverFile.path);
      return coverFile.path;
    }
    final cacheArtDir = await getStreamCacheArtworkDir();
    final file = File(p.join(cacheArtDir.path, '$stem.jpg'));
    if (await file.exists() && await file.length() > 0) {
      return file.path;
    }
    final docsArtDir = await getDownloadsArtworkDir();
    final dlFile = File(p.join(docsArtDir.path, '$stem.jpg'));
    if (await dlFile.exists() && await dlFile.length() > 0) {
      _localCoverPathIndex[trackId] = dlFile.path;
      LocalArtworkIndex.put(trackId, dlFile.path);
      return dlFile.path;
    }
    return null;
  }

  Future<void> cancelBackgroundCache(String trackId) async {
    final token = _activeCacheTokens.remove(trackId);
    if (token != null && !token.isCancelled) {
      token.cancel('Skipped');
    }
  }

  /// Removes any Tier 1 `stream_cache/` audio file (and `.part` leftover) for
  /// [track] and cancels any active background cache write so downloaded tracks
  /// are never double-stored or double-counted in Audio cache.
  Future<void> _removeStreamCacheCopyForTrack(Track track) async {
    final activeToken = _activeCacheTokens.remove(track.id);
    if (activeToken != null && !activeToken.isCancelled) {
      activeToken.cancel('Track downloaded');
    }
    final stem = MeloFormatters.sanitizeFileName(track.id);
    _lruAccessTimes.remove(stem);
    final targetNormKey = LocalAudioIndex.normalizedKey(
      track.title,
      track.artist,
    );
    Map<String, Track> tracksByStem = const <String, Track>{};
    if (targetNormKey.isNotEmpty) {
      try {
        final allTracks = await _tracksDao.getAllTracks();
        tracksByStem = <String, Track>{
          for (final tr in allTracks)
            MeloFormatters.sanitizeFileName(tr.id): tr,
        };
      } catch (_) {}
    }
    try {
      final cacheDir = await getStreamCacheDir();
      if (!await cacheDir.exists()) return;
      await for (final entity in cacheDir.list(followLinks: false)) {
        if (entity is! File) continue;
        final name = p.basename(entity.path);
        final isPart = name.endsWith('.part');
        final trimmed = isPart ? name.substring(0, name.length - 5) : name;
        final fileStem = p.basenameWithoutExtension(trimmed);
        final ext = p.extension(trimmed).replaceFirst('.', '').toLowerCase();
        if (!isPart && !_audioExts.contains(ext)) continue;

        var shouldDelete = fileStem == stem;
        if (!shouldDelete && targetNormKey.isNotEmpty) {
          final dbTrack = tracksByStem[fileStem];
          if (dbTrack != null) {
            final dbNorm = LocalAudioIndex.normalizedKey(
              dbTrack.title,
              dbTrack.artist,
            );
            if (dbNorm == targetNormKey) {
              shouldDelete = true;
            }
          }
        }
        if (shouldDelete) {
          await _safeDelete(entity);
          _lruAccessTimes.remove(fileStem);
        }
      }
    } catch (_) {}
  }

  /// Background-caches a remote [stream] into Tier 1 `.part` and renames atomically.
  Future<String?> cacheStreamInBackground(
    Track track,
    ResolvedStream stream,
  ) async {
    if (stream.isLocal) return null;
    if (await getStreamCacheMaxBytes() <= 0) return null;
    if (_activeCacheTokens.containsKey(track.id)) return null;

    if (LocalAudioIndex.hasLocal(track)) {
      return null;
    }
    final existingDl = await _downloadsDao.getCompletedDownload(track.id);
    if (existingDl != null && await File(existingDl.filePath).exists()) {
      return null;
    }
    final existingCache = await _findCachedAudioFile(track.id);
    if (existingCache != null) {
      markCacheAccessed(track.id);
      return existingCache.path;
    }

    final stem = MeloFormatters.sanitizeFileName(track.id);
    // Keep container extension consistent (e.g. YouTube WebM-wrapped Opus -> `.webm`).
    final ext = _resolveScratchExtension(stream);
    final cacheDir = await getStreamCacheDir();
    final finalFile = File(p.join(cacheDir.path, '$stem.$ext'));
    final partFile = File(p.join(cacheDir.path, '$stem.$ext.part'));

    final cancelToken = CancelToken();
    _activeCacheTokens[track.id] = cancelToken;

    try {
      await _downloadToFile(
        url: stream.uri,
        headers: stream.headers,
        partFile: partFile,
        cancelToken: cancelToken,
        append: false,
      );

      if (cancelToken.isCancelled || !await partFile.exists()) {
        await _safeDelete(partFile);
        return null;
      }

      final bytesWritten = await partFile.length();
      if (bytesWritten <= 0) {
        await _safeDelete(partFile);
        return null;
      }

      await evictLruIfNeeded(incomingBytes: bytesWritten);

      if (await finalFile.exists()) {
        await _safeDelete(finalFile);
      }
      await partFile.rename(finalFile.path);
      _lruAccessTimes[stem] = DateTime.now();

      unawaited(_cacheArtworkBestEffort(track));
      return finalFile.path;
    } catch (_) {
      await _safeDelete(partFile);
      return null;
    } finally {
      _activeCacheTokens.remove(track.id);
    }
  }

  /// Pre-fetches the next queued track into Tier 1 if not already stored locally.
  Future<void> prefetchTrack(Track track) async {
    if (_isOfflineMode()) return;
    if (_activePrefetches.contains(track.id)) return;
    if (LocalAudioIndex.hasLocal(track)) return;
    if (await _findCachedAudioFile(track.id) != null) return;
    final completed = await _downloadsDao.getCompletedDownload(track.id);
    if (completed != null && await File(completed.filePath).exists()) return;

    _activePrefetches.add(track.id);
    try {
      final resolved = await _resolveForDownload(
        track,
        forceRefresh: false,
        excludedSources: const <String>{},
      );
      if (resolved == null || resolved.isLocal) return;
      await cacheStreamInBackground(track, resolved);
    } catch (_) {
      // Prefetch failures are completely silent
    } finally {
      _activePrefetches.remove(track.id);
    }
  }

  Future<int> getStreamCacheMaxBytes() async {
    final mb = await _settingsDao.getIntSetting(
      AppConstants.settingStreamCacheMaxMb,
      defaultValue: 200,
    );
    if (mb <= 0) return 0;
    return mb.clamp(1, 8192) * AppConstants.bytesPerMb;
  }

  Future<int> getStreamCacheSizeBytes() async {
    final cacheDir = await getStreamCacheDir();
    if (!await cacheDir.exists()) return 0;
    var sum = 0;
    await for (final entity in cacheDir.list(followLinks: false)) {
      if (entity is! File) continue;
      if (p.basename(entity.path).endsWith('.part')) continue;
      try {
        sum += await entity.length();
      } catch (_) {}
    }
    return sum;
  }

  /// Evicts oldest cached files until `totalBytes + incomingBytes <= maxBytes`,
  /// strictly protecting `activeTrackId` and `nextTrackId`.
  Future<void> evictLruIfNeeded({int incomingBytes = 0}) async {
    final maxBytes = await getStreamCacheMaxBytes();
    final cacheDir = await getStreamCacheDir();
    if (!await cacheDir.exists()) return;
    if (maxBytes <= 0) {
      await clearStreamCache();
      return;
    }

    final protectedStems = <String>{};
    if (_activeTrackId != null) {
      protectedStems.add(MeloFormatters.sanitizeFileName(_activeTrackId!));
    }
    if (_nextTrackId != null) {
      protectedStems.add(MeloFormatters.sanitizeFileName(_nextTrackId!));
    }

    final entries = <_CacheFileEntry>[];
    var totalBytes = 0;

    await for (final entity in cacheDir.list(followLinks: false)) {
      if (entity is! File) continue;
      final name = p.basename(entity.path);
      if (name.endsWith('.part')) {
        // Delete orphaned .part files not tied to an active cache transfer
        final targetStem = p.basenameWithoutExtension(
          name.substring(0, name.length - 5),
        );
        final isActive = _activeCacheTokens.keys.any(
          (id) => MeloFormatters.sanitizeFileName(id) == targetStem,
        );
        if (!isActive) {
          await _safeDelete(entity);
        }
        continue;
      }

      try {
        final stat = await entity.stat();
        final stem = p.basenameWithoutExtension(name);
        final recordedAccess = _lruAccessTimes[stem];
        final effectiveAccess = recordedAccess ?? stat.modified;
        totalBytes += stat.size;
        entries.add(
          _CacheFileEntry(
            file: entity,
            stem: stem,
            sizeBytes: stat.size,
            lastAccessed: effectiveAccess,
          ),
        );
      } catch (_) {}
    }

    if (totalBytes + incomingBytes <= maxBytes) return;

    // Sort oldest-accessed first.
    entries.sort((a, b) => a.lastAccessed.compareTo(b.lastAccessed));

    // Protect first 4 MiB head-span cached entries (up to `_headBudgetBytes`)
    // from premature eviction so track openings remain instant until larger
    // entries are reclaimed first.
    final headProtected = <_CacheFileEntry>[];
    final regularEvictable = <_CacheFileEntry>[];
    var protectedHeadBytes = 0;

    for (final entry in entries.reversed) {
      if (protectedStems.contains(entry.stem)) continue;
      if (entry.sizeBytes <= _headSpanProtectionBytes &&
          protectedHeadBytes + entry.sizeBytes <= _headBudgetBytes) {
        headProtected.add(entry);
        protectedHeadBytes += entry.sizeBytes;
      } else {
        regularEvictable.add(entry);
      }
    }

    // Re-order both buckets oldest-first for LRU eviction.
    final orderedRegular = regularEvictable.reversed.toList(growable: false);
    final orderedHeads = headProtected.reversed.toList(growable: false);

    for (final entry in orderedRegular) {
      if (totalBytes + incomingBytes <= maxBytes) break;
      if (await _safeDelete(entry.file)) {
        totalBytes -= entry.sizeBytes;
        _lruAccessTimes.remove(entry.stem);
      }
    }

    for (final entry in orderedHeads) {
      if (totalBytes + incomingBytes <= maxBytes) break;
      if (await _safeDelete(entry.file)) {
        totalBytes -= entry.sizeBytes;
        _lruAccessTimes.remove(entry.stem);
      }
    }
  }

  Future<void> clearStreamCache({bool keepProtected = false}) async {
    for (final token in _activeCacheTokens.values) {
      if (!token.isCancelled) token.cancel('Cache cleared');
    }
    _activeCacheTokens.clear();

    final protectedStems = <String>{};
    if (keepProtected) {
      if (_activeTrackId != null) {
        protectedStems.add(MeloFormatters.sanitizeFileName(_activeTrackId!));
      }
      if (_nextTrackId != null) {
        protectedStems.add(MeloFormatters.sanitizeFileName(_nextTrackId!));
      }
    }

    final cacheDir = await getStreamCacheDir();
    if (await cacheDir.exists()) {
      await for (final entity in cacheDir.list(followLinks: false)) {
        if (entity is File) {
          final stem = p.basenameWithoutExtension(p.basename(entity.path));
          if (keepProtected && protectedStems.contains(stem)) continue;
          await _safeDelete(entity);
        }
      }
    }
    if (!keepProtected) {
      _lruAccessTimes.clear();
      final artDir = await getStreamCacheArtworkDir();
      if (await artDir.exists()) {
        await for (final entity in artDir.list(followLinks: false)) {
          if (entity is File) await _safeDelete(entity);
        }
      }
    }
  }

  // ── Tier 2: Permanent Offline Vault & Concurrency-Capped Queue ─────────────

  /// Enqueues [track] for Tier 2 permanent storage (max 2 concurrent workers).
  /// When [preferredStream] is supplied, downloads directly from that chosen
  /// source without re-resolving or falling back through the default waterfall.
  Future<DownloadEnqueueResult> enqueueDownload(
    Track track, {
    AudioQualityPreset? quality,
    ResolvedStream? preferredStream,
  }) async {
    // Low storage guard (< 200 MB)
    final freeSpace = await _freeSpaceBytesProvider?.call();
    if (freeSpace != null &&
        freeSpace < AppConstants.minFreeSpaceForDownloadBytes) {
      return const DownloadEnqueueResult(
        accepted: false,
        notice: AppConstants.copyLowStorageNotice,
      );
    }

    await _tracksDao.upsertTrack(track);

    final existing = await _downloadsDao.getCompletedDownload(track.id);
    if (existing != null && await File(existing.filePath).exists()) {
      return const DownloadEnqueueResult(
        accepted: true,
        alreadyCompleted: true,
      );
    }

    // Zero-redownload shortcut: promote Tier 1 cached stream directly to Tier 2
    // unless the user explicitly chose a specific download source stream.
    final cachedFile = preferredStream == null
        ? await _findCachedAudioFile(track.id)
        : null;
    if (cachedFile != null && await cachedFile.exists()) {
      final len = await cachedFile.length();
      if (len > 0) {
        final stem = MeloFormatters.sanitizeFileName(track.id);
        final ext = p
            .extension(cachedFile.path)
            .replaceFirst('.', '')
            .toLowerCase();
        final audioDir = await getDownloadsAudioDir();
        final plainDest = File(p.join(audioDir.path, '$stem.$ext'));

        await _moveFileSafely(cachedFile, plainDest);
        final finalized = await _finalizeStoredAudioFile(
          track: track,
          plainAudioFile: plainDest,
          format: ext.isEmpty ? 'm4a' : ext,
        );
        final artPath = await _persistOfflineArtwork(track);
        unawaited(_persistOfflineLyrics(track));

        await _downloadsDao.upsertDownload(
          DownloadItem(
            trackId: track.id,
            filePath: finalized.storedFile.path,
            artworkPath: artPath,
            format: finalized.format,
            sizeBytes: finalized.payloadSizeBytes,
            status: DownloadStatus.completed,
            progress: 1.0,
            downloadedAt: DateTime.now(),
          ),
        );
        LocalAudioIndex.put(
          track.id,
          finalized.storedFile.path,
          title: track.title,
          artist: track.artist,
        );
        if (artPath != null && artPath.isNotEmpty) {
          _localCoverPathIndex[track.id] = artPath;
          LocalArtworkIndex.put(
            track.id,
            artPath,
            title: track.title,
            artist: track.artist,
          );
        }
        await _tracksDao.upsertTrack(
          track.copyWith(localPath: finalized.storedFile.path),
        );
        await _upsertLibraryManifestEntry(
          track: track,
          filename: p.basename(finalized.storedFile.path),
          codec: finalized.format,
        );
        await _removeStreamCacheCopyForTrack(track);
        return const DownloadEnqueueResult(
          accepted: true,
          movedFromCache: true,
        );
      }
    }

    if (_activeDownloadIds.contains(track.id) ||
        _downloadQueue.any((j) => j.track.id == track.id)) {
      return const DownloadEnqueueResult(accepted: true);
    }

    _pausedDownloadIds.remove(track.id);
    final stem = MeloFormatters.sanitizeFileName(track.id);
    final audioDir = await getDownloadsAudioDir();
    final placeholderPath = p.join(audioDir.path, '$stem.m4a');

    await _downloadsDao.upsertDownload(
      DownloadItem(
        trackId: track.id,
        filePath: placeholderPath,
        format: 'm4a',
        sizeBytes: 0,
        status: DownloadStatus.queued,
        progress: 0.0,
        downloadedAt: DateTime.now(),
      ),
    );

    final job = _QueuedDownloadJob(
      track: track,
      quality: quality,
      preferredStream: preferredStream,
    );
    _pausedOrQueuedJobs[track.id] = job;
    _downloadQueue.add(job);
    _pumpQueue();

    return const DownloadEnqueueResult(accepted: true);
  }

  Future<void> pauseDownload(String trackId) async {
    _pausedDownloadIds.add(trackId);
    _downloadQueue.removeWhere((j) => j.track.id == trackId);
    final token = _activeDownloadTokens[trackId];
    if (token != null && !token.isCancelled) {
      token.cancel('Paused');
    }
    final existing = await _downloadsDao.getDownload(trackId);
    if (existing != null && !existing.isCompleted) {
      await _downloadsDao.updateProgress(
        trackId: trackId,
        status: DownloadStatus.paused,
        progress: existing.progress,
      );
    }
  }

  Future<void> resumeDownload(String trackId) async {
    _pausedDownloadIds.remove(trackId);
    if (_activeDownloadIds.contains(trackId) ||
        _downloadQueue.any((j) => j.track.id == trackId)) {
      return;
    }
    final savedJob = _pausedOrQueuedJobs[trackId];
    final track = savedJob?.track ?? await _tracksDao.getTrackById(trackId);
    if (track == null) return;

    final existing = await _downloadsDao.getDownload(trackId);
    await _downloadsDao.updateProgress(
      trackId: trackId,
      status: DownloadStatus.queued,
      progress: existing?.progress ?? 0.0,
    );

    _downloadQueue.add(savedJob ?? _QueuedDownloadJob(track: track));
    _pumpQueue();
  }

  /// Single atomic batch enqueue for 50–500 playlist/album tracks.
  /// Filters already-downloaded IDs in memory (`O(1)`), inserts all pending rows
  /// inside ONE SQLite transaction, and processes via the bounded 2-worker pool.
  Future<int> enqueueBatchDownloads(
    List<Track> tracks, {
    AudioQualityPreset? quality,
    AudioSourcePreference? preferredSource,
  }) async {
    if (tracks.isEmpty) return 0;
    final freeSpace = await _freeSpaceBytesProvider?.call();
    if (freeSpace != null &&
        freeSpace < AppConstants.minFreeSpaceForDownloadBytes) {
      if (!_noticeController.isClosed) {
        _noticeController.add(AppConstants.copyLowStorageNotice);
      }
      return 0;
    }

    final existingRows = await _downloadsDao.getAllDownloads();
    final completedIds = <String>{
      for (final d in existingRows)
        if (d.status == DownloadStatus.completed) d.trackId,
    };

    final pendingTracks = <Track>[];
    final seenIds = <String>{};
    for (final track in tracks) {
      if (track.source == 'local') continue;
      if (!seenIds.add(track.id)) continue;
      if (completedIds.contains(track.id)) continue;
      if (_activeDownloadIds.contains(track.id) ||
          _downloadQueue.any((j) => j.track.id == track.id)) {
        continue;
      }
      pendingTracks.add(track);
    }
    if (pendingTracks.isEmpty) return 0;

    await _tracksDao.upsertTracks(pendingTracks);
    final audioDir = await getDownloadsAudioDir();
    final now = DateTime.now();
    final batchItems = <DownloadItem>[];

    for (final track in pendingTracks) {
      _pausedDownloadIds.remove(track.id);
      final stem = MeloFormatters.sanitizeFileName(track.id);
      final item = DownloadItem(
        trackId: track.id,
        filePath: p.join(audioDir.path, '$stem.m4a'),
        format: 'm4a',
        sizeBytes: 0,
        status: DownloadStatus.queued,
        progress: 0.0,
        downloadedAt: now,
      );
      batchItems.add(item);
      final job = _QueuedDownloadJob(
        track: track,
        quality: quality,
        preferredSource: preferredSource,
      );
      _pausedOrQueuedJobs[track.id] = job;
      _downloadQueue.add(job);
    }

    await _downloadsDao.upsertDownloadsBatch(batchItems);
    for (final item in batchItems) {
      _emitTrackDownloadState(item, item.trackId);
    }
    _pumpQueue();
    return pendingTracks.length;
  }

  /// Removes a single downloaded song, deletes its audio + cover + lyrics files,
  /// removes its DB row, and updates the in-memory artwork index immediately.
  Future<void> cancelDownload(String trackId) async {
    _pausedDownloadIds.remove(trackId);
    _pausedOrQueuedJobs.remove(trackId);
    _downloadQueue.removeWhere((j) => j.track.id == trackId);

    final token = _activeDownloadTokens[trackId];
    if (token != null && !token.isCancelled) {
      token.cancel('Cancelled');
    }

    await _deleteFilesForTrack(trackId);
    await _downloadsDao.deleteDownload(trackId);
    _localCoverPathIndex.remove(trackId);
    LocalAudioIndex.remove(trackId);
    LocalArtworkIndex.remove(trackId);
    _emitTrackDownloadState(null, trackId);
  }

  Future<void> deleteDownload(String trackId) => cancelDownload(trackId);

  int get activeDownloadCount => _activeDownloadIds.length;
  int get queuedDownloadCount => _downloadQueue.length;

  /// Waits until all queued and active Tier 2 downloads have settled.
  Future<void> waitForIdleDownloads() {
    if (_activeDownloadIds.isEmpty && _downloadQueue.isEmpty) {
      return Future.value();
    }
    final completer = Completer<void>();
    _idleWaiters.add(completer);
    return completer.future;
  }

  void _pumpQueue() {
    while (_activeDownloadIds.length < AppConstants.maxConcurrentDownloads &&
        _downloadQueue.isNotEmpty) {
      final job = _downloadQueue.removeFirst();
      final trackId = job.track.id;
      if (_pausedDownloadIds.contains(trackId)) continue;
      _activeDownloadIds.add(trackId);
      unawaited(_runDownloadWorker(job));
    }
    _notifyIdleIfDone();
  }

  void _notifyIdleIfDone() {
    if (_activeDownloadIds.isEmpty && _downloadQueue.isEmpty) {
      final waiters = List<Completer<void>>.from(_idleWaiters);
      _idleWaiters.clear();
      for (final c in waiters) {
        if (!c.isCompleted) c.complete();
      }
    }
  }

  Future<void> _runDownloadWorker(_QueuedDownloadJob job) async {
    final track = job.track;
    final token = CancelToken();
    _activeDownloadTokens[track.id] = token;

    File? partFile;
    try {
      final existingRow = await _downloadsDao.getDownload(track.id);
      if (existingRow != null) {
        _emitTrackDownloadState(
          existingRow.copyWith(status: DownloadStatus.downloading),
          track.id,
        );
      }
      await _downloadsDao.updateProgress(
        trackId: track.id,
        status: DownloadStatus.downloading,
        progress: existingRow?.progress ?? 0.0,
      );

      final downloadQuality =
          job.quality ?? await _getPreferredDownloadQuality();
      final excludedSources = <String>{};
      ResolvedStream? resolved =
          job.preferredStream ??
          await (_resolveForDownloadWithSource != null
              ? _resolveForDownloadWithSource(
                  track,
                  qualityOverride: downloadQuality,
                  sourceOverride: job.preferredSource,
                  forceRefresh: false,
                  excludedSources: excludedSources,
                  cancelToken: token,
                )
              : _resolveForDownload(
                  track,
                  qualityOverride: downloadQuality,
                  forceRefresh: false,
                  excludedSources: excludedSources,
                  cancelToken: token,
                ));

      if (resolved == null) {
        if (!_pausedDownloadIds.contains(track.id)) {
          await _downloadsDao.updateProgress(
            trackId: track.id,
            status: DownloadStatus.failed,
            progress: existingRow?.progress ?? 0.0,
          );
          _emitDownloadUnavailableNotice();
        }
        return;
      }

      File? completedDestFile;
      String? completedExt;

      for (var attempt = 0; attempt < 2; attempt++) {
        final activeStream = resolved!;
        if (kDebugMode) {
          debugPrint(
            '[CacheManager] Download attempt=${attempt + 1} trackId=${track.id} source=${activeStream.source} format=${activeStream.format} isLocal=${activeStream.isLocal}',
          );
        }

        final stem = MeloFormatters.sanitizeFileName(track.id);
        final ext = _sanitizeExtension(activeStream.format);
        final audioDir = await getDownloadsAudioDir();
        final destFile = File(p.join(audioDir.path, '$stem.$ext'));
        partFile = File(p.join(audioDir.path, '$stem.$ext.part'));

        if (activeStream.isLocal) {
          final src = File(activeStream.uri);
          if (!await src.exists()) {
            await _downloadsDao.updateProgress(
              trackId: track.id,
              status: DownloadStatus.failed,
              progress: 0.0,
            );
            _emitDownloadUnavailableNotice();
            return;
          }
          await src.copy(destFile.path);
          completedDestFile = destFile;
          completedExt = ext;
          break;
        }

        try {
          var lastProgressUpdate = DateTime.fromMillisecondsSinceEpoch(0);
          var lastReportedProgress = -1.0;

          await _downloadAudioRemote(
            url: activeStream.uri,
            headers: activeStream.headers,
            partFile: partFile,
            cancelToken: token,
            trackId: track.id,
            source: activeStream.source,
            onProgress: (received, total) async {
              if (total <= 0) return;
              final ratio = (received / total).clamp(0.0, 0.99);
              final now = DateTime.now();
              if (now.difference(lastProgressUpdate).inMilliseconds >= 200 ||
                  (ratio - lastReportedProgress).abs() >= 0.02) {
                lastProgressUpdate = now;
                lastReportedProgress = ratio;
                _emitTrackDownloadState(
                  DownloadItem(
                    trackId: track.id,
                    filePath: destFile.path,
                    format: ext,
                    sizeBytes: total,
                    status: DownloadStatus.downloading,
                    progress: ratio,
                    downloadedAt: now,
                  ),
                  track.id,
                );
                await _downloadsDao.updateProgress(
                  trackId: track.id,
                  status: DownloadStatus.downloading,
                  progress: ratio,
                  sizeBytes: total,
                );
              }
            },
          );

          if (token.isCancelled || _pausedDownloadIds.contains(track.id)) {
            return;
          }

          if (await destFile.exists()) {
            await _safeDelete(destFile);
          }
          await partFile.rename(destFile.path);
          await _safeDelete(File('${partFile.path}.meta'));
          completedDestFile = destFile;
          completedExt = ext;
          break;
        } catch (error) {
          if (error is DioException && CancelToken.isCancel(error)) {
            rethrow;
          }
          if (token.isCancelled || _pausedDownloadIds.contains(track.id)) {
            return;
          }

          if (kDebugMode) {
            final status = error is DioException
                ? error.response?.statusCode
                : null;
            debugPrint(
              '[CacheManager] Download failed trackId=${track.id} source=${activeStream.source} status=$status error=$error',
            );
          }

          if (attempt == 0 &&
              job.preferredStream == null &&
              _shouldFallbackDownload(error)) {
            _addExcludedDownloadSource(excludedSources, activeStream.source);
            await _safeDelete(partFile);
            await _safeDelete(File('${partFile.path}.meta'));

            resolved = await _resolveForDownload(
              track,
              qualityOverride: downloadQuality,
              forceRefresh: true,
              excludedSources: Set<String>.unmodifiable(excludedSources),
              cancelToken: token,
            );
            if (resolved != null) {
              continue;
            }
          }
          rethrow;
        }
      }

      if (completedDestFile == null || completedExt == null) {
        if (!_pausedDownloadIds.contains(track.id)) {
          await _downloadsDao.updateProgress(
            trackId: track.id,
            status: DownloadStatus.failed,
            progress: existingRow?.progress ?? 0.0,
          );
          _emitDownloadUnavailableNotice();
        }
        return;
      }

      final finalized = await _finalizeStoredAudioFile(
        track: track,
        plainAudioFile: completedDestFile,
        format: completedExt,
      );
      final artPath = await _persistOfflineArtwork(track);
      unawaited(_persistOfflineLyrics(track));

      final completedItem = DownloadItem(
        trackId: track.id,
        filePath: finalized.storedFile.path,
        artworkPath: artPath,
        format: finalized.format,
        sizeBytes: finalized.payloadSizeBytes,
        status: DownloadStatus.completed,
        progress: 1.0,
        downloadedAt: DateTime.now(),
      );
      await _downloadsDao.upsertDownload(completedItem);
      LocalAudioIndex.put(
        track.id,
        finalized.storedFile.path,
        title: track.title,
        artist: track.artist,
      );
      if (artPath != null && artPath.isNotEmpty) {
        _localCoverPathIndex[track.id] = artPath;
        LocalArtworkIndex.put(
          track.id,
          artPath,
          title: track.title,
          artist: track.artist,
        );
      }
      _emitTrackDownloadState(completedItem, track.id);
      await _tracksDao.upsertTrack(
        track.copyWith(localPath: finalized.storedFile.path),
      );
      await _upsertLibraryManifestEntry(
        track: track,
        filename: p.basename(finalized.storedFile.path),
        codec: finalized.format,
      );
      await _removeStreamCacheCopyForTrack(track);
      _pausedOrQueuedJobs.remove(track.id);
    } on DioException catch (e) {
      if (CancelToken.isCancel(e) || _pausedDownloadIds.contains(track.id)) {
        return;
      }
      final prev = await _downloadsDao.getDownload(track.id);
      if (prev != null && !prev.isCompleted) {
        await _downloadsDao.updateProgress(
          trackId: track.id,
          status: DownloadStatus.failed,
          progress: prev.progress,
        );
      }
      _emitDownloadUnavailableNotice();
    } catch (_) {
      if (!_pausedDownloadIds.contains(track.id)) {
        final prev = await _downloadsDao.getDownload(track.id);
        if (prev != null && !prev.isCompleted) {
          await _downloadsDao.updateProgress(
            trackId: track.id,
            status: DownloadStatus.failed,
            progress: prev.progress,
          );
        }
        _emitDownloadUnavailableNotice();
      }
    } finally {
      _activeDownloadTokens.remove(track.id);
      _activeDownloadIds.remove(track.id);
      _pumpQueue();
    }
  }

  void _emitDownloadUnavailableNotice() {
    if (!_noticeController.isClosed) {
      _noticeController.add(AppConstants.copyDownloadUnavailable);
    }
  }

  bool _shouldFallbackDownload(Object error) {
    if (error is DioException) {
      final code = error.response?.statusCode;
      if (code == 401 || code == 403 || code == 404 || code == 410) {
        return true;
      }
      if (error.type == DioExceptionType.badResponse ||
          error.type == DioExceptionType.connectionError) {
        return true;
      }
    }
    final text = error.toString().toLowerCase();
    return text.contains('401') ||
        text.contains('403') ||
        text.contains('404') ||
        text.contains('410');
  }

  void _addExcludedDownloadSource(Set<String> excluded, String source) {
    excluded.add(source);
    if (source == 'addon' || source == 'lossless_addon') {
      excluded.add('addon');
      excluded.add('lossless_addon');
      _onAddonUnavailable?.call();
    }
  }

  Future<AudioQualityPreset> _getPreferredDownloadQuality() async {
    final raw = await _settingsDao.getSetting(
      AppConstants.settingDownloadQuality,
    );
    return AudioQualityPreset.fromString(
      raw ?? AudioQualityPreset.high.storageKey,
    );
  }

  static const int parallelThresholdBytes = 2 * 1024 * 1024; // 2 MB
  static const int parallelChunkSizeBytes = 1536 * 1024; // 1.5 MB
  static const int parallelMaxWorkers = 4;
  static final RegExp _contentRangeTotalRegex = RegExp(
    r'bytes\s+\d+-\d+/(\d+)',
    caseSensitive: false,
  );

  bool _isYouTubeAudioStream(String url, String? source) {
    if (source == 'youtube') return true;
    final host = Uri.tryParse(url)?.host.toLowerCase() ?? '';
    return host.contains('googlevideo.com');
  }

  Future<void> _downloadAudioRemote({
    required String url,
    required Map<String, String> headers,
    required File partFile,
    required CancelToken cancelToken,
    required String trackId,
    String? source,
    Future<void> Function(int received, int total)? onProgress,
  }) async {
    final metaFile = File('${partFile.path}.meta');
    final useYouTubeRanged = _isYouTubeAudioStream(url, source);

    if (useYouTubeRanged && await metaFile.exists()) {
      await _safeDelete(metaFile);
      await _safeDelete(partFile);
    }

    // If a single-stream `.part` already exists without chunk metadata, resume it directly.
    if (await partFile.exists() && !await metaFile.exists()) {
      final existingBytes = await partFile.length();
      if (existingBytes > 0) {
        await _downloadToFile(
          url: url,
          headers: headers,
          partFile: partFile,
          cancelToken: cancelToken,
          source: source,
          append: true,
          resumeOffset: existingBytes,
          onProgress: onProgress,
        );
        return;
      }
    }

    if (useYouTubeRanged) {
      var ytRangedOk = false;
      try {
        ytRangedOk = await _downloadYouTubeRanged(
          url: url,
          headers: headers,
          partFile: partFile,
          cancelToken: cancelToken,
          onProgress: onProgress,
        );
      } on DioException catch (error) {
        if (CancelToken.isCancel(error)) rethrow;
        if (cancelToken.isCancelled || _pausedDownloadIds.contains(trackId)) {
          return;
        }
        if (kDebugMode) {
          debugPrint(
            '[CacheManager] YouTube &range= download failed trackId=$trackId status=${error.response?.statusCode} error=$error — falling back to single stream',
          );
        }
        ytRangedOk = false;
      } catch (error) {
        if (cancelToken.isCancelled || _pausedDownloadIds.contains(trackId)) {
          return;
        }
        if (kDebugMode) {
          debugPrint(
            '[CacheManager] YouTube &range= download failed trackId=$trackId error=$error — falling back to single stream',
          );
        }
        ytRangedOk = false;
      }

      if (ytRangedOk ||
          cancelToken.isCancelled ||
          _pausedDownloadIds.contains(trackId)) {
        return;
      }
      await _safeDelete(metaFile);
      await _safeDelete(partFile);
    } else {
      final probe = await _probeRangeCapability(
        url: url,
        headers: headers,
        cancelToken: cancelToken,
      );
      if (cancelToken.isCancelled) return;

      if (probe.supportsRanges && probe.totalBytes >= parallelThresholdBytes) {
        var parallelOk = false;
        try {
          parallelOk = await _downloadParallelRanges(
            url: url,
            headers: headers,
            partFile: partFile,
            metaFile: metaFile,
            totalBytes: probe.totalBytes,
            cancelToken: cancelToken,
            onProgress: onProgress,
          );
        } on DioException catch (error) {
          if (CancelToken.isCancel(error)) rethrow;
          if (cancelToken.isCancelled || _pausedDownloadIds.contains(trackId)) {
            return;
          }
          if (kDebugMode) {
            debugPrint(
              '[CacheManager] Parallel chunk download failed trackId=$trackId source=$source status=${error.response?.statusCode} error=$error — falling back to single stream',
            );
          }
          parallelOk = false;
        } catch (error) {
          if (cancelToken.isCancelled || _pausedDownloadIds.contains(trackId)) {
            return;
          }
          if (kDebugMode) {
            debugPrint(
              '[CacheManager] Parallel chunk download failed trackId=$trackId source=$source error=$error — falling back to single stream',
            );
          }
          parallelOk = false;
        }

        if (parallelOk ||
            cancelToken.isCancelled ||
            _pausedDownloadIds.contains(trackId)) {
          return;
        }
        // Server rejected partial chunk or chunk worker failed: clean sidecar and fall back.
        await _safeDelete(metaFile);
        await _safeDelete(partFile);
      }
    }

    var existingBytes = 0;
    if (await partFile.exists() && !await metaFile.exists()) {
      existingBytes = await partFile.length();
    } else if (await metaFile.exists()) {
      await _safeDelete(metaFile);
      await _safeDelete(partFile);
    }

    await _downloadToFile(
      url: url,
      headers: headers,
      partFile: partFile,
      cancelToken: cancelToken,
      source: source,
      append: existingBytes > 0,
      resumeOffset: existingBytes,
      onProgress: onProgress,
    );
  }

  Future<_RangeProbeResult> _probeRangeCapability({
    required String url,
    required Map<String, String> headers,
    required CancelToken cancelToken,
  }) async {
    // 1. Lightweight HEAD probe
    try {
      final headResp = await _dio.head<void>(
        url,
        cancelToken: cancelToken,
        options: Options(
          headers: headers,
          receiveTimeout: const Duration(seconds: 5),
          validateStatus: (status) => status != null && status < 500,
        ),
      );
      final code = headResp.statusCode ?? 0;
      if (code >= 200 && code < 300) {
        final acceptRanges = (headResp.headers.value('accept-ranges') ?? '')
            .toLowerCase();
        final contentLength =
            int.tryParse(
              headResp.headers.value(Headers.contentLengthHeader) ?? '',
            ) ??
            -1;
        if (acceptRanges.contains('bytes') && contentLength > 0) {
          return _RangeProbeResult(
            supportsRanges: true,
            totalBytes: contentLength,
          );
        }
        if (acceptRanges == 'none' && contentLength > 0) {
          return _RangeProbeResult(
            supportsRanges: false,
            totalBytes: contentLength,
          );
        }
      }
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) rethrow;
    } catch (_) {}

    if (cancelToken.isCancelled) {
      return const _RangeProbeResult(supportsRanges: false, totalBytes: -1);
    }

    // 2. Fallback 1-byte Range GET probe (HTTP 206 + Content-Range)
    try {
      final probeHeaders = Map<String, String>.from(headers)
        ..['Range'] = 'bytes=0-0';
      final getResp = await _dio.get<ResponseBody>(
        url,
        cancelToken: cancelToken,
        options: Options(
          responseType: ResponseType.stream,
          headers: probeHeaders,
          receiveTimeout: const Duration(seconds: 5),
          validateStatus: (status) => status != null && status < 500,
        ),
      );

      try {
        final sub = getResp.data?.stream.listen((_) {});
        await sub?.cancel();
      } catch (_) {}

      final code = getResp.statusCode ?? 0;
      if (code == 206) {
        final contentRange = getResp.headers.value('content-range') ?? '';
        final match = _contentRangeTotalRegex.firstMatch(contentRange);
        final total = int.tryParse(match?.group(1) ?? '') ?? -1;
        if (total > 0) {
          return _RangeProbeResult(supportsRanges: true, totalBytes: total);
        }
      }
      final fallbackLen =
          int.tryParse(
            getResp.headers.value(Headers.contentLengthHeader) ?? '',
          ) ??
          -1;
      return _RangeProbeResult(supportsRanges: false, totalBytes: fallbackLen);
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) rethrow;
      return const _RangeProbeResult(supportsRanges: false, totalBytes: -1);
    } catch (_) {
      return const _RangeProbeResult(supportsRanges: false, totalBytes: -1);
    }
  }

  Future<bool> _downloadParallelRanges({
    required String url,
    required Map<String, String> headers,
    required File partFile,
    required File metaFile,
    required int totalBytes,
    required CancelToken cancelToken,
    Future<void> Function(int received, int total)? onProgress,
  }) async {
    final chunks = <_ChunkSpec>[];
    var offset = 0;
    var index = 0;
    while (offset < totalBytes) {
      final end = math.min(offset + parallelChunkSizeBytes - 1, totalBytes - 1);
      chunks.add(_ChunkSpec(index: index++, start: offset, end: end));
      offset = end + 1;
    }

    final completedSet = <int>{};
    if (await partFile.exists() && await metaFile.exists()) {
      try {
        final rawMeta = jsonDecode(await metaFile.readAsString());
        if (rawMeta is Map &&
            (rawMeta['totalBytes'] as num?)?.toInt() == totalBytes &&
            (rawMeta['chunkSize'] as num?)?.toInt() == parallelChunkSizeBytes) {
          final rawCompleted =
              rawMeta['completedChunks'] as List<dynamic>? ?? const [];
          for (final item in rawCompleted) {
            final idx = (item as num?)?.toInt();
            if (idx != null && idx >= 0 && idx < chunks.length) {
              completedSet.add(idx);
            }
          }
        }
      } catch (_) {
        completedSet.clear();
      }
    }

    // Open `.part` with FileMode.write + pre-allocate exact byte size so
    // RandomAccessFile.setPosition writes cleanly at exact offsets on both POSIX & Windows.
    RandomAccessFile raf;
    if (completedSet.isNotEmpty && await partFile.exists()) {
      final backupFile = File('${partFile.path}.bak');
      if (await backupFile.exists()) {
        await _safeDelete(backupFile);
      }
      await partFile.rename(backupFile.path);
      raf = await partFile.open(mode: FileMode.write);
      await raf.truncate(totalBytes);

      final srcRaf = await backupFile.open(mode: FileMode.read);
      try {
        const copyBufSize = 256 * 1024;
        for (final idx in completedSet) {
          final spec = chunks[idx];
          var pos = spec.start;
          final limitEnd = spec.end;
          await srcRaf.setPosition(pos);
          await raf.setPosition(pos);
          while (pos <= limitEnd) {
            final toRead = math.min(copyBufSize, limitEnd - pos + 1);
            final bytes = await srcRaf.read(toRead);
            if (bytes.isEmpty) {
              throw StateError('Truncated backup chunk $idx');
            }
            await raf.writeFrom(bytes);
            pos += bytes.length;
          }
        }
      } catch (_) {
        completedSet.clear();
      } finally {
        await srcRaf.close();
        await _safeDelete(backupFile);
      }
    } else {
      raf = await partFile.open(mode: FileMode.write);
      await raf.truncate(totalBytes);
    }

    Future<void> writeMeta() async {
      final sorted = completedSet.toList()..sort();
      await metaFile.writeAsString(
        jsonEncode({
          'totalBytes': totalBytes,
          'chunkSize': parallelChunkSizeBytes,
          'completedChunks': sorted,
        }),
        flush: true,
      );
    }

    await writeMeta();

    final completedBytes = completedSet.fold<int>(
      0,
      (sum, idx) => sum + chunks[idx].length,
    );
    final activeChunkBytes = <int, int>{};
    var maxReportedBytes = completedBytes;

    // Async mutex serializing RandomAccessFile seeks/writes and metadata flushes.
    Future<void> writeChain = Future<void>.value();
    Future<void> enqueueIo(Future<void> Function() op) {
      final next = writeChain.then((_) => op());
      writeChain = next.catchError((_) {});
      return next;
    }

    final pending = Queue<_ChunkSpec>.from(
      chunks.where((c) => !completedSet.contains(c.index)),
    );

    if (pending.isEmpty) {
      await raf.flush();
      await raf.close();
      return true;
    }

    var fallbackNeeded = false;
    Object? fatalError;

    Future<void> emitMonotonicProgress() async {
      if (onProgress == null) return;
      final inFlight = activeChunkBytes.values.fold<int>(0, (a, b) => a + b);
      final totalNow = math.min(totalBytes, completedBytes + inFlight);
      if (totalNow > maxReportedBytes) {
        maxReportedBytes = totalNow;
      }
      await onProgress(maxReportedBytes, totalBytes);
    }

    Future<void> runWorker() async {
      while (!cancelToken.isCancelled &&
          !fallbackNeeded &&
          fatalError == null) {
        if (pending.isEmpty) break;
        final spec = pending.removeFirst();
        var succeeded = false;

        for (
          var attempt = 0;
          attempt < 3 && !cancelToken.isCancelled;
          attempt++
        ) {
          if (attempt > 0) {
            await Future<void>.delayed(Duration(milliseconds: 200 * attempt));
          }
          try {
            final reqHeaders = Map<String, String>.from(headers)
              ..['Range'] = 'bytes=${spec.start}-${spec.end}';
            final response = await _dio.get<ResponseBody>(
              url,
              cancelToken: cancelToken,
              options: Options(
                responseType: ResponseType.stream,
                headers: reqHeaders,
                validateStatus: (s) => s != null && s < 500,
              ),
            );

            final status = response.statusCode ?? 200;
            if (status != 206) {
              try {
                final sub = response.data?.stream.listen((_) {});
                await sub?.cancel();
              } catch (_) {}
              if (status == 200) {
                fallbackNeeded = true;
                return;
              }
              continue;
            }

            final body = response.data;
            if (body == null) continue;

            var chunkWritten = 0;
            activeChunkBytes[spec.index] = 0;
            await for (final packet in body.stream) {
              if (cancelToken.isCancelled || fallbackNeeded) break;
              final remaining = spec.length - chunkWritten;
              if (remaining <= 0) break;
              final slice = packet.length <= remaining
                  ? packet
                  : packet.sublist(0, remaining);
              final writeOffset = spec.start + chunkWritten;
              chunkWritten += slice.length;

              await enqueueIo(() async {
                await raf.setPosition(writeOffset);
                await raf.writeFrom(slice);
              });

              activeChunkBytes[spec.index] = chunkWritten;
              await emitMonotonicProgress();
            }

            if (chunkWritten == spec.length) {
              await enqueueIo(() async {
                completedSet.add(spec.index);
                await writeMeta();
              });
              succeeded = true;
              break;
            }
          } on DioException catch (e) {
            if (CancelToken.isCancel(e)) return;
            if (attempt == 2) fatalError = e;
          } catch (e) {
            if (attempt == 2) fatalError = e;
          }
        }

        if (!succeeded && !cancelToken.isCancelled && !fallbackNeeded) {
          fatalError ??= StateError('Failed to download chunk ${spec.index}');
          return;
        }
      }
    }

    try {
      final workerCount = math.min(parallelMaxWorkers, pending.length);
      await Future.wait([for (var i = 0; i < workerCount; i++) runWorker()]);
      await enqueueIo(() async {
        await raf.flush();
      });
    } finally {
      await writeChain.catchError((_) {});
      await raf.close();
    }

    if (fallbackNeeded) {
      return false;
    }
    if (fatalError != null && !cancelToken.isCancelled) {
      throw fatalError!;
    }
    return completedSet.length == chunks.length;
  }

  static const int _youtubeRangeChunkBytes = 1024 * 1024;
  static const int _youtubeRangeMaxConcurrency = 3;

  String _withQueryParam(String url, String key, String value) {
    final uri = Uri.parse(url);
    final updatedParams = Map<String, String>.from(uri.queryParameters)
      ..[key] = value;
    return uri.replace(queryParameters: updatedParams).toString();
  }

  Future<int?> _probeYouTubeTotalBytes({
    required String url,
    required Map<String, String> headers,
    required CancelToken cancelToken,
  }) async {
    final uri = Uri.tryParse(url);
    final clen = int.tryParse(uri?.queryParameters['clen'] ?? '');
    if (clen != null && clen > 0) {
      return clen;
    }

    try {
      final probeUrl = _withQueryParam(url, 'range', '0-0');
      final reqHeaders = Map<String, String>.from(headers)
        ..remove('Range')
        ..remove('range');
      final resp = await _dio.get<ResponseBody>(
        probeUrl,
        cancelToken: cancelToken,
        options: Options(
          responseType: ResponseType.stream,
          headers: reqHeaders,
          receiveTimeout: const Duration(seconds: 5),
          validateStatus: (status) => status != null && status < 500,
        ),
      );
      try {
        final sub = resp.data?.stream.listen((_) {});
        await sub?.cancel();
      } catch (_) {}

      final code = resp.statusCode ?? 0;
      if (code != 200 && code != 206) return null;

      final contentRange = resp.headers.value('content-range') ?? '';
      final rangeMatch = _contentRangeTotalRegex.firstMatch(contentRange);
      final totalFromRange = int.tryParse(rangeMatch?.group(1) ?? '');
      if (totalFromRange != null && totalFromRange > 0) {
        return totalFromRange;
      }

      final len = int.tryParse(
        resp.headers.value(Headers.contentLengthHeader) ?? '',
      );
      if (len != null && len > 1) {
        return len;
      }
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) rethrow;
    } catch (_) {}
    return null;
  }

  Future<bool> _downloadYouTubeRanged({
    required String url,
    required Map<String, String> headers,
    required File partFile,
    required CancelToken cancelToken,
    Future<void> Function(int received, int total)? onProgress,
  }) async {
    final totalBytes = await _probeYouTubeTotalBytes(
      url: url,
      headers: headers,
      cancelToken: cancelToken,
    );
    if (cancelToken.isCancelled) return false;
    if (totalBytes == null || totalBytes <= _youtubeRangeChunkBytes) {
      return false;
    }

    final chunks = <_ChunkSpec>[];
    var offset = 0;
    var index = 0;
    while (offset < totalBytes) {
      final end = math.min(
        offset + _youtubeRangeChunkBytes - 1,
        totalBytes - 1,
      );
      chunks.add(_ChunkSpec(index: index++, start: offset, end: end));
      offset = end + 1;
    }

    final raf = await partFile.open(mode: FileMode.write);
    await raf.truncate(totalBytes);

    var writeChain = Future<void>.value();
    Future<void> enqueueIo(Future<void> Function() op) {
      final next = writeChain.then((_) => op());
      writeChain = next.catchError((_) {});
      return next;
    }

    final chunkBytesReceived = List<int>.filled(chunks.length, 0);
    var lastReportedBytes = -1;
    var lastReportAt = DateTime.fromMillisecondsSinceEpoch(0);

    Future<void> emitProgress() async {
      if (onProgress == null) return;
      final sum = chunkBytesReceived.fold<int>(0, (acc, v) => acc + v);
      final clamped = sum.clamp(0, totalBytes);
      if (clamped <= lastReportedBytes) return;
      final now = DateTime.now();
      if (now.difference(lastReportAt).inMilliseconds < 80 &&
          clamped < totalBytes) {
        return;
      }
      lastReportedBytes = clamped;
      lastReportAt = now;
      await onProgress(clamped, totalBytes);
    }

    final baseHeaders = Map<String, String>.from(headers)
      ..remove('Range')
      ..remove('range');

    var nextQueuePos = 0;
    var completedCount = 0;
    Object? fatalError;

    Future<void> runWorker() async {
      while (!cancelToken.isCancelled && fatalError == null) {
        if (nextQueuePos >= chunks.length) break;
        final spec = chunks[nextQueuePos++];

        var succeeded = false;
        for (
          var attempt = 0;
          attempt < 2 && !cancelToken.isCancelled && fatalError == null;
          attempt++
        ) {
          if (attempt > 0) {
            await Future<void>.delayed(const Duration(milliseconds: 150));
          }
          try {
            final chunkUrl = _withQueryParam(
              url,
              'range',
              '${spec.start}-${spec.end}',
            );
            final response = await _dio.get<ResponseBody>(
              chunkUrl,
              cancelToken: cancelToken,
              options: Options(
                responseType: ResponseType.stream,
                headers: baseHeaders,
                validateStatus: (status) => status != null && status < 500,
              ),
            );

            final status = response.statusCode ?? 0;
            if (status != 200 && status != 206) {
              try {
                final sub = response.data?.stream.listen((_) {});
                await sub?.cancel();
              } catch (_) {}
              fatalError = StateError(
                'YouTube range chunk ${spec.index} rejected with HTTP $status',
              );
              return;
            }

            final body = response.data;
            if (body == null) continue;

            var chunkWritten = 0;
            chunkBytesReceived[spec.index] = 0;
            await for (final packet in body.stream) {
              if (cancelToken.isCancelled || fatalError != null) break;
              if (chunkWritten + packet.length > spec.length) {
                throw StateError(
                  'YouTube range chunk ${spec.index} exceeded expected length',
                );
              }
              final writeOffset = spec.start + chunkWritten;
              chunkWritten += packet.length;
              await enqueueIo(() async {
                await raf.setPosition(writeOffset);
                await raf.writeFrom(packet);
              });
              chunkBytesReceived[spec.index] = chunkWritten;
              await emitProgress();
            }

            if (chunkWritten == spec.length) {
              completedCount++;
              succeeded = true;
              break;
            }
          } on DioException catch (e) {
            if (CancelToken.isCancel(e)) rethrow;
            if (attempt == 1) fatalError = e;
          } catch (e) {
            if (attempt == 1) fatalError = e;
          }
        }

        if (!succeeded && !cancelToken.isCancelled) {
          fatalError ??= StateError(
            'YouTube range chunk ${spec.index} incomplete',
          );
          return;
        }
      }
    }

    try {
      final workerCount = math.min(_youtubeRangeMaxConcurrency, chunks.length);
      await Future.wait([for (var i = 0; i < workerCount; i++) runWorker()]);
      await enqueueIo(() async {
        await raf.flush();
      });
    } finally {
      await writeChain.catchError((_) {});
      await raf.close();
    }

    if (fatalError != null && !cancelToken.isCancelled) {
      throw fatalError!;
    }
    return completedCount == chunks.length;
  }

  Future<void> _downloadToFile({
    required String url,
    required Map<String, String> headers,
    required File partFile,
    required CancelToken cancelToken,
    String? source,
    bool append = false,
    int resumeOffset = 0,
    Future<void> Function(int received, int total)? onProgress,
  }) async {
    final reqHeaders = Map<String, String>.from(headers);
    if (append && resumeOffset > 0) {
      reqHeaders['Range'] = 'bytes=$resumeOffset-';
    }

    final Response<ResponseBody> response;
    try {
      response = await _dio.get<ResponseBody>(
        url,
        cancelToken: cancelToken,
        options: Options(
          responseType: ResponseType.stream,
          headers: reqHeaders,
        ),
      );
    } on DioException catch (error) {
      if (!CancelToken.isCancel(error) && kDebugMode) {
        final host = Uri.tryParse(url)?.host ?? 'unknown';
        debugPrint(
          '[CacheManager] Single-stream download error source=$source host=$host uaPresent=${reqHeaders.containsKey('User-Agent')} status=${error.response?.statusCode} error=$error',
        );
      }
      rethrow;
    }

    final statusCode = response.statusCode ?? 200;
    final isPartial = statusCode == 206 && append && resumeOffset > 0;
    final body = response.data;
    if (body == null) {
      throw StateError('Empty audio stream body');
    }

    final contentLengthHeader = response.headers.value(
      Headers.contentLengthHeader,
    );
    final chunkLength = int.tryParse(contentLengthHeader ?? '') ?? -1;
    final totalExpected = isPartial && chunkLength > 0
        ? resumeOffset + chunkLength
        : chunkLength;

    final sink = partFile.openWrite(
      mode: isPartial ? FileMode.append : FileMode.write,
    );
    var received = isPartial ? resumeOffset : 0;

    try {
      await for (final chunk in body.stream) {
        if (cancelToken.isCancelled) break;
        sink.add(chunk);
        received += chunk.length;
        if (onProgress != null && totalExpected > 0) {
          await onProgress(received, totalExpected);
        }
      }
      await sink.flush();
    } finally {
      await sink.close();
    }
  }

  Future<void> _cacheArtworkBestEffort(Track track) async {
    final url = track.artworkUrl?.trim();
    if (url == null || url.isEmpty) return;
    final stem = MeloFormatters.sanitizeFileName(track.id);
    final artDir = await getStreamCacheArtworkDir();
    final dest = File(p.join(artDir.path, '$stem.jpg'));
    if (await dest.exists() && await dest.length() > 0) return;

    try {
      final resp = await _dio.get<List<int>>(
        url,
        options: Options(responseType: ResponseType.bytes),
      );
      final bytes = resp.data;
      if (bytes != null && bytes.isNotEmpty) {
        await dest.writeAsBytes(bytes, flush: true);
      }
    } catch (_) {}
  }

  Future<String?> _persistOfflineArtwork(Track track) async {
    final stem = MeloFormatters.sanitizeFileName(track.id);
    final coversDir = await getDownloadsCoversDir();
    final dest = File(p.join(coversDir.path, '$stem.jpg'));
    if (await dest.exists() && await dest.length() > 0) {
      _localCoverPathIndex[track.id] = dest.path;
      LocalArtworkIndex.put(
        track.id,
        dest.path,
        title: track.title,
        artist: track.artist,
      );
      return dest.path;
    }

    // Legacy `downloads/artwork/` migration if present
    final legacyArtDir = await getDownloadsArtworkDir();
    final legacyArt = File(p.join(legacyArtDir.path, '$stem.jpg'));
    if (await legacyArt.exists() && await legacyArt.length() > 0) {
      await _moveFileSafely(legacyArt, dest);
      _localCoverPathIndex[track.id] = dest.path;
      LocalArtworkIndex.put(
        track.id,
        dest.path,
        title: track.title,
        artist: track.artist,
      );
      return dest.path;
    }

    // Move or copy from Tier 1 cached artwork if available
    final cacheArtDir = await getStreamCacheArtworkDir();
    final cachedArt = File(p.join(cacheArtDir.path, '$stem.jpg'));
    if (await cachedArt.exists() && await cachedArt.length() > 0) {
      await _moveFileSafely(cachedArt, dest);
      _localCoverPathIndex[track.id] = dest.path;
      LocalArtworkIndex.put(
        track.id,
        dest.path,
        title: track.title,
        artist: track.artist,
      );
      return dest.path;
    }

    final url = track.artworkUrl?.trim();
    if (url == null || url.isEmpty) return null;

    try {
      final resp = await _dio
          .get<List<int>>(
            url,
            options: Options(
              responseType: ResponseType.bytes,
              sendTimeout: const Duration(seconds: 8),
              receiveTimeout: const Duration(seconds: 8),
            ),
          )
          .timeout(const Duration(seconds: 8));
      final bytes = resp.data;
      if (bytes != null && bytes.isNotEmpty) {
        await dest.writeAsBytes(bytes, flush: true);
        _localCoverPathIndex[track.id] = dest.path;
        LocalArtworkIndex.put(
          track.id,
          dest.path,
          title: track.title,
          artist: track.artist,
        );
        return dest.path;
      }
    } catch (_) {}
    return null;
  }

  /// Low-priority background backfill fetching missing offline cover images
  /// (max 2 concurrent requests, once per app session when online).
  Future<int> backfillMissingCovers({
    bool Function()? isOffline,
    bool force = false,
  }) async {
    if (!force && _backfillRanThisSession) return 0;
    final offlineCheck = isOffline ?? _isOfflineMode;
    if (offlineCheck()) return 0;
    _backfillRanThisSession = true;

    final downloads = await _downloadsDao.watchCompletedDownloads().first;
    final missing = <({DownloadItem dl, Track track})>[];
    for (final dl in downloads) {
      final currentArt = dl.artworkPath;
      if (currentArt != null &&
          currentArt.isNotEmpty &&
          await File(currentArt).exists()) {
        _localCoverPathIndex[dl.trackId] = currentArt;
        continue;
      }
      final tr = await _tracksDao.getTrackById(dl.trackId);
      if (tr?.artworkUrl == null || tr!.artworkUrl!.trim().isEmpty) continue;
      missing.add((dl: dl, track: tr));
    }
    if (missing.isEmpty) return 0;

    var filled = 0;
    var cursor = 0;
    Future<void> worker() async {
      while (cursor < missing.length && !offlineCheck()) {
        final item = missing[cursor++];
        final saved = await _persistOfflineArtwork(item.track);
        if (saved != null && saved.isNotEmpty) {
          await _downloadsDao.updateLocalCoverPath(item.dl.trackId, saved);
          filled++;
        }
      }
    }

    await Future.wait([worker(), worker()]);
    return filled;
  }

  Future<void> _persistOfflineLyrics(Track track) async {
    try {
      await _lrclibService.getLyrics(track).timeout(const Duration(seconds: 5));
      final cachedRow = await _downloadsDao.attachedDatabase.lyricsDao
          .getCachedLyrics(track.id);
      final rawLrc = cachedRow?.syncedLrc ?? cachedRow?.plainLyrics;
      if (rawLrc != null && rawLrc.trim().isNotEmpty) {
        final stem = MeloFormatters.sanitizeFileName(track.id);
        final lyricsDir = await getDownloadsLyricsDir();
        final file = File(p.join(lyricsDir.path, '$stem.lrc'));
        await file.writeAsString(rawLrc, flush: true);
      }
    } catch (_) {}
  }

  Future<void> _deleteFilesForTrack(String trackId) async {
    await _removeLibraryManifestEntry(trackId);
    final dl = await _downloadsDao.getDownload(trackId);
    if (dl != null && dl.filePath.isNotEmpty) {
      await _safeDelete(File(dl.filePath));
      await _safeDelete(File('${dl.filePath}.tmp'));
    }

    final stem = MeloFormatters.sanitizeFileName(trackId);
    final vaultDir = await getMeloVaultDir();
    await _safeDelete(File(p.join(vaultDir.path, '$stem.melo')));
    await _safeDelete(File(p.join(vaultDir.path, '$stem.melo.tmp')));

    final audioDir = await getDownloadsAudioDir();
    if (await audioDir.exists()) {
      await for (final entity in audioDir.list(followLinks: false)) {
        if (entity is! File) continue;
        final name = p.basename(entity.path);
        if (name.startsWith('$stem.')) {
          await _safeDelete(entity);
        }
      }
    }
    final coversDir = await getDownloadsCoversDir();
    await _safeDelete(File(p.join(coversDir.path, '$stem.jpg')));
    final artDir = await getDownloadsArtworkDir();
    await _safeDelete(File(p.join(artDir.path, '$stem.jpg')));

    final lyricsDir = await getDownloadsLyricsDir();
    await _safeDelete(File(p.join(lyricsDir.path, '$stem.lrc')));
  }

  Future<File> _resolveUniqueDownloadFile(
    Directory dir,
    Track track,
    String ext,
  ) async {
    final existing = await _downloadsDao.getDownload(track.id);
    final existingPath = existing?.filePath;
    final videoId = _videoIdForTrack(track);

    for (var dup = 1; dup <= 50; dup++) {
      final fileName = MeloFormatters.buildHumanReadableAudioFileName(
        artist: track.artist,
        title: track.title,
        ext: ext,
        videoId: videoId,
        duplicateIndex: dup == 1 ? null : dup,
      );
      final candidate = File(p.join(dir.path, fileName));
      if (existingPath != null && p.equals(existingPath, candidate.path)) {
        return candidate;
      }
      if (!await candidate.exists()) {
        return candidate;
      }
    }

    final fallback = MeloFormatters.buildHumanReadableAudioFileName(
      artist: track.artist,
      title: '${track.title} ${MeloFormatters.sanitizeFileName(track.id)}',
      ext: ext,
      videoId: videoId,
    );
    return File(p.join(dir.path, fallback));
  }

  /// Stores [plainAudioFile] either inside `melo_vault/<Artist> - <Title>.melo`
  /// when encryption is enabled, or inside `downloads/audio/<Artist> - <Title>.<ext>`
  /// when encryption is turned OFF.
  Future<({File storedFile, String format, int payloadSizeBytes})>
  _finalizeStoredAudioFile({
    required Track track,
    required File plainAudioFile,
    required String format,
  }) async {
    final cleanFormat = _sanitizeExtension(format);
    final payloadSize = await plainAudioFile.length();
    final crypto = _vaultCrypto;
    final encryptEnabled = crypto != null && await isEncryptDownloadsEnabled();

    if (!encryptEnabled) {
      final audioDir = await getDownloadsAudioDir();
      final targetFile = await _resolveUniqueDownloadFile(
        audioDir,
        track,
        cleanFormat,
      );
      if (!p.equals(plainAudioFile.path, targetFile.path)) {
        await _moveFileSafely(plainAudioFile, targetFile);
      }
      await _tracksDao.upsertTrack(track.copyWith(localPath: targetFile.path));
      return (
        storedFile: targetFile,
        format: cleanFormat,
        payloadSizeBytes: payloadSize,
      );
    }

    final masterKey = await crypto.getOrCreateMasterKey();
    final vaultDir = await getMeloVaultDir();
    final meloFile = await _resolveUniqueDownloadFile(vaultDir, track, 'melo');
    final srcPath = plainAudioFile.path;
    final dstPath = meloFile.path;

    await Isolate.run(() async {
      final isoCrypto = MeloVaultCrypto(inMemoryOverrideKey: masterKey);
      await isoCrypto.encryptFileToMelo(
        File(srcPath),
        File(dstPath),
        containerExt: cleanFormat,
        keyOverride: masterKey,
      );
    });

    await _safeDelete(plainAudioFile);
    await _tracksDao.upsertTrack(track.copyWith(localPath: meloFile.path));
    return (
      storedFile: meloFile,
      format: cleanFormat,
      payloadSizeBytes: payloadSize,
    );
  }

  /// Migrates legacy unencrypted downloads (e.g. from `downloads/audio/`) into
  /// AES-256-CTR `.melo` vault files when `encryptDownloads` is enabled.
  Future<int> migrateLegacyCacheToVault() async {
    final crypto = _vaultCrypto;
    if (crypto == null || !await isEncryptDownloadsEnabled()) return 0;

    final allDownloads = await _downloadsDao.watchCompletedDownloads().first;
    var migrated = 0;

    for (final item in allDownloads) {
      if (item.filePath.toLowerCase().endsWith('.melo')) continue;
      final srcFile = File(item.filePath);
      if (!await srcFile.exists()) continue;
      final track = await _tracksDao.getTrackById(item.trackId);
      if (track == null) continue;

      try {
        final finalized = await _finalizeStoredAudioFile(
          track: track,
          plainAudioFile: srcFile,
          format: item.format,
        );
        await _downloadsDao.upsertDownload(
          item.copyWith(
            filePath: finalized.storedFile.path,
            format: finalized.format,
            sizeBytes: finalized.payloadSizeBytes,
          ),
        );
        migrated++;
      } catch (_) {}
    }

    return migrated;
  }

  /// Reconciles both unencrypted files in `downloads/` (and `downloads/audio/`)
  /// and encrypted `.melo`/`.enc` vault files in `melo_vault/` (plus legacy app
  /// support subfolders) with Drift `downloads` + `tracks.localPath`,
  /// `LocalAudioIndex`, and `LocalArtworkIndex` WITHOUT destructively deleting
  /// older download rows whose paths shifted across updates.
  Future<int> reconcileOfflineDownloads() async {
    const validExts = <String>{
      'mp3',
      'flac',
      'm4a',
      'opus',
      'ogg',
      'wav',
      'aac',
      'webm',
      'melo',
      'enc',
    };

    final existingDownloads = await _downloadsDao.getAllDownloads();
    final byPath = <String, DownloadItem>{};
    final byTrackId = <String, DownloadItem>{};
    for (final dl in existingDownloads) {
      byTrackId[dl.trackId] = dl;
      if (dl.filePath.isNotEmpty) {
        byPath[p.normalize(dl.filePath)] = dl;
      }
    }

    final allTracks = await _tracksDao.getAllTracks();
    final tracksById = <String, Track>{};
    final trackByLocalPath = <String, Track>{};
    final trackByHumanBase = <String, Track>{};
    final trackBySanitizedId = <String, Track>{};
    final trackBySourceId = <String, Track>{};
    final bracketVideoIdRegex = RegExp(r'\s*\[([A-Za-z0-9_-]{6,32})\]$');
    for (final tr in allTracks) {
      tracksById[tr.id] = tr;
      if (tr.localPath != null && tr.localPath!.isNotEmpty) {
        trackByLocalPath[p.normalize(tr.localPath!)] = tr;
      }
      final stemKey =
          '${MeloFormatters.sanitizeFileName(tr.artist)} - ${MeloFormatters.sanitizeFileName(tr.title)}'
              .toLowerCase();
      trackByHumanBase.putIfAbsent(stemKey, () => tr);
      trackBySanitizedId.putIfAbsent(
        MeloFormatters.sanitizeFileName(tr.id).toLowerCase(),
        () => tr,
      );
      if (tr.sourceId.trim().isNotEmpty) {
        final srcLower = tr.sourceId.trim().toLowerCase();
        trackBySourceId.putIfAbsent(srcLower, () => tr);
        trackBySanitizedId.putIfAbsent(
          MeloFormatters.sanitizeFileName(tr.sourceId).toLowerCase(),
          () => tr,
        );
      }
    }

    // Collect every known download/vault directory (current + legacy support).
    final candidateDirs = <Directory>[];
    final seenDirPaths = <String>{};
    void addCandidateDir(Directory d) {
      final norm = p.normalize(d.path);
      if (seenDirPaths.add(norm)) candidateDirs.add(d);
    }

    final docs = await _docsDirProvider();
    addCandidateDir(await getDownloadsAudioDir());
    addCandidateDir(Directory(p.join(docs.path, AppConstants.downloadsDirName)));
    addCandidateDir(await getMeloVaultDir());
    try {
      final support = await getApplicationSupportDirectory();
      addCandidateDir(
        Directory(
          p.join(
            support.path,
            AppConstants.downloadsDirName,
            AppConstants.downloadsAudioSubdir,
          ),
        ),
      );
      addCandidateDir(
        Directory(p.join(support.path, AppConstants.downloadsDirName)),
      );
      addCandidateDir(
        Directory(p.join(support.path, AppConstants.meloVaultDirName)),
      );
    } catch (_) {}

    final scannedByBaseLower = <String, File>{};
    final scannedByFileNameLower = <String, File>{};
    final scannedByVideoId = <String, File>{};
    var reconciled = 0;

    try {
      for (final dir in candidateDirs) {
        if (!await dir.exists()) continue;
        await for (final entity in dir.list(followLinks: false)) {
          if (entity is! File) continue;
          final fileName = p.basename(entity.path);
          final lowerName = fileName.toLowerCase();
          if (lowerName.endsWith('.part') || lowerName.endsWith('.part.meta')) {
            continue;
          }
          final ext = p
              .extension(entity.path)
              .replaceFirst('.', '')
              .toLowerCase();
          if (!validExts.contains(ext)) continue;

          final baseName = p.basenameWithoutExtension(entity.path);
          final baseLower = baseName.toLowerCase();
          final vidMatch = bracketVideoIdRegex.firstMatch(baseName);
          final extractedVid = vidMatch?.group(1);
          final strippedBaseLower = vidMatch != null
              ? baseName.substring(0, vidMatch.start).trim().toLowerCase()
              : baseLower;
          scannedByBaseLower.putIfAbsent(baseLower, () => entity);
          scannedByBaseLower.putIfAbsent(strippedBaseLower, () => entity);
          scannedByFileNameLower.putIfAbsent(lowerName, () => entity);
          if (extractedVid != null && extractedVid.isNotEmpty) {
            scannedByVideoId.putIfAbsent(
              extractedVid.toLowerCase(),
              () => entity,
            );
          }

          final normPath = p.normalize(entity.path);
          final existing = byPath[normPath];
          if (existing != null && existing.status == DownloadStatus.completed) {
            continue;
          }

          var sizeBytes = 0;
          DateTime modified = DateTime.now();
          try {
            sizeBytes = await entity.length();
            if (sizeBytes <= 0) continue;
            final stat = await entity.stat();
            modified = stat.modified;
          } catch (_) {
            continue;
          }

          final matchedTrack =
              trackByLocalPath[normPath] ??
              (extractedVid != null
                  ? trackBySourceId[extractedVid.toLowerCase()]
                  : null) ??
              trackByHumanBase[strippedBaseLower] ??
              trackByHumanBase[baseLower] ??
              trackBySanitizedId[baseLower];

          Track resolvedTrack;
          if (matchedTrack != null) {
            resolvedTrack = matchedTrack.localPath == entity.path
                ? matchedTrack
                : matchedTrack.copyWith(localPath: entity.path);
            if (matchedTrack.localPath != entity.path) {
              await _tracksDao.upsertTrack(resolvedTrack);
            }
          } else {
            final sepIdx = baseName.indexOf(' - ');
            final parsedArtist = sepIdx > 0
                ? baseName.substring(0, sepIdx).trim()
                : 'Offline Audio';
            final parsedTitle = sepIdx > 0
                ? baseName.substring(sepIdx + 3).trim()
                : baseName.trim();
            final syntheticId =
                'dl_file_${MeloFormatters.sanitizeFileName(baseName)}';
            resolvedTrack = Track(
              id: syntheticId,
              title: parsedTitle.isEmpty ? baseName : parsedTitle,
              artist: parsedArtist.isEmpty ? 'Offline Audio' : parsedArtist,
              durationMs: 0,
              source: 'local',
              sourceId: syntheticId,
              localPath: entity.path,
            );
            await _tracksDao.upsertTrack(resolvedTrack);
          }
          tracksById[resolvedTrack.id] = resolvedTrack;

          var storedFormat = ext;
          if (ext == 'melo' || ext == 'enc') {
            try {
              final header = await MeloVaultCrypto.readHeader(entity);
              if (header != null && header.format.isNotEmpty) {
                storedFormat = header.format;
              }
            } catch (_) {}
          }

          final item = DownloadItem(
            trackId: resolvedTrack.id,
            filePath: entity.path,
            format: storedFormat,
            sizeBytes: sizeBytes,
            status: DownloadStatus.completed,
            progress: 1.0,
            downloadedAt: modified,
          );
          await _downloadsDao.upsertDownload(item);
          byPath[normPath] = item;
          byTrackId[resolvedTrack.id] = item;
          reconciled++;
        }
      }
    } catch (_) {}

    // Non-destructive re-linking for completed DB rows whose saved filePath
    // shifted (legacy subdir, renamed vault stem, or updated OS container path).
    // NEVER delete rows automatically — orphaned entries stay intact in SQLite.
    final liveAudioByTrackId = <String, String>{};
    final liveAudioByNorm = <String, String>{};
    final liveCoverByTrackId = <String, String>{};
    final liveCoverByNorm = <String, String>{};

    final coversDirs = <Directory>[
      await getDownloadsCoversDir(),
      await getDownloadsArtworkDir(),
      Directory(p.join((await getMeloVaultDir()).path, 'artwork')),
    ];

    for (final dl in byTrackId.values) {
      if (dl.status != DownloadStatus.completed) continue;
      final tr = tracksById[dl.trackId];
      var resolvedPath = dl.filePath;
      var fileExists =
          resolvedPath.isNotEmpty && await File(resolvedPath).exists();

      if (!fileExists) {
        final origNameLower = resolvedPath.isNotEmpty
            ? p.basename(resolvedPath).toLowerCase()
            : '';
        final idStemLower = MeloFormatters.sanitizeFileName(dl.trackId).toLowerCase();
        final srcStemLower = tr != null && tr.sourceId.trim().isNotEmpty
            ? MeloFormatters.sanitizeFileName(tr.sourceId).toLowerCase()
            : '';
        final humanLower = tr != null
            ? '${MeloFormatters.sanitizeFileName(tr.artist)} - ${MeloFormatters.sanitizeFileName(tr.title)}'
                  .toLowerCase()
            : '';

        final relinked =
            (origNameLower.isNotEmpty
                ? scannedByFileNameLower[origNameLower]
                : null) ??
            (srcStemLower.isNotEmpty
                ? scannedByVideoId[tr!.sourceId.trim().toLowerCase()]
                : null) ??
            scannedByBaseLower[idStemLower] ??
            (srcStemLower.isNotEmpty ? scannedByBaseLower[srcStemLower] : null) ??
            (humanLower.isNotEmpty ? scannedByBaseLower[humanLower] : null);

        if (relinked != null && await relinked.exists()) {
          resolvedPath = relinked.path;
          fileExists = true;
          final size = await relinked.length();
          await _downloadsDao.upsertDownload(
            DownloadItem(
              trackId: dl.trackId,
              filePath: resolvedPath,
              artworkPath: dl.artworkPath,
              format: dl.format,
              sizeBytes: size,
              status: DownloadStatus.completed,
              progress: 1.0,
              downloadedAt: dl.downloadedAt,
            ),
          );
          if (tr != null) {
            await _tracksDao.upsertTrack(tr.copyWith(localPath: resolvedPath));
          }
          reconciled++;
        }
      }

      if (fileExists) {
        liveAudioByTrackId[dl.trackId] = resolvedPath;
        if (tr != null) {
          final normKey = LocalAudioIndex.normalizedKey(tr.title, tr.artist);
          if (normKey.isNotEmpty) {
            liveAudioByNorm.putIfAbsent(normKey, () => resolvedPath);
          }
        }
      }

      String? foundCover = dl.artworkPath;
      if (foundCover == null ||
          foundCover.isEmpty ||
          !await File(foundCover).exists()) {
        foundCover = null;
        final stem = MeloFormatters.sanitizeFileName(dl.trackId);
        for (final cDir in coversDirs) {
          final cand = File(p.join(cDir.path, '$stem.jpg'));
          if (await cand.exists() && await cand.length() > 0) {
            foundCover = cand.path;
            break;
          }
        }
      }
      if (foundCover != null) {
        liveCoverByTrackId[dl.trackId] = foundCover;
        if (tr != null) {
          final cNorm = LocalArtworkIndex.normalizedKey(tr.title, tr.artist);
          if (cNorm.isNotEmpty) {
            liveCoverByNorm.putIfAbsent(cNorm, () => foundCover!);
          }
        }
      }
    }

    LocalAudioIndex.replaceAll(
      byTrackId: liveAudioByTrackId,
      byNormalizedKey: liveAudioByNorm,
    );
    _localCoverPathIndex
      ..clear()
      ..addAll(liveCoverByTrackId);
    LocalArtworkIndex.replaceAll(
      liveCoverByTrackId,
      normalized: liveCoverByNorm,
    );

    // Purge any Tier 1 `stream_cache/` files whose track is already permanently
    // downloaded (by exact sanitized trackId stem OR cross-source canonical key).
    try {
      final completedStems = <String>{
        for (final id in liveAudioByTrackId.keys)
          MeloFormatters.sanitizeFileName(id),
      };
      final tracksByStem = <String, Track>{
        for (final tr in allTracks)
          MeloFormatters.sanitizeFileName(tr.id): tr,
      };
      final cacheDir = await getStreamCacheDir();
      if (await cacheDir.exists()) {
        await for (final entity in cacheDir.list(followLinks: false)) {
          if (entity is! File) continue;
          final name = p.basename(entity.path);
          final isPart = name.endsWith('.part');
          final trimmed = isPart ? name.substring(0, name.length - 5) : name;
          final fileStem = p.basenameWithoutExtension(trimmed);
          final ext = p.extension(trimmed).replaceFirst('.', '').toLowerCase();
          if (!isPart && !_audioExts.contains(ext)) continue;

          var isDuplicate = completedStems.contains(fileStem);
          if (!isDuplicate) {
            final dbTrack = tracksByStem[fileStem];
            if (dbTrack != null) {
              final normKey = LocalAudioIndex.normalizedKey(
                dbTrack.title,
                dbTrack.artist,
              );
              if (normKey.isNotEmpty && liveAudioByNorm.containsKey(normKey)) {
                isDuplicate = true;
              }
            }
          }
          if (isDuplicate) {
            await _safeDelete(entity);
            _lruAccessTimes.remove(fileStem);
          }
        }
      }
    } catch (_) {}

    return reconciled;
  }

  /// Computes the single authoritative offline downloads snapshot reconciled
  /// against real files on disk (`downloads/`, `downloads/audio`, `melo_vault`, `covers`).
  Future<DownloadsStorageSummary> getUnifiedDownloadsSummary() async {
    final rows = await _downloadsDao.getAllDownloads();
    final allTracks = await _tracksDao.getAllTracks();
    final tracksById = <String, Track>{for (final t in allTracks) t.id: t};
    final ids = <String>{};
    final audioPaths = <String, String>{};
    final audioNormPaths = <String, String>{};
    final coverPaths = <String, String>{};
    final coverNormPaths = <String, String>{};
    var totalBytes = 0;

    final coversDir = await getDownloadsCoversDir();
    final legacyArtDir = await getDownloadsArtworkDir();
    final vaultArtDir = Directory(p.join((await getMeloVaultDir()).path, 'artwork'));

    for (final dl in rows) {
      if (dl.status != DownloadStatus.completed) continue;
      if (dl.filePath.isEmpty) continue;
      final audioFile = File(dl.filePath);
      if (!await audioFile.exists()) continue;

      int audioLen = dl.sizeBytes;
      try {
        final actual = await audioFile.length();
        if (actual <= 0) continue;
        audioLen = actual;
      } catch (_) {
        continue;
      }

      final tr = tracksById[dl.trackId];
      ids.add(dl.trackId);
      audioPaths[dl.trackId] = dl.filePath;
      if (tr != null) {
        final aNorm = LocalAudioIndex.normalizedKey(tr.title, tr.artist);
        if (aNorm.isNotEmpty) {
          audioNormPaths.putIfAbsent(aNorm, () => dl.filePath);
        }
      }
      totalBytes += audioLen;

      String? foundCover = dl.artworkPath;
      if (foundCover == null ||
          foundCover.isEmpty ||
          !await File(foundCover).exists()) {
        final stem = MeloFormatters.sanitizeFileName(dl.trackId);
        final coverCand = File(p.join(coversDir.path, '$stem.jpg'));
        final legacyCand = File(p.join(legacyArtDir.path, '$stem.jpg'));
        final vaultCand = File(p.join(vaultArtDir.path, '$stem.jpg'));
        if (await coverCand.exists() && await coverCand.length() > 0) {
          foundCover = coverCand.path;
        } else if (await legacyCand.exists() && await legacyCand.length() > 0) {
          foundCover = legacyCand.path;
        } else if (await vaultCand.exists() && await vaultCand.length() > 0) {
          foundCover = vaultCand.path;
        } else {
          foundCover = null;
        }
      }
      if (foundCover != null) {
        coverPaths[dl.trackId] = foundCover;
        if (tr != null) {
          final cNorm = LocalArtworkIndex.normalizedKey(tr.title, tr.artist);
          if (cNorm.isNotEmpty) {
            coverNormPaths.putIfAbsent(cNorm, () => foundCover!);
          }
        }
        try {
          totalBytes += await File(foundCover).length();
        } catch (_) {}
      }
    }

    LocalAudioIndex.replaceAll(
      byTrackId: audioPaths,
      byNormalizedKey: audioNormPaths,
    );
    _localCoverPathIndex
      ..clear()
      ..addAll(coverPaths);
    LocalArtworkIndex.replaceAll(
      coverPaths,
      normalized: coverNormPaths,
    );

    return DownloadsStorageSummary(
      count: ids.length,
      totalBytes: totalBytes,
      downloadedTrackIds: Set<String>.unmodifiable(ids),
      localAudioPaths: Map<String, String>.unmodifiable(audioPaths),
      localCoverPaths: Map<String, String>.unmodifiable(coverPaths),
    );
  }

  /// Returns total bytes used by offline downloads (vault + audio + covers + art + lyrics).
  Future<int> getOfflineVaultSizeBytes() async {
    var total = 0;
    for (final dir in [
      await getMeloVaultDir(),
      await getDownloadsAudioDir(),
      await getDownloadsCoversDir(),
      await getDownloadsArtworkDir(),
      await getDownloadsLyricsDir(),
    ]) {
      if (!await dir.exists()) continue;
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is File) {
          try {
            total += await entity.length();
          } catch (_) {}
        }
      }
    }
    return total;
  }

  /// Removes all offline vault files and download records cleanly.
  Future<void> clearOfflineVault() async {
    for (final token in _activeDownloadTokens.values) {
      if (!token.isCancelled) token.cancel('Offline cache cleared');
    }
    _activeDownloadTokens.clear();
    _activeDownloadIds.clear();
    _downloadQueue.clear();
    _pausedOrQueuedJobs.clear();
    _pausedDownloadIds.clear();

    final rows = await _downloadsDao.watchAllDownloads().first;
    for (final item in rows) {
      await _deleteFilesForTrack(item.trackId);
      await _downloadsDao.deleteDownload(item.trackId);
      final tr = await _tracksDao.getTrackById(item.trackId);
      if (tr != null &&
          tr.source != 'local' &&
          tr.localPath != null &&
          tr.localPath!.isNotEmpty) {
        await _tracksDao.upsertTrack(
          Track(
            id: tr.id,
            title: tr.title,
            artist: tr.artist,
            album: tr.album,
            durationMs: tr.durationMs,
            artworkUrl: tr.artworkUrl,
            source: tr.source,
            sourceId: tr.sourceId,
            createdAt: tr.createdAt,
          ),
        );
      }
    }

    for (final dir in [
      await getMeloVaultDir(),
      await getDownloadsAudioDir(),
      await getDownloadsCoversDir(),
      await getDownloadsArtworkDir(),
      await getDownloadsLyricsDir(),
    ]) {
      if (!await dir.exists()) continue;
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is File) {
          await _safeDelete(entity);
        }
      }
    }
    await _downloadsDao.deleteAllDownloads();
    _localCoverPathIndex.clear();
    LocalAudioIndex.clear();
    LocalArtworkIndex.clear();
    for (final notifier in _trackProgressNotifiers.values) {
      notifier.value = null;
    }
    await _writeLibraryManifest(<String, dynamic>{});
    _notifyIdleIfDone();
  }

  /// 1-tap local folder scan & restore. Reads `melo_library_manifest.json` when
  /// present, extracts `[videoId]` from portable filenames, and upserts Drift
  /// rows with **zero network calls**.
  Future<({int restored, int alreadyInLibrary, int skipped})>
  scanAndRestoreDownloadsFolder({Directory? folder}) async {
    final dir = folder ?? await getDownloadsAudioDir();
    if (!await dir.exists()) {
      return (restored: 0, alreadyInLibrary: 0, skipped: 0);
    }
    final manifest = await readLibraryManifest();
    final manifestByFilename = <String, Map<String, dynamic>>{};
    final manifestById = <String, Map<String, dynamic>>{};
    for (final entry in manifest.values) {
      if (entry is! Map) continue;
      final map = entry.cast<String, dynamic>();
      final filename = (map['filename'] ?? '').toString();
      if (filename.isNotEmpty) manifestByFilename[filename] = map;
      final id = (map['id'] ?? '').toString();
      if (id.isNotEmpty) manifestById[id] = map;
    }

    const allowedExts = <String>{'opus', 'm4a', 'mp3', 'flac', 'webm', 'ogg'};
    final existing = await _downloadsDao.getAllDownloads();
    final existingIds = <String>{for (final d in existing) d.trackId};
    final existingPaths = <String>{
      for (final d in existing)
        if (d.filePath.isNotEmpty) p.normalize(d.filePath),
    };

    var restored = 0;
    var already = 0;
    var skipped = 0;
    final vidRegex = RegExp(r'\[([A-Za-z0-9_-]{6,32})\]\.[^.]+$');

    await for (final entity in dir.list(followLinks: false)) {
      if (entity is! File) continue;
      final filename = p.basename(entity.path);
      if (filename == libraryManifestFileName) continue;
      final ext = p.extension(filename).replaceFirst('.', '').toLowerCase();
      if (!allowedExts.contains(ext)) {
        skipped++;
        continue;
      }
      final normPath = p.normalize(entity.path);
      if (existingPaths.contains(normPath)) {
        already++;
        continue;
      }

      final vidMatch = vidRegex.firstMatch(filename);
      final filenameManifest = manifestByFilename[filename];
      final manifestId = (filenameManifest?['id'] ?? '').toString().trim();
      final videoId = (vidMatch?.group(1) ?? manifestId).trim();
      final matchedManifest = filenameManifest ?? manifestById[videoId];

      String trackId;
      String source;
      String sourceId;
      String title;
      String artist;
      if (videoId.isNotEmpty) {
        trackId = 'yt:$videoId';
        source = 'youtube';
        sourceId = videoId;
      } else {
        final base = p.basenameWithoutExtension(filename);
        source = 'local';
        sourceId = 'restored_${MeloFormatters.sanitizeFileName(base)}';
        trackId = 'dl_file_$sourceId';
      }
      if (existingIds.contains(trackId)) {
        already++;
        continue;
      }

      final baseStem = p
          .basenameWithoutExtension(filename)
          .replaceAll(RegExp(r'\s*\[[A-Za-z0-9_-]{6,32}\]\s*$'), '')
          .trim();
      final sepIdx = baseStem.indexOf(' - ');
      title = (matchedManifest?['title'] ?? '').toString().trim();
      artist = (matchedManifest?['artist'] ?? '').toString().trim();
      if (title.isEmpty || artist.isEmpty) {
        if (sepIdx > 0) {
          if (artist.isEmpty) artist = baseStem.substring(0, sepIdx).trim();
          if (title.isEmpty) title = baseStem.substring(sepIdx + 3).trim();
        } else if (title.isEmpty) {
          title = baseStem.isEmpty ? 'Offline Track' : baseStem;
        }
        if (artist.isEmpty) artist = 'Unknown Artist';
      }

      String? parseYear(dynamic raw) {
        if (raw is num) return raw.toInt().toString();
        if (raw is String && raw.trim().isNotEmpty) return raw.trim();
        return null;
      }

      final releaseYearRaw = parseYear(matchedManifest?['releaseYear']);
      final durationMs = (matchedManifest?['durationMs'] as num?)?.toInt() ?? 0;
      final fileSize = await entity.length();
      final modified = (await entity.stat()).modified;
      final addedAtMs = (matchedManifest?['addedAtMs'] as num?)?.toInt();

      final track = Track(
        id: trackId,
        title: title,
        artist: artist,
        album: (matchedManifest?['album']?.toString().trim().isEmpty ?? true)
            ? null
            : matchedManifest!['album'].toString().trim(),
        durationMs: durationMs,
        artworkUrl:
            (matchedManifest?['artworkUrl']?.toString().trim().isEmpty ?? true)
            ? null
            : matchedManifest!['artworkUrl'].toString().trim(),
        source: source,
        sourceId: sourceId,
        localPath: entity.path,
        releaseYear: releaseYearRaw != null
            ? int.tryParse(releaseYearRaw)
            : null,
      );
      await _tracksDao.upsertTrack(track);
      await _downloadsDao.upsertDownload(
        DownloadItem(
          trackId: trackId,
          filePath: entity.path,
          artworkPath: null,
          format: ext,
          sizeBytes: fileSize,
          status: DownloadStatus.completed,
          progress: 1.0,
          downloadedAt: addedAtMs != null && addedAtMs > 0
              ? DateTime.fromMillisecondsSinceEpoch(addedAtMs)
              : modified,
        ),
      );
      await _upsertLibraryManifestEntry(
        track: track,
        filename: filename,
        codec: ext,
      );
      existingIds.add(trackId);
      existingPaths.add(normPath);
      restored++;
    }

    return (restored: restored, alreadyInLibrary: already, skipped: skipped);
  }

  Future<void> _moveFileSafely(File src, File dest) async {
    if (await dest.exists()) {
      await _safeDelete(dest);
    }
    try {
      await src.rename(dest.path);
    } on FileSystemException {
      await src.copy(dest.path);
      await _safeDelete(src);
    }
  }

  Future<bool> _safeDelete(File file) async {
    try {
      if (await file.exists()) {
        await file.delete();
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  String _sanitizeExtension(String format) {
    final cleaned = format.trim().toLowerCase().replaceAll('.', '');
    if (_audioExts.contains(cleaned)) return cleaned;
    return 'm4a';
  }
}

class _RangeProbeResult {
  const _RangeProbeResult({
    required this.supportsRanges,
    required this.totalBytes,
  });

  final bool supportsRanges;
  final int totalBytes;
}

class _ChunkSpec {
  const _ChunkSpec({
    required this.index,
    required this.start,
    required this.end,
  });

  final int index;
  final int start;
  final int end;

  int get length => end - start + 1;
}

class _CacheFileEntry {
  const _CacheFileEntry({
    required this.file,
    required this.stem,
    required this.sizeBytes,
    required this.lastAccessed,
  });

  final File file;
  final String stem;
  final int sizeBytes;
  final DateTime lastAccessed;
}

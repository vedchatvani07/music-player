import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../core/constants/app_constants.dart';
import '../core/utils/formatters.dart';
import '../data/db/daos/downloads_dao.dart';
import '../data/db/daos/settings_dao.dart';
import '../data/db/daos/tracks_dao.dart';
import '../data/lyrics/lrclib_service.dart';
import '../data/models/download_item.dart';
import '../data/models/track.dart';
import '../data/providers/audio_provider.dart';
import '../data/vault/melo_vault_crypto.dart';

typedef DownloadStreamResolver = Future<ResolvedStream?> Function(
  Track track, {
  AudioQualityPreset? qualityOverride,
  bool forceRefresh,
  Set<String> excludedSources,
  CancelToken? cancelToken,
});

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

class _QueuedDownloadJob {
  _QueuedDownloadJob({
    required this.track,
    this.quality,
    this.preferredStream,
  });

  final Track track;
  final AudioQualityPreset? quality;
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
    this._onAddonUnavailable,
    DirectoryProvider? tempDirProvider,
    DirectoryProvider? docsDirProvider,
    this._freeSpaceBytesProvider,
    this._vaultCrypto,
  }) : _tempDirProvider = tempDirProvider ?? getTemporaryDirectory,
       _docsDirProvider = docsDirProvider ?? getApplicationDocumentsDirectory;

  final Dio _dio;
  final DownloadsDao _downloadsDao;
  final TracksDao _tracksDao;
  final SettingsDao _settingsDao;
  final LrclibService _lrclibService;
  final DownloadStreamResolver _resolveForDownload;
  final VoidCallback? _onAddonUnavailable;
  final DirectoryProvider _tempDirProvider;
  final DirectoryProvider _docsDirProvider;
  final FreeSpaceBytesProvider? _freeSpaceBytesProvider;
  final MeloVaultCrypto? _vaultCrypto;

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

  Future<void> dispose() => _noticeController.close();

  final Queue<_QueuedDownloadJob> _downloadQueue = Queue<_QueuedDownloadJob>();
  final Map<String, _QueuedDownloadJob> _pausedOrQueuedJobs = {};
  final Map<String, CancelToken> _activeDownloadTokens = {};
  final Set<String> _activeDownloadIds = {};
  final Set<String> _pausedDownloadIds = {};
  final List<Completer<void>> _idleWaiters = [];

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

  Future<Directory> getStreamCacheDir() async {
    final root = await _tempDirProvider();
    final dir = Directory(p.join(root.path, AppConstants.streamCacheDirName));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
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
    final stem = MeloFormatters.sanitizeFileName(trackId);
    final cacheArtDir = await getStreamCacheArtworkDir();
    final file = File(p.join(cacheArtDir.path, '$stem.jpg'));
    if (await file.exists() && await file.length() > 0) {
      return file.path;
    }
    final docsArtDir = await getDownloadsArtworkDir();
    final dlFile = File(p.join(docsArtDir.path, '$stem.jpg'));
    if (await dlFile.exists() && await dlFile.length() > 0) {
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

  /// Background-caches a remote [stream] into Tier 1 `.part` and renames atomically.
  Future<String?> cacheStreamInBackground(
    Track track,
    ResolvedStream stream,
  ) async {
    if (stream.isLocal) return null;
    if (_activeCacheTokens.containsKey(track.id)) return null;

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
    final ext = _sanitizeExtension(stream.format);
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
    if (_activePrefetches.contains(track.id)) return;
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
      defaultValue: 500,
    );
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

    entries.sort((a, b) => a.lastAccessed.compareTo(b.lastAccessed));

    for (final entry in entries) {
      if (totalBytes + incomingBytes <= maxBytes) break;
      if (protectedStems.contains(entry.stem)) continue;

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
    if (freeSpace != null && freeSpace < AppConstants.minFreeSpaceForDownloadBytes) {
      return const DownloadEnqueueResult(
        accepted: false,
        notice: AppConstants.copyLowStorageNotice,
      );
    }

    await _tracksDao.upsertTrack(track);

    final existing = await _downloadsDao.getCompletedDownload(track.id);
    if (existing != null && await File(existing.filePath).exists()) {
      return const DownloadEnqueueResult(accepted: true, alreadyCompleted: true);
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
        final ext = p.extension(cachedFile.path).replaceFirst('.', '').toLowerCase();
        final audioDir = await getDownloadsAudioDir();
        final plainDest = File(p.join(audioDir.path, '$stem.$ext'));

        await _moveFileSafely(cachedFile, plainDest);
        final finalized = await _finalizeStoredAudioFile(
          track: track,
          plainAudioFile: plainDest,
          format: ext.isEmpty ? 'm4a' : ext,
        );
        final artPath = await _persistOfflineArtwork(track);
        await _persistOfflineLyrics(track);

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
        await _tracksDao.upsertTrack(
          track.copyWith(localPath: finalized.storedFile.path),
        );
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

    _downloadQueue.add(
      savedJob ?? _QueuedDownloadJob(track: track),
    );
    _pumpQueue();
  }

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
          await _resolveForDownload(
            track,
            qualityOverride: downloadQuality,
            forceRefresh: false,
            excludedSources: excludedSources,
            cancelToken: token,
          );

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
              if (now.difference(lastProgressUpdate).inMilliseconds >= 150 ||
                  (ratio - lastReportedProgress).abs() >= 0.05) {
                lastProgressUpdate = now;
                lastReportedProgress = ratio;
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
            final status =
                error is DioException ? error.response?.statusCode : null;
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
      await _persistOfflineLyrics(track);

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
      await _tracksDao.upsertTrack(
        track.copyWith(localPath: finalized.storedFile.path),
      );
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
    return AudioQualityPreset.fromString(raw ?? AudioQualityPreset.high.storageKey);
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
        final acceptRanges =
            (headResp.headers.value('accept-ranges') ?? '').toLowerCase();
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
      while (!cancelToken.isCancelled && !fallbackNeeded && fatalError == null) {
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
      await Future.wait([
        for (var i = 0; i < workerCount; i++) runWorker(),
      ]);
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
      final end = math.min(offset + _youtubeRangeChunkBytes - 1, totalBytes - 1);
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
      await Future.wait([
        for (var i = 0; i < workerCount; i++) runWorker(),
      ]);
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

    final contentLengthHeader =
        response.headers.value(Headers.contentLengthHeader);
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
    final dlArtDir = await getDownloadsArtworkDir();
    final dest = File(p.join(dlArtDir.path, '$stem.jpg'));
    if (await dest.exists() && await dest.length() > 0) return dest.path;

    // Move or copy from Tier 1 cached artwork if available
    final cacheArtDir = await getStreamCacheArtworkDir();
    final cachedArt = File(p.join(cacheArtDir.path, '$stem.jpg'));
    if (await cachedArt.exists() && await cachedArt.length() > 0) {
      await _moveFileSafely(cachedArt, dest);
      return dest.path;
    }

    final url = track.artworkUrl?.trim();
    if (url == null || url.isEmpty) return null;

    try {
      final resp = await _dio.get<List<int>>(
        url,
        options: Options(responseType: ResponseType.bytes),
      );
      final bytes = resp.data;
      if (bytes != null && bytes.isNotEmpty) {
        await dest.writeAsBytes(bytes, flush: true);
        return dest.path;
      }
    } catch (_) {}
    return null;
  }

  Future<void> _persistOfflineLyrics(Track track) async {
    try {
      await _lrclibService.getLyrics(track);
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

    for (var dup = 1; dup <= 50; dup++) {
      final fileName = MeloFormatters.buildHumanReadableAudioFileName(
        artist: track.artist,
        title: track.title,
        ext: ext,
        duplicateIndex: dup == 1 ? null : dup,
      );
      final candidate = File(p.join(dir.path, fileName));
      if (existingPath != null &&
          p.equals(existingPath, candidate.path)) {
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
    final encryptEnabled =
        crypto != null && await isEncryptDownloadsEnabled();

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
      await _tracksDao.upsertTrack(
        track.copyWith(localPath: targetFile.path),
      );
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

  /// Reconciles both unencrypted files in `downloads/audio/` and encrypted
  /// `.melo` vault files in `melo_vault/` with Drift `downloads` + `tracks.localPath`
  /// so **Library -> Downloads** always shows all completed offline tracks.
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
    };

    final existingDownloads = await _downloadsDao.getAllDownloads();
    final byPath = <String, DownloadItem>{};
    for (final dl in existingDownloads) {
      if (dl.filePath.isNotEmpty) {
        byPath[p.normalize(dl.filePath)] = dl;
      }
    }

    final allTracks = await _tracksDao.getAllTracks();
    final trackByLocalPath = <String, Track>{};
    final trackByHumanBase = <String, Track>{};
    for (final tr in allTracks) {
      if (tr.localPath != null && tr.localPath!.isNotEmpty) {
        trackByLocalPath[p.normalize(tr.localPath!)] = tr;
      }
      final stemKey =
          '${MeloFormatters.sanitizeFileName(tr.artist)} - ${MeloFormatters.sanitizeFileName(tr.title)}'
              .toLowerCase();
      trackByHumanBase.putIfAbsent(stemKey, () => tr);
    }

    var reconciled = 0;
    try {
      for (final dir in [
        await getDownloadsAudioDir(),
        await getMeloVaultDir(),
      ]) {
        if (!await dir.exists()) continue;
        await for (final entity in dir.list(followLinks: false)) {
          if (entity is! File) continue;
          final lowerName = p.basename(entity.path).toLowerCase();
          if (lowerName.endsWith('.part') || lowerName.endsWith('.part.meta')) {
            continue;
          }
          final ext = p.extension(entity.path).replaceFirst('.', '').toLowerCase();
          if (!validExts.contains(ext)) continue;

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

          final baseName = p.basenameWithoutExtension(entity.path);
          final matchedTrack =
              trackByLocalPath[normPath] ??
              trackByHumanBase[baseName.toLowerCase()];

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

          var storedFormat = ext;
          if (ext == 'melo') {
            try {
              final header = await MeloVaultCrypto.readHeader(entity);
              if (header != null && header.format.isNotEmpty) {
                storedFormat = header.format;
              }
            } catch (_) {}
          }

          await _downloadsDao.upsertDownload(
            DownloadItem(
              trackId: resolvedTrack.id,
              filePath: entity.path,
              format: storedFormat,
              sizeBytes: sizeBytes,
              status: DownloadStatus.completed,
              progress: 1.0,
              downloadedAt: modified,
            ),
          );
          byPath[normPath] = DownloadItem(
            trackId: resolvedTrack.id,
            filePath: entity.path,
            format: storedFormat,
            sizeBytes: sizeBytes,
            status: DownloadStatus.completed,
            progress: 1.0,
            downloadedAt: modified,
          );
          reconciled++;
        }
      }
    } catch (_) {}
    return reconciled;
  }

  /// Returns total bytes used by offline downloads (vault + audio + art + lyrics).
  Future<int> getOfflineVaultSizeBytes() async {
    var total = 0;
    for (final dir in [
      await getMeloVaultDir(),
      await getDownloadsAudioDir(),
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
    _notifyIdleIfDone();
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

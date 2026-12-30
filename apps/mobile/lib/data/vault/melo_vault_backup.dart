import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:pointycastle/export.dart';

import '../../audio/cache_manager.dart';
import '../../core/utils/formatters.dart';
import '../db/daos/downloads_dao.dart';
import '../db/daos/library_dao.dart';
import '../db/daos/tracks_dao.dart';
import '../models/download_item.dart';
import '../models/track.dart';
import 'melo_vault_crypto.dart';

class BackupExportResult {
  const BackupExportResult({
    required this.backupDir,
    required this.folderName,
    required this.trackCount,
    required this.playlistCount,
    required this.totalBytes,
  });

  final Directory backupDir;
  final String folderName;
  final int trackCount;
  final int playlistCount;
  final int totalBytes;
}

class BackupRestoreResult {
  const BackupRestoreResult({
    required this.restoredTracks,
    required this.restoredPlaylists,
    required this.restoredLikes,
  });

  final int restoredTracks;
  final int restoredPlaylists;
  final int restoredLikes;
}

class BackupFolderSummary {
  const BackupFolderSummary({
    required this.directory,
    required this.name,
    this.exportedAt,
    required this.trackCount,
    required this.playlistCount,
  });

  final Directory directory;
  final String name;
  final DateTime? exportedAt;
  final int trackCount;
  final int playlistCount;
}

typedef BackupRootProvider = Future<Directory> Function();

/// Portable encrypted backup exporter & restorer writing `manifest.json` +
/// wrapped per-file keys + `.melo` audio containers + artwork into
/// `MELO_Backup_<YYYYMMDD>/`.
class MeloVaultBackupService {
  MeloVaultBackupService({
    required this._crypto,
    required this._cacheManager,
    required this._downloadsDao,
    required this._libraryDao,
    required this._tracksDao,
    this._backupRootProvider,
  });

  final MeloVaultCrypto _crypto;
  final CacheManager _cacheManager;
  final DownloadsDao _downloadsDao;
  final LibraryDao _libraryDao;
  final TracksDao _tracksDao;
  final BackupRootProvider? _backupRootProvider;

  // Deterministic transport wrapping key so exported manifests remain portable
  // across devices/fresh installs while protecting wrapped per-file vault keys.
  static final Uint8List _portableTransportKey = Uint8List.fromList(
    utf8.encode('MELO_PORTABLE_VAULT_WRAP_KEY_V1!'),
  );

  Future<Directory> _resolveBackupRoot() async {
    if (_backupRootProvider != null) {
      final root = await _backupRootProvider();
      if (!await root.exists()) {
        await root.create(recursive: true);
      }
      return root;
    }

    final publicDownload = Directory('/storage/emulated/0/Download');
    if (await _isWritableDirectory(publicDownload)) {
      return publicDownload;
    }

    if (Platform.isAndroid) {
      final ext = await getExternalStorageDirectory();
      if (ext != null && await _isWritableDirectory(ext)) {
        return ext;
      }
    }

    final docs = await getApplicationDocumentsDirectory();
    final fallback = Directory(p.join(docs.path, 'backups'));
    if (!await fallback.exists()) {
      await fallback.create(recursive: true);
    }
    return fallback;
  }

  static Future<bool> _isWritableDirectory(Directory dir) async {
    try {
      if (!await dir.exists()) return false;
      final probe = File(
        p.join(dir.path, '.melo_probe_${DateTime.now().microsecondsSinceEpoch}'),
      );
      await probe.writeAsString('ok');
      await probe.delete();
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Wraps a 32-byte file key with a random 16-byte IV using AES-256-CTR.
  static String wrapKey(Uint8List rawKey) {
    final iv = MeloVaultCrypto.generateRandomBytes(16);
    final aes = AESEngine()..init(true, KeyParameter(_portableTransportKey));
    final cipher = MeloVaultCrypto.processAesCtrAtOffset(
      aes: aes,
      baseIv: iv,
      byteOffset: 0,
      input: rawKey,
    );
    return base64Encode(Uint8List.fromList([...iv, ...cipher]));
  }

  static Uint8List unwrapKey(String wrappedB64) {
    final bytes = base64Decode(wrappedB64);
    if (bytes.length < 48) {
      throw const FormatException('Invalid wrapped backup key');
    }
    final iv = Uint8List.fromList(bytes.sublist(0, 16));
    final cipher = Uint8List.fromList(bytes.sublist(16));
    final aes = AESEngine()..init(true, KeyParameter(_portableTransportKey));
    return MeloVaultCrypto.processAesCtrAtOffset(
      aes: aes,
      baseIv: iv,
      byteOffset: 0,
      input: cipher,
    );
  }

  Future<File> _resolveUniqueAudioFile(
    Directory dir, {
    required Track? track,
    required String fallbackTrackId,
    required String ext,
  }) async {
    for (var dup = 1; dup <= 50; dup++) {
      final name = track != null
          ? MeloFormatters.buildHumanReadableAudioFileName(
              artist: track.artist,
              title: track.title,
              ext: ext,
              duplicateIndex: dup == 1 ? null : dup,
            )
          : '${MeloFormatters.sanitizeFileName(fallbackTrackId)}${dup == 1 ? '' : ' ($dup)'}.${ext.replaceAll('.', '')}';
      final candidate = File(p.join(dir.path, name));
      if (!await candidate.exists()) {
        return candidate;
      }
    }
    return File(
      p.join(
        dir.path,
        '${MeloFormatters.sanitizeFileName(fallbackTrackId)}.${ext.replaceAll('.', '')}',
      ),
    );
  }

  Future<BackupExportResult> exportOfflineBackup({DateTime? now}) async {
    final timestamp = now ?? DateTime.now();
    final dateStamp =
        '${timestamp.year.toString().padLeft(4, '0')}'
        '${timestamp.month.toString().padLeft(2, '0')}'
        '${timestamp.day.toString().padLeft(2, '0')}';
    final folderName = 'MELO_Backup_$dateStamp';
    final root = await _resolveBackupRoot();
    final backupDir = Directory(p.join(root.path, folderName));
    final encryptEnabled = await _cacheManager.isEncryptDownloadsEnabled();
    final vaultSubdir = Directory(p.join(backupDir.path, 'vault'));
    final audioSubdir = Directory(p.join(backupDir.path, 'audio'));
    final artSubdir = Directory(p.join(backupDir.path, 'artwork'));
    final coversSubdir = Directory(p.join(backupDir.path, 'covers'));

    if (encryptEnabled) {
      await vaultSubdir.create(recursive: true);
    } else {
      await audioSubdir.create(recursive: true);
    }
    await artSubdir.create(recursive: true);
    await coversSubdir.create(recursive: true);

    final masterKey = encryptEnabled ||
            (await _downloadsDao.watchCompletedDownloads().first).any(
              (d) => d.filePath.toLowerCase().endsWith('.melo'),
            )
        ? await _crypto.getOrCreateMasterKey()
        : Uint8List(32);
    final playlists = await _libraryDao.watchPlaylists().first;
    final favorites = await _libraryDao.getFavoritesList();
    final downloads = await _downloadsDao.watchCompletedDownloads().first;

    final trackMap = <String, Track>{};
    for (final t in favorites) {
      trackMap[t.id] = t;
    }

    final playlistRecords = <Map<String, dynamic>>[];
    for (final pl in playlists) {
      final plTracks = await _libraryDao.getPlaylistTracks(pl.id);
      for (final t in plTracks) {
        trackMap[t.id] = t;
      }
      playlistRecords.add({
        'id': pl.id,
        'name': pl.name,
        'description': pl.description,
        'artworkUrl': pl.artworkUrl,
        'sourceUrl': pl.sourceUrl,
        'trackIds': plTracks.map((t) => t.id).toList(growable: false),
      });
    }

    final vaultFileRecords = <Map<String, dynamic>>[];
    var totalBytes = 0;

    for (final dl in downloads) {
      final tr = await _tracksDao.getTrackById(dl.trackId);
      if (tr != null) {
        trackMap[tr.id] = tr;
      }
      final srcFile = File(dl.filePath);
      if (!await srcFile.exists()) continue;

      final stem = MeloFormatters.sanitizeFileName(dl.trackId);
      final isAlreadyMelo =
          dl.filePath.toLowerCase().endsWith('.melo') ||
          await MeloVaultCrypto.isMeloFile(srcFile);
      final existingHeader =
          isAlreadyMelo ? await MeloVaultCrypto.readHeader(srcFile) : null;
      final realExt =
          (existingHeader?.format ?? dl.format).trim().toLowerCase().isNotEmpty
              ? (existingHeader?.format ?? dl.format).trim().toLowerCase()
              : 'm4a';

      late final File destFile;
      late final String exportedFileName;
      late final String relativePath;
      String? wrappedKey;

      if (encryptEnabled) {
        destFile = await _resolveUniqueAudioFile(
          vaultSubdir,
          track: tr ?? trackMap[dl.trackId],
          fallbackTrackId: dl.trackId,
          ext: 'melo',
        );
        exportedFileName = p.basename(destFile.path);
        relativePath = 'vault/$exportedFileName';
        final exportKey = MeloVaultCrypto.generateRandomBytes(32);
        final srcPath = srcFile.path;
        final dstPath = destFile.path;
        if (isAlreadyMelo) {
          await Isolate.run(() async {
            final worker = MeloVaultCrypto(inMemoryOverrideKey: exportKey);
            await worker.reEncryptMeloFile(
              File(srcPath),
              File(dstPath),
              sourceKey: masterKey,
              targetKeyOverride: exportKey,
            );
          });
        } else {
          await Isolate.run(() async {
            final worker = MeloVaultCrypto(inMemoryOverrideKey: exportKey);
            await worker.encryptFileToMelo(
              File(srcPath),
              File(dstPath),
              containerExt: realExt,
              keyOverride: exportKey,
            );
          });
        }
        wrappedKey = wrapKey(exportKey);
      } else {
        destFile = await _resolveUniqueAudioFile(
          audioSubdir,
          track: tr ?? trackMap[dl.trackId],
          fallbackTrackId: dl.trackId,
          ext: realExt,
        );
        exportedFileName = p.basename(destFile.path);
        relativePath = 'audio/$exportedFileName';
        if (isAlreadyMelo) {
          final srcPath = srcFile.path;
          final dstPath = destFile.path;
          await Isolate.run(() async {
            final worker = MeloVaultCrypto(inMemoryOverrideKey: masterKey);
            await worker.decryptMeloToFile(
              File(srcPath),
              File(dstPath),
              keyOverride: masterKey,
            );
          });
        } else {
          await srcFile.copy(destFile.path);
        }
      }

      final coverCandidates = <String>[
        if (dl.artworkPath != null && dl.artworkPath!.isNotEmpty) dl.artworkPath!,
        p.join((await _cacheManager.getDownloadsCoversDir()).path, '$stem.jpg'),
        p.join((await _cacheManager.getDownloadsArtworkDir()).path, '$stem.jpg'),
      ];
      for (final candPath in coverCandidates) {
        final artSrc = File(candPath);
        if (await artSrc.exists()) {
          final coverDest = File(p.join(coversSubdir.path, '$stem.jpg'));
          await artSrc.copy(coverDest.path);
          break;
        }
      }

      final fileSize = await destFile.length();
      totalBytes += fileSize;
      vaultFileRecords.add({
        'trackId': dl.trackId,
        'fileName': exportedFileName,
        'relativePath': relativePath,
        'encrypted': encryptEnabled,
        'format': realExt,
        'sizeBytes': encryptEnabled ? dl.sizeBytes : fileSize,
        'wrappedKey': ?wrappedKey,
      });
    }

    final manifest = <String, dynamic>{
      'version': 1,
      'exportedAt': timestamp.toUtc().toIso8601String(),
      'likedTrackIds': favorites.map((t) => t.id).toList(growable: false),
      'playlists': playlistRecords,
      'tracks': trackMap.values.map((t) => t.toJson()).toList(growable: false),
      'vaultFiles': vaultFileRecords,
    };

    final manifestFile = File(p.join(backupDir.path, 'manifest.json'));
    await manifestFile.writeAsString(
      const JsonEncoder.withIndent('  ').convert(manifest),
      flush: true,
    );

    return BackupExportResult(
      backupDir: backupDir,
      folderName: folderName,
      trackCount: vaultFileRecords.length,
      playlistCount: playlistRecords.length,
      totalBytes: totalBytes,
    );
  }

  /// Discovers portable `MELO_Backup_*` directories containing a valid `manifest.json`.
  Future<List<BackupFolderSummary>> listAvailableBackups() async {
    final candidateRoots = <Directory>[];
    if (_backupRootProvider != null) {
      candidateRoots.add(await _backupRootProvider());
    } else {
      candidateRoots.add(Directory('/storage/emulated/0/Download'));
      if (Platform.isAndroid) {
        final ext = await getExternalStorageDirectory();
        if (ext != null) candidateRoots.add(ext);
      }
      final docs = await getApplicationDocumentsDirectory();
      candidateRoots.add(Directory(p.join(docs.path, 'backups')));
    }

    final found = <BackupFolderSummary>[];
    final seenPaths = <String>{};

    for (final root in candidateRoots) {
      try {
        if (!await root.exists()) continue;
        await for (final entity in root.list(followLinks: false)) {
          if (entity is! Directory) continue;
          final name = p.basename(entity.path);
          if (!name.startsWith('MELO_Backup_')) continue;
          if (!seenPaths.add(entity.path)) continue;
          final manifestFile = File(p.join(entity.path, 'manifest.json'));
          if (!await manifestFile.exists()) continue;
          try {
            final parsed =
                jsonDecode(await manifestFile.readAsString())
                    as Map<String, dynamic>;
            final exportedAt = DateTime.tryParse(
              parsed['exportedAt'] as String? ?? '',
            );
            final vaultFiles =
                parsed['vaultFiles'] as List<dynamic>? ?? const [];
            final playlists =
                parsed['playlists'] as List<dynamic>? ?? const [];
            found.add(
              BackupFolderSummary(
                directory: entity,
                name: name,
                exportedAt: exportedAt,
                trackCount: vaultFiles.length,
                playlistCount: playlists.length,
              ),
            );
          } catch (_) {}
        }
      } catch (_) {}
    }

    found.sort((a, b) {
      final ad = a.exportedAt ?? DateTime.fromMillisecondsSinceEpoch(0);
      final bd = b.exportedAt ?? DateTime.fromMillisecondsSinceEpoch(0);
      return bd.compareTo(ad);
    });
    return found;
  }

  /// Restores playlists, liked tracks, and encrypted `.melo` containers from [backupDir].
  Future<BackupRestoreResult> restoreOfflineBackup(Directory backupDir) async {
    final manifestFile = File(p.join(backupDir.path, 'manifest.json'));
    if (!await manifestFile.exists()) {
      throw const FormatException('Backup details not found in folder');
    }

    final raw =
        jsonDecode(await manifestFile.readAsString()) as Map<String, dynamic>;
    final rawTracks = raw['tracks'] as List<dynamic>? ?? const [];
    final restoredTrackMap = <String, Track>{};

    for (final entry in rawTracks.whereType<Map<String, dynamic>>()) {
      try {
        final track = Track.fromJson(entry);
        restoredTrackMap[track.id] = track;
      } catch (_) {}
    }
    if (restoredTrackMap.isNotEmpty) {
      await _tracksDao.upsertTracks(
        restoredTrackMap.values.toList(growable: false),
      );
    }

    var restoredLikes = 0;
    final likedIds =
        (raw['likedTrackIds'] as List<dynamic>? ?? const [])
            .whereType<String>();
    for (final trackId in likedIds) {
      if (!restoredTrackMap.containsKey(trackId) &&
          await _tracksDao.getTrackById(trackId) == null) {
        continue;
      }
      final alreadyLiked = await _libraryDao.isFavorite(trackId);
      if (!alreadyLiked) {
        await _libraryDao.toggleFavorite(trackId);
      }
      restoredLikes++;
    }

    var restoredPlaylists = 0;
    final rawPlaylists = raw['playlists'] as List<dynamic>? ?? const [];
    for (final item in rawPlaylists.whereType<Map<String, dynamic>>()) {
      final id = (item['id'] as String? ?? '').trim();
      final name = (item['name'] as String? ?? '').trim();
      if (id.isEmpty || name.isEmpty) continue;
      await _libraryDao.upsertPlaylist(
        id: id,
        name: name,
        description: item['description'] as String?,
        artworkUrl: item['artworkUrl'] as String?,
        sourceUrl: item['sourceUrl'] as String?,
      );
      final rawIds =
          (item['trackIds'] as List<dynamic>? ?? const [])
              .whereType<String>()
              .toList(growable: false);
      final validIds = <String>[];
      for (final tid in rawIds) {
        if (restoredTrackMap.containsKey(tid) ||
            await _tracksDao.getTrackById(tid) != null) {
          validIds.add(tid);
        }
      }
      await _libraryDao.replacePlaylistTracks(
        playlistId: id,
        trackIds: validIds,
      );
      restoredPlaylists++;
    }

    var restoredFiles = 0;
    final encryptEnabled = await _cacheManager.isEncryptDownloadsEnabled();
    final masterKey = await _crypto.getOrCreateMasterKey();
    final vaultDir = await _cacheManager.getMeloVaultDir();
    final audioDir = await _cacheManager.getDownloadsAudioDir();
    final dlArtDir = await _cacheManager.getDownloadsCoversDir();
    final vaultSubdir = Directory(p.join(backupDir.path, 'vault'));
    final audioSubdir = Directory(p.join(backupDir.path, 'audio'));
    final artSubdir = Directory(p.join(backupDir.path, 'artwork'));
    final coversSubdir = Directory(p.join(backupDir.path, 'covers'));

    final vaultFiles = raw['vaultFiles'] as List<dynamic>? ?? const [];
    for (final item in vaultFiles.whereType<Map<String, dynamic>>()) {
      final trackId = (item['trackId'] as String? ?? '').trim();
      final fileName = (item['fileName'] as String? ?? '').trim();
      final relPath = (item['relativePath'] as String? ?? '').trim();
      final wrappedKey = (item['wrappedKey'] as String? ?? '').trim();
      if (trackId.isEmpty || fileName.isEmpty) continue;

      File? backupFile;
      if (relPath.isNotEmpty) {
        final candidate = File(p.join(backupDir.path, relPath));
        if (await candidate.exists()) backupFile = candidate;
      }
      if (backupFile == null) {
        final vCand = File(p.join(vaultSubdir.path, fileName));
        final aCand = File(p.join(audioSubdir.path, fileName));
        if (await vCand.exists()) {
          backupFile = vCand;
        } else if (await aCand.exists()) {
          backupFile = aCand;
        }
      }
      if (backupFile == null) continue;

      final isSourceMelo =
          (item['encrypted'] as bool? ?? wrappedKey.isNotEmpty) &&
          (backupFile.path.toLowerCase().endsWith('.melo') ||
              await MeloVaultCrypto.isMeloFile(backupFile));

      final track =
          restoredTrackMap[trackId] ?? await _tracksDao.getTrackById(trackId);
      final header =
          isSourceMelo ? await MeloVaultCrypto.readHeader(backupFile) : null;
      final realFormat =
          header?.format ?? (item['format'] as String? ?? 'm4a');

      late final File targetFile;
      if (encryptEnabled) {
        targetFile = await _resolveUniqueAudioFile(
          vaultDir,
          track: track,
          fallbackTrackId: trackId,
          ext: 'melo',
        );
        final srcPath = backupFile.path;
        final dstPath = targetFile.path;
        if (isSourceMelo && wrappedKey.isNotEmpty) {
          final sourceKey = unwrapKey(wrappedKey);
          await Isolate.run(() async {
            final worker = MeloVaultCrypto(inMemoryOverrideKey: masterKey);
            await worker.reEncryptMeloFile(
              File(srcPath),
              File(dstPath),
              sourceKey: sourceKey,
              targetKeyOverride: masterKey,
            );
          });
        } else {
          await Isolate.run(() async {
            final worker = MeloVaultCrypto(inMemoryOverrideKey: masterKey);
            await worker.encryptFileToMelo(
              File(srcPath),
              File(dstPath),
              containerExt: realFormat,
              keyOverride: masterKey,
            );
          });
        }
      } else {
        targetFile = await _resolveUniqueAudioFile(
          audioDir,
          track: track,
          fallbackTrackId: trackId,
          ext: realFormat,
        );
        if (isSourceMelo && wrappedKey.isNotEmpty) {
          final sourceKey = unwrapKey(wrappedKey);
          final srcPath = backupFile.path;
          final dstPath = targetFile.path;
          await Isolate.run(() async {
            final worker = MeloVaultCrypto(inMemoryOverrideKey: sourceKey);
            await worker.decryptMeloToFile(
              File(srcPath),
              File(dstPath),
              keyOverride: sourceKey,
            );
          });
        } else {
          await backupFile.copy(targetFile.path);
        }
      }

      final stem = MeloFormatters.sanitizeFileName(trackId);
      String? localArtPath;
      final backupCover = File(p.join(coversSubdir.path, '$stem.jpg'));
      final backupArt = File(p.join(artSubdir.path, '$stem.jpg'));
      final chosenBackupArt =
          await backupCover.exists()
              ? backupCover
              : (await backupArt.exists() ? backupArt : null);
      if (chosenBackupArt != null) {
        final targetArt = File(p.join(dlArtDir.path, '$stem.jpg'));
        await chosenBackupArt.copy(targetArt.path);
        localArtPath = targetArt.path;
      }

      if (track != null) {
        await _tracksDao.upsertTrack(track.copyWith(localPath: targetFile.path));
      }

      final payloadSize = header?.payloadLength ??
          (item['sizeBytes'] as int? ?? await targetFile.length());
      await _downloadsDao.upsertDownload(
        DownloadItem(
          trackId: trackId,
          filePath: targetFile.path,
          artworkPath: localArtPath,
          format: realFormat,
          sizeBytes: payloadSize,
          status: DownloadStatus.completed,
          progress: 1.0,
          downloadedAt: DateTime.now(),
        ),
      );
      restoredFiles++;
    }

    return BackupRestoreResult(
      restoredTracks: restoredFiles,
      restoredPlaylists: restoredPlaylists,
      restoredLikes: restoredLikes,
    );
  }
}

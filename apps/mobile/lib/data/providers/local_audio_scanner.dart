import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:audio_metadata_reader/audio_metadata_reader.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../core/constants/app_constants.dart';
import '../db/daos/tracks_dao.dart';
import '../models/track.dart';

class LocalAudioMeta {
  const LocalAudioMeta({
    this.title,
    this.artist,
    this.album,
    required this.durationMs,
    this.artworkBytes,
  });

  final String? title;
  final String? artist;
  final String? album;
  final int durationMs;
  final Uint8List? artworkBytes;
}

class LocalScanResult {
  const LocalScanResult({
    required this.scannedCount,
    required this.skippedShortCount,
    this.permissionDenied = false,
  });

  final int scannedCount;
  final int skippedShortCount;
  final bool permissionDenied;
}

typedef LocalMetadataReader = LocalAudioMeta? Function(File file);
typedef LocalPermissionRequester = Future<bool> Function();
typedef LocalScanRootsProvider = Future<List<Directory>> Function();
typedef LocalCoversDirProvider = Future<Directory> Function();

class _IsolateScanOutput {
  const _IsolateScanOutput({
    required this.tracks,
    required this.skippedShortCount,
  });

  final List<Track> tracks;
  final int skippedShortCount;
}

/// Scans on-device audio inside a background Dart isolate (`Isolate.run`),
/// extracting ID3/FLAC/MP4 tags and embedded album artwork into
/// `local_covers/<hash>.jpg`, while skipping short clips (< 15s) and `/Android/`.
class LocalAudioScanner {
  LocalAudioScanner({
    required this._tracksDao,
    LocalPermissionRequester? permissionRequester,
    LocalScanRootsProvider? scanRootsProvider,
    LocalMetadataReader? metadataReader,
    LocalCoversDirProvider? coversDirProvider,
  }) : _permissionRequester = permissionRequester ?? _defaultRequestPermission,
       _scanRootsProvider = scanRootsProvider ?? _defaultScanRoots,
       _metadataReader = metadataReader ?? _defaultReadMetadata,
       _coversDirProvider = coversDirProvider ?? _defaultCoversDir;

  final TracksDao _tracksDao;
  final LocalPermissionRequester _permissionRequester;
  final LocalScanRootsProvider _scanRootsProvider;
  final LocalMetadataReader _metadataReader;
  final LocalCoversDirProvider _coversDirProvider;

  static Future<bool> _defaultRequestPermission() async {
    if (!Platform.isAndroid && !Platform.isIOS) return true;
    final audioStatus = await Permission.audio.request();
    if (audioStatus.isGranted) return true;
    final storageStatus = await Permission.storage.request();
    return storageStatus.isGranted;
  }

  static Future<Directory> _defaultCoversDir() async {
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory(p.join(docs.path, AppConstants.localCoversDirName));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  static Future<List<Directory>> _defaultScanRoots() async {
    const candidates = [
      '/storage/emulated/0/Music',
      '/storage/emulated/0/Download',
      '/storage/emulated/0/Audio',
      '/storage/emulated/0/Documents',
    ];
    final existing = <Directory>[];
    for (final path in candidates) {
      final dir = Directory(path);
      if (await dir.exists()) {
        existing.add(dir);
      }
    }
    return existing;
  }

  static LocalAudioMeta? _defaultReadMetadata(File file) {
    try {
      final meta = readMetadata(file, getImage: true);
      Uint8List? artBytes;
      if (meta.pictures.isNotEmpty) {
        final picBytes = meta.pictures.first.bytes;
        if (picBytes.isNotEmpty) {
          artBytes = picBytes;
        }
      }
      return LocalAudioMeta(
        title: meta.title,
        artist: meta.artist,
        album: meta.album,
        durationMs: meta.duration?.inMilliseconds ?? 0,
        artworkBytes: artBytes,
      );
    } catch (_) {
      return null;
    }
  }

  static bool isIgnoredDirectoryPath(String path) {
    final normalized = path.replaceAll('\\', '/').toLowerCase();
    for (final excluded in const [
      '/android/',
      '/android/data',
      '/android/obb',
      '/ringtones',
      '/notifications',
      '/alarms',
    ]) {
      if (normalized.contains(excluded) || normalized.endsWith('/android')) {
        return true;
      }
    }
    return false;
  }

  static bool isSupportedAudioExtension(String filePath) {
    final ext = p.extension(filePath).toLowerCase();
    return AppConstants.supportedLocalExtensions.contains(ext);
  }

  static String stableLocalTrackId(String filePath) {
    final normalized = filePath.replaceAll('\\', '/');
    var hash = 0x811c9dc5;
    for (final code in normalized.codeUnits) {
      hash ^= code;
      hash = (hash * 0x01000193) & 0xFFFFFFFF;
    }
    return 'local_${hash.toRadixString(16).padLeft(8, '0')}';
  }

  Future<LocalScanResult> scanDeviceAudio() async {
    final granted = await _permissionRequester();
    if (!granted) {
      return const LocalScanResult(
        scannedCount: 0,
        skippedShortCount: 0,
        permissionDenied: true,
      );
    }

    final roots = await _scanRootsProvider();
    final rootPaths = roots
        .map((d) => d.path)
        .where((path) => path.trim().isNotEmpty)
        .toList(growable: false);

    if (rootPaths.isEmpty) {
      return const LocalScanResult(scannedCount: 0, skippedShortCount: 0);
    }

    String? coversDirPath;
    try {
      final coversDir = await _coversDirProvider();
      if (!await coversDir.exists()) {
        await coversDir.create(recursive: true);
      }
      coversDirPath = coversDir.path;
    } catch (_) {
      coversDirPath = null;
    }

    final reader = _metadataReader;
    final scanOutput = await Isolate.run<_IsolateScanOutput>(() {
      return _scanRootsSync(rootPaths, reader, coversDirPath: coversDirPath);
    });

    if (scanOutput.tracks.isNotEmpty) {
      await _tracksDao.upsertTracks(scanOutput.tracks);
    }

    return LocalScanResult(
      scannedCount: scanOutput.tracks.length,
      skippedShortCount: scanOutput.skippedShortCount,
    );
  }

  static _IsolateScanOutput _scanRootsSync(
    List<String> rootPaths,
    LocalMetadataReader reader, {
    String? coversDirPath,
  }) {
    final discovered = <Track>[];
    final seenPaths = <String>{};
    var skippedShort = 0;

    for (final rootPath in rootPaths) {
      final rootDir = Directory(rootPath);
      if (!rootDir.existsSync() || isIgnoredDirectoryPath(rootDir.path)) {
        continue;
      }

      void walkDir(Directory dir) {
        if (isIgnoredDirectoryPath(dir.path)) return;
        List<FileSystemEntity> children;
        try {
          children = dir.listSync(followLinks: false);
        } catch (_) {
          return;
        }

        for (final entity in children) {
          if (entity is Directory) {
            walkDir(entity);
            continue;
          }
          if (entity is! File) continue;
          final filePath = entity.path;
          if (!isSupportedAudioExtension(filePath)) continue;
          if (!seenPaths.add(filePath)) continue;

          final meta = reader(entity);
          final durationMs = meta?.durationMs ?? 0;
          if (durationMs < AppConstants.minLocalAudioDurationMs) {
            skippedShort++;
            continue;
          }

          final trackId = stableLocalTrackId(filePath);
          String? coverPath;
          final artBytes = meta?.artworkBytes;
          if (coversDirPath != null && artBytes != null && artBytes.isNotEmpty) {
            final coverFile = File(p.join(coversDirPath, '$trackId.jpg'));
            try {
              if (!coverFile.existsSync() || coverFile.lengthSync() == 0) {
                coverFile.writeAsBytesSync(artBytes, flush: true);
              }
              coverPath = coverFile.path;
            } catch (_) {}
          }

          final fallbackTitle = p.basenameWithoutExtension(filePath).trim();
          final rawTitle = meta?.title?.trim();
          final rawArtist = meta?.artist?.trim();
          final rawAlbum = meta?.album?.trim();

          final title = (rawTitle != null && rawTitle.isNotEmpty)
              ? rawTitle
              : (fallbackTitle.isEmpty ? 'Unknown Track' : fallbackTitle);
          final artist = (rawArtist != null && rawArtist.isNotEmpty)
              ? rawArtist
              : 'Unknown Artist';

          discovered.add(
            Track(
              id: trackId,
              title: title,
              artist: artist,
              album: (rawAlbum != null && rawAlbum.isNotEmpty) ? rawAlbum : null,
              durationMs: durationMs,
              artworkUrl: coverPath,
              source: 'local',
              sourceId: filePath,
              localPath: filePath,
            ),
          );
        }
      }

      walkDir(rootDir);
    }

    return _IsolateScanOutput(
      tracks: discovered,
      skippedShortCount: skippedShort,
    );
  }
}

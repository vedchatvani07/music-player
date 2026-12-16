import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/data/db/app_database.dart';
import 'package:mobile/data/providers/local_audio_scanner.dart';
import 'package:path/path.dart' as p;

// Top-level isolate-safe metadata reader for deterministic `Isolate.run()` testing.
LocalAudioMeta? _mockIsolateMetadataReader(File file) {
  final name = p.basename(file.path).toLowerCase();
  if (name.contains('short_clip')) {
    return const LocalAudioMeta(
      title: 'Notification Beep',
      artist: 'System',
      durationMs: 4200, // < 15000ms -> must be filtered out
    );
  }
  if (name.contains('untagged')) {
    return const LocalAudioMeta(durationMs: 185000);
  }
  return LocalAudioMeta(
    title: 'Parsed ${p.basenameWithoutExtension(file.path)}',
    artist: 'Studio Artist',
    album: 'Local Vault',
    durationMs: 210000,
    artworkBytes: Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10]),
  );
}

void main() {
  late AppDatabase db;
  late Directory scanRoot;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    scanRoot = await Directory.systemTemp.createTemp('melo_local_scan_');
  });

  tearDown(() async {
    await db.close();
    if (await scanRoot.exists()) {
      await scanRoot.delete(recursive: true);
    }
  });

  test('scans valid audio files in Isolate.run(), excludes < 15s and system folders, and upserts into Drift', () async {
    final validMp3 = File(p.join(scanRoot.path, 'night_drive.mp3'))
      ..writeAsBytesSync(const [1, 2, 3]);
    final validFlac = File(p.join(scanRoot.path, 'Subfolder', 'untagged.flac'))
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync(const [4, 5, 6]);
    final shortClip = File(p.join(scanRoot.path, 'short_clip.m4a'))
      ..writeAsBytesSync(const [7, 8, 9]);
    File(p.join(scanRoot.path, 'cover.jpg')).writeAsBytesSync(const [0]);
    File(p.join(scanRoot.path, 'notes.txt')).writeAsStringSync('ignore me');

    // System folders that must be skipped even when containing audio files
    for (final dirName in [
      'Ringtones',
      'Notifications',
      'Alarms',
      p.join('Android', 'data'),
    ]) {
      final excludedFile = File(p.join(scanRoot.path, dirName, 'chime.mp3'))
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync(const [1]);
      expect(excludedFile.existsSync(), isTrue);
    }

    final coversRoot = Directory(p.join(scanRoot.path, '_covers_out'));
    final scanner = LocalAudioScanner(
      tracksDao: db.tracksDao,
      permissionRequester: () async => true,
      scanRootsProvider: () async => [scanRoot],
      metadataReader: _mockIsolateMetadataReader,
      coversDirProvider: () async => coversRoot,
    );

    final result = await scanner.scanDeviceAudio();
    expect(result.permissionDenied, isFalse);
    expect(result.scannedCount, 2);
    expect(result.skippedShortCount, 1);

    final stored = await db.tracksDao.watchLocalTracks().first;
    expect(stored.length, 2);

    final mp3Row = stored.firstWhere((t) => t.localPath == validMp3.path);
    expect(mp3Row.source, 'local');
    expect(mp3Row.title, 'Parsed night_drive');
    expect(mp3Row.artist, 'Studio Artist');
    expect(mp3Row.artworkUrl, isNotNull);
    expect(File(mp3Row.artworkUrl!).existsSync(), isTrue);

    final flacRow = stored.firstWhere((t) => t.localPath == validFlac.path);
    expect(flacRow.title, 'untagged'); // filename fallback
    expect(flacRow.artist, 'Unknown Artist');
    expect(shortClip.existsSync(), isTrue);
  });

  test('returns permissionDenied cleanly when storage/audio permission is declined', () async {
    final scanner = LocalAudioScanner(
      tracksDao: db.tracksDao,
      permissionRequester: () async => false,
      scanRootsProvider: () async => [scanRoot],
      metadataReader: _mockIsolateMetadataReader,
    );

    final res = await scanner.scanDeviceAudio();
    expect(res.permissionDenied, isTrue);
    expect(res.scannedCount, 0);
  });
}

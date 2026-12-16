import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/audio/cache_manager.dart';
import 'package:mobile/core/utils/formatters.dart';
import 'package:mobile/data/db/app_database.dart';
import 'package:mobile/data/lyrics/lrclib_service.dart';
import 'package:mobile/data/models/download_item.dart';
import 'package:mobile/data/models/track.dart';
import 'package:mobile/data/providers/stream_resolver.dart';
import 'package:mobile/data/vault/melo_vault_backup.dart';
import 'package:mobile/data/vault/melo_vault_crypto.dart';
import 'package:mobile/data/vault/melo_vault_server.dart';
import 'package:path/path.dart' as p;

class _FakeHttpAdapter implements HttpClientAdapter {
  _FakeHttpAdapter(this.payload);

  final Uint8List payload;

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    return ResponseBody.fromBytes(
      payload,
      200,
      headers: {
        Headers.contentLengthHeader: ['${payload.length}'],
      },
    );
  }
}

void main() {
  late Directory tempRoot;
  late Directory docsRoot;
  late Directory backupRoot;
  late AppDatabase db;
  late MeloVaultCrypto crypto;

  Uint8List makeDeterministicAudio(int length) {
    final rng = math.Random(42);
    return Uint8List.fromList(
      List<int>.generate(length, (_) => rng.nextInt(256)),
    );
  }

  setUp(() async {
    tempRoot = await Directory.systemTemp.createTemp('melo_vault_temp_');
    docsRoot = await Directory.systemTemp.createTemp('melo_vault_docs_');
    backupRoot = await Directory.systemTemp.createTemp('melo_vault_backup_');
    db = AppDatabase(NativeDatabase.memory());
    crypto = MeloVaultCrypto(
      inMemoryOverrideKey: Uint8List.fromList(
        List<int>.generate(32, (i) => (i * 7 + 3) & 0xFF),
      ),
    );
  });

  tearDown(() async {
    await db.close();
    for (final dir in [tempRoot, docsRoot, backupRoot]) {
      if (await dir.exists()) await dir.delete(recursive: true);
    }
  });

  test('encryptFileToMelo writes 32B MELO header, encrypts payload, and decryptRange matches exact mid-file bytes', () async {
    final plaintext = makeDeterministicAudio(32768);
    final plainFile = File(p.join(tempRoot.path, 'plain.opus'));
    await plainFile.writeAsBytes(plaintext, flush: true);

    final meloFile = File(p.join(docsRoot.path, 'melo_vault', 'track_1.melo'));
    final header = await crypto.encryptFileToMelo(
      plainFile,
      meloFile,
      containerExt: 'opus',
    );

    final rawMelo = await meloFile.readAsBytes();
    expect(rawMelo.length, 32 + plaintext.length);
    // Magic MELO\x01
    expect(rawMelo.sublist(0, 5), [0x4D, 0x45, 0x4C, 0x4F, 0x01]);
    // Container code 1 = opus
    expect(rawMelo[5], 1);
    expect(header.format, 'opus');
    expect(header.payloadLength, plaintext.length);
    // Ciphertext diverges completely from plaintext
    expect(rawMelo.sublist(32), isNot(equals(plaintext)));

    final raf = await meloFile.open(mode: FileMode.read);
    try {
      final slice = await crypto.decryptRange(raf, header.iv, 1024, 4095);
      expect(slice, equals(plaintext.sublist(1024, 4096)));

      // Unaligned arbitrary mid-block boundary
      final oddSlice = await crypto.decryptRange(raf, header.iv, 17, 2501);
      expect(oddSlice, equals(plaintext.sublist(17, 2502)));
    } finally {
      await raf.close();
    }
  });

  test('MeloVaultServer serves HTTP 200 full stream, HTTP 206 byte ranges matching plaintext, and 403 on bad token', () async {
    final plaintext = makeDeterministicAudio(16384);
    final plainFile = File(p.join(tempRoot.path, 'song.m4a'));
    await plainFile.writeAsBytes(plaintext, flush: true);

    const trackId = 'yt:vault_stream_1';
    final meloFile = File(
      p.join(
        docsRoot.path,
        'melo_vault',
        '${MeloFormatters.sanitizeFileName(trackId)}.melo',
      ),
    );
    await crypto.encryptFileToMelo(
      plainFile,
      meloFile,
      containerExt: 'm4a',
    );

    final server = MeloVaultServer(
      crypto: crypto,
      resolveVaultFile: (id) async => id == trackId ? meloFile : null,
    );
    await server.start();
    addTearDown(server.stop);

    final client = HttpClient();
    addTearDown(() => client.close(force: true));

    // 1. Missing or invalid session token -> 403 Forbidden
    final badUri = Uri.parse(
      'http://127.0.0.1:${server.port}/vault/${Uri.encodeComponent(trackId)}?token=wrong',
    );
    final badReq = await client.getUrl(badUri);
    final badResp = await badReq.close();
    expect(badResp.statusCode, HttpStatus.forbidden);

    // 2. Full 200 OK stream
    final validUri = server.buildStreamUri(trackId);
    final fullReq = await client.getUrl(validUri);
    final fullResp = await fullReq.close();
    expect(fullResp.statusCode, HttpStatus.ok);
    expect(fullResp.headers.value('accept-ranges'), 'bytes');
    expect(fullResp.headers.value('content-type'), 'audio/mp4');
    final fullBytes = await fullResp.fold<List<int>>(
      <int>[],
      (acc, chunk) => acc..addAll(chunk),
    );
    expect(fullBytes, equals(plaintext));

    // 3. HTTP 206 Partial Content Range: bytes=1024-4095
    final rangeReq = await client.getUrl(validUri);
    rangeReq.headers.set('Range', 'bytes=1024-4095');
    final rangeResp = await rangeReq.close();
    expect(rangeResp.statusCode, HttpStatus.partialContent);
    expect(
      rangeResp.headers.value('content-range'),
      'bytes 1024-4095/${plaintext.length}',
    );
    final rangeBytes = await rangeResp.fold<List<int>>(
      <int>[],
      (acc, chunk) => acc..addAll(chunk),
    );
    expect(rangeBytes, equals(plaintext.sublist(1024, 4096)));
  });

  test('CacheManager encrypts downloads into .melo, StreamResolver yields loopback URI, and backup export/restore round-trips cleanly', () async {
    final audioBytes = makeDeterministicAudio(12288);
    final dio = Dio()..httpClientAdapter = _FakeHttpAdapter(audioBytes);
    final lrclib = LrclibService(dio: dio, lyricsDao: db.lyricsDao);
    late final CacheManager cache;

    final server = MeloVaultServer(
      crypto: crypto,
      resolveVaultFile: (trackId) => cache.findVaultFileForTrack(trackId),
    );
    addTearDown(server.stop);

    final resolver = StreamResolver(
      downloadsDao: db.downloadsDao,
      tracksDao: db.tracksDao,
      settingsDao: db.settingsDao,
      vaultServer: server,
    );

    const track = Track(
      id: 'yt:backup_1',
      title: 'Encrypted Vault Song',
      artist: 'The Weeknd',
      album: 'After Hours',
      durationMs: 210000,
      source: 'youtube',
      sourceId: 'backup_1',
    );

    cache = CacheManager(
      dio: dio,
      downloadsDao: db.downloadsDao,
      tracksDao: db.tracksDao,
      settingsDao: db.settingsDao,
      lrclibService: lrclib,
      vaultCrypto: crypto,
      tempDirProvider: () async => tempRoot,
      docsDirProvider: () async => docsRoot,
      freeSpaceBytesProvider: () async => 2 * 1024 * 1024 * 1024,
      resolveForDownload: (
        _, {
        qualityOverride,
        forceRefresh = false,
        excludedSources = const <String>{},
        cancelToken,
      }) async => const ResolvedStream(
        uri: 'https://cdn.example/backup_1.flac',
        isLocal: false,
        format: 'flac',
        bitrateKbps: 1411,
        source: 'addon',
      ),
    );
    addTearDown(cache.dispose);

    await cache.enqueueDownload(track);
    await cache.waitForIdleDownloads();

    final dlRow = await db.downloadsDao.getCompletedDownload(track.id);
    expect(dlRow, isNotNull);
    expect(dlRow!.filePath.endsWith('.melo'), isTrue);
    expect(dlRow.sizeBytes, audioBytes.length);
    expect(await MeloVaultCrypto.isMeloFile(File(dlRow.filePath)), isTrue);

    // StreamResolver resolves encrypted .melo via authenticated 127.0.0.1 loopback bridge
    final playbackStream = await resolver.resolve(track);
    expect(playbackStream, isNotNull);
    expect(playbackStream!.isLocal, isTrue);
    expect(playbackStream.format, 'flac');
    expect(playbackStream.uri, startsWith('http://127.0.0.1:'));
    expect(playbackStream.uri, contains('token='));

    // Save playlist + favorite and export portable backup
    await db.libraryDao.ensureTrackAndToggleFavorite(track);
    await db.libraryDao.upsertPlaylist(id: 'pl_test', name: 'Offline Drive');
    await db.libraryDao.ensureTrackAndAddToPlaylist(
      playlistId: 'pl_test',
      track: track,
    );

    final backupService = MeloVaultBackupService(
      crypto: crypto,
      cacheManager: cache,
      downloadsDao: db.downloadsDao,
      libraryDao: db.libraryDao,
      tracksDao: db.tracksDao,
      backupRootProvider: () async => backupRoot,
    );

    final exportRes = await backupService.exportOfflineBackup(
      now: DateTime(2026, 12, 11),
    );
    expect(exportRes.folderName, 'MELO_Backup_20261211');
    expect(exportRes.trackCount, 1);
    expect(exportRes.playlistCount, 1);
    expect(File(p.join(exportRes.backupDir.path, 'manifest.json')).existsSync(), isTrue);

    final discovered = await backupService.listAvailableBackups();
    expect(discovered.length, 1);
    expect(discovered.first.name, 'MELO_Backup_20261211');

    // Wipe local vault + DB, switch to a NEW device master key, and restore!
    await cache.clearOfflineVault();
    await db.libraryDao.deletePlaylist('pl_test');
    await db.libraryDao.toggleFavorite(track.id);
    expect(await db.downloadsDao.getCompletedDownload(track.id), isNull);

    final freshDeviceCrypto = MeloVaultCrypto(
      inMemoryOverrideKey: Uint8List.fromList(
        List<int>.generate(32, (i) => (255 - i) & 0xFF),
      ),
    );
    final restoreService = MeloVaultBackupService(
      crypto: freshDeviceCrypto,
      cacheManager: cache,
      downloadsDao: db.downloadsDao,
      libraryDao: db.libraryDao,
      tracksDao: db.tracksDao,
      backupRootProvider: () async => backupRoot,
    );

    final restoreRes = await restoreService.restoreOfflineBackup(
      exportRes.backupDir,
    );
    expect(restoreRes.restoredTracks, 1);
    expect(restoreRes.restoredPlaylists, 1);
    expect(restoreRes.restoredLikes, 1);

    final restoredDl = await db.downloadsDao.getCompletedDownload(track.id);
    expect(restoredDl, isNotNull);
    expect(restoredDl!.status, DownloadStatus.completed);
    final restoredMelo = File(restoredDl.filePath);
    expect(await restoredMelo.exists(), isTrue);

    // Decrypt restored file with the new device's master key and verify byte-exact audio
    final verifyPlain = File(p.join(tempRoot.path, 'restored_verify.flac'));
    await freshDeviceCrypto.decryptMeloToFile(restoredMelo, verifyPlain);
    expect(await verifyPlain.readAsBytes(), equals(audioBytes));
  });
}

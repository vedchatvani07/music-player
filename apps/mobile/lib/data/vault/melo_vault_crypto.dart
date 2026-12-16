import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:pointycastle/export.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Parsed 32-byte `.melo` container header.
class MeloVaultHeader {
  const MeloVaultHeader({
    required this.containerCode,
    required this.format,
    required this.iv,
    required this.payloadLength,
  });

  final int containerCode;
  final String format;
  final Uint8List iv;
  final int payloadLength;
}

/// Abstract secure key store seam allowing headless tests to override or mock
/// device key persistence cleanly.
abstract interface class VaultMasterKeyStore {
  Future<String?> readKey();
  Future<void> writeKey(String base64Key);
}

class SecureVaultKeyStore implements VaultMasterKeyStore {
  SecureVaultKeyStore({FlutterSecureStorage? storage})
      : _storage = storage ?? const FlutterSecureStorage();

  final FlutterSecureStorage _storage;
  static const String _storageKey = 'melo_vault_master_key_v1';

  @override
  Future<String?> readKey() async {
    try {
      final val = await _storage.read(key: _storageKey);
      if (val != null && val.trim().isNotEmpty) return val.trim();
    } on MissingPluginException {
      // Headless unit test fallback below.
    } catch (_) {}

    try {
      final prefs = await SharedPreferences.getInstance();
      final val = prefs.getString(_storageKey);
      if (val != null && val.trim().isNotEmpty) return val.trim();
    } catch (_) {}
    return null;
  }

  @override
  Future<void> writeKey(String base64Key) async {
    try {
      await _storage.write(key: _storageKey, value: base64Key);
      return;
    } on MissingPluginException {
      // Headless unit test fallback below.
    } catch (_) {}

    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_storageKey, base64Key);
    } catch (_) {}
  }
}

/// AES-256-CTR `.melo` vault engine with a 32-byte binary header:
/// - Bytes `0..4`: Magic `MELO\x01` (5 bytes)
/// - Byte `5`: Original audio container code (`1=opus`, `2=m4a`, `3=mp3`, `4=flac`, `0=unknown`)
/// - Bytes `6..7`: Reserved (`0x00, 0x00`)
/// - Bytes `8..23`: Random 16-byte AES-CTR IV/nonce
/// - Bytes `24..31`: Unencrypted payload byte length (`uint64` big-endian)
/// - Bytes `32..end`: AES-256-CTR ciphertext bytes
class MeloVaultCrypto {
  MeloVaultCrypto({
    VaultMasterKeyStore? keyStore,
    Uint8List? inMemoryOverrideKey,
  }) : _keyStore = keyStore ?? SecureVaultKeyStore() {
    if (inMemoryOverrideKey != null) {
      if (inMemoryOverrideKey.length != 32) {
        throw ArgumentError.value(
          inMemoryOverrideKey.length,
          'inMemoryOverrideKey',
          'AES-256 requires a 32-byte key',
        );
      }
      _cachedMasterKey = Uint8List.fromList(inMemoryOverrideKey);
    }
  }

  static const int headerSize = 32;
  static const int _streamChunkSize = 64 * 1024;
  static const List<int> magicBytes = [0x4D, 0x45, 0x4C, 0x4F, 0x01];

  final VaultMasterKeyStore _keyStore;
  Uint8List? _cachedMasterKey;

  /// Resolves or initializes the persistent 256-bit (32-byte) master key.
  Future<Uint8List> getOrCreateMasterKey() async {
    final cached = _cachedMasterKey;
    if (cached != null && cached.length == 32) {
      return cached;
    }

    final storedB64 = await _keyStore.readKey();
    if (storedB64 != null && storedB64.isNotEmpty) {
      try {
        final decoded = base64Decode(storedB64);
        if (decoded.length == 32) {
          final key = Uint8List.fromList(decoded);
          _cachedMasterKey = key;
          return key;
        }
      } catch (_) {}
    }

    final generated = generateRandomBytes(32);
    await _keyStore.writeKey(base64Encode(generated));
    _cachedMasterKey = generated;
    return generated;
  }

  static Uint8List generateRandomBytes(int length) {
    final rng = Random.secure();
    final out = Uint8List(length);
    for (var i = 0; i < length; i++) {
      out[i] = rng.nextInt(256);
    }
    return out;
  }

  static int containerCodeForExtension(String ext) {
    final clean = ext.trim().toLowerCase().replaceFirst('.', '');
    return switch (clean) {
      'opus' || 'ogg' || 'webm' => 1,
      'm4a' || 'aac' || 'mp4' => 2,
      'mp3' => 3,
      'flac' => 4,
      _ => 0,
    };
  }

  static String formatForContainerCode(int code) {
    return switch (code) {
      1 => 'opus',
      2 => 'm4a',
      3 => 'mp3',
      4 => 'flac',
      _ => 'm4a',
    };
  }

  static Uint8List buildHeader({
    required String containerExt,
    required Uint8List iv,
    required int payloadLength,
  }) {
    if (iv.length != 16) {
      throw ArgumentError.value(iv.length, 'iv', 'Expected 16-byte IV');
    }
    final header = Uint8List(headerSize);
    header.setRange(0, 5, magicBytes);
    header[5] = containerCodeForExtension(containerExt);
    header[6] = 0x00;
    header[7] = 0x00;
    header.setRange(8, 24, iv);

    final view = ByteData.sublistView(header, 24, 32);
    final high = (payloadLength >> 32) & 0xFFFFFFFF;
    final low = payloadLength & 0xFFFFFFFF;
    view.setUint32(0, high, Endian.big);
    view.setUint32(4, low, Endian.big);
    return header;
  }

  static MeloVaultHeader? parseHeaderBytes(Uint8List bytes) {
    if (bytes.length < headerSize) return null;
    for (var i = 0; i < magicBytes.length; i++) {
      if (bytes[i] != magicBytes[i]) return null;
    }
    final code = bytes[5];
    final iv = Uint8List.fromList(bytes.sublist(8, 24));
    final view = ByteData.sublistView(bytes, 24, 32);
    final high = view.getUint32(0, Endian.big);
    final low = view.getUint32(4, Endian.big);
    final payloadLen = (high << 32) | low;
    if (payloadLen < 0) return null;
    return MeloVaultHeader(
      containerCode: code,
      format: formatForContainerCode(code),
      iv: iv,
      payloadLength: payloadLen,
    );
  }

  static Future<bool> isMeloFile(File file) async {
    try {
      if (!await file.exists()) return false;
      final len = await file.length();
      if (len < headerSize) return false;
      final raf = await file.open(mode: FileMode.read);
      try {
        final head = await raf.read(headerSize);
        return parseHeaderBytes(head) != null;
      } finally {
        await raf.close();
      }
    } catch (_) {
      return false;
    }
  }

  static Future<MeloVaultHeader?> readHeader(File file) async {
    try {
      if (!await file.exists()) return null;
      final raf = await file.open(mode: FileMode.read);
      try {
        return await readHeaderFromRaf(raf);
      } finally {
        await raf.close();
      }
    } catch (_) {
      return null;
    }
  }

  static Future<MeloVaultHeader?> readHeaderFromRaf(RandomAccessFile raf) async {
    await raf.setPosition(0);
    final head = await raf.read(headerSize);
    return parseHeaderBytes(head);
  }

  /// Encrypts [plainSource] into [meloDest] using 64KB streaming AES-256-CTR
  /// chunks so arbitrarily large FLAC/Opus files keep memory flat.
  Future<MeloVaultHeader> encryptFileToMelo(
    File plainSource,
    File meloDest, {
    required String containerExt,
    Uint8List? keyOverride,
  }) async {
    final key = keyOverride ?? await getOrCreateMasterKey();
    final iv = generateRandomBytes(16);
    final payloadLen = await plainSource.length();
    final header = buildHeader(
      containerExt: containerExt,
      iv: iv,
      payloadLength: payloadLen,
    );

    if (!await meloDest.parent.exists()) {
      await meloDest.parent.create(recursive: true);
    }

    final tmpDest = File('${meloDest.path}.tmp');
    final aes = AESEngine()..init(true, KeyParameter(key));
    final outSink = tmpDest.openWrite();
    final srcRaf = await plainSource.open(mode: FileMode.read);
    try {
      outSink.add(header);
      var offset = 0;
      while (offset < payloadLen) {
        final chunk = await srcRaf.read(_streamChunkSize);
        if (chunk.isEmpty) break;
        final encrypted = processAesCtrAtOffset(
          aes: aes,
          baseIv: iv,
          byteOffset: offset,
          input: chunk,
        );
        outSink.add(encrypted);
        offset += chunk.length;
      }
      await outSink.flush();
    } finally {
      await outSink.close();
      await srcRaf.close();
    }

    if (await meloDest.exists()) {
      await meloDest.delete();
    }
    await tmpDest.rename(meloDest.path);

    return parseHeaderBytes(header)!;
  }

  /// Decrypts an entire `.melo` container back to plaintext audio [plainDest].
  Future<void> decryptMeloToFile(
    File meloSource,
    File plainDest, {
    Uint8List? keyOverride,
  }) async {
    final key = keyOverride ?? await getOrCreateMasterKey();
    final raf = await meloSource.open(mode: FileMode.read);
    try {
      final header = await readHeaderFromRaf(raf);
      if (header == null) {
        throw const FormatException('Invalid encrypted vault container');
      }
      if (!await plainDest.parent.exists()) {
        await plainDest.parent.create(recursive: true);
      }
      final sink = plainDest.openWrite();
      try {
        var offset = 0;
        while (offset < header.payloadLength) {
          final end = min(
            offset + _streamChunkSize - 1,
            header.payloadLength - 1,
          );
          final dec = await decryptRange(
            raf,
            header.iv,
            offset,
            end,
            keyOverride: key,
          );
          sink.add(dec);
          offset = end + 1;
        }
        await sink.flush();
      } finally {
        await sink.close();
      }
    } finally {
      await raf.close();
    }
  }

  /// Re-encrypts a portable backup `.melo` container from [sourceKey] to this
  /// device's active master key (or [targetKeyOverride]) in streaming 64KB chunks.
  Future<void> reEncryptMeloFile(
    File backupMelo,
    File targetMelo, {
    required Uint8List sourceKey,
    Uint8List? targetKeyOverride,
  }) async {
    final targetKey = targetKeyOverride ?? await getOrCreateMasterKey();
    final srcRaf = await backupMelo.open(mode: FileMode.read);
    try {
      final header = await readHeaderFromRaf(srcRaf);
      if (header == null) {
        throw const FormatException('Corrupt backup container');
      }
      final newIv = generateRandomBytes(16);
      final newHeader = buildHeader(
        containerExt: header.format,
        iv: newIv,
        payloadLength: header.payloadLength,
      );
      if (!await targetMelo.parent.exists()) {
        await targetMelo.parent.create(recursive: true);
      }
      final tmp = File('${targetMelo.path}.tmp');
      final dstAes = AESEngine()..init(true, KeyParameter(targetKey));
      final sink = tmp.openWrite();
      try {
        sink.add(newHeader);
        var offset = 0;
        while (offset < header.payloadLength) {
          final end = min(
            offset + _streamChunkSize - 1,
            header.payloadLength - 1,
          );
          final plainChunk = await decryptRange(
            srcRaf,
            header.iv,
            offset,
            end,
            keyOverride: sourceKey,
          );
          final reEncrypted = processAesCtrAtOffset(
            aes: dstAes,
            baseIv: newIv,
            byteOffset: offset,
            input: plainChunk,
          );
          sink.add(reEncrypted);
          offset = end + 1;
        }
        await sink.flush();
      } finally {
        await sink.close();
      }
      if (await targetMelo.exists()) {
        await targetMelo.delete();
      }
      await tmp.rename(targetMelo.path);
    } finally {
      await srcRaf.close();
    }
  }

  /// O(1) random-access AES-256-CTR byte-range decryption over `[startByte..endByteInclusive]`
  /// relative to the unencrypted audio payload (`0`-based, excluding the 32B header).
  Future<Uint8List> decryptRange(
    RandomAccessFile raf,
    Uint8List headerIv,
    int startByte,
    int endByteInclusive, {
    Uint8List? keyOverride,
  }) async {
    if (startByte < 0 || endByteInclusive < startByte) {
      return Uint8List(0);
    }
    final key = keyOverride ?? await getOrCreateMasterKey();
    final requestedLength = endByteInclusive - startByte + 1;
    await raf.setPosition(headerSize + startByte);
    final cipherBytes = await raf.read(requestedLength);
    if (cipherBytes.isEmpty) {
      return Uint8List(0);
    }
    final aes = AESEngine()..init(true, KeyParameter(key));
    return processAesCtrAtOffset(
      aes: aes,
      baseIv: headerIv,
      byteOffset: startByte,
      input: cipherBytes,
    );
  }

  /// Streams decrypted bytes for `[startByte..endByteInclusive]` in 64KB chunks
  /// for responsive `127.0.0.1` loopback range streaming.
  Stream<Uint8List> decryptRangeStream(
    File meloFile,
    MeloVaultHeader header,
    int startByte,
    int endByteInclusive, {
    Uint8List? keyOverride,
  }) async* {
    if (startByte < 0 || endByteInclusive < startByte) return;
    final clampedEnd = min(endByteInclusive, header.payloadLength - 1);
    if (startByte > clampedEnd) return;

    final key = keyOverride ?? await getOrCreateMasterKey();
    final aes = AESEngine()..init(true, KeyParameter(key));
    final raf = await meloFile.open(mode: FileMode.read);
    try {
      var cursor = startByte;
      while (cursor <= clampedEnd) {
        final toRead = min(_streamChunkSize, clampedEnd - cursor + 1);
        await raf.setPosition(headerSize + cursor);
        final chunk = await raf.read(toRead);
        if (chunk.isEmpty) break;
        yield processAesCtrAtOffset(
          aes: aes,
          baseIv: header.iv,
          byteOffset: cursor,
          input: chunk,
        );
        cursor += chunk.length;
      }
    } finally {
      await raf.close();
    }
  }

  /// Core RFC 3686 / NIST SP 800-38A big-endian 128-bit AES-CTR transformation
  /// beginning at arbitrary [byteOffset]. Symmetric for encrypt and decrypt.
  static Uint8List processAesCtrAtOffset({
    required BlockCipher aes,
    required Uint8List baseIv,
    required int byteOffset,
    required Uint8List input,
  }) {
    if (input.isEmpty) return Uint8List(0);
    if (baseIv.length != 16) {
      throw ArgumentError.value(baseIv.length, 'baseIv', 'Must be 16 bytes');
    }

    final output = Uint8List(input.length);
    var blockIndex = byteOffset ~/ 16;
    var inBlockPos = byteOffset % 16;

    final counter = incrementCounterBe(baseIv, blockIndex);
    final keystream = Uint8List(16);
    aes.processBlock(counter, 0, keystream, 0);

    for (var i = 0; i < input.length; i++) {
      if (inBlockPos == 16) {
        blockIndex++;
        incrementCounterInPlace(counter);
        aes.processBlock(counter, 0, keystream, 0);
        inBlockPos = 0;
      }
      output[i] = input[i] ^ keystream[inBlockPos];
      inBlockPos++;
    }
    return output;
  }

  /// Adds [blockIndex] (`>= 0`) to a 16-byte big-endian 128-bit counter block.
  static Uint8List incrementCounterBe(Uint8List baseIv, int blockIndex) {
    final counter = Uint8List.fromList(baseIv);
    var carry = blockIndex;
    for (var i = 15; i >= 0 && carry > 0; i--) {
      final sum = counter[i] + (carry & 0xFF);
      counter[i] = sum & 0xFF;
      carry = (carry >> 8) + (sum >> 8);
    }
    return counter;
  }

  static void incrementCounterInPlace(Uint8List counter) {
    for (var i = 15; i >= 0; i--) {
      final next = (counter[i] + 1) & 0xFF;
      counter[i] = next;
      if (next != 0) break;
    }
  }
}

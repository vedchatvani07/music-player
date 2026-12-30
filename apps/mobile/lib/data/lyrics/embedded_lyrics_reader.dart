import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../models/track.dart';

/// Clean-room pure-Dart Tier 0 offline lyrics reader:
/// 1. `lyrics.lrc` sidecar next to offline audio files / `.m3u8` packages
/// 2. Container tags within the first `8 MiB`:
///    - MP4/M4A `©lyr` atom (`moov/udta/meta/ilst`)
///    - FLAC Vorbis comment (`LYRICS` / `UNSYNCEDLYRICS`)
///    - ID3v2 `USLT` frame (UTF-8 / UTF-16 / Latin-1)
class EmbeddedLyricsReader {
  EmbeddedLyricsReader._();

  static const int maxTagBytes = 8 * 1024 * 1024;
  static final RegExp _stampedLrcRegex = RegExp(
    r'\[\d{1,3}:\d{2}(?:[.:]\d{1,3})?\]',
  );

  static Future<({String? syncedLrc, String? plainLyrics})?> readForTrack(
    Track track,
  ) async {
    final localPath = track.localPath?.trim();
    if (localPath == null || localPath.isEmpty) return null;
    final audioFile = File(localPath);
    if (!await audioFile.exists()) return null;

    // 1. Check sibling `lyrics.lrc` sidecar first.
    final parent = audioFile.parent;
    final sidecarCandidates = <File>[
      File(p.join(parent.path, 'lyrics.lrc')),
      File('${p.withoutExtension(audioFile.path)}.lrc'),
    ];
    for (final sidecar in sidecarCandidates) {
      try {
        if (await sidecar.exists()) {
          final len = await sidecar.length();
          if (len > 0 && len <= maxTagBytes) {
            final raw = await sidecar.readAsString();
            final split = classifyRawLyrics(raw);
            if (split != null) return split;
          }
        }
      } catch (_) {}
    }

    // 2. Read container header/tag bytes up to `8 MiB`.
    try {
      final raf = await audioFile.open();
      try {
        final totalLen = await raf.length();
        final toRead = totalLen < maxTagBytes ? totalLen : maxTagBytes;
        if (toRead <= 12) return null;
        final bytes = await raf.read(toRead);
        final raw = extractFromBytes(bytes);
        if (raw == null || raw.trim().isEmpty) return null;
        return classifyRawLyrics(raw);
      } finally {
        await raf.close();
      }
    } catch (_) {
      return null;
    }
  }

  static ({String? syncedLrc, String? plainLyrics})? classifyRawLyrics(
    String raw,
  ) {
    final clean = raw.trim();
    if (clean.isEmpty) return null;
    final isSynced =
        _stampedLrcRegex.hasMatch(clean) ||
        clean.contains('<p ') ||
        clean.contains('<tt');
    if (isSynced) {
      return (syncedLrc: clean, plainLyrics: null);
    }
    return (syncedLrc: null, plainLyrics: clean);
  }

  static String? extractFromBytes(Uint8List bytes) {
    if (bytes.length < 12) return null;
    if (_startsWithAscii(bytes, 'fLaC')) {
      return _readFlacLyrics(bytes);
    }
    if (_startsWithAscii(bytes, 'ID3')) {
      return _readId3Lyrics(bytes);
    }
    if (_looksLikeMp4(bytes)) {
      return _readMp4Lyrics(bytes);
    }
    return null;
  }

  static bool _startsWithAscii(Uint8List bytes, String sig) {
    if (bytes.length < sig.length) return false;
    for (var i = 0; i < sig.length; i++) {
      if (bytes[i] != sig.codeUnitAt(i)) return false;
    }
    return true;
  }

  static bool _looksLikeMp4(Uint8List bytes) {
    if (bytes.length < 12) return false;
    final type = String.fromCharCodes(bytes.sublist(4, 8));
    return type == 'ftyp' || type == 'moov' || type == 'mdat';
  }

  // ── FLAC Vorbis Comment ──────────────────────────────────────────────────

  static String? _readFlacLyrics(Uint8List bytes) {
    var pos = 4;
    while (pos + 4 <= bytes.length) {
      final header = bytes[pos];
      final isLast = (header & 0x80) != 0;
      final blockType = header & 0x7F;
      final len = (bytes[pos + 1] << 16) | (bytes[pos + 2] << 8) | bytes[pos + 3];
      pos += 4;
      if (pos + len > bytes.length) break;
      if (blockType == 4) {
        final comment = _parseVorbisComment(bytes.sublist(pos, pos + len));
        if (comment != null) return comment;
      }
      pos += len;
      if (isLast) break;
    }
    return null;
  }

  static String? _parseVorbisComment(Uint8List block) {
    if (block.length < 8) return null;
    var pos = 0;
    final vendorLen = _readLe32(block, pos);
    pos += 4;
    if (vendorLen < 0 || pos + vendorLen + 4 > block.length) return null;
    pos += vendorLen;
    final count = _readLe32(block, pos);
    pos += 4;
    String? fallback;
    for (var i = 0; i < count && pos + 4 <= block.length; i++) {
      final entryLen = _readLe32(block, pos);
      pos += 4;
      if (entryLen < 0 || pos + entryLen > block.length) break;
      final raw = utf8.decode(
        block.sublist(pos, pos + entryLen),
        allowMalformed: true,
      );
      pos += entryLen;
      final eq = raw.indexOf('=');
      if (eq <= 0) continue;
      final key = raw.substring(0, eq).trim().toUpperCase();
      final val = raw.substring(eq + 1).trim();
      if (val.isEmpty) continue;
      if (key == 'MELO_LYRICS' || key == 'BITCHORD_LYRICS') return val;
      if (key == 'LYRICS' || key == 'UNSYNCEDLYRICS') fallback ??= val;
    }
    return fallback;
  }

  // ── ID3v2 USLT ───────────────────────────────────────────────────────────

  static String? _readId3Lyrics(Uint8List bytes) {
    if (bytes.length < 10) return null;
    final major = bytes[3];
    if (major < 3 || major > 4) return null;
    final tagSize = _readSyncsafeInt(bytes, 6);
    final limit = (10 + tagSize).clamp(10, bytes.length);
    var pos = 10;
    // Skip extended header if bit 6 set.
    if ((bytes[5] & 0x40) != 0 && pos + 4 <= limit) {
      final extSize = major == 4
          ? _readSyncsafeInt(bytes, pos)
          : _readBe32(bytes, pos);
      pos += (extSize > 0 ? extSize : 0);
    }

    while (pos + 10 <= limit) {
      final id = String.fromCharCodes(bytes.sublist(pos, pos + 4));
      if (id == '\x00\x00\x00\x00') break;
      final frameSize = major == 4
          ? _readSyncsafeInt(bytes, pos + 4)
          : _readBe32(bytes, pos + 4);
      pos += 10;
      if (frameSize <= 0 || pos + frameSize > limit) break;
      if (id == 'USLT') {
        final text = _decodeUslt(bytes.sublist(pos, pos + frameSize));
        if (text != null && text.isNotEmpty) return text;
      }
      pos += frameSize;
    }
    return null;
  }

  static String? _decodeUslt(Uint8List data) {
    if (data.length < 5) return null;
    final encoding = data[0];
    // Bytes 1..3 are ISO-639-2 language code.
    var cursor = 4;
    // Skip null-terminated content descriptor.
    if (encoding == 1 || encoding == 2) {
      while (cursor + 1 < data.length) {
        if (data[cursor] == 0 && data[cursor + 1] == 0) {
          cursor += 2;
          break;
        }
        cursor += 2;
      }
    } else {
      while (cursor < data.length) {
        if (data[cursor] == 0) {
          cursor++;
          break;
        }
        cursor++;
      }
    }
    if (cursor >= data.length) return null;
    final payload = data.sublist(cursor);
    return _decodeId3Text(encoding, payload).trim();
  }

  static String _decodeId3Text(int encoding, Uint8List payload) {
    if (payload.isEmpty) return '';
    if (encoding == 3) {
      return utf8.decode(payload, allowMalformed: true);
    }
    if (encoding == 1 || encoding == 2) {
      var littleEndian = encoding == 2 ? false : true;
      var start = 0;
      if (payload.length >= 2) {
        if (payload[0] == 0xFF && payload[1] == 0xFE) {
          littleEndian = true;
          start = 2;
        } else if (payload[0] == 0xFE && payload[1] == 0xFF) {
          littleEndian = false;
          start = 2;
        }
      }
      final units = <int>[];
      for (var i = start; i + 1 < payload.length; i += 2) {
        final unit = littleEndian
            ? (payload[i] | (payload[i + 1] << 8))
            : ((payload[i] << 8) | payload[i + 1]);
        units.add(unit);
      }
      return String.fromCharCodes(units);
    }
    return latin1.decode(payload, allowInvalid: true);
  }

  // ── MP4 / M4A (`©lyr`) ───────────────────────────────────────────────────

  static String? _readMp4Lyrics(Uint8List bytes) {
    final moov = _findBox(bytes, 0, bytes.length, 'moov');
    if (moov == null) return null;
    final udta = _findBox(bytes, moov.$1, moov.$2, 'udta');
    if (udta == null) return null;
    final meta = _findBox(bytes, udta.$1, udta.$2, 'meta');
    if (meta == null) return null;
    // `meta` is a FullBox with 4 bytes version+flags before children.
    final ilstStart = meta.$1 + 4;
    if (ilstStart >= meta.$2) return null;
    final ilst = _findBox(bytes, ilstStart, meta.$2, 'ilst');
    if (ilst == null) return null;

    var pos = ilst.$1;
    while (pos + 8 <= ilst.$2) {
      final size = _readBe32(bytes, pos);
      if (size < 8 || pos + size > ilst.$2) break;
      final atomType = latin1.decode(bytes.sublist(pos + 4, pos + 8));
      if (atomType == '©lyr' || atomType == '\u00a9lyr') {
        final dataBox = _findBox(bytes, pos + 8, pos + size, 'data');
        if (dataBox != null && dataBox.$2 - dataBox.$1 > 8) {
          final text = utf8
              .decode(bytes.sublist(dataBox.$1 + 8, dataBox.$2), allowMalformed: true)
              .trim();
          if (text.isNotEmpty) return text;
        }
      }
      pos += size;
    }
    return null;
  }

  static (int start, int end)? _findBox(
    Uint8List bytes,
    int start,
    int end,
    String targetType,
  ) {
    var pos = start;
    while (pos + 8 <= end) {
      final declared = _readBe32(bytes, pos);
      var header = 8;
      var size = declared;
      if (declared == 1) {
        if (pos + 16 > end) return null;
        size = _readBe32(bytes, pos + 12);
        header = 16;
      } else if (declared == 0) {
        size = end - pos;
      }
      if (size < header || pos + size > end) return null;
      final type = latin1.decode(bytes.sublist(pos + 4, pos + 8));
      if (type == targetType) {
        return (pos + header, pos + size);
      }
      pos += size;
    }
    return null;
  }

  static int _readLe32(Uint8List b, int o) =>
      b[o] | (b[o + 1] << 8) | (b[o + 2] << 16) | (b[o + 3] << 24);

  static int _readBe32(Uint8List b, int o) =>
      (b[o] << 24) | (b[o + 1] << 16) | (b[o + 2] << 8) | b[o + 3];

  static int _readSyncsafeInt(Uint8List b, int o) =>
      ((b[o] & 0x7F) << 21) |
      ((b[o + 1] & 0x7F) << 14) |
      ((b[o + 2] & 0x7F) << 7) |
      (b[o + 3] & 0x7F);
}

import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/theme/oled_tokens.dart';
import '../theme/oled_theme.dart';

class _QrVersionSpec {
  const _QrVersionSpec(
    this.version,
    this.totalCodewords,
    this.ecPerBlock,
    this.g1Blocks,
    this.g1Data,
    this.g2Blocks,
    this.g2Data,
    this.alignments,
  );

  final int version;
  final int totalCodewords;
  final int ecPerBlock;
  final int g1Blocks;
  final int g1Data;
  final int g2Blocks;
  final int g2Data;
  final List<int> alignments;

  int get dataCodewords => g1Blocks * g1Data + g2Blocks * g2Data;
  int get size => 17 + version * 4;
}

/// Pure-Dart ISO/IEC 18004 QR Code encoder (Byte mode, ECC Level L, Versions 1–25).
class QrMatrix {
  const QrMatrix({required this.version, required this.modules});

  final int version;
  final List<List<bool>> modules;

  int get size => modules.length;

  static const List<_QrVersionSpec> _specs = <_QrVersionSpec>[
    _QrVersionSpec(1, 26, 7, 1, 19, 0, 0, []),
    _QrVersionSpec(2, 44, 10, 1, 34, 0, 0, [6, 18]),
    _QrVersionSpec(3, 70, 15, 1, 55, 0, 0, [6, 22]),
    _QrVersionSpec(4, 100, 20, 1, 80, 0, 0, [6, 26]),
    _QrVersionSpec(5, 134, 26, 1, 108, 0, 0, [6, 30]),
    _QrVersionSpec(6, 172, 18, 2, 68, 0, 0, [6, 34]),
    _QrVersionSpec(7, 196, 20, 2, 78, 0, 0, [6, 22, 38]),
    _QrVersionSpec(8, 242, 24, 2, 97, 0, 0, [6, 24, 42]),
    _QrVersionSpec(9, 292, 30, 2, 116, 0, 0, [6, 26, 46]),
    _QrVersionSpec(10, 346, 18, 2, 68, 2, 69, [6, 28, 50]),
    _QrVersionSpec(11, 404, 20, 4, 81, 0, 0, [6, 30, 54]),
    _QrVersionSpec(12, 466, 24, 2, 92, 2, 93, [6, 32, 58]),
    _QrVersionSpec(13, 532, 26, 4, 107, 0, 0, [6, 34, 62]),
    _QrVersionSpec(14, 581, 30, 3, 115, 1, 116, [6, 26, 46, 66]),
    _QrVersionSpec(15, 655, 22, 5, 87, 1, 88, [6, 26, 48, 70]),
    _QrVersionSpec(16, 733, 24, 5, 98, 1, 99, [6, 26, 50, 74]),
    _QrVersionSpec(17, 815, 28, 1, 107, 5, 108, [6, 30, 54, 78]),
    _QrVersionSpec(18, 901, 30, 5, 120, 1, 121, [6, 30, 56, 82]),
    _QrVersionSpec(19, 991, 28, 3, 113, 4, 114, [6, 30, 58, 86]),
    _QrVersionSpec(20, 1085, 28, 3, 107, 5, 108, [6, 34, 62, 90]),
    _QrVersionSpec(21, 1156, 28, 4, 116, 4, 117, [6, 28, 50, 72, 94]),
    _QrVersionSpec(22, 1258, 28, 2, 111, 7, 112, [6, 26, 50, 74, 98]),
    _QrVersionSpec(23, 1364, 30, 4, 121, 5, 122, [6, 30, 54, 78, 102]),
    _QrVersionSpec(24, 1474, 30, 6, 117, 4, 118, [6, 28, 54, 80, 106]),
    _QrVersionSpec(25, 1588, 26, 8, 106, 4, 107, [6, 32, 58, 84, 110]),
  ];

  static QrMatrix encode(String input) {
    final bytes = utf8.encode(input);
    _QrVersionSpec? chosen;
    for (final spec in _specs) {
      final charCountBits = spec.version <= 9 ? 8 : 16;
      final totalBitsNeeded = 4 + charCountBits + bytes.length * 8;
      if (totalBitsNeeded <= spec.dataCodewords * 8) {
        chosen = spec;
        break;
      }
    }
    if (chosen == null) {
      throw ArgumentError('QR payload exceeds supported capacity (${bytes.length} bytes).');
    }

    final dataCodewords = _buildDataCodewords(bytes, chosen);
    final interleaved = _interleaveWithEcc(dataCodewords, chosen);
    final size = chosen.size;

    final isFunction = List.generate(size, (_) => List<bool>.filled(size, false));
    final baseGrid = List.generate(size, (_) => List<bool>.filled(size, false));

    _drawFunctionPatterns(baseGrid, isFunction, chosen);
    _placeDataBits(baseGrid, isFunction, interleaved);

    var bestPenalty = 1 << 30;
    var bestGrid = baseGrid;
    for (var mask = 0; mask < 8; mask++) {
      final candidate = List.generate(
        size,
        (r) => List<bool>.from(baseGrid[r]),
      );
      _applyMask(candidate, isFunction, mask);
      _drawFormatBits(candidate, mask);
      final penalty = _evaluatePenalty(candidate);
      if (penalty < bestPenalty) {
        bestPenalty = penalty;
        bestGrid = candidate;
      }
    }

    return QrMatrix(
      version: chosen.version,
      modules: List<List<bool>>.unmodifiable(
        bestGrid.map(List<bool>.unmodifiable),
      ),
    );
  }

  static List<int> _buildDataCodewords(List<int> bytes, _QrVersionSpec spec) {
    final bits = <int>[];
    void appendBits(int val, int len) {
      for (var i = len - 1; i >= 0; i--) {
        bits.add((val >> i) & 1);
      }
    }

    // Byte mode indicator (0100) + byte length.
    appendBits(0x4, 4);
    appendBits(bytes.length, spec.version <= 9 ? 8 : 16);
    for (final b in bytes) {
      appendBits(b, 8);
    }

    final capacityBits = spec.dataCodewords * 8;
    final terminatorLen = math.min(4, capacityBits - bits.length);
    appendBits(0, terminatorLen);
    while (bits.length % 8 != 0) {
      bits.add(0);
    }

    final codewords = <int>[];
    for (var i = 0; i < bits.length; i += 8) {
      var byte = 0;
      for (var j = 0; j < 8; j++) {
        byte = (byte << 1) | bits[i + j];
      }
      codewords.add(byte);
    }

    const padBytes = <int>[0xEC, 0x11];
    var padIdx = 0;
    while (codewords.length < spec.dataCodewords) {
      codewords.add(padBytes[padIdx % 2]);
      padIdx++;
    }
    return codewords;
  }

  static List<int> _interleaveWithEcc(List<int> data, _QrVersionSpec spec) {
    final blocks = <List<int>>[];
    final ecBlocks = <List<int>>[];
    final divisor = _rsComputeDivisor(spec.ecPerBlock);

    var offset = 0;
    for (var i = 0; i < spec.g1Blocks; i++) {
      final block = data.sublist(offset, offset + spec.g1Data);
      offset += spec.g1Data;
      blocks.add(block);
      ecBlocks.add(_rsComputeRemainder(block, divisor));
    }
    for (var i = 0; i < spec.g2Blocks; i++) {
      final block = data.sublist(offset, offset + spec.g2Data);
      offset += spec.g2Data;
      blocks.add(block);
      ecBlocks.add(_rsComputeRemainder(block, divisor));
    }

    final maxDataLen = math.max(spec.g1Data, spec.g2Data);
    final result = <int>[];
    for (var col = 0; col < maxDataLen; col++) {
      for (final block in blocks) {
        if (col < block.length) {
          result.add(block[col]);
        }
      }
    }
    for (var col = 0; col < spec.ecPerBlock; col++) {
      for (final ec in ecBlocks) {
        result.add(ec[col]);
      }
    }
    return result;
  }

  static int _gfMultiply(int x, int y) {
    var z = 0;
    for (var i = 7; i >= 0; i--) {
      z = (z << 1) ^ ((z >> 7) * 0x11D);
      z ^= ((y >> i) & 1) * x;
    }
    return z;
  }

  static List<int> _rsComputeDivisor(int degree) {
    final result = List<int>.filled(degree, 0);
    result[degree - 1] = 1;
    var root = 1;
    for (var i = 0; i < degree; i++) {
      for (var j = 0; j < degree; j++) {
        result[j] = _gfMultiply(result[j], root);
        if (j + 1 < degree) {
          result[j] ^= result[j + 1];
        }
      }
      root = _gfMultiply(root, 0x02);
    }
    return result;
  }

  static List<int> _rsComputeRemainder(List<int> data, List<int> divisor) {
    final result = List<int>.filled(divisor.length, 0);
    for (final b in data) {
      final factor = b ^ result[0];
      for (var i = 0; i < result.length - 1; i++) {
        result[i] = result[i + 1];
      }
      result[result.length - 1] = 0;
      for (var i = 0; i < divisor.length; i++) {
        result[i] ^= _gfMultiply(divisor[i], factor);
      }
    }
    return result;
  }

  static void _drawFunctionPatterns(
    List<List<bool>> grid,
    List<List<bool>> isFunc,
    _QrVersionSpec spec,
  ) {
    final size = spec.size;

    void setMod(int r, int c, bool dark) {
      if (r < 0 || r >= size || c < 0 || c >= size) return;
      grid[r][c] = dark;
      isFunc[r][c] = true;
    }

    // Timing patterns
    for (var i = 0; i < size; i++) {
      setMod(6, i, i % 2 == 0);
      setMod(i, 6, i % 2 == 0);
    }

    // Finder patterns + 1px white separator
    void drawFinder(int top, int left) {
      for (var dy = -1; dy <= 7; dy++) {
        for (var dx = -1; dx <= 7; dx++) {
          final r = top + dy;
          final c = left + dx;
          final dist = math.max((dy - 3).abs(), (dx - 3).abs());
          final dark = dist != 2 && dist != 4;
          setMod(r, c, dark);
        }
      }
    }

    drawFinder(0, 0);
    drawFinder(0, size - 7);
    drawFinder(size - 7, 0);

    // Alignment patterns
    final pos = spec.alignments;
    for (var i = 0; i < pos.length; i++) {
      for (var j = 0; j < pos.length; j++) {
        final isCorner =
            (i == 0 && j == 0) ||
            (i == 0 && j == pos.length - 1) ||
            (i == pos.length - 1 && j == 0);
        if (isCorner) continue;
        final cy = pos[i];
        final cx = pos[j];
        for (var dy = -2; dy <= 2; dy++) {
          for (var dx = -2; dx <= 2; dx++) {
            final dist = math.max(dy.abs(), dx.abs());
            setMod(cy + dy, cx + dx, dist != 1);
          }
        }
      }
    }

    // Reserve format info strips (filled later per mask)
    for (var i = 0; i <= 8; i++) {
      if (i != 6) {
        setMod(8, i, false);
        setMod(i, 8, false);
      }
    }
    for (var i = 0; i < 8; i++) {
      setMod(8, size - 1 - i, false);
      if (i < 7) {
        setMod(size - 1 - i, 8, false);
      }
    }
    // Dark module
    setMod(size - 8, 8, true);

    // Version info (>= 7)
    if (spec.version >= 7) {
      var rem = spec.version;
      for (var i = 0; i < 12; i++) {
        rem = (rem << 1) ^ ((rem >> 11) * 0x1F25);
      }
      final bits = (spec.version << 12) | rem;
      for (var i = 0; i < 18; i++) {
        final dark = ((bits >> i) & 1) == 1;
        final a = size - 11 + i % 3;
        final b = i ~/ 3;
        setMod(a, b, dark);
        setMod(b, a, dark);
      }
    }
  }

  static void _placeDataBits(
    List<List<bool>> grid,
    List<List<bool>> isFunc,
    List<int> codewords,
  ) {
    final size = grid.length;
    var bitIndex = 0;
    final totalBits = codewords.length * 8;
    var upward = true;

    for (var right = size - 1; right >= 1; right -= 2) {
      if (right == 6) right = 5;
      for (var vert = 0; vert < size; vert++) {
        final r = upward ? (size - 1 - vert) : vert;
        for (var j = 0; j < 2; j++) {
          final c = right - j;
          if (!isFunc[r][c]) {
            var dark = false;
            if (bitIndex < totalBits) {
              final byte = codewords[bitIndex >> 3];
              final bitOffset = 7 - (bitIndex & 7);
              dark = ((byte >> bitOffset) & 1) == 1;
              bitIndex++;
            }
            grid[r][c] = dark;
          }
        }
      }
      upward = !upward;
    }
  }

  static void _applyMask(
    List<List<bool>> grid,
    List<List<bool>> isFunc,
    int mask,
  ) {
    final size = grid.length;
    for (var r = 0; r < size; r++) {
      for (var c = 0; c < size; c++) {
        if (isFunc[r][c]) continue;
        final invert = switch (mask) {
          0 => (r + c) % 2 == 0,
          1 => r % 2 == 0,
          2 => c % 3 == 0,
          3 => (r + c) % 3 == 0,
          4 => ((r ~/ 2) + (c ~/ 3)) % 2 == 0,
          5 => (r * c) % 2 + (r * c) % 3 == 0,
          6 => ((r * c) % 2 + (r * c) % 3) % 2 == 0,
          _ => ((r + c) % 2 + (r * c) % 3) % 2 == 0,
        };
        if (invert) {
          grid[r][c] = !grid[r][c];
        }
      }
    }
  }

  static void _drawFormatBits(List<List<bool>> grid, int mask) {
    final size = grid.length;
    // ECC L = 01
    final data = (1 << 3) | mask;
    var rem = data;
    for (var i = 0; i < 10; i++) {
      rem = (rem << 1) ^ ((rem >> 9) * 0x537);
    }
    final bits = ((data << 10) | rem) ^ 0x5412;

    for (var i = 0; i <= 5; i++) {
      grid[8][i] = ((bits >> i) & 1) == 1;
    }
    grid[8][7] = ((bits >> 6) & 1) == 1;
    grid[8][8] = ((bits >> 7) & 1) == 1;
    grid[7][8] = ((bits >> 8) & 1) == 1;
    for (var i = 9; i < 15; i++) {
      grid[14 - i][8] = ((bits >> i) & 1) == 1;
    }

    for (var i = 0; i < 8; i++) {
      grid[8][size - 1 - i] = ((bits >> i) & 1) == 1;
    }
    for (var i = 8; i < 15; i++) {
      grid[size - 15 + i][8] = ((bits >> i) & 1) == 1;
    }
    grid[size - 8][8] = true;
  }

  static int _evaluatePenalty(List<List<bool>> grid) {
    final n = grid.length;
    var result = 0;

    // Rule 1: 5+ consecutive same-color modules in rows & columns
    for (var r = 0; r < n; r++) {
      var runColor = grid[r][0];
      var runLen = 1;
      for (var c = 1; c < n; c++) {
        if (grid[r][c] == runColor) {
          runLen++;
        } else {
          if (runLen >= 5) result += 3 + (runLen - 5);
          runColor = grid[r][c];
          runLen = 1;
        }
      }
      if (runLen >= 5) result += 3 + (runLen - 5);
    }
    for (var c = 0; c < n; c++) {
      var runColor = grid[0][c];
      var runLen = 1;
      for (var r = 1; r < n; r++) {
        if (grid[r][c] == runColor) {
          runLen++;
        } else {
          if (runLen >= 5) result += 3 + (runLen - 5);
          runColor = grid[r][c];
          runLen = 1;
        }
      }
      if (runLen >= 5) result += 3 + (runLen - 5);
    }

    // Rule 2: 2x2 blocks
    for (var r = 0; r < n - 1; r++) {
      for (var c = 0; c < n - 1; c++) {
        final col = grid[r][c];
        if (col == grid[r][c + 1] &&
            col == grid[r + 1][c] &&
            col == grid[r + 1][c + 1]) {
          result += 3;
        }
      }
    }

    // Rule 4: dark ratio
    var darkCount = 0;
    for (final row in grid) {
      for (final cell in row) {
        if (cell) darkCount++;
      }
    }
    final k = ((darkCount * 20 - n * n * 10).abs()) ~/ (n * n);
    result += k * 10;
    return result;
  }
}

class QrCodeWidget extends StatelessWidget {
  const QrCodeWidget({
    super.key,
    required this.data,
    this.size = 220,
    this.padding = 12,
  });

  final String data;
  final double size;
  final double padding;

  @override
  Widget build(BuildContext context) {
    final matrix = QrMatrix.encode(data);
    return Container(
      width: size,
      height: size,
      padding: EdgeInsets.all(padding),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
      ),
      child: CustomPaint(
        painter: _QrCodePainter(matrix),
        size: Size.square(size - padding * 2),
      ),
    );
  }
}

class _QrCodePainter extends CustomPainter {
  const _QrCodePainter(this.matrix);

  final QrMatrix matrix;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = Colors.black
      ..style = PaintingStyle.fill;
    final n = matrix.size;
    final modSize = size.width / n;
    for (var r = 0; r < n; r++) {
      final row = matrix.modules[r];
      for (var c = 0; c < n; c++) {
        if (row[c]) {
          canvas.drawRect(
            Rect.fromLTWH(
              c * modSize,
              r * modSize,
              modSize + 0.15,
              modSize + 0.15,
            ),
            paint,
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(covariant _QrCodePainter oldDelegate) =>
      oldDelegate.matrix != matrix;
}

Future<void> showQrShareSheet(
  BuildContext context, {
  required String title,
  required String subtitle,
  required String payload,
  String? badgeText,
}) {
  return showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    backgroundColor: OledTokens.obsidianElevated,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (ctx) {
      return SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(title, style: OledTokens.sectionHeader),
              const SizedBox(height: 4),
              Text(
                subtitle,
                style: OledTokens.microLabel,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 18),
              QrCodeWidget(data: payload, size: 224),
              if (badgeText != null && badgeText.isNotEmpty) ...[
                const SizedBox(height: 14),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 7,
                  ),
                  decoration: BoxDecoration(
                    color: OledTokens.obsidianSurface,
                    borderRadius: BorderRadius.circular(99),
                    border: Border.all(color: OledTheme.hairlineColor),
                  ),
                  child: Text(
                    badgeText,
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 2,
                      fontSize: 13,
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () {
                        Clipboard.setData(ClipboardData(text: payload));
                        ScaffoldMessenger.maybeOf(ctx)
                          ?..hideCurrentSnackBar()
                          ..showSnackBar(
                            const SnackBar(
                              content: Text('Share link copied'),
                            ),
                          );
                      },
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.white,
                        side: BorderSide(color: OledTheme.hairlineColor),
                        minimumSize: const Size.fromHeight(46),
                      ),
                      icon: const Icon(Icons.copy_rounded, size: 16),
                      label: const Text('Copy Link'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: FilledButton(
                      onPressed: () => Navigator.of(ctx).pop(),
                      style: FilledButton.styleFrom(
                        backgroundColor: Colors.white,
                        foregroundColor: OledTokens.oledBlack,
                        minimumSize: const Size.fromHeight(46),
                      ),
                      child: const Text(
                        'Done',
                        style: TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    },
  );
}

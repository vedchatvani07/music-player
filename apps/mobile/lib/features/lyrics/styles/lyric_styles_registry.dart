import 'package:material_ui/material_ui.dart';

import '../../../core/theme/oled_tokens.dart';
import '../lyric_style_id.dart';
import '../lyric_viewport.dart';
import 'branches_style.dart';
import 'codestyle_style.dart';
import 'codestyle_visual_style.dart';
import 'constellation_style.dart';
import 'glass_lens_style.dart';
import 'gravity_drop_style.dart';
import 'hyperspace_style.dart';
import 'native_design_style.dart';
import 'redacted_style.dart';
import 'ship_style.dart';
import 'split_flap_style.dart';
import 'visual_style.dart';
import 'web_silk_style.dart';

/// Metadata & thumbnail preview specification for one of the 13 Desktop styles.
@immutable
class LyricStyleDescriptor {
  const LyricStyleDescriptor({
    required this.id,
    required this.name,
    required this.subtitle,
    required this.previewGradient,
    required this.previewWidget,
  });

  final LyricStyleId id;
  final String name;
  final String subtitle;
  final Gradient previewGradient;
  final Widget previewWidget;
}

/// All 13 Desktop styles in exact Desktop order.
final List<LyricStyleDescriptor> kAllLyricStyleDescriptors =
    List<LyricStyleDescriptor>.unmodifiable([
      LyricStyleDescriptor(
        id: LyricStyleId.ship,
        name: LyricStyleId.ship.displayName,
        subtitle: 'Floating stage spotlight',
        previewGradient: const RadialGradient(
          colors: [Color(0xFF1B4D7C), Color(0xFF0D2847), Color(0xFF081A2E)],
        ),
        previewWidget: const _ShipPreview(),
      ),
      LyricStyleDescriptor(
        id: LyricStyleId.visual,
        name: LyricStyleId.visual.displayName,
        subtitle: 'Expressive emoji cascade',
        previewGradient: const RadialGradient(
          colors: [Color(0xFF13705D), Color(0xFF0A493C), Color(0xFF062B23)],
        ),
        previewWidget: const Text(
          '🔥 ignite',
          style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Colors.white),
        ),
      ),
      LyricStyleDescriptor(
        id: LyricStyleId.codestyle,
        name: LyricStyleId.codestyle.displayName,
        subtitle: 'Monospace live stream',
        previewGradient: const RadialGradient(
          colors: [Color(0xFF212C40), Color(0xFF151D2C), Color(0xFF0C111A)],
        ),
        previewWidget: const _ThemeAwareMonoText(
          '> run▌',
          fontSize: 12,
          color: Colors.white,
        ),
      ),
      LyricStyleDescriptor(
        id: LyricStyleId.codestyleVisual,
        name: LyricStyleId.codestyleVisual.displayName,
        subtitle: 'Monospace + floating emojis',
        previewGradient: const RadialGradient(
          colors: [Color(0xFF521F5F), Color(0xFF34123D), Color(0xFF1C0821)],
        ),
        previewWidget: const _ThemeAwareMonoText(
          '✦ // glow',
          fontSize: 11.5,
          color: Colors.white,
        ),
      ),
      LyricStyleDescriptor(
        id: LyricStyleId.branches,
        name: LyricStyleId.branches.displayName,
        subtitle: 'Organic vine & nodes',
        previewGradient: const RadialGradient(
          colors: [Color(0xFF155842), Color(0xFF0E3D2D), Color(0xFF08251B)],
        ),
        previewWidget: const Icon(Icons.account_tree_outlined, color: Colors.white70, size: 20),
      ),
      LyricStyleDescriptor(
        id: LyricStyleId.web,
        name: LyricStyleId.web.displayName,
        subtitle: 'Radial woven silk',
        previewGradient: const RadialGradient(
          colors: [Color(0xFF5F2B12), Color(0xFF401D0C), Color(0xFF261107)],
        ),
        previewWidget: const Icon(Icons.hub_outlined, color: Colors.white70, size: 20),
      ),
      LyricStyleDescriptor(
        id: LyricStyleId.constellation,
        name: LyricStyleId.constellation.displayName,
        subtitle: 'Celestial star chart',
        previewGradient: const RadialGradient(
          colors: [Color(0xFF242661), Color(0xFF15173C), Color(0xFF0D0E26)],
        ),
        previewWidget: const Text(
          '✦ · ✦',
          style: TextStyle(fontSize: 13, color: Colors.white),
        ),
      ),
      LyricStyleDescriptor(
        id: LyricStyleId.nativeDesign,
        name: LyricStyleId.nativeDesign.displayName,
        subtitle: 'Live message bubbles',
        previewGradient: const RadialGradient(
          colors: [Color(0xFF163A66), Color(0xFF09182C), Color(0xFF05080F)],
        ),
        previewWidget: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          decoration: BoxDecoration(
            color: const Color(0xFF0A84FF),
            borderRadius: BorderRadius.circular(99),
          ),
          child: const Text(
            'Good night',
            style: TextStyle(fontSize: 10, color: Colors.white, fontWeight: FontWeight.w600),
          ),
        ),
      ),
      LyricStyleDescriptor(
        id: LyricStyleId.splitFlap,
        name: LyricStyleId.splitFlap.displayName,
        subtitle: 'Mechanical flip tiles',
        previewGradient: const RadialGradient(
          colors: [Color(0xFF4A3519), Color(0xFF24190C), Color(0xFF120C06)],
        ),
        previewWidget: const _ThemeAwareMonoText(
          '[M][E][L][Ø]',
          fontSize: 10.5,
          color: Color(0xFFFEF3C7),
          fontWeight: FontWeight.w700,
        ),
      ),
      LyricStyleDescriptor(
        id: LyricStyleId.redacted,
        name: LyricStyleId.redacted.displayName,
        subtitle: 'Classified reveal bars',
        previewGradient: const RadialGradient(
          colors: [Color(0xFF5C1824), Color(0xFF330D15), Color(0xFF170609)],
        ),
        previewWidget: const _ThemeAwareMonoText(
          'NOW ████',
          fontSize: 11,
          color: Colors.white,
        ),
      ),
      LyricStyleDescriptor(
        id: LyricStyleId.glassLens,
        name: LyricStyleId.glassLens.displayName,
        subtitle: 'Optical focus pill',
        previewGradient: const RadialGradient(
          colors: [Color(0xFF1E3B70), Color(0xFF112247), Color(0xFF070E21)],
        ),
        previewWidget: Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
          decoration: BoxDecoration(
            color: Colors.white24,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: Colors.white38, width: 0.7),
          ),
          child: const Text('clear', style: TextStyle(fontSize: 11, color: Colors.white)),
        ),
      ),
      LyricStyleDescriptor(
        id: LyricStyleId.gravityDrop,
        name: LyricStyleId.gravityDrop.displayName,
        subtitle: 'Weighted spring bounce',
        previewGradient: const RadialGradient(
          colors: [Color(0xFF2B325C), Color(0xFF181C36), Color(0xFF0B0D1A)],
        ),
        previewWidget: const Text(
          'heavy drop',
          style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: Colors.white),
        ),
      ),
      LyricStyleDescriptor(
        id: LyricStyleId.hyperspace,
        name: LyricStyleId.hyperspace.displayName,
        subtitle: '3D warp-speed streaks',
        previewGradient: const RadialGradient(
          colors: [Color(0xFF31256B), Color(0xFF19123B), Color(0xFF09061A)],
        ),
        previewWidget: const Text(
          'warp ✦',
          style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w900, color: Colors.white),
        ),
      ),
    ]);

/// Renders any of the 13 animated lyric styles for [frame].
Widget buildLyricStyleWidget(
  LyricStyleId styleId,
  LyricFrameState frame, {
  ValueChanged<Duration>? onSeek,
  bool isLandscapeDesk = false,
}) {
  final Widget child = switch (styleId) {
    LyricStyleId.ship => ShipLyricStyle(
        frame: frame,
        isLandscapeDesk: isLandscapeDesk,
      ),
    LyricStyleId.visual => VisualLyricStyle(
        frame: frame,
        isLandscapeDesk: isLandscapeDesk,
      ),
    LyricStyleId.codestyle => CodestyleLyricStyle(
        frame: frame,
        isLandscapeDesk: isLandscapeDesk,
      ),
    LyricStyleId.codestyleVisual => CodestyleVisualLyricStyle(
        frame: frame,
        isLandscapeDesk: isLandscapeDesk,
      ),
    LyricStyleId.branches => BranchesLyricStyle(frame: frame),
    LyricStyleId.web => WebSilkLyricStyle(
        frame: frame,
        isLandscapeDesk: isLandscapeDesk,
      ),
    LyricStyleId.constellation => ConstellationLyricStyle(
        frame: frame,
        isLandscapeDesk: isLandscapeDesk,
      ),
    LyricStyleId.nativeDesign => NativeDesignLyricStyle(
        frame: frame,
        onSeek: onSeek,
      ),
    LyricStyleId.splitFlap => SplitFlapLyricStyle(
        frame: frame,
        isLandscapeDesk: isLandscapeDesk,
      ),
    LyricStyleId.redacted => RedactedLyricStyle(
        frame: frame,
        isLandscapeDesk: isLandscapeDesk,
      ),
    LyricStyleId.glassLens => GlassLensLyricStyle(
        frame: frame,
        isLandscapeDesk: isLandscapeDesk,
      ),
    LyricStyleId.gravityDrop => GravityDropLyricStyle(
        frame: frame,
        isLandscapeDesk: isLandscapeDesk,
      ),
    LyricStyleId.hyperspace => HyperspaceLyricStyle(
        frame: frame,
        isLandscapeDesk: isLandscapeDesk,
      ),
  };

  return DefaultTextStyle.merge(
    style: TextStyle(fontFamily: frame.lyricFontFamily),
    child: child,
  );
}

class _ThemeAwareMonoText extends StatelessWidget {
  const _ThemeAwareMonoText(
    this.text, {
    required this.fontSize,
    required this.color,
    this.fontWeight,
  });

  final String text;
  final double fontSize;
  final Color color;
  final FontWeight? fontWeight;

  @override
  Widget build(BuildContext context) {
    final activeThemeFont = Theme.of(context).textTheme.bodyMedium?.fontFamily;
    final monoFamily = activeThemeFont == 'Satoshi' ? 'MeloMono' : null;
    return Text(
      text,
      style: TextStyle(
        fontFamily: monoFamily,
        fontSize: fontSize,
        color: color,
        fontWeight: fontWeight,
      ),
    );
  }
}

class _ShipPreview extends StatelessWidget {
  const _ShipPreview();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(3),
      ),
      child: const Text(
        'city',
        style: TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.w800,
          color: OledTokens.oledBlack,
        ),
      ),
    );
  }
}

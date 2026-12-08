import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:dreamisle/src/rust/models.dart';

/// Shared cross-platform typography fallback so Windows renders crisp
/// Microsoft YaHei UI / Segoe UI instead of mismatched fallback glyphs.
const List<String> kDreamFontFallback = [
  'Microsoft YaHei UI',
  'PingFang SC',
  'Hiragino Sans GB',
  'Noto Sans CJK SC',
  'sans-serif',
];

const String kDreamFontFamily = 'Segoe UI';

/// Calibrated Dreamisle + Apple Liquid Glass visual tokens:
/// - Breathing diagonal canvas gradients (never flat pure #FFFFFF or #000000)
/// - Luminous HSL-lifted cover ambient clouds so light mode stays bright & translucent
/// - Concentric superellipse radii + recessed frosted glass slots vs solid workpane tokens
class DreamTokens {
  final bool isLight;

  const DreamTokens(this.isLight);

  factory DreamTokens.of(BuildContext context) {
    final b = CupertinoTheme.maybeBrightnessOf(context) ??
        MediaQuery.maybePlatformBrightnessOf(context) ??
        Brightness.light;
    return DreamTokens(b == Brightness.light);
  }

  // Primary ink hierarchy (deep plum ink on light, luminous white on dark)
  Color get ink1 => isLight ? const Color(0xFF2B2336) : const Color(0xFFFFFFFF);
  Color get ink2 =>
      isLight ? const Color(0xBF2B2336) : const Color(0xC8FFFFFF);
  Color get ink3 =>
      isLight ? const Color(0x942B2336) : const Color(0x9EFFFFFF);
  Color get ink4 =>
      isLight ? const Color(0x6E2B2336) : const Color(0x75FFFFFF);

  // Lyrics ink (pure crisp ink on light so depth-blurred lyrics stay legible)
  Color get lyric1 => isLight ? const Color(0xFF0A080E) : const Color(0xFFFFFFFF);
  Color get lyric2 =>
      isLight ? const Color(0xB80A080E) : const Color(0xBFFFFFFF);
  Color get lyric3 =>
      isLight ? const Color(0xA60A080E) : const Color(0x9EFFFFFF);
  Color get lyric4 =>
      isLight ? const Color(0x780A080E) : const Color(0x85FFFFFF);

  // Breathing diagonal canvas base (skill.md §1.1)
  Color get baseBg => isLight ? const Color(0xFFF3EFF8) : const Color(0xFF140D1D);
  Color get canvasGradA =>
      isLight ? const Color(0xFFEEF1F8) : const Color(0xFF0E0916);
  Color get canvasGradB =>
      isLight ? const Color(0xFFF7F5FC) : const Color(0xFF1A1026);
  Color get canvasGradC =>
      isLight ? const Color(0xFFECE9F5) : const Color(0xFF0B0712);

  // Luminous center atmospheric veil (keeps light-mode center stage radiant)
  Color get veil1 =>
      isLight ? const Color(0x40FFFFFF) : const Color(0x2E140A1E);
  Color get veil2 =>
      isLight ? const Color(0x1CFFFFFF) : const Color(0x7808040D);

  // Default ambient light-field blobs
  List<Color> get defaultBlobs => isLight
      ? const [
          Color(0x949D88FA),
          Color(0x90FF94B0),
          Color(0x76FFC4A8),
          Color(0x86E49AF0),
        ]
      : const [
          Color(0xE0784CE8),
          Color(0xD4E23E58),
          Color(0xB0D28462),
          Color(0xA8AE4CC2),
        ];

  /// Maps cover RGB palette into luminous airy pastel (light) or jewel (dark)
  /// ambient clouds so dark covers never turn light mode muddy.
  List<Color> ambientBlobsFromPalette(List<PaletteRgb> palette) {
    if (palette.length < 4) return defaultBlobs;

    if (isLight) {
      const alphas = [0.56, 0.52, 0.44, 0.46];
      return List.generate(4, (i) {
        final c = palette[i];
        final hsl = HSLColor.fromColor(Color.fromARGB(255, c.r, c.g, c.b));
        final liftedSat = hsl.saturation < 0.08
            ? hsl.saturation
            : (hsl.saturation * 1.45 + 0.12).clamp(0.35, 0.90);
        final liftedLight = (0.60 + hsl.lightness * 0.22).clamp(0.64, 0.82);
        return HSLColor.fromAHSL(
          alphas[i],
          hsl.hue,
          liftedSat,
          liftedLight,
        ).toColor();
      });
    }

    const alphas = [0.84, 0.78, 0.66, 0.64];
    return List.generate(4, (i) {
      final c = palette[i];
      final hsl = HSLColor.fromColor(Color.fromARGB(255, c.r, c.g, c.b));
      final richSat = hsl.saturation < 0.08
          ? hsl.saturation
          : (hsl.saturation * 1.32 + 0.06).clamp(0.32, 0.90);
      final deepLight = hsl.lightness.clamp(0.28, 0.56);
      return HSLColor.fromAHSL(
        alphas[i],
        hsl.hue,
        richSat,
        deepLight,
      ).toColor();
    });
  }

  // Edge-hugging bottom bar chrome: translucent glass that lets the light-field breathe through
  Color get barBg =>
      isLight ? const Color(0x6EFFFFFF) : const Color(0x78140E1D);
  Color get barBorder =>
      isLight ? const Color(0x282B2336) : const Color(0x1EFFFFFF);

  // Frosted recessed slots inside Liquid Glass sheets (skill.md §1.1: 56% white light / 7.5% dark)
  Color get glassRecessedFill =>
      isLight ? const Color(0x8EFFFFFF) : const Color(0x13FFFFFF);
  Color get glassRecessedBorder =>
      isLight ? const Color(0xC7FFFFFF) : const Color(0x24FFFFFF);

  // Clean solid workpane (macOS 26 Settings right pane: #F2F2F7 light / #09090B dark)
  Color get solidPaneBg =>
      isLight ? const Color(0xFFF2F2F7) : const Color(0xFF0E0C14);
  Color get solidCardBg =>
      isLight ? const Color(0xFFFFFFFF) : const Color(0xFF1A1624);
  Color get solidCardBorder =>
      isLight ? const Color(0x122B2336) : const Color(0x18FFFFFF);

  // Hairlines & interactive fills
  Color get hair =>
      isLight ? const Color(0x182B2336) : const Color(0x18FFFFFF);
  Color get cardBg =>
      isLight ? const Color(0x122B2336) : const Color(0x12FFFFFF);
  Color get fieldBg =>
      isLight ? const Color(0x52FFFFFF) : const Color(0x1CFFFFFF);
  Color get rowHover =>
      isLight ? const Color(0x0E2B2336) : const Color(0x14FFFFFF);
  Color get rowOn =>
      isLight ? const Color(0x162B2336) : const Color(0x20FFFFFF);

  // Brand accents & primary pills
  Color get accent => isLight ? const Color(0xFFD4435E) : const Color(0xFFFF8EA0);
  Color get accentSolid =>
      isLight ? const Color(0xFFC83E5B) : const Color(0xFFFF8EA0);
  Color get onAccent =>
      isLight ? const Color(0xFFFFFFFF) : const Color(0xFF1A0B10);
  Color get track =>
      isLight ? const Color(0x222B2336) : const Color(0x26FFFFFF);
  Color get playBg => isLight ? const Color(0xFF2B2336) : const Color(0xFFFFFFFF);
  Color get playInk =>
      isLight ? const Color(0xFFFFFFFF) : const Color(0xFF2A1C2E);
  Color get chrome =>
      isLight ? const Color(0xAA2B2336) : const Color(0xBAFFFFFF);
  Color get shadowSoft =>
      isLight ? const Color(0x142B2336) : const Color(0x5A000000);

  // Vinyl disc palette
  Color get discGrooveA =>
      isLight ? const Color(0xFF221F2B) : const Color(0xFF191522);
  Color get discGrooveB =>
      isLight ? const Color(0xFF332E3F) : const Color(0xFF272233);
  Color get discBase =>
      isLight ? const Color(0xFF26232D) : const Color(0xFF1A1721);
  Color get discEdge =>
      isLight ? const Color(0x66FFFFFF) : const Color(0x28FFFFFF);
  Color get discRim =>
      isLight ? const Color(0x14000000) : const Color(0x1CFFFFFF);
  Color get discShadow =>
      isLight ? const Color(0x28000000) : const Color(0x5A000000);
  Color get labelRing =>
      isLight ? const Color(0xCCFFFFFF) : const Color(0x4DFFFFFF);

  // Quality tier badges
  (Color fg, Color bd, Color bg, String label) tierStyle(String tier) {
    switch (tier) {
      case 'hires':
        return (
          isLight ? const Color(0xFF9A6B12) : const Color(0xFFF6C86A),
          isLight ? const Color(0x73BE8C28) : const Color(0x59F6C86A),
          isLight ? const Color(0x38F6C86A) : const Color(0x18F6C86A),
          'Hi-Res',
        );
      case 'sq':
        return (
          isLight ? const Color(0xFF6B3FC4) : const Color(0xFFB18CF0),
          isLight ? const Color(0x73825AD2) : const Color(0x59B18CF0),
          isLight ? const Color(0x33B18CF0) : const Color(0x1AB18CF0),
          'SQ',
        );
      case 'hq':
        return (
          isLight ? const Color(0xFF0A7A52) : const Color(0xFF2EE6A8),
          isLight ? const Color(0x6614A06E) : const Color(0x4D2EE6A8),
          isLight ? const Color(0x2E2EE6A8) : const Color(0x162EE6A8),
          'HQ',
        );
      default:
        return (
          isLight ? const Color(0xFF6A7085) : const Color(0xFF9AA1B5),
          isLight ? const Color(0x4D646E87) : const Color(0x24FFFFFF),
          isLight ? const Color(0x1F788296) : const Color(0x0EFFFFFF),
          'STD',
        );
    }
  }
}

/// Concentric superellipse inner radius formula (skill.md §1.1).
double concentricRadius(double outer, double inset, {double min = 8.0}) {
  final r = outer - inset;
  return r < min ? min : r;
}

String formatDurationMs(BigInt msBig) {
  final totalSec = (msBig.toInt() ~/ 1000).clamp(0, 359999);
  final m = totalSec ~/ 60;
  final s = totalSec % 60;
  return '$m:${s.toString().padLeft(2, '0')}';
}

String formatDurationInt(int ms) {
  final totalSec = (ms ~/ 1000).clamp(0, 359999);
  final m = totalSec ~/ 60;
  final s = totalSec % 60;
  return '$m:${s.toString().padLeft(2, '0')}';
}

String eqPresetLabel(String id) {
  switch (id) {
    case 'flat':
      return '平直';
    case 'custom':
      return '自定义';
    case 'clear':
      return '清澈';
    case 'hifi':
      return 'Hi-Fi';
    case 'vocal':
      return '人声';
    case 'pop':
      return '流行';
    case 'acg':
      return 'ACG';
    case 'rock':
      return '摇滚';
    case 'acoustic':
      return '原声';
    case 'classical':
      return '古典';
    case 'electronic':
      return '电子';
    case 'bass':
      return '低音';
    case 'jazz':
      return '爵士';
    case 'night':
      return '深夜';
    default:
      return id;
  }
}

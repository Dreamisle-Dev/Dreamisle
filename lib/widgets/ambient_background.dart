import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:dreamisle/src/rust/models.dart';
import 'package:dreamisle/theme/dream_tokens.dart';

/// Luminous breathing ambient light-field canvas:
/// - Pearl-tinted diagonal canvas gradient so Liquid Glass refracts clean luminance
/// - 4 perimeter-anchored Gaussian-falloff color clouds drifting on co-prime periods (18/13/23/15s)
/// - Luminous center atmospheric veil keeping light-mode center stage bright & high-contrast
/// - Accepts `mouseNormListenable` so mouse parallax NEVER rebuilds parent widget trees
class AmbientBackground extends StatefulWidget {
  final List<PaletteRgb> palette;
  final bool performanceMode;
  final Offset mouseNorm;
  final ValueListenable<Offset>? mouseNormListenable;

  const AmbientBackground({
    super.key,
    required this.palette,
    required this.performanceMode,
    this.mouseNorm = Offset.zero,
    this.mouseNormListenable,
  });

  @override
  State<AmbientBackground> createState() => _AmbientBackgroundState();
}

class _AmbientBackgroundState extends State<AmbientBackground>
    with SingleTickerProviderStateMixin {
  late final AnimationController _clock;
  List<Color> _fromColors = const [];
  List<Color> _toColors = const [];
  double _colorLerp = 1.0;

  @override
  void initState() {
    super.initState();
    _clock = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 120),
    );
    if (!widget.performanceMode) {
      _clock.repeat();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncTargetColors();
  }

  @override
  void didUpdateWidget(covariant AmbientBackground oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.performanceMode != oldWidget.performanceMode) {
      if (widget.performanceMode) {
        _clock.stop();
      } else {
        _clock.repeat();
      }
    }
    _syncTargetColors();
  }

  void _syncTargetColors() {
    final tokens = DreamTokens.of(context);
    final next = tokens.ambientBlobsFromPalette(widget.palette);
    if (_toColors.isEmpty) {
      _fromColors = next;
      _toColors = next;
      _colorLerp = 1.0;
    } else if (!_colorsEqual(_toColors, next)) {
      _fromColors = _currentColors();
      _toColors = next;
      _colorLerp = 0.0;
    }
  }

  bool _colorsEqual(List<Color> a, List<Color> b) {
    if (a.length != b.length) return false;
    for (int i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  List<Color> _currentColors() {
    if (_fromColors.length < 4 || _toColors.length < 4) return _toColors;
    return List.generate(
      4,
      (i) => Color.lerp(_fromColors[i], _toColors[i], _colorLerp) ?? _toColors[i],
    );
  }

  @override
  void dispose() {
    _clock.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = DreamTokens.of(context);
    final listenable = widget.mouseNormListenable != null
        ? Listenable.merge([_clock, widget.mouseNormListenable!])
        : _clock;
    return AnimatedBuilder(
      animation: listenable,
      builder: (context, _) {
        if (_colorLerp < 1.0) {
          _colorLerp = (_colorLerp + 0.035).clamp(0.0, 1.0);
        }
        final colors = _currentColors();
        final t = widget.performanceMode ? 0.0 : _clock.value * 120.0;
        final mouse = widget.performanceMode
            ? Offset.zero
            : (widget.mouseNormListenable?.value ?? widget.mouseNorm);
        return RepaintBoundary(
          child: CustomPaint(
            painter: _AmbientPainter(
              gradA: tokens.canvasGradA,
              gradB: tokens.canvasGradB,
              gradC: tokens.canvasGradC,
              veil1: tokens.veil1,
              veil2: tokens.veil2,
              blobs: colors.length == 4 ? colors : tokens.defaultBlobs,
              timeSec: t,
              mouseNorm: mouse,
            ),
            size: Size.infinite,
          ),
        );
      },
    );
  }
}

class _AmbientPainter extends CustomPainter {
  final Color gradA;
  final Color gradB;
  final Color gradC;
  final Color veil1;
  final Color veil2;
  final List<Color> blobs;
  final double timeSec;
  final Offset mouseNorm;

  const _AmbientPainter({
    required this.gradA,
    required this.gradB,
    required this.gradC,
    required this.veil1,
    required this.veil2,
    required this.blobs,
    required this.timeSec,
    required this.mouseNorm,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;

    // 1. Clean pearl/night diagonal gradient base
    canvas.drawRect(
      rect,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [gradA, gradB, gradC],
          stops: const [0.0, 0.50, 1.0],
        ).createShader(rect),
    );

    final vmax = math.max(size.width, size.height);
    final mx = mouseNorm.dx * 28.0;
    final my = mouseNorm.dy * 28.0;

    // 2. Perimeter-anchored Gaussian-falloff color clouds:
    // keeps the center stage airy & bright while corners bloom with cover hues.
    final specs = [
      (
        base: Offset(size.width * 0.02, size.height * 0.02),
        dx: math.sin(timeSec * 2 * math.pi / 18.0) * size.width * 0.12,
        dy: math.cos(timeSec * 2 * math.pi / 18.0 + 0.7) * size.height * 0.10,
        radius: vmax * (0.64 + 0.05 * math.sin(timeSec * 2 * math.pi / 18.0)),
        color: blobs[0],
      ),
      (
        base: Offset(size.width * 0.94, size.height * 0.06),
        dx: math.cos(timeSec * 2 * math.pi / 13.0) * size.width * 0.12,
        dy: math.sin(timeSec * 2 * math.pi / 13.0 + 1.1) * size.height * 0.10,
        radius: vmax * (0.62 + 0.06 * math.cos(timeSec * 2 * math.pi / 13.0)),
        color: blobs[1],
      ),
      (
        base: Offset(size.width * 0.08, size.height * 0.92),
        dx: math.sin(timeSec * 2 * math.pi / 23.0 + 1.9) * size.width * 0.13,
        dy: math.cos(timeSec * 2 * math.pi / 23.0) * size.height * 0.11,
        radius: vmax * (0.66 + 0.05 * math.sin(timeSec * 2 * math.pi / 23.0)),
        color: blobs[2],
      ),
      (
        base: Offset(size.width * 0.92, size.height * 0.88),
        dx: math.cos(timeSec * 2 * math.pi / 15.0 + 2.4) * size.width * 0.12,
        dy: math.sin(timeSec * 2 * math.pi / 15.0) * size.height * 0.11,
        radius: vmax * (0.68 + 0.05 * math.cos(timeSec * 2 * math.pi / 15.0)),
        color: blobs[3],
      ),
    ];

    for (final s in specs) {
      final center = Offset(s.base.dx + s.dx + mx, s.base.dy + s.dy + my);
      final zeroSameHue = s.color.withValues(alpha: 0.0);
      final paint = Paint()
        ..shader = RadialGradient(
          colors: [
            s.color,
            s.color.withValues(alpha: s.color.a * 0.56),
            s.color.withValues(alpha: s.color.a * 0.18),
            zeroSameHue,
          ],
          stops: const [0.0, 0.30, 0.62, 1.0],
        ).createShader(Rect.fromCircle(center: center, radius: s.radius));
      canvas.drawCircle(center, s.radius, paint);
    }

    // 3. Soft radial luminous center veil
    final veilCenter = Offset(size.width * 0.44, size.height * 0.45);
    canvas.drawRect(
      rect,
      Paint()
        ..shader = RadialGradient(
          colors: [veil1, veil2],
          stops: const [0.0, 1.0],
        ).createShader(Rect.fromCircle(center: veilCenter, radius: vmax * 0.78)),
    );
  }

  @override
  bool shouldRepaint(covariant _AmbientPainter old) {
    return old.timeSec != timeSec ||
        old.gradA != gradA ||
        old.mouseNorm != mouseNorm ||
        old.blobs != blobs;
  }
}

import 'dart:io';
import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/gestures.dart';

import 'package:dreamisle/theme/dream_tokens.dart';
import 'package:dreamisle/theme/liquid_glass_system.dart';

/// Signature rotating grooved vinyl disc matching Dreamisle-electron's `img1.png`:
/// - High-density 1.6px concentric grooves + asymmetric diagonal sheen + crisp edge rim
/// - Circular album art center label (44.8% diameter) with 3px luminous translucent ring
/// - Smooth 45s/rev rotation paused/resumed in place + Liquid Glass volume HUD on scroll
class VinylDiscWidget extends StatefulWidget {
  final double size;
  final bool isPlaying;
  final String? coverPath;
  final String? artworkUrl;
  final bool hideCenterHole;
  final bool performanceMode;
  final double volume;
  final ValueChanged<double>? onVolumeScroll;
  final VoidCallback? onTap;

  const VinylDiscWidget({
    super.key,
    required this.size,
    required this.isPlaying,
    this.coverPath,
    this.artworkUrl,
    this.hideCenterHole = false,
    this.performanceMode = false,
    this.volume = 0.75,
    this.onVolumeScroll,
    this.onTap,
  });

  @override
  State<VinylDiscWidget> createState() => _VinylDiscWidgetState();
}

class _VinylDiscWidgetState extends State<VinylDiscWidget>
    with SingleTickerProviderStateMixin {
  late final AnimationController _spin;
  bool _showVolHud = false;
  int _hudSeq = 0;

  @override
  void initState() {
    super.initState();
    _spin = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 45),
    );
    if (widget.isPlaying) {
      _spin.repeat();
    }
  }

  @override
  void didUpdateWidget(covariant VinylDiscWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isPlaying && !_spin.isAnimating) {
      _spin.repeat();
    } else if (!widget.isPlaying && _spin.isAnimating) {
      _spin.stop(canceled: false);
    }
  }

  @override
  void dispose() {
    _spin.dispose();
    super.dispose();
  }

  void _handleScroll(PointerSignalEvent event) {
    if (event is PointerScrollEvent && widget.onVolumeScroll != null) {
      final delta = event.scrollDelta.dy > 0 ? -0.05 : 0.05;
      final next = (widget.volume + delta).clamp(0.0, 1.0);
      widget.onVolumeScroll!(next);
      final seq = ++_hudSeq;
      setState(() => _showVolHud = true);
      Future<void>.delayed(const Duration(milliseconds: 1100), () {
        if (mounted && seq == _hudSeq) {
          setState(() => _showVolHud = false);
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = DreamTokens.of(context);
    final labelSize = widget.size * 0.448;
    final holeSize = (widget.size * 0.018).clamp(11.0, 15.0);

    Widget coverWidget;
    if (widget.coverPath != null && widget.coverPath!.isNotEmpty) {
      coverWidget = Image.file(
        File(widget.coverPath!),
        width: labelSize,
        height: labelSize,
        fit: BoxFit.cover,
        gaplessPlayback: true,
        errorBuilder: (_, _, _) => _defaultCover(labelSize),
      );
    } else if (widget.artworkUrl != null && widget.artworkUrl!.isNotEmpty) {
      coverWidget = Image.network(
        widget.artworkUrl!,
        width: labelSize,
        height: labelSize,
        fit: BoxFit.cover,
        gaplessPlayback: true,
        errorBuilder: (_, _, _) => _defaultCover(labelSize),
      );
    } else {
      coverWidget = _defaultCover(labelSize);
    }

    return Listener(
      onPointerSignal: _handleScroll,
      child: MouseRegion(
        cursor: widget.onTap != null
            ? SystemMouseCursors.click
            : SystemMouseCursors.basic,
        child: GestureDetector(
          onTap: widget.onTap,
          child: SizedBox(
            width: widget.size,
            height: widget.size,
            child: Stack(
              alignment: Alignment.center,
              children: [
                AnimatedBuilder(
                  animation: _spin,
                  builder: (_, child) => Transform.rotate(
                    angle: _spin.value * 2 * math.pi,
                    child: child,
                  ),
                  child: SizedBox(
                    width: widget.size,
                    height: widget.size,
                    child: Stack(
                      alignment: Alignment.center,
                      children: [
                        DecoratedBox(
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            boxShadow: [
                              BoxShadow(
                                color: tokens.discShadow,
                                blurRadius: 48,
                                spreadRadius: -8,
                                offset: const Offset(0, 14),
                              ),
                            ],
                          ),
                          child: RepaintBoundary(
                            child: CustomPaint(
                              size: Size.square(widget.size),
                              painter: _VinylPlatterPainter(
                                grooveA: tokens.discGrooveA,
                                grooveB: tokens.discGrooveB,
                                baseColor: tokens.discBase,
                                edgeColor: tokens.discEdge,
                                rimColor: tokens.discRim,
                              ),
                            ),
                          ),
                        ),
                        // Circular album label with 3px luminous ring
                        Container(
                          width: labelSize,
                          height: labelSize,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            boxShadow: [
                              BoxShadow(
                                color: tokens.labelRing,
                                spreadRadius: 2.6,
                                blurRadius: 0,
                              ),
                            ],
                          ),
                          child: ClipOval(child: coverWidget),
                        ),
                        if (!widget.hideCenterHole)
                          Container(
                            width: holeSize,
                            height: holeSize,
                            decoration: const BoxDecoration(
                              shape: BoxShape.circle,
                              color: Color(0xFF0C0912),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                // Liquid Glass Volume HUD
                AnimatedOpacity(
                  opacity: _showVolHud ? 1.0 : 0.0,
                  duration: const Duration(milliseconds: 200),
                  child: IgnorePointer(
                    child: DreamGlassSurface(
                      level: DreamGlassLevel.pill,
                      borderRadius: 22,
                      performanceMode: widget.performanceMode,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 18,
                        vertical: 9,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            widget.volume <= 0.01
                                ? CupertinoIcons.volume_off
                                : CupertinoIcons.volume_up,
                            size: 16,
                            color: tokens.ink1,
                          ),
                          const SizedBox(width: 8),
                          Text(
                            '${(widget.volume * 100).round()}%',
                            style: TextStyle(
                              color: tokens.ink1,
                              fontWeight: FontWeight.w600,
                              fontSize: 14,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _defaultCover(double size) {
    return Container(
      width: size,
      height: size,
      color: const Color(0x59000000),
      alignment: Alignment.center,
      child: Icon(
        CupertinoIcons.music_note_2,
        size: size * 0.30,
        color: const Color(0x40FFFFFF),
      ),
    );
  }
}

class _VinylPlatterPainter extends CustomPainter {
  final Color grooveA;
  final Color grooveB;
  final Color baseColor;
  final Color edgeColor;
  final Color rimColor;

  const _VinylPlatterPainter({
    required this.grooveA,
    required this.grooveB,
    required this.baseColor,
    required this.edgeColor,
    required this.rimColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = size.width / 2;

    canvas.drawCircle(center, radius, Paint()..color = baseColor);

    // Fine 2.2px-pitch concentric vinyl grooves matching img1.png texture
    final innerR = radius * 0.455;
    final groovePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.1;
    int idx = 0;
    for (double r = innerR; r < radius - 1.5; r += 2.2) {
      groovePaint.color = idx.isEven ? grooveA : grooveB;
      canvas.drawCircle(center, r, groovePaint);
      idx++;
    }

    // Subtle inner depth shadow
    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..shader = RadialGradient(
          colors: const [
            Color(0x00000000),
            Color(0x00000000),
            Color(0x4D000000),
          ],
          stops: const [0.0, 0.78, 1.0],
        ).createShader(Rect.fromCircle(center: center, radius: radius)),
    );

    // Asymmetric diagonal conic sheen so disc spin is perceptibly smooth
    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..shader = SweepGradient(
          colors: const [
            Color(0x00FFFFFF),
            Color(0x28FFFFFF),
            Color(0x00FFFFFF),
            Color(0x00FFFFFF),
            Color(0x18FFFFFF),
            Color(0x00FFFFFF),
          ],
          stops: const [0.0, 0.11, 0.29, 0.53, 0.68, 0.84],
          transform: const GradientRotation(3.42),
        ).createShader(Rect.fromCircle(center: center, radius: radius)),
    );

    // Neutral crisp rim (no colored halo)
    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..shader = RadialGradient(
          colors: [
            const Color(0x00000000),
            rimColor.withValues(alpha: rimColor.a * 0.35),
            edgeColor,
          ],
          stops: const [0.90, 0.975, 1.0],
        ).createShader(Rect.fromCircle(center: center, radius: radius)),
    );

    canvas.drawCircle(
      center,
      radius - 0.5,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0
        ..color = edgeColor,
    );
  }

  @override
  bool shouldRepaint(covariant _VinylPlatterPainter old) =>
      old.baseColor != baseColor || old.rimColor != rimColor;
}

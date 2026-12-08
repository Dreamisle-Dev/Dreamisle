import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import 'package:dreamisle/src/rust/models.dart';
import 'package:dreamisle/state/player_controller.dart';
import 'package:dreamisle/theme/dream_tokens.dart';
import 'package:dreamisle/theme/liquid_glass_system.dart';

/// 130px edge-hugging Liquid Glass transport bar matching Dreamisle-electron's exact geometry:
/// - Edge-to-edge bar uses `ClipRect + BackdropFilter` Rec.709 vibrancy (`borderRadius: 0`, skill.md §1.2)
/// - Scrubber switches smoothly between dense live FFT bars (playing) and clean solid line (paused)
/// - Signature `2px × 28px` glowing vertical playhead bar + floating Liquid Glass hover tooltip
/// - Truly centered transport controls (52px solid play/pause circle) + symmetrical left/right chrome
class PlayerBarWidget extends StatefulWidget {
  final PlayerController controller;
  final bool isCompact;
  final bool hidden;

  const PlayerBarWidget({
    super.key,
    required this.controller,
    required this.isCompact,
    this.hidden = false,
  });

  @override
  State<PlayerBarWidget> createState() => _PlayerBarWidgetState();
}

class _PlayerBarWidgetState extends State<PlayerBarWidget> {
  double? _dragRatio;
  final ValueNotifier<double?> _hoverRatio = ValueNotifier<double?>(null);

  @override
  void dispose() {
    _hoverRatio.dispose();
    super.dispose();
  }

  String? _lyricPreviewAt(PlaybackSnapshot? snap, int targetMs) {
    if (snap == null || snap.lyrics.isEmpty || snap.lyrics.first.isStatic) {
      return null;
    }
    LyricLine? found;
    for (final line in snap.lyrics) {
      if (line.timeMs.toInt() <= targetMs) {
        found = line;
      } else {
        break;
      }
    }
    return found?.text;
  }

  @override
  Widget build(BuildContext context) {
    final tokens = DreamTokens.of(context);
    final c = widget.controller;
    final snap = c.snapshot;
    final track = snap?.currentTrack;
    final durationMs = snap?.durationMs.toInt() ?? 0;
    final barHeight = widget.isCompact ? 128.0 : 130.0;

    return AnimatedSlide(
      offset: widget.hidden ? const Offset(0, 1) : Offset.zero,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      child: AnimatedOpacity(
        opacity: widget.hidden ? 0.0 : 1.0,
        duration: const Duration(milliseconds: 200),
        child: DreamGlassSurface(
          borderRadius: 0,
          performanceMode: c.settings.performanceMode,
          provideGlassScope: true,
          child: Container(
            height: barHeight,
            decoration: BoxDecoration(
              border: Border(
                top: BorderSide(color: tokens.barBorder, width: 0.9),
              ),
            ),
            padding: EdgeInsets.fromLTRB(
              widget.isCompact ? 16 : 26,
              8,
              widget.isCompact ? 16 : 26,
              10,
            ),
            child: Column(
              children: [
                // Top Scrubber: Isolated RepaintBoundary for high-frequency Ticker + Spectrum updates
                RepaintBoundary(
                  child: SizedBox(
                    height: 28,
                    child: AnimatedBuilder(
                    animation: Listenable.merge([
                      c.clock.positionMs,
                      c.spectrum,
                      _hoverRatio,
                    ]),
                    builder: (context, _) {
                      final livePosMs = c.clock.positionMs.value.round();
                      final hoverRatio = _hoverRatio.value;
                      final ratio = _dragRatio ??
                          (durationMs > 0
                              ? (livePosMs / durationMs).clamp(0.0, 1.0)
                              : 0.0);
                      final displayPosMs = _dragRatio != null
                          ? (_dragRatio! * durationMs).round()
                          : livePosMs;

                      return Row(
                        children: [
                          SizedBox(
                            width: 44,
                            child: Text(
                              formatDurationInt(displayPosMs),
                              style: TextStyle(
                                fontSize: 12.5,
                                letterSpacing: 0.4,
                                color: tokens.ink3,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          ),
                          Expanded(
                            child: _SpectrumProgressBar(
                              ratio: ratio,
                              hoverRatio: hoverRatio,
                              isDragging: _dragRatio != null,
                              isPlaying: c.isPlaying,
                              spectrum: c.spectrum.value,
                              tokens: tokens,
                              performanceMode: c.settings.performanceMode,
                              tooltipTime: hoverRatio != null && durationMs > 0
                                  ? formatDurationInt(
                                      (hoverRatio * durationMs).round(),
                                    )
                                  : null,
                              tooltipLyric:
                                  hoverRatio != null && durationMs > 0
                                      ? _lyricPreviewAt(
                                          snap,
                                          (hoverRatio * durationMs).round(),
                                        )
                                      : null,
                              onHover: (r) => _hoverRatio.value = r,
                              onDragUpdate: (r) =>
                                  setState(() => _dragRatio = r),
                              onSeekCommit: (r) {
                                setState(() => _dragRatio = null);
                                if (durationMs > 0) {
                                  c.seekToMs((r * durationMs).round());
                                }
                              },
                            ),
                          ),
                          SizedBox(
                            width: 44,
                            child: Text(
                              formatDurationInt(durationMs),
                              textAlign: TextAlign.right,
                              style: TextStyle(
                                fontSize: 12.5,
                                letterSpacing: 0.4,
                                color: tokens.ink3,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                  ),
                ),
                const SizedBox(height: 8),
                // Main Transport Row
                Expanded(
                  child: widget.isCompact
                      ? _buildCompactControls(tokens, snap)
                      : _buildDesktopControls(context, tokens, snap, track),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildDesktopControls(
    BuildContext context,
    DreamTokens tokens,
    PlaybackSnapshot? snap,
    Track? track,
  ) {
    final c = widget.controller;

    // Stack ensures the center transport controls stay dead-center regardless of title/tool width
    return Stack(
      alignment: Alignment.center,
      children: [
        // Left: 54×54 cover + bold 18px title + refined 12.5px artist
        Align(
          alignment: Alignment.centerLeft,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 340),
            child: Row(
              children: [
                _BarThumb(
                  coverPath: snap?.coverPath,
                  artworkUrl: track?.artworkUrl,
                  tokens: tokens,
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        track?.title ?? 'Dreamisle',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 17.5,
                          fontWeight: FontWeight.w700,
                          letterSpacing: -0.2,
                          color: tokens.ink1,
                        ),
                      ),
                      if (track != null) ...[
                        const SizedBox(height: 2.5),
                        Text(
                          track.artist,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.5,
                            letterSpacing: 0.2,
                            color: tokens.ink3,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),

        // Dead-center transport controls (52px solid play/pause circle)
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _BarIcon(
              icon: _playModeIcon(snap?.playMode ?? PlayMode.listLoop),
              size: 19,
              color: tokens.ink2,
              onTap: c.cyclePlayMode,
            ),
            const SizedBox(width: 16),
            _BarIcon(
              icon: CupertinoIcons.backward_end_fill,
              size: 21,
              color: tokens.ink1,
              onTap: c.previousTrack,
            ),
            const SizedBox(width: 18),
            _PlayPauseCircle(
              isPlaying: c.isPlaying,
              isLoading: c.isLoading,
              tokens: tokens,
              performanceMode: c.settings.performanceMode,
              size: 52,
              onTap: c.togglePlay,
            ),
            const SizedBox(width: 18),
            _BarIcon(
              icon: CupertinoIcons.forward_end_fill,
              size: 21,
              color: tokens.ink1,
              onTap: c.nextTrack,
            ),
            const SizedBox(width: 16),
            _QueueBadgeBtn(
              count: snap?.queueLength ?? 0,
              active: c.queueDrawerOpen,
              tokens: tokens,
              onTap: () => c.toggleQueueDrawer(),
            ),
          ],
        ),

        // Right: minimalist Cover Flow entrance (matches Dreamisle-electron symmetrical bottom bar)
        Align(
          alignment: Alignment.centerRight,
          child: _BarIcon(
            icon: CupertinoIcons.square_stack_3d_down_right,
            size: 20,
            active: c.overlay == ActiveOverlay.albums,
            color: c.overlay == ActiveOverlay.albums
                ? tokens.accent
                : tokens.chrome,
            onTap: () => c.setOverlay(ActiveOverlay.albums),
          ),
        ),
      ],
    );
  }

  Widget _buildCompactControls(DreamTokens tokens, PlaybackSnapshot? snap) {
    final c = widget.controller;
    return Row(
      children: [
        _BarIcon(
          icon: _playModeIcon(snap?.playMode ?? PlayMode.listLoop),
          size: 20,
          color: tokens.ink2,
          onTap: c.cyclePlayMode,
        ),
        const Spacer(),
        _BarIcon(
          icon: CupertinoIcons.backward_end_fill,
          size: 24,
          color: tokens.ink1,
          onTap: c.previousTrack,
        ),
        const SizedBox(width: 18),
        _PlayPauseCircle(
          isPlaying: c.isPlaying,
          isLoading: c.isLoading,
          tokens: tokens,
          performanceMode: c.settings.performanceMode,
          size: 50,
          onTap: c.togglePlay,
        ),
        const SizedBox(width: 18),
        _BarIcon(
          icon: CupertinoIcons.forward_end_fill,
          size: 24,
          color: tokens.ink1,
          onTap: c.nextTrack,
        ),
        const Spacer(),
        _QueueBadgeBtn(
          count: snap?.queueLength ?? 0,
          active: c.queueDrawerOpen,
          tokens: tokens,
          onTap: () => c.toggleQueueDrawer(),
        ),
      ],
    );
  }

  IconData _playModeIcon(PlayMode mode) {
    switch (mode) {
      case PlayMode.listLoop:
        return CupertinoIcons.repeat;
      case PlayMode.singleLoop:
        return CupertinoIcons.repeat_1;
      case PlayMode.shuffle:
        return CupertinoIcons.shuffle;
    }
  }
}

class _BarThumb extends StatelessWidget {
  final String? coverPath;
  final String? artworkUrl;
  final DreamTokens tokens;

  const _BarThumb({
    required this.coverPath,
    required this.artworkUrl,
    required this.tokens,
  });

  @override
  Widget build(BuildContext context) {
    Widget img;
    if (coverPath != null && coverPath!.isNotEmpty) {
      img = Image.file(
        File(coverPath!),
        width: 54,
        height: 54,
        fit: BoxFit.cover,
        gaplessPlayback: true,
        errorBuilder: (_, _, _) => _fallback(),
      );
    } else if (artworkUrl != null && artworkUrl!.isNotEmpty) {
      img = Image.network(
        artworkUrl!,
        width: 54,
        height: 54,
        fit: BoxFit.cover,
        gaplessPlayback: true,
        errorBuilder: (_, _, _) => _fallback(),
      );
    } else {
      img = _fallback();
    }

    return ClipRSuperellipse(
      borderRadius: BorderRadius.circular(11),
      child: Container(
        width: 54,
        height: 54,
        color: tokens.cardBg,
        child: img,
      ),
    );
  }

  Widget _fallback() {
    return Container(
      color: tokens.cardBg,
      alignment: Alignment.center,
      child: Icon(CupertinoIcons.music_note, size: 22, color: tokens.ink3),
    );
  }
}

class _PlayPauseCircle extends StatelessWidget {
  final bool isPlaying;
  final bool isLoading;
  final DreamTokens tokens;
  final bool performanceMode;
  final double size;
  final VoidCallback onTap;

  const _PlayPauseCircle({
    required this.isPlaying,
    required this.isLoading,
    required this.tokens,
    required this.performanceMode,
    required this.size,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final quality = DreamGlassQualityScope.resolve(
      context,
      performanceMode: performanceMode,
    );
    return DreamPressable(
      onTap: onTap,
      borderRadius: size / 2,
      pressedScale: 0.93,
      hoverColor: const Color(0x00000000),
      enableHaptics: true,
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: tokens.playBg,
          shape: BoxShape.circle,
          boxShadow: [
            BoxShadow(
              color: tokens.shadowSoft,
              blurRadius: 16,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        alignment: Alignment.center,
        child: isLoading
            ? GlassProgressIndicator.circular(
                color: tokens.playInk,
                size: size * 0.42,
                strokeWidth: 2.4,
                useOwnLayer: true,
                quality: quality,
              )
            : Icon(
                isPlaying
                    ? CupertinoIcons.pause_fill
                    : CupertinoIcons.play_fill,
                color: tokens.playInk,
                size: size * 0.44,
              ),
      ),
    );
  }
}

class _BarIcon extends StatelessWidget {
  final IconData icon;
  final Color color;
  final double size;
  final bool active;
  final VoidCallback onTap;

  const _BarIcon({
    required this.icon,
    required this.color,
    this.size = 20,
    this.active = false,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = DreamTokens.of(context);
    return DreamPressable(
      onTap: onTap,
      borderRadius: 19,
      child: Container(
        width: 36,
        height: 36,
        decoration: BoxDecoration(
          color: active
              ? tokens.accent.withValues(alpha: 0.13)
              : const Color(0x00000000),
          shape: BoxShape.circle,
          border: active
              ? Border.all(
                  color: tokens.accent.withValues(alpha: 0.34),
                  width: 0.9,
                )
              : null,
        ),
        alignment: Alignment.center,
        child: Icon(icon, size: size, color: color),
      ),
    );
  }
}

class _QueueBadgeBtn extends StatelessWidget {
  final int count;
  final bool active;
  final DreamTokens tokens;
  final VoidCallback onTap;

  const _QueueBadgeBtn({
    required this.count,
    required this.active,
    required this.tokens,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return DreamPressable(
      onTap: onTap,
      borderRadius: 18,
      child: Container(
        height: 36,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: ShapeDecoration(
          color: active ? tokens.rowOn : const Color(0x00000000),
          shape: RoundedSuperellipseBorder(
            borderRadius: BorderRadius.circular(18),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              CupertinoIcons.list_bullet,
              size: 19,
              color: active ? tokens.accent : tokens.ink2,
            ),
            if (count > 0) ...[
              const SizedBox(width: 4),
              Text(
                '$count',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: active ? tokens.accent : tokens.ink3,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _SpectrumProgressBar extends StatelessWidget {
  final double ratio;
  final double? hoverRatio;
  final bool isDragging;
  final bool isPlaying;
  final List<double> spectrum;
  final DreamTokens tokens;
  final bool performanceMode;
  final String? tooltipTime;
  final String? tooltipLyric;
  final ValueChanged<double?> onHover;
  final ValueChanged<double> onDragUpdate;
  final ValueChanged<double> onSeekCommit;

  const _SpectrumProgressBar({
    required this.ratio,
    required this.hoverRatio,
    required this.isDragging,
    required this.isPlaying,
    required this.spectrum,
    required this.tokens,
    required this.performanceMode,
    required this.tooltipTime,
    required this.tooltipLyric,
    required this.onHover,
    required this.onDragUpdate,
    required this.onSeekCommit,
  });

  double _ratioFromDx(double dx, double width) {
    if (width <= 0) return 0.0;
    return (dx / width).clamp(0.0, 1.0);
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth;
        return MouseRegion(
          cursor: isDragging
              ? SystemMouseCursors.grabbing
              : SystemMouseCursors.click,
          onHover: (e) => onHover(_ratioFromDx(e.localPosition.dx, w)),
          onExit: (_) => onHover(null),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapUp: (d) => onSeekCommit(_ratioFromDx(d.localPosition.dx, w)),
            onHorizontalDragStart: (d) =>
                onDragUpdate(_ratioFromDx(d.localPosition.dx, w)),
            onHorizontalDragUpdate: (d) =>
                onDragUpdate(_ratioFromDx(d.localPosition.dx, w)),
            onHorizontalDragEnd: (_) => onSeekCommit(ratio),
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                CustomPaint(
                  size: Size(w, 28),
                  painter: _SpectrumPainter(
                    ratio: ratio,
                    hoverRatio: hoverRatio,
                    isDragging: isDragging,
                    isPlaying: isPlaying,
                    spectrum: spectrum,
                    playedColor: tokens.ink1,
                    trackColor: tokens.track,
                    isLight: tokens.isLight,
                  ),
                ),
                if (tooltipTime != null && hoverRatio != null)
                  Positioned(
                    left: (hoverRatio! * w - 70)
                        .clamp(0.0, (w - 140).clamp(0.0, w)),
                    top: -38,
                    child: IgnorePointer(
                      child: DreamGlassSurface(
                        level: DreamGlassLevel.elevated,
                        borderRadius: 11,
                        performanceMode: performanceMode,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 5,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              tooltipTime!,
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: tokens.ink1,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                            if (tooltipLyric != null &&
                                tooltipLyric!.isNotEmpty) ...[
                              Container(
                                width: 1,
                                height: 11,
                                margin:
                                    const EdgeInsets.symmetric(horizontal: 7),
                                color: tokens.hair,
                              ),
                              ConstrainedBox(
                                constraints:
                                    const BoxConstraints(maxWidth: 210),
                                child: Text(
                                  tooltipLyric!,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: tokens.ink2,
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _SpectrumPainter extends CustomPainter {
  final double ratio;
  final double? hoverRatio;
  final bool isDragging;
  final bool isPlaying;
  final List<double> spectrum;
  final Color playedColor;
  final Color trackColor;
  final bool isLight;

  const _SpectrumPainter({
    required this.ratio,
    required this.hoverRatio,
    required this.isDragging,
    required this.isPlaying,
    required this.spectrum,
    required this.playedColor,
    required this.trackColor,
    required this.isLight,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final cy = size.height / 2;
    final playedX = (ratio * size.width).clamp(0.0, size.width);
    final lineThickness = isDragging ? 3.0 : 2.0;

    // Unplayed base track line
    canvas.drawLine(
      Offset(0, cy),
      Offset(size.width, cy),
      Paint()
        ..color = trackColor
        ..strokeWidth = lineThickness
        ..strokeCap = StrokeCap.round,
    );

    // Played segment: when playing -> live spectrum bars; when paused -> crisp solid line (index.css:680)
    final hasEnergy = isPlaying && spectrum.any((v) => v > 0.015);
    if (playedX > 1.0) {
      if (hasEnergy) {
        final barCount = (size.width / 6.5).floor().clamp(32, 160);
        final step = size.width / barCount;
        final barPaint = Paint()
          ..color = playedColor.withValues(alpha: 0.82)
          ..strokeCap = StrokeCap.round
          ..strokeWidth = 2.6;

        canvas.save();
        canvas.clipRect(Rect.fromLTWH(0, 0, playedX, size.height));
        for (int i = 0; i < barCount; i++) {
          final x = (i + 0.5) * step;
          // Smoothly sample 48-bin spectrum across barCount
          final pos = (i / barCount) * (spectrum.length - 1);
          final lo = pos.floor().clamp(0, spectrum.length - 1);
          final hi = (lo + 1).clamp(0, spectrum.length - 1);
          final frac = pos - lo;
          final amp = spectrum[lo] * (1 - frac) + spectrum[hi] * frac;
          final halfH =
              (1.6 + amp * (size.height * 0.44)).clamp(1.6, size.height * 0.46);
          canvas.drawLine(
            Offset(x, cy - halfH),
            Offset(x, cy + halfH),
            barPaint,
          );
        }
        canvas.restore();
      } else {
        canvas.drawLine(
          Offset(0, cy),
          Offset(playedX, cy),
          Paint()
            ..color = playedColor
            ..strokeWidth = lineThickness
            ..strokeCap = StrokeCap.round,
        );
      }
    }

    // Hover indicator line
    if (hoverRatio != null && !isDragging) {
      final hx = (hoverRatio! * size.width).clamp(0.0, size.width);
      canvas.drawLine(
        Offset(hx, 4),
        Offset(hx, size.height - 4),
        Paint()
          ..color = playedColor.withValues(alpha: 0.45)
          ..strokeWidth = 1.4
          ..strokeCap = StrokeCap.round,
      );
    }

    // Signature vertical luminous playhead bar (`2px × 28px`, index.css:731)
    final headW = isDragging ? 3.0 : 2.0;
    final glowColor = isLight
        ? playedColor.withValues(alpha: 0.35)
        : const Color(0xD9FFFFFF);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(
          center: Offset(playedX, cy),
          width: headW + 4,
          height: size.height,
        ),
        const Radius.circular(3),
      ),
      Paint()
        ..color = glowColor
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5),
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(
          center: Offset(playedX, cy),
          width: headW,
          height: size.height,
        ),
        const Radius.circular(2),
      ),
      Paint()..color = playedColor,
    );
  }

  @override
  bool shouldRepaint(covariant _SpectrumPainter old) => true;
}

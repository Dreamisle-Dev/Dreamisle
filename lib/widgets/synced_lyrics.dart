import 'dart:async';
import 'dart:ui';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';

import 'package:dreamisle/src/rust/models.dart';
import 'package:dreamisle/state/playback_clock.dart';
import 'package:dreamisle/theme/dream_tokens.dart';
import 'package:dreamisle/theme/liquid_glass_system.dart';

/// Immersive depth-of-field synced lyrics matching Dreamisle-electron (`img1.png`):
/// - Uses content equality + `SingleChildScrollView` + `Column` so all line keys stay
///   permanently measured and snapshot rebuilds / clicks NEVER cause scroll drift.
/// - Only explicit user drag or mouse wheel pauses auto-follow briefly (layout resizes never do).
/// - Active line crisp bold (`36*u`), inactive lines progressively blur & dim by distance.
class SyncedLyricsWidget extends StatefulWidget {
  final String? trackId;
  final List<LyricLine> lyrics;
  final PlaybackClock clock;
  final bool showTranslation;
  final bool performanceMode;
  final bool isCompact;
  final ValueChanged<int> onSeekMs;

  const SyncedLyricsWidget({
    super.key,
    this.trackId,
    required this.lyrics,
    required this.clock,
    required this.showTranslation,
    required this.performanceMode,
    this.isCompact = false,
    required this.onSeekMs,
  });

  @override
  State<SyncedLyricsWidget> createState() => _SyncedLyricsWidgetState();
}

class _SyncedLyricsWidgetState extends State<SyncedLyricsWidget> {
  final ScrollController _scrollController = ScrollController();
  final Map<int, GlobalKey> _lineKeys = {};
  bool _userScrolling = false;
  Timer? _resumeScrollTimer;
  int _lastScrolledIndex = -1;
  Size? _lastViewportSize;

  @override
  void initState() {
    super.initState();
    widget.clock.activeLyricIndex.addListener(_onActiveLineChanged);
    final initialIdx = widget.clock.activeLyricIndex.value;
    if (initialIdx >= 0) {
      _lastScrolledIndex = initialIdx;
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _scrollToActive(initialIdx, jump: true),
      );
    }
  }

  static bool _sameLyricsContent(List<LyricLine> a, List<LyricLine> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    if (a.isEmpty) return true;
    return a.first.timeMs == b.first.timeMs &&
        a.first.text == b.first.text &&
        a.last.timeMs == b.last.timeMs &&
        a.last.text == b.last.text;
  }

  @override
  void didUpdateWidget(covariant SyncedLyricsWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.clock != widget.clock) {
      oldWidget.clock.activeLyricIndex.removeListener(_onActiveLineChanged);
      widget.clock.activeLyricIndex.addListener(_onActiveLineChanged);
    }

    final trackChanged = oldWidget.trackId != widget.trackId ||
        !_sameLyricsContent(oldWidget.lyrics, widget.lyrics);

    if (trackChanged) {
      _lineKeys.clear();
      _lastScrolledIndex = -1;
      _userScrolling = false;
      _resumeScrollTimer?.cancel();
      if (_scrollController.hasClients) {
        _scrollController.jumpTo(0);
      }
      final idx = widget.clock.activeLyricIndex.value;
      if (idx >= 0) {
        _lastScrolledIndex = idx;
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => _scrollToActive(idx, jump: true),
        );
      }
    } else if (oldWidget.showTranslation != widget.showTranslation ||
        oldWidget.isCompact != widget.isCompact) {
      // Re-center smoothly after translation toggle / compact resize without resetting
      final idx = widget.clock.activeLyricIndex.value;
      if (idx >= 0 && !_userScrolling) {
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => _scrollToActive(idx),
        );
      }
    }
  }

  void _onActiveLineChanged() {
    final idx = widget.clock.activeLyricIndex.value;
    if (idx != _lastScrolledIndex && idx >= 0 && !_userScrolling) {
      _lastScrolledIndex = idx;
      WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToActive(idx));
    }
  }

  void _scrollToActive(int index, {bool jump = false}) {
    if (!mounted || !_scrollController.hasClients) return;
    final ctx = _lineKeys[index]?.currentContext;
    if (ctx != null) {
      Scrollable.ensureVisible(
        ctx,
        alignment: 0.44,
        duration: (jump || widget.performanceMode)
            ? Duration.zero
            : const Duration(milliseconds: 420),
        curve: Curves.easeOutCubic,
      );
    }
  }

  void _onExplicitUserScroll() {
    _userScrolling = true;
    _resumeScrollTimer?.cancel();
    _resumeScrollTimer = Timer(const Duration(seconds: 3), () {
      if (mounted) {
        _userScrolling = false;
        final idx = widget.clock.activeLyricIndex.value;
        if (idx >= 0) _scrollToActive(idx);
      }
    });
  }

  @override
  void dispose() {
    widget.clock.activeLyricIndex.removeListener(_onActiveLineChanged);
    _resumeScrollTimer?.cancel();
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = DreamTokens.of(context);
    final width = MediaQuery.sizeOf(context).width;
    final u = (width / 1800.0).clamp(0.62, 1.25);

    if (widget.lyrics.isEmpty) {
      return Align(
        alignment: widget.isCompact ? Alignment.center : Alignment.centerLeft,
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: widget.isCompact ? 24 : 20),
          child: Icon(
            CupertinoIcons.text_quote,
            size: widget.isCompact ? 28 : 34 * u,
            color: tokens.lyric4,
          ),
        ),
      );
    }

    return ShaderMask(
      shaderCallback: (bounds) => const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          Color(0x00000000),
          Color(0xFF000000),
          Color(0xFF000000),
          Color(0x00000000),
        ],
        stops: [0.0, 0.13, 0.87, 1.0],
      ).createShader(bounds),
      blendMode: BlendMode.dstIn,
      child: Listener(
        onPointerSignal: (event) {
          if (event is PointerScrollEvent) {
            _onExplicitUserScroll();
          }
        },
        child: NotificationListener<UserScrollNotification>(
          onNotification: (notification) {
            // Only genuine user drag directions pause auto-follow; idle events never do.
            if (notification.direction != ScrollDirection.idle) {
              _onExplicitUserScroll();
            }
            return false;
          },
          child: ValueListenableBuilder<int>(
            valueListenable: widget.clock.activeLyricIndex,
            builder: (context, activeIndex, _) {
              return LayoutBuilder(
                builder: (context, constraints) {
                  final vpSize =
                      Size(constraints.maxWidth, constraints.maxHeight);
                  if (_lastViewportSize != null &&
                      _lastViewportSize != vpSize &&
                      !_userScrolling &&
                      activeIndex >= 0) {
                    WidgetsBinding.instance.addPostFrameCallback(
                      (_) => _scrollToActive(activeIndex),
                    );
                  }
                  _lastViewportSize = vpSize;

                  final vPad =
                      (constraints.maxHeight * 0.36).clamp(56.0, 220.0);

                  return ScrollConfiguration(
                    behavior: const DreamScrollBehavior(),
                    child: SingleChildScrollView(
                      controller: _scrollController,
                      padding: EdgeInsets.symmetric(
                        vertical: vPad,
                        horizontal: widget.isCompact ? 22 : 20,
                      ),
                      child: Column(
                        crossAxisAlignment: widget.isCompact
                            ? CrossAxisAlignment.center
                            : CrossAxisAlignment.start,
                        children: List.generate(widget.lyrics.length, (index) {
                          final line = widget.lyrics[index];
                          final isActive =
                              !line.isStatic && index == activeIndex;
                          final dist = activeIndex < 0
                              ? (index == 0 ? 0 : index)
                              : (index - activeIndex).abs();
                          final key = _lineKeys.putIfAbsent(
                            index,
                            () => GlobalKey(),
                          );

                          return RepaintBoundary(
                            child: _LyricRow(
                              key: key,
                              line: line,
                              isActive: isActive,
                              distance: line.isStatic ? 0 : dist,
                              positionListenable: widget.clock.positionMs,
                              showTranslation: widget.showTranslation,
                              performanceMode: widget.performanceMode,
                              isCompact: widget.isCompact,
                              u: u,
                              tokens: tokens,
                              onTap: line.isStatic
                                  ? null
                                  : () {
                                      _userScrolling = false;
                                      _resumeScrollTimer?.cancel();
                                      widget.onSeekMs(line.timeMs.toInt());
                                    },
                            ),
                          );
                        }),
                      ),
                    ),
                  );
                },
              );
            },
          ),
        ),
      ),
    );
  }
}

class _LyricRow extends StatefulWidget {
  final LyricLine line;
  final bool isActive;
  final int distance;
  final ValueListenable<double> positionListenable;
  final bool showTranslation;
  final bool performanceMode;
  final bool isCompact;
  final double u;
  final DreamTokens tokens;
  final VoidCallback? onTap;

  const _LyricRow({
    super.key,
    required this.line,
    required this.isActive,
    required this.distance,
    required this.positionListenable,
    required this.showTranslation,
    required this.performanceMode,
    required this.isCompact,
    required this.u,
    required this.tokens,
    this.onTap,
  });

  @override
  State<_LyricRow> createState() => _LyricRowState();
}

class _LyricRowState extends State<_LyricRow> {
  final ValueNotifier<bool> _hovered = ValueNotifier<bool>(false);

  @override
  void dispose() {
    _hovered.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: _hovered,
      builder: (context, isHovered, _) => _buildRowContent(context, isHovered),
    );
  }

  Widget _buildRowContent(BuildContext context, bool isHovered) {
    final active = widget.isActive;
    final clear = active || isHovered || widget.line.isStatic;
    // Keep visible depth blur continuous across tall mobile viewports; skip GPU blur only far off-screen.
    final nearCenter = widget.distance <= 14;
    final blurSigma = (clear || widget.performanceMode || !nearCenter)
        ? 0.0
        : (widget.distance * 1.15).clamp(0.0, 4.6);
    final opacity =
        clear ? 1.0 : (1.0 - widget.distance * 0.14).clamp(0.24, 0.86);

    final mainFontSize = widget.isCompact
        ? (active ? 23.0 : 17.0)
        : (active ? 36.0 * widget.u : 28.0 * widget.u).clamp(18.0, 44.0);
    final transFontSize = widget.isCompact
        ? (active ? 14.5 : 12.5)
        : (active ? 23.0 * widget.u : 19.0 * widget.u).clamp(13.0, 28.0);

    final mainStyle = TextStyle(
      fontSize: mainFontSize,
      height: 1.28,
      fontWeight: active ? FontWeight.w700 : FontWeight.w500,
      letterSpacing: active ? -0.3 : -0.1,
      color: active || isHovered ? widget.tokens.lyric1 : widget.tokens.lyric2,
    );

    Widget mainTextWidget;
    if (active && widget.line.words.isNotEmpty) {
      mainTextWidget = ValueListenableBuilder<double>(
        valueListenable: widget.positionListenable,
        builder: (_, posMs, _) => _KaraokeWordsLine(
          words: widget.line.words,
          positionMs: posMs,
          style: mainStyle,
          activeColor: widget.tokens.lyric1,
          todoColor: widget.tokens.lyric1.withValues(alpha: 0.42),
          centered: widget.isCompact,
        ),
      );
    } else {
      mainTextWidget = Text(
        widget.line.text,
        textAlign: widget.isCompact ? TextAlign.center : TextAlign.left,
        style: mainStyle,
      );
    }

    final hasTrans = widget.showTranslation &&
        widget.line.translation != null &&
        widget.line.translation!.isNotEmpty;

    Widget content = Padding(
      padding: EdgeInsets.symmetric(
        vertical: widget.isCompact ? 9.0 : (13.0 * widget.u).clamp(8.0, 18.0),
      ),
      child: Column(
        crossAxisAlignment: widget.isCompact
            ? CrossAxisAlignment.center
            : CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          mainTextWidget,
          if (hasTrans) ...[
            SizedBox(height: widget.isCompact ? 3 : 5 * widget.u),
            Text(
              widget.line.translation!,
              textAlign: widget.isCompact ? TextAlign.center : TextAlign.left,
              style: TextStyle(
                fontSize: transFontSize,
                height: 1.30,
                fontWeight: FontWeight.w400,
                color: active ? widget.tokens.lyric3 : widget.tokens.lyric4,
              ),
            ),
          ],
        ],
      ),
    );

    if (blurSigma > 0.1) {
      content = ImageFiltered(
        imageFilter: ImageFilter.blur(
          sigmaX: blurSigma,
          sigmaY: blurSigma,
          tileMode: TileMode.decal,
        ),
        child: content,
      );
    }

    return MouseRegion(
      cursor: widget.onTap != null
          ? SystemMouseCursors.click
          : SystemMouseCursors.basic,
      onEnter: (_) => _hovered.value = true,
      onExit: (_) => _hovered.value = false,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedOpacity(
          duration: widget.performanceMode
              ? Duration.zero
              : const Duration(milliseconds: 260),
          opacity: opacity,
          child: content,
        ),
      ),
    );
  }
}

class _KaraokeWordsLine extends StatelessWidget {
  final List<LyricWord> words;
  final double positionMs;
  final TextStyle style;
  final Color activeColor;
  final Color todoColor;
  final bool centered;

  const _KaraokeWordsLine({
    required this.words,
    required this.positionMs,
    required this.style,
    required this.activeColor,
    required this.todoColor,
    required this.centered,
  });

  @override
  Widget build(BuildContext context) {
    return Wrap(
      alignment: centered ? WrapAlignment.center : WrapAlignment.start,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: words.map((w) {
        final start = w.timeMs.toDouble();
        final end = w.endTimeMs.toDouble();
        double progress;
        if (positionMs <= start) {
          progress = 0.0;
        } else if (positionMs >= end || end <= start) {
          progress = 1.0;
        } else {
          progress = ((positionMs - start) / (end - start)).clamp(0.0, 1.0);
        }

        if (progress <= 0.001) {
          return Text(w.text, style: style.copyWith(color: todoColor));
        }
        if (progress >= 0.999) {
          return Text(w.text, style: style.copyWith(color: activeColor));
        }

        final softEdge = (progress + 0.08).clamp(0.0, 1.0);
        return ShaderMask(
          blendMode: BlendMode.srcIn,
          shaderCallback: (bounds) => LinearGradient(
            colors: [activeColor, activeColor, todoColor, todoColor],
            stops: [0.0, progress, softEdge, 1.0],
          ).createShader(bounds),
          child: Text(
            w.text,
            style: style.copyWith(color: CupertinoColors.white),
          ),
        );
      }).toList(),
    );
  }
}

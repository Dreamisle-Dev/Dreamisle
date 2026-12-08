import 'dart:io';
import 'dart:ui';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import 'package:dreamisle/theme/dream_tokens.dart';

/// Glass material hierarchy tiers calibrated separately for Metal/Vulkan 3D refraction
/// (`GlassQuality.premium`) and Windows/Linux ANGLE 2D lightweight shader (`GlassQuality.standard`).
enum DreamGlassLevel {
  ultraThin,
  thin,
  regular,
  sidebar,
  elevated,
  pill,
}

enum DreamButtonVariant {
  plain,
  tinted,
  filled,
  glass,
  destructive,
}

/// Custom scroll behavior suppressing unwanted desktop scrollbars on immersive stages
/// (lyrics column, Cover Flow backlist, drawers) while preserving crisp physics.
class DreamScrollBehavior extends CupertinoScrollBehavior {
  const DreamScrollBehavior();

  @override
  Widget buildScrollbar(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) {
    return child;
  }
}

/// Broadcasts optional desktop 3D refraction toggle without rebuilding page trees (skill.md §3.1).
class DreamGlassQualityScope extends InheritedNotifier<ValueNotifier<bool>> {
  const DreamGlassQualityScope({
    super.key,
    required ValueNotifier<bool> super.notifier,
    required super.child,
  });

  static bool isDesktop3dPlatform() {
    return !kIsWeb && (Platform.isWindows || Platform.isLinux);
  }

  static GlassQuality resolve(BuildContext context, {bool performanceMode = false}) {
    if (performanceMode) return GlassQuality.minimal;
    if (kIsWeb || Platform.isAndroid) return GlassQuality.standard;
    if (Platform.isIOS || Platform.isMacOS) {
      return GlassQuality.premium;
    }
    final scope = context.dependOnInheritedWidgetOfExactType<DreamGlassQualityScope>();
    final want3d = scope?.notifier?.value ?? false;
    return want3d ? GlassQuality.premium : GlassQuality.standard;
  }
}

/// Propagates whether nested grouped cards sit inside a translucent Liquid Glass container
/// (recessed frosted cards) or a clean solid workspace (skill.md §1.1).
class DreamGlassScope extends InheritedWidget {
  final bool isInsideGlass;

  const DreamGlassScope({
    super.key,
    required this.isInsideGlass,
    required super.child,
  });

  static bool of(BuildContext context) {
    return context
            .dependOnInheritedWidgetOfExactType<DreamGlassScope>()
            ?.isInsideGlass ??
        false;
  }

  @override
  bool updateShouldNotify(covariant DreamGlassScope oldWidget) =>
      oldWidget.isInsideGlass != isInsideGlass;
}

/// App-wide Liquid Glass theme calibrated cleanly for crystal transparency (no "milky plastic").
GlassThemeData buildDreamGlassTheme({required bool isDesktop}) {
  return GlassThemeData(
    light: GlassThemeVariant(
      settings: GlassThemeSettings(
        glassColor: const Color(0x3DFFFFFF),
        thickness: isDesktop ? 10.2 : 24.0,
        blur: isDesktop ? 10.0 : 5.5,
        frost: isDesktop ? 0.0 : 2.5,
        rimLight: isDesktop ? 0.0 : 0.88,
        bodyShade: isDesktop ? 0.0 : 0.05,
        lightIntensity: isDesktop ? 0.56 : 0.80,
        saturation: 1.42,
        chromaticAberration: 0.05,
        lensModel: isDesktop ? null : GlassLensModel.spherical,
      ),
      glowColors: const GlassGlowColors(
        primary: Color(0xFFD4435E),
        danger: Color(0xFFC83E5B),
        pressLight: Color(0x40FFFFFF),
      ),
    ),
    dark: GlassThemeVariant(
      settings: GlassThemeSettings(
        glassColor: const Color(0x2E161020),
        thickness: isDesktop ? 10.2 : 24.0,
        blur: isDesktop ? 12.0 : 6.0,
        frost: isDesktop ? 0.0 : 3.0,
        rimLight: isDesktop ? 0.0 : 0.88,
        bodyShade: isDesktop ? 0.0 : 0.05,
        lightIntensity: isDesktop ? 0.46 : 0.68,
        saturation: 1.38,
        chromaticAberration: 0.05,
        lensModel: isDesktop ? null : GlassLensModel.spherical,
      ),
      glowColors: const GlassGlowColors(
        primary: Color(0xFFFF8EA0),
        danger: Color(0xFFFF6B82),
        pressLight: Color(0x28FFFFFF),
      ),
    ),
  );
}

/// Calibrated Rec.709 vibrancy saturation matrix for full-width edge-hugging bars (`radius == 0`).
ColorFilter _rec709SaturationFilter(double sat) {
  final inv = 1.0 - sat;
  const r = 0.2126;
  const g = 0.7152;
  const b = 0.0722;
  return ColorFilter.matrix([
    inv * r + sat, inv * g, inv * b, 0, 0,
    inv * r, inv * g + sat, inv * b, 0, 0,
    inv * r, inv * g, inv * b + sat, 0, 0,
    0, 0, 0, 1, 0,
  ]);
}

/// Crystalline Liquid Glass optical parameter calibration (skill.md §1.2):
/// - Low fill opacity + high Rec.709 saturation (1.34-1.44) + specular highlights
/// - Strictly separates 3D spherical refraction (`premium`) from 2D `lightweight_glass.frag` (`standard`).
LiquidGlassSettings resolveDreamGlassSettings({
  required DreamGlassLevel level,
  required bool isLight,
  required GlassQuality quality,
}) {
  final isPremium = quality == GlassQuality.premium;

  if (isPremium) {
    switch (level) {
      case DreamGlassLevel.ultraThin:
        return LiquidGlassSettings(
          lensModel: GlassLensModel.spherical,
          glassColor: isLight
              ? const Color(0x22FFFFFF)
              : const Color(0x18140E1C),
          thickness: 22,
          blur: 3.5,
          frost: 1.6,
          rimLight: 0.88,
          lightIntensity: isLight ? 0.72 : 0.62,
          saturation: 1.40,
          chromaticAberration: 0.05,
        );
      case DreamGlassLevel.thin:
      case DreamGlassLevel.pill:
        return LiquidGlassSettings(
          lensModel: GlassLensModel.spherical,
          glassColor: isLight
              ? const Color(0x34FFFFFF)
              : const Color(0x28161020),
          thickness: 24,
          blur: 4.5,
          frost: 2.2,
          rimLight: 0.92,
          lightIntensity: isLight ? 0.80 : 0.70,
          saturation: 1.42,
          chromaticAberration: 0.06,
        );
      case DreamGlassLevel.regular:
      case DreamGlassLevel.sidebar:
        return LiquidGlassSettings(
          lensModel: GlassLensModel.spherical,
          glassColor: isLight
              ? const Color(0x4AFAF8FE)
              : const Color(0x46140E1D),
          thickness: 26,
          blur: 6.0,
          frost: 3.2,
          rimLight: 0.90,
          lightIntensity: isLight ? 0.76 : 0.65,
          saturation: 1.38,
          chromaticAberration: 0.05,
        );
      case DreamGlassLevel.elevated:
        return LiquidGlassSettings(
          lensModel: GlassLensModel.spherical,
          glassColor: isLight
              ? const Color(0x64FCF9FF)
              : const Color(0x5E161020),
          thickness: 28,
          blur: 7.5,
          frost: 4.2,
          rimLight: 0.94,
          lightIntensity: isLight ? 0.80 : 0.68,
          saturation: 1.34,
          chromaticAberration: 0.05,
        );
    }
  }

  // 2D lightweight_glass.frag (Windows / Linux ANGLE / Web):
  // Low opacity avoids "milky plastic", while frost/rimLight/bodyShade MUST stay 0.
  switch (level) {
    case DreamGlassLevel.ultraThin:
      return LiquidGlassSettings(
        glassColor:
            isLight ? const Color(0x26FFFFFF) : const Color(0x1C140E1C),
        thickness: 9.8,
        blur: 8.5,
        frost: 0.0,
        rimLight: 0.0,
        bodyShade: 0.0,
        lightIntensity: isLight ? 0.50 : 0.44,
        saturation: 1.42,
        chromaticAberration: 0.04,
      );
    case DreamGlassLevel.thin:
    case DreamGlassLevel.pill:
      return LiquidGlassSettings(
        glassColor:
            isLight ? const Color(0x3DFFFFFF) : const Color(0x2E161020),
        thickness: 10.2,
        blur: 10.5,
        frost: 0.0,
        rimLight: 0.0,
        bodyShade: 0.0,
        lightIntensity: isLight ? 0.56 : 0.48,
        saturation: 1.42,
        chromaticAberration: 0.05,
      );
    case DreamGlassLevel.regular:
    case DreamGlassLevel.sidebar:
      return LiquidGlassSettings(
        glassColor:
            isLight ? const Color(0x63FAF8FE) : const Color(0x5C140E1D),
        thickness: 10.6,
        blur: 14.0,
        frost: 0.0,
        rimLight: 0.0,
        bodyShade: 0.0,
        lightIntensity: isLight ? 0.56 : 0.46,
        saturation: 1.38,
        chromaticAberration: 0.04,
      );
    case DreamGlassLevel.elevated:
      return LiquidGlassSettings(
        glassColor:
            isLight ? const Color(0x82FCF9FF) : const Color(0x78161020),
        thickness: 11.0,
        blur: 16.0,
        frost: 0.0,
        rimLight: 0.0,
        bodyShade: 0.0,
        lightIntensity: isLight ? 0.60 : 0.50,
        saturation: 1.34,
        chromaticAberration: 0.04,
      );
  }
}

/// Unified Apple Liquid Glass surface container with continuous superellipse geometry.
/// - `radius == 0`: uses `ClipRect + BackdropFilter` (blur + Rec.709 vibrancy) to avoid edge bevel artifacts.
/// - `performanceMode == true`: falls back cleanly to a crisp superellipse without GPU blur.
class DreamGlassSurface extends StatelessWidget {
  final Widget child;
  final DreamGlassLevel level;
  final double borderRadius;
  final EdgeInsetsGeometry? padding;
  final bool performanceMode;
  final bool provideGlassScope;
  final Color? tintOverride;
  final List<BoxShadow>? shadows;

  const DreamGlassSurface({
    super.key,
    required this.child,
    this.level = DreamGlassLevel.regular,
    this.borderRadius = 22.0,
    this.padding,
    this.performanceMode = false,
    this.provideGlassScope = true,
    this.tintOverride,
    this.shadows,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = DreamTokens.of(context);
    final quality = DreamGlassQualityScope.resolve(
      context,
      performanceMode: performanceMode,
    );

    Widget content = padding != null ? Padding(padding: padding!, child: child) : child;
    if (provideGlassScope) {
      content = DreamGlassScope(isInsideGlass: true, child: content);
    }

    // Full-width edge-hugging bar (radius == 0): ClipRect + BackdropFilter + Rec.709 vibrancy
    if (borderRadius <= 0) {
      if (performanceMode) {
        return ColoredBox(
          color: tintOverride ?? tokens.baseBg.withValues(alpha: 0.94),
          child: content,
        );
      }
      return ClipRect(
        child: BackdropFilter(
          filter: ImageFilter.compose(
            outer: ImageFilter.blur(sigmaX: 28, sigmaY: 28),
            inner: _rec709SaturationFilter(1.45),
          ),
          child: ColoredBox(
            color: tintOverride ?? tokens.barBg,
            child: content,
          ),
        ),
      );
    }

    // Performance mode fallback: crisp superellipse without GPU blur
    if (performanceMode) {
      final fallbackBg = tintOverride ??
          (tokens.isLight
              ? const Color(0xF2FAF8FD)
              : const Color(0xF2191224));
      return DecoratedBox(
        decoration: ShapeDecoration(
          color: fallbackBg,
          shape: RoundedSuperellipseBorder(
            borderRadius: BorderRadius.circular(borderRadius),
            side: BorderSide(color: tokens.hair, width: 1),
          ),
          shadows: shadows,
        ),
        child: ClipRSuperellipse(
          borderRadius: BorderRadius.circular(borderRadius),
          child: content,
        ),
      );
    }

    var settings = resolveDreamGlassSettings(
      level: level,
      isLight: tokens.isLight,
      quality: quality,
    );
    if (tintOverride != null) {
      settings = settings.copyWith(glassColor: tintOverride);
    }

    final glass = AdaptiveGlass(
      shape: LiquidRoundedSuperellipse(borderRadius: borderRadius),
      settings: settings,
      quality: quality,
      useOwnLayer: true,
      child: content,
    );

    if (shadows != null && shadows!.isNotEmpty) {
      return DecoratedBox(
        decoration: ShapeDecoration(
          shape: RoundedSuperellipseBorder(
            borderRadius: BorderRadius.circular(borderRadius),
          ),
          shadows: shadows,
        ),
        child: glass,
      );
    }
    return glass;
  }
}

/// Recessed translucent frosted slot inside Liquid Glass sheets vs crisp solid card inside solid panes.
class DreamCard extends StatelessWidget {
  final Widget child;
  final double borderRadius;
  final EdgeInsetsGeometry padding;

  const DreamCard({
    super.key,
    required this.child,
    this.borderRadius = 16.0,
    this.padding = const EdgeInsets.all(14),
  });

  @override
  Widget build(BuildContext context) {
    final tokens = DreamTokens.of(context);
    final inGlass = DreamGlassScope.of(context);
    final fill = inGlass ? tokens.glassRecessedFill : tokens.solidCardBg;
    final border = inGlass ? tokens.glassRecessedBorder : tokens.solidCardBorder;

    return DecoratedBox(
      decoration: ShapeDecoration(
        color: fill,
        shape: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.circular(borderRadius),
          side: BorderSide(color: border, width: 0.9),
        ),
      ),
      child: ClipRSuperellipse(
        borderRadius: BorderRadius.circular(borderRadius),
        child: Padding(padding: padding, child: child),
      ),
    );
  }
}

/// Physical spring-pressable primitive with safe deactivate guard (skill.md §2 & §4.2).
/// Never wrap non-interactive widgets with this.
class DreamPressable extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onSecondaryTap;
  final double borderRadius;
  final double pressedScale;
  final Color? hoverColor;
  final bool enableHaptics;

  const DreamPressable({
    super.key,
    required this.child,
    this.onTap,
    this.onSecondaryTap,
    this.borderRadius = 14.0,
    this.pressedScale = 0.965,
    this.hoverColor,
    this.enableHaptics = false,
  });

  @override
  State<DreamPressable> createState() => _DreamPressableState();
}

class _DreamPressableState extends State<DreamPressable> {
  bool _active = true;
  bool _pressed = false;
  final ValueNotifier<bool> _hovered = ValueNotifier<bool>(false);
  bool _reduceMotion = false;

  @override
  void dispose() {
    _hovered.dispose();
    super.dispose();
  }

  @override
  void activate() {
    super.activate();
    _active = true;
  }

  @override
  void deactivate() {
    _active = false;
    super.deactivate();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
  }

  void _setPressed(bool v) {
    if (!_active || !mounted || _pressed == v) return;
    setState(() => _pressed = v);
  }

  void _setHovered(bool v) {
    if (_hovered.value != v) _hovered.value = v;
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null || widget.onSecondaryTap != null;
    if (!enabled) return widget.child;

    final tokens = DreamTokens.of(context);
    final hoverTint = widget.hoverColor ?? tokens.rowHover;
    final scale = (_pressed && !_reduceMotion) ? widget.pressedScale : 1.0;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => _setHovered(true),
      onExit: (_) => _setHovered(false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => _setPressed(true),
        onTapUp: (_) => _setPressed(false),
        onTapCancel: () => _setPressed(false),
        onTap: () {
          if (widget.enableHaptics) HapticFeedback.lightImpact();
          widget.onTap?.call();
        },
        onSecondaryTap: widget.onSecondaryTap,
        child: AnimatedScale(
          scale: scale,
          duration: _reduceMotion
              ? Duration.zero
              : const Duration(milliseconds: 120),
          curve: Curves.easeOutCubic,
          child: ValueListenableBuilder<bool>(
            valueListenable: _hovered,
            builder: (context, isHovered, child) {
              return DecoratedBox(
                decoration: ShapeDecoration(
                  color: isHovered ? hoverTint : const Color(0x00000000),
                  shape: RoundedSuperellipseBorder(
                    borderRadius: BorderRadius.circular(widget.borderRadius),
                  ),
                ),
                child: child,
              );
            },
            child: widget.child,
          ),
        ),
      ),
    );
  }
}

/// Unified Apple Liquid Glass button backed by `liquid_glass_widgets`'s physical `GlassButton`.
/// Supports `plain`, `tinted`, `filled`, `glass`, and `destructive` semantic roles.
class DreamGlassButton extends StatelessWidget {
  final Widget? icon;
  final String? label;
  final VoidCallback? onPressed;
  final DreamButtonVariant variant;
  final double borderRadius;
  final EdgeInsetsGeometry padding;
  final bool performanceMode;
  final bool expand;

  const DreamGlassButton({
    super.key,
    this.icon,
    this.label,
    required this.onPressed,
    this.variant = DreamButtonVariant.glass,
    this.borderRadius = 22.0,
    this.padding = const EdgeInsets.symmetric(horizontal: 18, vertical: 9),
    this.performanceMode = false,
    this.expand = false,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = DreamTokens.of(context);
    final quality = DreamGlassQualityScope.resolve(
      context,
      performanceMode: performanceMode,
    );
    final disabled = onPressed == null;

    Color fg;
    switch (variant) {
      case DreamButtonVariant.filled:
        fg = tokens.playInk;
        break;
      case DreamButtonVariant.tinted:
        fg = tokens.accent;
        break;
      case DreamButtonVariant.destructive:
        fg = CupertinoColors.white;
        break;
      case DreamButtonVariant.plain:
        fg = tokens.ink2;
        break;
      case DreamButtonVariant.glass:
        fg = tokens.ink1;
        break;
    }

    final inner = Padding(
      padding: padding,
      child: Row(
        mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          if (icon != null)
            IconTheme(
              data: IconThemeData(color: fg, size: 16),
              child: icon!,
            ),
          if (icon != null && label != null) const SizedBox(width: 7),
          if (label != null)
            Text(
              label!,
              style: TextStyle(
                fontFamily: kDreamFontFamily,
                fontFamilyFallback: kDreamFontFallback,
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
                color: fg,
              ),
            ),
        ],
      ),
    );

    if (variant == DreamButtonVariant.glass) {
      return GlassButton.custom(
        onTap: onPressed ?? () {},
        enabled: !disabled,
        width: expand ? double.infinity : null,
        shape: LiquidRoundedSuperellipse(borderRadius: borderRadius),
        useOwnLayer: true,
        quality: quality,
        settings: resolveDreamGlassSettings(
          level: DreamGlassLevel.pill,
          isLight: tokens.isLight,
          quality: quality,
        ),
        stretch: 0.12,
        child: inner,
      );
    }

    if (variant == DreamButtonVariant.plain) {
      return DreamPressable(
        onTap: onPressed,
        borderRadius: borderRadius,
        child: inner,
      );
    }

    final Color bg;
    BorderSide side = BorderSide.none;
    switch (variant) {
      case DreamButtonVariant.filled:
        bg = tokens.playBg;
        break;
      case DreamButtonVariant.tinted:
        bg = tokens.accent.withValues(alpha: 0.15);
        side = BorderSide(color: tokens.accent.withValues(alpha: 0.30), width: 0.9);
        break;
      case DreamButtonVariant.destructive:
        bg = tokens.accentSolid;
        break;
      case DreamButtonVariant.glass:
      case DreamButtonVariant.plain:
        bg = const Color(0x00000000);
        break;
    }

    final body = DecoratedBox(
      decoration: ShapeDecoration(
        color: bg,
        shape: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.circular(borderRadius),
          side: side,
        ),
        shadows: variant == DreamButtonVariant.filled
            ? [
                BoxShadow(
                  color: tokens.shadowSoft,
                  blurRadius: 12,
                  offset: const Offset(0, 4),
                ),
              ]
            : null,
      ),
      child: inner,
    );

    if (disabled) {
      return Opacity(opacity: 0.45, child: body);
    }

    return DreamPressable(
      onTap: onPressed,
      borderRadius: borderRadius,
      hoverColor: const Color(0x00000000),
      child: body,
    );
  }
}

/// Custom Liquid Glass text/search field with invariant widget tree topology (skill.md §2 & §4.1):
/// - Constant `DecoratedBox` + `Padding` guarantees first click NEVER loses focus
/// - Soft recessed slot tint + restrained `1.15px` accent focus border (zero harsh neon halo)
class DreamGlassTextField extends StatefulWidget {
  final TextEditingController controller;
  final String placeholder;
  final IconData? prefixIcon;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final VoidCallback? onClear;
  final double height;
  final int maxLines;
  final bool autofocus;
  final double borderRadius;
  final bool performanceMode;

  const DreamGlassTextField({
    super.key,
    required this.controller,
    this.placeholder = '',
    this.prefixIcon,
    this.onChanged,
    this.onSubmitted,
    this.onClear,
    this.height = 34,
    this.maxLines = 1,
    this.autofocus = false,
    this.borderRadius = 17,
    this.performanceMode = false,
  });

  @override
  State<DreamGlassTextField> createState() => _DreamGlassTextFieldState();
}

class _DreamGlassTextFieldState extends State<DreamGlassTextField> {
  final FocusNode _focusNode = FocusNode();
  bool _focused = false;

  @override
  void initState() {
    super.initState();
    _focusNode.addListener(_onFocusChange);
  }

  void _onFocusChange() {
    if (!mounted) return;
    if (_focused != _focusNode.hasFocus) {
      setState(() => _focused = _focusNode.hasFocus);
    }
  }

  @override
  void dispose() {
    _focusNode.removeListener(_onFocusChange);
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = DreamTokens.of(context);
    final hasText = widget.controller.text.isNotEmpty;

    // Invariant tree topology: never conditionally add/remove ancestor widgets on focus change!
    return SizedBox(
      height: widget.maxLines == 1 ? widget.height : null,
      child: DecoratedBox(
        decoration: ShapeDecoration(
          color: _focused ? tokens.glassRecessedFill : tokens.fieldBg,
          shape: RoundedSuperellipseBorder(
            borderRadius: BorderRadius.circular(widget.borderRadius),
            side: BorderSide(
              color: _focused
                  ? tokens.accent.withValues(alpha: 0.78)
                  : tokens.hair,
              width: _focused ? 1.15 : 0.85,
            ),
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 2),
          child: Row(
            children: [
              if (widget.prefixIcon != null) ...[
                Icon(
                  widget.prefixIcon,
                  size: 14.5,
                  color: _focused ? tokens.accent : tokens.ink3,
                ),
                const SizedBox(width: 7),
              ],
              Expanded(
                child: CupertinoTextField(
                  controller: widget.controller,
                  focusNode: _focusNode,
                  autofocus: widget.autofocus,
                  maxLines: widget.maxLines,
                  placeholder: widget.placeholder,
                  placeholderStyle: TextStyle(
                    fontFamily: kDreamFontFamily,
                    fontFamilyFallback: kDreamFontFallback,
                    fontSize: 12.5,
                    color: tokens.ink4,
                  ),
                  style: TextStyle(
                    fontFamily: kDreamFontFamily,
                    fontFamilyFallback: kDreamFontFallback,
                    fontSize: 13,
                    color: tokens.ink1,
                  ),
                  cursorColor: tokens.accent,
                  decoration: const BoxDecoration(),
                  padding: EdgeInsets.symmetric(
                    vertical: widget.maxLines > 1 ? 8 : 5,
                  ),
                  onChanged: (v) {
                    setState(() {});
                    widget.onChanged?.call(v);
                  },
                  onSubmitted: widget.onSubmitted,
                ),
              ),
              if (hasText && widget.onClear != null)
                DreamPressable(
                  onTap: () {
                    widget.controller.clear();
                    setState(() {});
                    widget.onClear?.call();
                  },
                  borderRadius: 12,
                  child: Padding(
                    padding: const EdgeInsets.all(4),
                    child: Icon(
                      CupertinoIcons.xmark_circle_fill,
                      size: 14.5,
                      color: tokens.ink3,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// iOS 26 / macOS 26 Liquid Glass centered modal dialog with stacked full-width capsule actions.
Future<T?> showDreamGlassDialog<T>({
  required BuildContext context,
  required String title,
  required Widget content,
  required List<Widget> actions,
  double maxWidth = 380,
  bool performanceMode = false,
}) {
  return showCupertinoDialog<T>(
    context: context,
    barrierDismissible: true,
    builder: (ctx) {
      final tokens = DreamTokens.of(ctx);
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: maxWidth,
              maxHeight: MediaQuery.sizeOf(ctx).height * 0.82,
            ),
            child: DreamGlassSurface(
              level: DreamGlassLevel.elevated,
              borderRadius: 26,
              performanceMode: performanceMode,
              shadows: [
                BoxShadow(
                  color: tokens.shadowSoft,
                  blurRadius: 42,
                  offset: const Offset(0, 18),
                ),
              ],
              padding: const EdgeInsets.fromLTRB(22, 22, 22, 18),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    title,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                      color: tokens.ink1,
                    ),
                  ),
                  const SizedBox(height: 16),
                  Flexible(
                    child: SingleChildScrollView(child: content),
                  ),
                  const SizedBox(height: 18),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (int i = 0; i < actions.length; i++) ...[
                        if (i > 0) const SizedBox(height: 8),
                        actions[i],
                      ],
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );
}

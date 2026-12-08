import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:window_manager/window_manager.dart';

import 'package:dreamisle/state/player_controller.dart';
import 'package:dreamisle/theme/dream_tokens.dart';
import 'package:dreamisle/theme/liquid_glass_system.dart';

/// Desktop: sleek 36px frameless drag bar matching Dreamisle-electron.
/// Mobile: iOS 26 three-part floating Liquid Glass pill navigation bar aligned via
/// `NavigationToolbar(centerMiddle: true)` with real `GlassIconButton` & `AdaptiveLiquidGlassLayer`.
class DreamTitleBar extends StatefulWidget {
  final PlayerController controller;
  final bool isCompact;

  const DreamTitleBar({
    super.key,
    required this.controller,
    required this.isCompact,
  });

  @override
  State<DreamTitleBar> createState() => _DreamTitleBarState();
}

class _DreamTitleBarState extends State<DreamTitleBar> {
  bool _isFullScreen = false;
  bool _isMaximized = false;

  void _toggleFullscreen() {
    if (!PlayerController.isDesktop) return;
    final win = WindowManager.instance.getCurrent();
    if (win == null) return;
    final next = !win.isFullScreen;
    win.isFullScreen = next;
    if (mounted) setState(() => _isFullScreen = next);
  }

  void _toggleMaximize() {
    if (!PlayerController.isDesktop) return;
    final win = WindowManager.instance.getCurrent();
    if (win == null) return;
    if (win.isMaximized) {
      win.unmaximize();
      if (mounted) setState(() => _isMaximized = false);
    } else {
      win.maximize();
      if (mounted) setState(() => _isMaximized = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = DreamTokens.of(context);
    final c = widget.controller;
    final perf = c.settings.performanceMode;
    final quality = DreamGlassQualityScope.resolve(
      context,
      performanceMode: perf,
    );
    final pillSettings = resolveDreamGlassSettings(
      level: DreamGlassLevel.pill,
      isLight: tokens.isLight,
      quality: quality,
    );

    if (widget.isCompact) {
      return SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 8, 14, 4),
          child: SizedBox(
            height: 44,
            child: NavigationToolbar(
              centerMiddle: true,
              leading: GlassIconButton(
                icon: Icon(
                  CupertinoIcons.music_albums,
                  color: c.libraryDrawerOpen ? tokens.accent : tokens.ink1,
                ),
                size: 42,
                iconSize: 18,
                useOwnLayer: true,
                quality: quality,
                settings: pillSettings,
                style: GlassButtonStyle.filled,
                onPressed: () => c.toggleLibraryDrawer(),
              ),
              middle: DreamGlassSurface(
                level: DreamGlassLevel.pill,
                borderRadius: 21,
                performanceMode: perf,
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      'Dreamisle',
                      style: TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 0.2,
                        color: tokens.ink1,
                      ),
                    ),
                    if (c.isSyncing) ...[
                      const SizedBox(width: 8),
                      GlassProgressIndicator.circular(
                        size: 13,
                        strokeWidth: 2,
                        color: tokens.accent,
                        useOwnLayer: true,
                        quality: quality,
                      ),
                    ],
                  ],
                ),
              ),
              trailing: DreamGlassSurface(
                level: DreamGlassLevel.pill,
                borderRadius: 21,
                performanceMode: perf,
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _MobilePillIcon(
                      icon: CupertinoIcons.square_stack_3d_down_right,
                      active: c.overlay == ActiveOverlay.albums,
                      tokens: tokens,
                      onTap: () => c.setOverlay(ActiveOverlay.albums),
                    ),
                    _MobilePillIcon(
                      icon: CupertinoIcons.globe,
                      active: c.overlay == ActiveOverlay.online,
                      tokens: tokens,
                      onTap: () => c.setOverlay(ActiveOverlay.online),
                    ),
                    _MobilePillIcon(
                      icon: CupertinoIcons.gear_alt,
                      active: c.overlay == ActiveOverlay.settings,
                      tokens: tokens,
                      onTap: () => c.setOverlay(ActiveOverlay.settings),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    final vinylBehindRight = c.overlay == ActiveOverlay.none ||
        c.overlay == ActiveOverlay.settings ||
        c.overlay == ActiveOverlay.stats;
    final rightChromeColor =
        vinylBehindRight ? const Color(0xD9FFFFFF) : tokens.chrome;
    final rightHoverBg =
        vinylBehindRight ? const Color(0x28FFFFFF) : tokens.rowHover;

    return SizedBox(
      height: 36,
      child: Row(
        children: [
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onDoubleTap: _toggleMaximize,
              onPanStart: (_) {
                if (PlayerController.isDesktop) {
                  // Defer Win32 modal drag loop until MouseTracker finishes device update
                  Future<void>.microtask(
                    () => WindowManager.instance.getCurrent()?.startDragging(),
                  );
                }
              },
              child: Padding(
                padding: const EdgeInsets.only(left: 14),
                child: Row(
                  children: [
                    Icon(CupertinoIcons.music_note_2,
                        size: 14, color: tokens.chrome),
                    const SizedBox(width: 7),
                    Text(
                      'Dreamisle',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w500,
                        color: tokens.chrome,
                        letterSpacing: 0.25,
                      ),
                    ),
                    if (c.isSyncing) ...[
                      const SizedBox(width: 10),
                      GlassProgressIndicator.circular(
                        size: 13,
                        strokeWidth: 2,
                        color: tokens.chrome,
                        useOwnLayer: true,
                        quality: quality,
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
          _TitleBtn(
            icon: CupertinoIcons.music_albums,
            color: c.libraryDrawerOpen ? tokens.accent : rightChromeColor,
            hoverBg: rightHoverBg,
            onPressed: () => c.toggleLibraryDrawer(),
          ),
          _TitleBtn(
            icon: CupertinoIcons.globe,
            color: c.overlay == ActiveOverlay.online
                ? tokens.accent
                : rightChromeColor,
            hoverBg: rightHoverBg,
            onPressed: () => c.setOverlay(ActiveOverlay.online),
          ),
          _TitleBtn(
            icon: CupertinoIcons.chart_bar_alt_fill,
            color: c.overlay == ActiveOverlay.stats
                ? tokens.accent
                : rightChromeColor,
            hoverBg: rightHoverBg,
            onPressed: () => c.setOverlay(ActiveOverlay.stats),
          ),
          _TitleBtn(
            icon: _isFullScreen
                ? CupertinoIcons.fullscreen_exit
                : CupertinoIcons.fullscreen,
            color: rightChromeColor,
            hoverBg: rightHoverBg,
            onPressed: _toggleFullscreen,
          ),
          _TitleBtn(
            icon: CupertinoIcons.gear_alt,
            color: c.overlay == ActiveOverlay.settings
                ? tokens.accent
                : rightChromeColor,
            hoverBg: rightHoverBg,
            onPressed: () => c.setOverlay(ActiveOverlay.settings),
          ),
          if (PlayerController.isDesktop) ...[
            _TitleBtn(
              icon: CupertinoIcons.minus,
              color: rightChromeColor,
              hoverBg: rightHoverBg,
              onPressed: () => WindowManager.instance.getCurrent()?.minimize(),
            ),
            _TitleBtn(
              icon: _isMaximized
                  ? CupertinoIcons.square_on_square
                  : CupertinoIcons.square,
              color: rightChromeColor,
              hoverBg: rightHoverBg,
              size: 13,
              onPressed: _toggleMaximize,
            ),
            _TitleBtn(
              icon: CupertinoIcons.xmark,
              color: rightChromeColor,
              hoverBg: const Color(0xFFE81123),
              hoverColor: CupertinoColors.white,
              onPressed: () => WindowManager.instance.getCurrent()?.close(),
            ),
          ],
        ],
      ),
    );
  }
}

class _MobilePillIcon extends StatelessWidget {
  final IconData icon;
  final bool active;
  final DreamTokens tokens;
  final VoidCallback onTap;

  const _MobilePillIcon({
    required this.icon,
    required this.active,
    required this.tokens,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return DreamPressable(
      onTap: onTap,
      borderRadius: 18,
      child: SizedBox(
        width: 36,
        height: 40,
        child: Icon(
          icon,
          size: 18,
          color: active ? tokens.accent : tokens.ink1,
        ),
      ),
    );
  }
}

class _TitleBtn extends StatefulWidget {
  final IconData icon;
  final Color color;
  final Color? hoverBg;
  final Color? hoverColor;
  final double size;
  final VoidCallback onPressed;

  const _TitleBtn({
    required this.icon,
    required this.color,
    this.hoverBg,
    this.hoverColor,
    this.size = 14,
    required this.onPressed,
  });

  @override
  State<_TitleBtn> createState() => _TitleBtnState();
}

class _TitleBtnState extends State<_TitleBtn> {
  final ValueNotifier<bool> _hover = ValueNotifier<bool>(false);

  @override
  void dispose() {
    _hover.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = DreamTokens.of(context);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => _hover.value = true,
      onExit: (_) => _hover.value = false,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onPressed,
        child: ValueListenableBuilder<bool>(
          valueListenable: _hover,
          builder: (_, isHover, _) => Container(
            width: 42,
            height: 36,
            color: isHover
                ? (widget.hoverBg ?? tokens.rowHover)
                : const Color(0x00000000),
            alignment: Alignment.center,
            child: Icon(
              widget.icon,
              size: widget.size,
              color: isHover && widget.hoverColor != null
                  ? widget.hoverColor
                  : widget.color,
            ),
          ),
        ),
      ),
    );
  }
}

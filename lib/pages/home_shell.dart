import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:window_manager/window_manager.dart';

import 'package:dreamisle/state/player_controller.dart';
import 'package:dreamisle/theme/dream_tokens.dart';
import 'package:dreamisle/theme/liquid_glass_system.dart';
import 'package:dreamisle/widgets/album_cover_flow.dart';
import 'package:dreamisle/widgets/ambient_background.dart';
import 'package:dreamisle/widgets/library_drawer.dart';
import 'package:dreamisle/widgets/online_explore.dart';
import 'package:dreamisle/widgets/player_bar.dart';
import 'package:dreamisle/widgets/queue_drawer.dart';
import 'package:dreamisle/widgets/settings_overlay.dart';
import 'package:dreamisle/widgets/stats_overlay.dart';
import 'package:dreamisle/widgets/synced_lyrics.dart';
import 'package:dreamisle/widgets/title_bar.dart';
import 'package:dreamisle/widgets/vinyl_disc.dart';

class HomeShell extends StatefulWidget {
  final PlayerController controller;

  const HomeShell({super.key, required this.controller});

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> with WidgetsBindingObserver {
  final ValueNotifier<Offset> _mouseNorm = ValueNotifier<Offset>(Offset.zero);
  bool _barAutoHidden = false;
  Timer? _hideBarTimer;
  bool _mobileLyricsFocused = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    HardwareKeyboard.instance.addHandler(_handleKeyEvent);
    _resetAutoHideTimer();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Non-destructive state reconciliation on resume (NEVER tears down healthy FRB streams!)
    if (state == AppLifecycleState.resumed) {
      unawaited(widget.controller.onAppResumed());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    HardwareKeyboard.instance.removeHandler(_handleKeyEvent);
    _hideBarTimer?.cancel();
    _mouseNorm.dispose();
    super.dispose();
  }

  bool _isEditingText() {
    final focus = FocusManager.instance.primaryFocus;
    if (focus == null) return false;
    final ctx = focus.context;
    if (ctx == null) return false;
    return ctx.widget is EditableText ||
        ctx.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  bool _handleKeyEvent(KeyEvent event) {
    if (event is! KeyDownEvent) return false;
    final c = widget.controller;
    final key = event.logicalKey;

    if (key == LogicalKeyboardKey.escape) {
      c.closeOverlays();
      return true;
    }

    if (_isEditingText()) return false;

    final ctrl = HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isMetaPressed;

    if (ctrl && key == LogicalKeyboardKey.comma) {
      c.setOverlay(ActiveOverlay.settings);
      return true;
    }
    if (key == LogicalKeyboardKey.f11 && PlayerController.isDesktop) {
      final win = WindowManager.instance.getCurrent();
      if (win != null) {
        win.isFullScreen = !win.isFullScreen;
      }
      return true;
    }

    if (key == LogicalKeyboardKey.space) {
      c.togglePlay();
      return true;
    }
    if (key == LogicalKeyboardKey.keyQ) {
      c.previousTrack();
      return true;
    }
    if (key == LogicalKeyboardKey.keyE) {
      c.nextTrack();
      return true;
    }
    if (key == LogicalKeyboardKey.keyR) {
      c.cyclePlayMode();
      return true;
    }
    if (key == LogicalKeyboardKey.keyA) {
      c.setOverlay(ActiveOverlay.albums);
      return true;
    }
    return false;
  }

  bool _hideRevealScheduled = false;

  void _resetAutoHideTimer() {
    _hideBarTimer?.cancel();
    if (_barAutoHidden && !_hideRevealScheduled) {
      _hideRevealScheduled = true;
      // Defer outside MouseTracker._deviceUpdatePhase to avoid !_debugDuringDeviceUpdate assertion.
      Future<void>.microtask(() {
        _hideRevealScheduled = false;
        if (mounted && _barAutoHidden) {
          setState(() => _barAutoHidden = false);
        }
      });
    }
    _hideBarTimer = Timer(const Duration(seconds: 4), () {
      if (!mounted) return;
      final c = widget.controller;
      final canHide = PlayerController.isDesktop &&
          c.settings.autoHideBar &&
          c.isPlaying &&
          c.overlay == ActiveOverlay.none &&
          !c.queueDrawerOpen &&
          !c.libraryDrawerOpen;
      if (canHide) {
        setState(() => _barAutoHidden = true);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) => _buildShell(context),
    );
  }

  Widget _buildShell(BuildContext context) {
    final c = widget.controller;
    final tokens = DreamTokens.of(context);
    final perf = c.settings.performanceMode;
    final snap = c.snapshot;
    final size = MediaQuery.sizeOf(context);
    final safeTop = MediaQuery.paddingOf(context).top;
    final isCompact = size.width < 760;
    final mobileTop = safeTop + 58.0;

    final shouldHideBar = !isCompact &&
        _barAutoHidden &&
        c.settings.autoHideBar &&
        c.overlay == ActiveOverlay.none &&
        !c.queueDrawerOpen &&
        !c.libraryDrawerOpen;

    final showMainStage = c.overlay == ActiveOverlay.none ||
        c.overlay == ActiveOverlay.settings ||
        c.overlay == ActiveOverlay.stats;
    final hideMainLyrics = c.overlay != ActiveOverlay.none;

    return CupertinoPageScaffold(
      backgroundColor: tokens.baseBg,
      child: MouseRegion(
        onHover: (e) {
          if (isCompact) return;
          if (_barAutoHidden || c.settings.autoHideBar) {
            _resetAutoHideTimer();
          }
          if (!perf && size.width > 0 && size.height > 0) {
            final nx = ((e.position.dx / size.width) - 0.5) * 2.0;
            final ny = ((e.position.dy / size.height) - 0.5) * 2.0;
            // ValueNotifier update: ZERO HomeShell rebuilds on mouse hover!
            _mouseNorm.value = Offset(nx, ny);
          }
        },
        child: Stack(
          fit: StackFit.expand,
          children: [
            // Layer 0: Breathing diagonal canvas + 4-blob cover-driven ambient light field
            AmbientBackground(
              palette: snap?.ambientPalette ?? const [],
              performanceMode: perf,
              mouseNormListenable: isCompact ? null : _mouseNorm,
            ),

            // Layer 1: Main Player Stage (Bleeding Vinyl Disc + Depth-of-Field Synced Lyrics)
            if (showMainStage)
              isCompact
                  ? _buildMobileStage(tokens, size, mobileTop)
                  : _buildDesktopStage(
                      tokens,
                      size,
                      hideMainLyrics: hideMainLyrics,
                      barHidden: shouldHideBar,
                    ),

            // Layer 2: Overlays (Cover Flow Albums / Online Explore / Settings / Stats)
            if (c.overlay == ActiveOverlay.albums)
              Positioned.fill(
                top: isCompact ? mobileTop : 36,
                child: AlbumCoverFlowOverlay(
                  controller: c,
                  isCompact: isCompact,
                ),
              ),
            if (c.overlay == ActiveOverlay.online)
              Positioned.fill(
                top: isCompact ? mobileTop : 36,
                child: OnlineExploreOverlay(
                  controller: c,
                  isCompact: isCompact,
                ),
              ),
            if (c.overlay == ActiveOverlay.settings)
              Positioned.fill(
                top: isCompact ? mobileTop : 36,
                child: SettingsOverlay(
                  controller: c,
                  isCompact: isCompact,
                ),
              ),
            if (c.overlay == ActiveOverlay.stats)
              Positioned.fill(
                top: isCompact ? mobileTop : 36,
                child: StatsOverlay(
                  controller: c,
                  isCompact: isCompact,
                ),
              ),

            // Layer 3: Floating Liquid Glass Bilingual Translation Toggle Pill (`译`)
            if (!hideMainLyrics && (snap?.lyricsHasTranslation ?? false))
              Positioned(
                right: isCompact ? 18 : 26,
                bottom: shouldHideBar ? 20 : (isCompact ? 144 : 148),
                child: IgnorePointer(
                  ignoring: shouldHideBar || c.queueDrawerOpen,
                  child: AnimatedOpacity(
                    opacity: (shouldHideBar || c.queueDrawerOpen) ? 0.0 : 1.0,
                    duration: const Duration(milliseconds: 200),
                    child: Builder(
                      builder: (context) {
                        final active = c.settings.showLyricsTranslation;
                        final useSolid = perf || active;
                        final quality = DreamGlassQualityScope.resolve(
                          context,
                          performanceMode: perf,
                        );
                        return GlassButton.custom(
                          width: 38,
                          height: 38,
                          shape: const LiquidOval(),
                          useOwnLayer: !useSolid,
                          surfaceStyle: useSolid
                              ? GlassSurfaceStyle.solid
                              : GlassSurfaceStyle.glass,
                          color: active
                              ? tokens.playBg
                              : (perf ? tokens.glassRecessedFill : null),
                          settings: useSolid
                              ? null
                              : resolveDreamGlassSettings(
                                  level: DreamGlassLevel.pill,
                                  isLight: tokens.isLight,
                                  quality: quality,
                                ),
                          quality: useSolid ? null : quality,
                          style: active
                              ? GlassButtonStyle.filled
                              : GlassButtonStyle.transparent,
                          onTap: () => c.updateSettings(
                            showLyricsTranslation: !active,
                          ),
                          child: Text(
                            '译',
                            style: TextStyle(
                              fontSize: 14.5,
                              fontWeight: FontWeight.w700,
                              color: active ? tokens.playInk : tokens.ink2,
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ),
              ),

            // Layer 4: Edge-Hugging Liquid Glass Transport Bar + 3px auto-hide hint
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: PlayerBarWidget(
                controller: c,
                isCompact: isCompact,
                hidden: shouldHideBar,
              ),
            ),
            if (shouldHideBar)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                height: 3,
                child: ColoredBox(color: tokens.barBorder),
              ),

            // Layer 5: Floating Superellipse Drawers (scrim stays above player bar so bar remains crisp & interactive)
            if (c.queueDrawerOpen || c.libraryDrawerOpen)
              Positioned.fill(
                bottom: shouldHideBar ? 0 : (isCompact ? 128 : 130),
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: c.closeOverlays,
                  child: ColoredBox(
                    color: const Color(0xFF000000).withValues(alpha: 0.14),
                  ),
                ),
              ),
            if (c.libraryDrawerOpen)
              Positioned(
                left: isCompact ? 10 : 12,
                top: isCompact ? mobileTop + 4 : 40,
                bottom: shouldHideBar ? 12 : (isCompact ? 136 : 138),
                child: LibraryDrawerWidget(
                  controller: c,
                  isCompact: isCompact,
                ),
              ),
            if (c.queueDrawerOpen)
              Positioned(
                right: isCompact ? 10 : 12,
                top: isCompact ? mobileTop + 4 : 40,
                bottom: shouldHideBar ? 12 : (isCompact ? 136 : 138),
                child: QueueDrawerWidget(
                  controller: c,
                  isCompact: isCompact,
                ),
              ),

            // Layer 6: Frameless Desktop Title Bar / iOS 26 Floating Pill Nav Bar
            Positioned(
              left: 0,
              right: 0,
              top: 0,
              child: DreamTitleBar(
                controller: c,
                isCompact: isCompact,
              ),
            ),

            // Layer 7: Floating Liquid Glass Toast Capsule
            if (c.toastMessage != null)
              Positioned(
                top: isCompact ? mobileTop + 6 : 46,
                left: 20,
                right: 20,
                child: IgnorePointer(
                  child: Center(
                    child: DreamGlassSurface(
                      level: DreamGlassLevel.elevated,
                      borderRadius: 20,
                      performanceMode: perf,
                      provideGlassScope: false,
                      shadows: [
                        BoxShadow(
                          color: tokens.shadowSoft,
                          blurRadius: 22,
                          offset: const Offset(0, 8),
                        ),
                      ],
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 8,
                      ),
                      child: Text(
                        c.toastMessage!,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w500,
                          color: tokens.ink1,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// Desktop signature stage matching `img1.png` 1:1 proportions.
  Widget _buildDesktopStage(
    DreamTokens tokens,
    Size size, {
    required bool hideMainLyrics,
    required bool barHidden,
  }) {
    final c = widget.controller;
    final snap = c.snapshot;
    final u = size.width / 1800.0;
    final discSize = (1000.0 * u).clamp(380.0, 980.0);
    final discLeft = 1012.0 * u;
    final discTop = 36.0 - 260.0 * u;

    final hasNoContent =
        snap?.currentTrack == null && c.libraryTracks.isEmpty && c.queue.isEmpty;

    return Stack(
      clipBehavior: Clip.hardEdge,
      children: [
        // Upper-right bleeding rotating vinyl disc
        Positioned(
          left: discLeft,
          top: discTop,
          child: VinylDiscWidget(
            size: discSize,
            isPlaying: c.isPlaying,
            coverPath: snap?.coverPath,
            artworkUrl: snap?.currentTrack?.artworkUrl,
            hideCenterHole: c.settings.hideVinylHole,
            volume: snap?.volume ?? 0.75,
            onVolumeScroll: c.setVolume,
            onTap: c.togglePlay,
          ),
        ),

        // Left-side depth-of-field synced lyrics (or clean onboarding)
        Positioned.fill(
          child: AnimatedOpacity(
            opacity: hideMainLyrics ? 0.0 : 1.0,
            duration: const Duration(milliseconds: 220),
            child: IgnorePointer(
              ignoring: hideMainLyrics,
              child: Padding(
                padding: EdgeInsets.only(
                  left: (92.0 * u).clamp(28.0, 128.0),
                  right: (size.width * 0.43).clamp(320.0, 900.0),
                  top: barHidden ? 72.0 : 48.0,
                  bottom: barHidden ? 32.0 : 142.0,
                ),
                child: hasNoContent
                    ? _buildEmptyOnboarding(tokens)
                    : SyncedLyricsWidget(
                        trackId: snap?.currentTrack?.id,
                        lyrics: snap?.lyrics ?? const [],
                        clock: c.clock,
                        showTranslation: c.settings.showLyricsTranslation,
                        performanceMode: c.settings.performanceMode,
                        onSeekMs: c.seekToMs,
                      ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// Mobile responsive stage: tappable vinyl <-> full synced lyrics toggle.
  Widget _buildMobileStage(DreamTokens tokens, Size size, double mobileTop) {
    final c = widget.controller;
    final snap = c.snapshot;
    final track = snap?.currentTrack;
    final hasNoContent =
        track == null && c.libraryTracks.isEmpty && c.queue.isEmpty;

    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.only(top: mobileTop, bottom: 136),
        child: hasNoContent
            ? Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24),
                child: _buildEmptyOnboarding(tokens),
              )
            : _mobileLyricsFocused
                ? Column(
                    children: [
                      GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () =>
                            setState(() => _mobileLyricsFocused = false),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 20,
                            vertical: 6,
                          ),
                          child: Column(
                            children: [
                              Text(
                                track?.title ?? 'Dreamisle',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w700,
                                  color: tokens.ink1,
                                ),
                              ),
                              Text(
                                track?.artist ?? '',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  color: tokens.ink3,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      Expanded(
                        child: SyncedLyricsWidget(
                          trackId: track?.id,
                          lyrics: snap?.lyrics ?? const [],
                          clock: c.clock,
                          showTranslation: c.settings.showLyricsTranslation,
                          performanceMode: c.settings.performanceMode,
                          isCompact: true,
                          onSeekMs: c.seekToMs,
                        ),
                      ),
                    ],
                  )
                : Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const Spacer(),
                      VinylDiscWidget(
                        size: (size.width * 0.72).clamp(210.0, 310.0),
                        isPlaying: c.isPlaying,
                        coverPath: snap?.coverPath,
                        artworkUrl: track?.artworkUrl,
                        hideCenterHole: c.settings.hideVinylHole,
                        onTap: () =>
                            setState(() => _mobileLyricsFocused = true),
                      ),
                      const SizedBox(height: 24),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 28),
                        child: Text(
                          track?.title ?? 'Dreamisle',
                          textAlign: TextAlign.center,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 21,
                            fontWeight: FontWeight.w700,
                            letterSpacing: -0.2,
                            color: tokens.ink1,
                          ),
                        ),
                      ),
                      if (track != null) ...[
                        const SizedBox(height: 4),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 28),
                          child: Text(
                            track.artist,
                            textAlign: TextAlign.center,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 14, color: tokens.ink3),
                          ),
                        ),
                      ],
                      const SizedBox(height: 16),
                      ValueListenableBuilder<int>(
                        valueListenable: c.clock.activeLyricIndex,
                        builder: (_, activeIdx, _) {
                          final lineText = _activeLyricLineText(snap, activeIdx);
                          return GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: () =>
                                setState(() => _mobileLyricsFocused = true),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 24,
                                vertical: 8,
                              ),
                              child: lineText != null
                                  ? Text(
                                      lineText,
                                      textAlign: TextAlign.center,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 14.5,
                                        fontWeight: FontWeight.w500,
                                        color: tokens.lyric2,
                                      ),
                                    )
                                  : Icon(
                                      CupertinoIcons.quote_bubble,
                                      size: 20,
                                      color: tokens.lyric4,
                                    ),
                            ),
                          );
                        },
                      ),
                      const Spacer(),
                    ],
                  ),
      ),
    );
  }

  String? _activeLyricLineText(dynamic snap, int idx) {
    if (snap == null || snap.lyrics.isEmpty) return null;
    if (idx >= 0 && idx < snap.lyrics.length) {
      return snap.lyrics[idx].text as String;
    }
    return snap.lyrics.first.text as String;
  }

  Widget _buildEmptyOnboarding(DreamTokens tokens) {
    final perf = widget.controller.settings.performanceMode;
    return Align(
      alignment: Alignment.centerLeft,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Dreamisle',
            style: TextStyle(
              fontSize: 38,
              fontWeight: FontWeight.w700,
              color: tokens.ink1,
              letterSpacing: -0.6,
            ),
          ),
          const SizedBox(height: 24),
          Wrap(
            spacing: 12,
            runSpacing: 10,
            children: [
              DreamGlassButton(
                variant: DreamButtonVariant.filled,
                icon: const Icon(CupertinoIcons.folder_open, size: 18),
                label: '本地曲库',
                padding: const EdgeInsets.symmetric(
                  horizontal: 20,
                  vertical: 12,
                ),
                performanceMode: perf,
                onPressed: widget.controller.pickAndAddMusicFolder,
              ),
              DreamGlassButton(
                variant: DreamButtonVariant.glass,
                icon: const Icon(CupertinoIcons.globe, size: 18),
                label: '在线音源',
                padding: const EdgeInsets.symmetric(
                  horizontal: 20,
                  vertical: 12,
                ),
                performanceMode: perf,
                onPressed: () =>
                    widget.controller.setOverlay(ActiveOverlay.online),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:window_manager/window_manager.dart';

import 'package:dreamisle/pages/home_shell.dart';
import 'package:dreamisle/state/player_controller.dart';
import 'package:dreamisle/theme/dream_tokens.dart';
import 'package:dreamisle/theme/liquid_glass_system.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Initialize FRB cleanly (<15ms dlopen + setup) before Frame 1 so Android UI
  // never calls `api.*` uninitialized, bounded by timeout so it can't hang launch.
  Object? frbInitError;
  try {
    await PlayerController.ensureFrbReady().timeout(
      const Duration(seconds: 3),
    );
  } catch (e) {
    frbInitError = e;
  }

  if (PlayerController.isDesktop) {
    final win = WindowManager.instance.getCurrent();
    if (win != null) {
      win.title = 'Dreamisle';
      win.minimumSize = const Size(820, 560).toNative();
      win.titleBarStyle = TitleBarStyle.hidden;
    }
  }

  final controller = PlayerController();
  // Render UI immediately on Frame 1; attach heavy audio/storage asynchronously.
  runApp(DreamisleApp(controller: controller));

  unawaited(_bootEngine(controller, frbInitError));
}

Future<void> _bootEngine(
  PlayerController controller,
  Object? preInitError,
) async {
  try {
    await PlayerController.ensureFrbReady();
    await controller.attach();
  } catch (e) {
    controller.showToast('音频引擎初始化失败: ${preInitError ?? e}');
  }

  WidgetsBinding.instance.addPostFrameCallback((_) {
    unawaited(
      LiquidGlassWidgets.initialize(
        warmUpMode: GlassWarmUpMode.auto,
      ),
    );
  });
}

class DreamisleApp extends StatefulWidget {
  final PlayerController controller;

  const DreamisleApp({super.key, required this.controller});

  @override
  State<DreamisleApp> createState() => _DreamisleAppState();
}

class _DreamisleAppState extends State<DreamisleApp>
    with WidgetsBindingObserver {
  final ValueNotifier<bool> _desktop3dEnabled = ValueNotifier<bool>(false);
  Brightness _platformBrightness =
      WidgetsBinding.instance.platformDispatcher.platformBrightness;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangePlatformBrightness() {
    final next = WidgetsBinding.instance.platformDispatcher.platformBrightness;
    if (_platformBrightness != next) {
      setState(() => _platformBrightness = next);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _desktop3dEnabled.dispose();
    super.dispose();
  }

  Brightness _resolveBrightness(String mode) {
    switch (mode) {
      case 'light':
        return Brightness.light;
      case 'dark':
        return Brightness.dark;
      default:
        return _platformBrightness;
    }
  }

  @override
  Widget build(BuildContext context) {
    final glassTheme = buildDreamGlassTheme(isDesktop: PlayerController.isDesktop);
    return LiquidGlassWidgets.wrap(
      theme: glassTheme,
      respectSystemAccessibility: true,
      child: DreamGlassQualityScope(
        notifier: _desktop3dEnabled,
        // ONLY rebuild CupertinoApp when themeMode actually changes (never on song/volume/cover updates!)
        child: ValueListenableBuilder<String>(
          valueListenable: widget.controller.themeModeNotifier,
          builder: (context, themeMode, _) {
            final brightness = _resolveBrightness(themeMode);
            final isLight = brightness == Brightness.light;
            return CupertinoApp(
              title: 'Dreamisle',
              debugShowCheckedModeBanner: false,
              scrollBehavior: const DreamScrollBehavior(),
              theme: CupertinoThemeData(
                brightness: brightness,
                primaryColor: isLight
                    ? const Color(0xFFD4435E)
                    : const Color(0xFFFF8EA0),
                scaffoldBackgroundColor: isLight
                    ? const Color(0xFFF5F1F9)
                    : const Color(0xFF1A1024),
                textTheme: CupertinoTextThemeData(
                  textStyle: TextStyle(
                    fontFamily: kDreamFontFamily,
                    fontFamilyFallback: kDreamFontFallback,
                    fontSize: 14,
                    color: isLight
                        ? const Color(0xFF2B2336)
                        : const Color(0xFFFFFFFF),
                  ),
                ),
              ),
              home: HomeShell(controller: widget.controller),
            );
          },
        ),
      ),
    );
  }
}

import 'dart:async';
import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:qr_flutter/qr_flutter.dart';

import 'package:dreamisle/src/rust/api/player_api.dart' as api;
import 'package:dreamisle/src/rust/models.dart';
import 'package:dreamisle/state/player_controller.dart';
import 'package:dreamisle/theme/dream_tokens.dart';
import 'package:dreamisle/theme/liquid_glass_system.dart';

/// macOS 26 / iOS 26 Liquid Glass Settings Center:
/// - Desktop: translucent Liquid Glass left navigation sidebar + clean solid right workpane (`DreamGlassScope(isInsideGlass: false)`)
/// - Mobile: floating header with `GlassSegmentedControl` + clean solid body
/// - Uses `GlassGroupedSection`, `GlassListTile`, `GlassSwitch`, `GlassToggle.button`, `GlassIconButton`, `GlassDivider`
class SettingsOverlay extends StatefulWidget {
  final PlayerController controller;
  final bool isCompact;

  const SettingsOverlay({
    super.key,
    required this.controller,
    required this.isCompact,
  });

  @override
  State<SettingsOverlay> createState() => _SettingsOverlayState();
}

class _SettingsOverlayState extends State<SettingsOverlay> {
  int _section = 0;

  static const _bandLabels = [
    '31',
    '62',
    '125',
    '250',
    '500',
    '1K',
    '2K',
    '4K',
    '8K',
    '16K',
  ];

  Future<void> _openNeteaseQrDialog(BuildContext context) async {
    QrLoginInit? init;
    try {
      await PlayerController.ensureFrbReady();
      init = await api.neteaseQrInit();
    } catch (e) {
      widget.controller.showToast('获取二维码失败: $e');
      return;
    }

    if (!context.mounted) return;
    await showCupertinoDialog<void>(
      context: context,
      barrierDismissible: true,
      builder: (ctx) => _NeteaseQrDialog(
        init: init!,
        performanceMode: widget.controller.settings.performanceMode,
        onConfirmed: () async {
          await widget.controller.refreshSettings();
        },
      ),
    );
  }

  Future<void> _promptCookieDialog(
    BuildContext context, {
    required String title,
    required String hint,
    required Future<void> Function(String) onSave,
  }) async {
    final ctrl = TextEditingController();
    final perf = widget.controller.settings.performanceMode;
    final res = await showDreamGlassDialog<String>(
      context: context,
      title: title,
      performanceMode: perf,
      content: DreamGlassTextField(
        controller: ctrl,
        placeholder: hint,
        height: 82,
        maxLines: 3,
        borderRadius: 14,
        autofocus: true,
        performanceMode: perf,
      ),
      actions: [
        DreamGlassButton(
          variant: DreamButtonVariant.filled,
          expand: true,
          label: '保存',
          performanceMode: perf,
          onPressed: () => Navigator.pop(context, ctrl.text),
        ),
        DreamGlassButton(
          variant: DreamButtonVariant.plain,
          expand: true,
          label: '取消',
          performanceMode: perf,
          onPressed: () => Navigator.pop(context),
        ),
      ],
    );
    ctrl.dispose();
    if (res != null) {
      await onSave(res);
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

    const navItems = [
      (CupertinoIcons.paintbrush, '外观'),
      (CupertinoIcons.folder, '曲库'),
      (CupertinoIcons.slider_horizontal_3, '均衡器'),
      (CupertinoIcons.globe, '在线'),
    ];

    if (widget.isCompact) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(10, 8, 10, 136),
        child: DreamGlassScope(
          isInsideGlass: false,
          child: DecoratedBox(
            decoration: ShapeDecoration(
              color: tokens.solidPaneBg,
              shape: RoundedSuperellipseBorder(
                borderRadius: BorderRadius.circular(24),
                side: BorderSide(color: tokens.solidCardBorder, width: 0.9),
              ),
              shadows: [
                BoxShadow(
                  color: tokens.shadowSoft,
                  blurRadius: 34,
                  offset: const Offset(0, 14),
                ),
              ],
            ),
            child: ClipRSuperellipse(
              borderRadius: BorderRadius.circular(24),
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(18, 14, 12, 10),
                    child: Row(
                      children: [
                        Icon(
                          CupertinoIcons.gear_alt,
                          size: 19,
                          color: tokens.ink1,
                        ),
                        const SizedBox(width: 8),
                        Text(
                          '设置',
                          style: TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w700,
                            color: tokens.ink1,
                          ),
                        ),
                        const Spacer(),
                        GlassIconButton(
                          icon: const Icon(CupertinoIcons.xmark),
                          size: 32,
                          iconSize: 15,
                          iconColor: tokens.ink2,
                          surfaceStyle: GlassSurfaceStyle.solid,
                          color: tokens.solidCardBg,
                          style: GlassButtonStyle.transparent,
                          onPressed: () => c.setOverlay(ActiveOverlay.none),
                        ),
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
                    child: GlassSegmentedControl(
                      segments: navItems
                          .map((e) => GlassSegment(label: e.$2))
                          .toList(),
                      selectedIndex: _section,
                      onSegmentSelected: (i) => setState(() => _section = i),
                      height: 34,
                      borderRadius: 17,
                      useOwnLayer: true,
                      quality: quality,
                      backgroundColor: tokens.cardBg,
                      indicatorColor: tokens.solidCardBg,
                      selectedTextStyle: TextStyle(
                        fontFamily: kDreamFontFamily,
                        fontFamilyFallback: kDreamFontFallback,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: tokens.ink1,
                      ),
                      unselectedTextStyle: TextStyle(
                        fontFamily: kDreamFontFamily,
                        fontFamilyFallback: kDreamFontFallback,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w500,
                        color: tokens.ink3,
                      ),
                    ),
                  ),
                  GlassDivider(thickness: 0.7, height: 1, color: tokens.hair),
                  Expanded(
                    child: _buildSectionBody(context, tokens, quality, perf),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    final size = MediaQuery.sizeOf(context);
    final maxW = (size.width - 72).clamp(580.0, 820.0);
    final maxH = (size.height - 178).clamp(440.0, 620.0);

    return Padding(
      padding: const EdgeInsets.only(bottom: 132),
      child: Center(
        child: SizedBox(
          width: maxW,
          height: maxH,
          child: Row(
            children: [
              // Left Liquid Glass navigation sidebar
              SizedBox(
                width: 204,
                child: DreamGlassSurface(
                  level: DreamGlassLevel.sidebar,
                  borderRadius: 24,
                  performanceMode: perf,
                  shadows: [
                    BoxShadow(
                      color: tokens.shadowSoft,
                      blurRadius: 32,
                      offset: const Offset(0, 10),
                    ),
                  ],
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(18, 18, 14, 14),
                        child: Row(
                          children: [
                            Icon(
                              CupertinoIcons.gear_alt_fill,
                              size: 17,
                              color: tokens.ink1,
                            ),
                            const SizedBox(width: 8),
                            Text(
                              '设置',
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w700,
                                color: tokens.ink1,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Expanded(
                        child: ScrollConfiguration(
                          behavior: const DreamScrollBehavior(),
                          child: ListView.builder(
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                            itemCount: navItems.length,
                            itemBuilder: (_, i) {
                              final active = _section == i;
                              return Padding(
                                padding: const EdgeInsets.only(bottom: 4),
                                child: DreamPressable(
                                  borderRadius: 12,
                                  onTap: () => setState(() => _section = i),
                                  child: AnimatedContainer(
                                    duration: const Duration(milliseconds: 160),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                      vertical: 11,
                                    ),
                                    decoration: ShapeDecoration(
                                      color: active
                                          ? tokens.rowOn
                                          : const Color(0x00000000),
                                      shape: RoundedSuperellipseBorder(
                                        borderRadius: BorderRadius.circular(12),
                                      ),
                                    ),
                                    child: Row(
                                      children: [
                                        Icon(
                                          navItems[i].$1,
                                          size: 16,
                                          color: active
                                              ? tokens.accent
                                              : tokens.ink3,
                                        ),
                                        const SizedBox(width: 10),
                                        Text(
                                          navItems[i].$2,
                                          style: TextStyle(
                                            fontSize: 13.5,
                                            fontWeight: active
                                                ? FontWeight.w700
                                                : FontWeight.w500,
                                            color: active
                                                ? tokens.ink1
                                                : tokens.ink2,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 12),

              // Right clean solid workpane (macOS 26 Settings contrast per skill §1.1)
              Expanded(
                child: DreamGlassScope(
                  isInsideGlass: false,
                  child: DecoratedBox(
                    decoration: ShapeDecoration(
                      color: tokens.solidPaneBg,
                      shape: RoundedSuperellipseBorder(
                        borderRadius: BorderRadius.circular(24),
                        side: BorderSide(
                          color: tokens.solidCardBorder,
                          width: 0.9,
                        ),
                      ),
                      shadows: [
                        BoxShadow(
                          color: tokens.shadowSoft,
                          blurRadius: 32,
                          offset: const Offset(0, 10),
                        ),
                      ],
                    ),
                    child: ClipRSuperellipse(
                      borderRadius: BorderRadius.circular(24),
                      child: Column(
                        children: [
                          Padding(
                            padding: const EdgeInsets.fromLTRB(22, 14, 14, 10),
                            child: Row(
                              children: [
                                Text(
                                  navItems[_section].$2,
                                  style: TextStyle(
                                    fontSize: 16.5,
                                    fontWeight: FontWeight.w700,
                                    color: tokens.ink1,
                                  ),
                                ),
                                const Spacer(),
                                GlassIconButton(
                                  icon: const Icon(CupertinoIcons.xmark),
                                  size: 32,
                                  iconSize: 15,
                                  iconColor: tokens.ink2,
                                  surfaceStyle: GlassSurfaceStyle.solid,
                                  color: tokens.solidCardBg,
                                  style: GlassButtonStyle.transparent,
                                  onPressed: () =>
                                      c.setOverlay(ActiveOverlay.none),
                                ),
                              ],
                            ),
                          ),
                          GlassDivider(
                            thickness: 0.7,
                            height: 1,
                            color: tokens.hair,
                          ),
                          Expanded(
                            child: _buildSectionBody(
                              context,
                              tokens,
                              quality,
                              perf,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSectionBody(
    BuildContext context,
    DreamTokens tokens,
    GlassQuality quality,
    bool perf,
  ) {
    final Widget body;
    switch (_section) {
      case 0:
        body = _buildAppearance(context, tokens, quality);
      case 1:
        body = _buildLibrary(tokens, quality, perf);
      case 2:
        body = _buildEqualizer(tokens, quality, perf);
      default:
        body = _buildOnlineAccounts(context, tokens, quality, perf);
    }
    return ScrollConfiguration(
      behavior: const DreamScrollBehavior(),
      child: body,
    );
  }

  Widget _buildAppearance(
    BuildContext context,
    DreamTokens tokens,
    GlassQuality quality,
  ) {
    final c = widget.controller;
    final s = c.settings;
    final themeIdx = switch (s.themeMode) {
      'light' => 1,
      'dark' => 2,
      _ => 0,
    };

    final qualityScope =
        context.dependOnInheritedWidgetOfExactType<DreamGlassQualityScope>();
    final desktop3dEnabled = qualityScope?.notifier?.value ?? false;

    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        DreamCard(
          borderRadius: 16,
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    CupertinoIcons.circle_lefthalf_fill,
                    size: 16,
                    color: tokens.ink3,
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '主题',
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                      color: tokens.ink1,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              GlassSegmentedControl(
                segments: const [
                  GlassSegment(label: '跟随系统'),
                  GlassSegment(label: '浅色'),
                  GlassSegment(label: '深色'),
                ],
                selectedIndex: themeIdx,
                onSegmentSelected: (idx) {
                  final mode = switch (idx) {
                    1 => 'light',
                    2 => 'dark',
                    _ => 'system',
                  };
                  c.updateSettings(themeMode: mode);
                },
                height: 34,
                borderRadius: 17,
                useOwnLayer: true,
                quality: quality,
                backgroundColor: tokens.cardBg,
                indicatorColor: tokens.solidCardBg,
                selectedTextStyle: TextStyle(
                  fontFamily: kDreamFontFamily,
                  fontFamilyFallback: kDreamFontFallback,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: tokens.ink1,
                ),
                unselectedTextStyle: TextStyle(
                  fontFamily: kDreamFontFamily,
                  fontFamilyFallback: kDreamFontFallback,
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                  color: tokens.ink3,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        GlassGroupedSection(
          surfaceStyle: GlassSurfaceStyle.solid,
          color: tokens.solidCardBg,
          margin: EdgeInsets.zero,
          shape: const LiquidRoundedSuperellipse(borderRadius: 16),
          dividerIndent: 46,
          children: [
            _switchTile(
              icon: CupertinoIcons.textformat,
              title: '双语翻译',
              value: s.showLyricsTranslation,
              tokens: tokens,
              quality: quality,
              onChanged: (v) => c.updateSettings(showLyricsTranslation: v),
            ),
            _switchTile(
              icon: CupertinoIcons.eye_slash,
              title: '播放栏自动隐藏',
              value: s.autoHideBar,
              tokens: tokens,
              quality: quality,
              onChanged: (v) => c.updateSettings(autoHideBar: v),
            ),
            _switchTile(
              icon: CupertinoIcons.circle,
              title: '隐藏黑胶轴孔',
              value: s.hideVinylHole,
              tokens: tokens,
              quality: quality,
              onChanged: (v) => c.updateSettings(hideVinylHole: v),
            ),
            _switchTile(
              icon: CupertinoIcons.bolt,
              title: '性能模式',
              value: s.performanceMode,
              tokens: tokens,
              quality: quality,
              onChanged: (v) => c.updateSettings(performanceMode: v),
            ),
            if (DreamGlassQualityScope.isDesktop3dPlatform() &&
                qualityScope?.notifier != null)
              _switchTile(
                icon: CupertinoIcons.cube,
                title: '3D 玻璃折射',
                value: desktop3dEnabled,
                tokens: tokens,
                quality: quality,
                onChanged: (v) {
                  qualityScope!.notifier!.value = v;
                  if (v) {
                    unawaited(
                      LiquidGlassWidgets.initialize(
                        warmUpMode: GlassWarmUpMode.always,
                      ),
                    );
                  }
                },
              ),
          ],
        ),
      ],
    );
  }

  GlassListTile _switchTile({
    required IconData icon,
    required String title,
    required bool value,
    required DreamTokens tokens,
    required GlassQuality quality,
    required ValueChanged<bool> onChanged,
  }) {
    final style = TextStyle(
      fontFamily: kDreamFontFamily,
      fontFamilyFallback: kDreamFontFallback,
      fontSize: 13.5,
      fontWeight: FontWeight.w500,
      color: tokens.ink1,
    );
    return GlassListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      leading: Icon(icon, size: 17, color: tokens.ink3),
      titleStyle: style,
      title: Text(title, style: style),
      trailing: GlassSwitch(
        value: value,
        activeColor: tokens.accent,
        width: 54,
        height: 26,
        useOwnLayer: true,
        quality: quality,
        onChanged: onChanged,
      ),
    );
  }

  Widget _buildLibrary(
    DreamTokens tokens,
    GlassQuality quality,
    bool perf,
  ) {
    final c = widget.controller;
    final folders = c.settings.musicFolders;
    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          runSpacing: 8,
          children: [
            DecoratedBox(
              decoration: ShapeDecoration(
                color: tokens.cardBg,
                shape: RoundedSuperellipseBorder(
                  borderRadius: BorderRadius.circular(11),
                ),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
                child: Text(
                  '${c.libraryTracks.length} 首',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: tokens.ink2,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (Platform.isAndroid)
                  DreamGlassButton(
                    variant: DreamButtonVariant.tinted,
                    icon: const Icon(CupertinoIcons.music_note_list, size: 16),
                    label: '扫描本机',
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 8,
                    ),
                    performanceMode: perf,
                    onPressed: c.isSyncing
                        ? null
                        : c.discoverAndAddAndroidMusicFolders,
                  ),
                DreamGlassButton(
                  variant: DreamButtonVariant.tinted,
                  icon: const Icon(CupertinoIcons.folder_badge_plus, size: 16),
                  label: '添加目录',
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 8,
                  ),
                  performanceMode: perf,
                  onPressed: c.isSyncing ? null : c.pickAndAddMusicFolder,
                ),
                DreamGlassButton(
                  variant: DreamButtonVariant.glass,
                  icon: c.isSyncing
                      ? GlassProgressIndicator.circular(
                          size: 14,
                          strokeWidth: 2,
                          color: tokens.accent,
                          useOwnLayer: false,
                          quality: quality,
                        )
                      : const Icon(CupertinoIcons.arrow_2_circlepath, size: 15),
                  label: '同步',
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 8,
                  ),
                  performanceMode: perf,
                  onPressed: c.isSyncing ? null : c.syncLibrary,
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 14),
        if (folders.isEmpty)
          DreamPressable(
            borderRadius: 16,
            onTap: c.isSyncing ? null : c.pickAndAddMusicFolder,
            child: DreamCard(
              borderRadius: 16,
              padding: const EdgeInsets.symmetric(vertical: 34),
              child: Center(
                child: Icon(
                  CupertinoIcons.folder_badge_plus,
                  size: 32,
                  color: tokens.ink4,
                ),
              ),
            ),
          )
        else
          GlassGroupedSection(
            surfaceStyle: GlassSurfaceStyle.solid,
            color: tokens.solidCardBg,
            margin: EdgeInsets.zero,
            shape: const LiquidRoundedSuperellipse(borderRadius: 16),
            dividerIndent: 44,
            children: folders.map((folderPath) {
              return GlassListTile(
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 10,
                ),
                leading: Icon(
                  CupertinoIcons.folder_fill,
                  size: 17,
                  color: tokens.ink2,
                ),
                titleStyle: TextStyle(
                  fontFamily: kDreamFontFamily,
                  fontFamilyFallback: kDreamFontFallback,
                  fontSize: 12.5,
                  color: tokens.ink1,
                ),
                title: Text(
                  folderPath,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontFamily: kDreamFontFamily,
                    fontFamilyFallback: kDreamFontFallback,
                    fontSize: 12.5,
                    color: tokens.ink1,
                  ),
                ),
                trailing: GlassIconButton(
                  icon: const Icon(CupertinoIcons.trash),
                  size: 30,
                  iconSize: 15,
                  iconColor: tokens.accent,
                  surfaceStyle: GlassSurfaceStyle.solid,
                  color: const Color(0x00000000),
                  style: GlassButtonStyle.transparent,
                  onPressed: c.isSyncing
                      ? () {}
                      : () => c.removeMusicFolder(folderPath),
                ),
              );
            }).toList(),
          ),
      ],
    );
  }

  Widget _buildEqualizer(
    DreamTokens tokens,
    GlassQuality quality,
    bool perf,
  ) {
    final c = widget.controller;
    final eq = c.snapshot?.eq;
    final enabled = eq?.enabled ?? false;
    final gains = eq != null && eq.gains.length == 10
        ? eq.gains.toList()
        : List<double>.filled(10, 0.0);
    final presetId = eq?.presetId ?? 'flat';
    final preamp = eq?.preampDb ?? 0.0;

    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        DreamCard(
          borderRadius: 16,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Row(
            children: [
              DecoratedBox(
                decoration: ShapeDecoration(
                  color: tokens.cardBg,
                  shape: RoundedSuperellipseBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 9,
                    vertical: 4,
                  ),
                  child: Text(
                    '${preamp.toStringAsFixed(1)} dB',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: tokens.ink2,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ),
              const Spacer(),
              GlassIconButton(
                icon: const Icon(CupertinoIcons.refresh),
                size: 32,
                iconSize: 15,
                iconColor: tokens.ink3,
                surfaceStyle: GlassSurfaceStyle.solid,
                color: tokens.cardBg,
                style: GlassButtonStyle.transparent,
                onPressed: c.resetEq,
              ),
              const SizedBox(width: 8),
              GlassSwitch(
                value: enabled,
                activeColor: tokens.accent,
                width: 54,
                height: 26,
                useOwnLayer: true,
                quality: quality,
                onChanged: (v) => c.setEqualizer(v, gains),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        Wrap(
          spacing: 7,
          runSpacing: 7,
          children: [
            _presetButton(
              tokens: tokens,
              quality: quality,
              label: '平直',
              active: presetId == 'flat',
              onTap: () => c.applyEqPreset('flat'),
            ),
            ...c.eqPresets.map(
              (p) => _presetButton(
                tokens: tokens,
                quality: quality,
                label: eqPresetLabel(p.id),
                active: presetId == p.id && enabled,
                onTap: () => c.applyEqPreset(p.id),
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        DreamCard(
          borderRadius: 18,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 14),
          child: SizedBox(
            height: 215,
            child: Row(
              children: List.generate(10, (i) {
                final g = gains[i];
                return Expanded(
                  child: Column(
                    children: [
                      Text(
                        '${g >= 0 ? '+' : ''}${g.round()}',
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                          color: enabled ? tokens.accent : tokens.ink4,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                      const SizedBox(height: 6),
                      Expanded(
                        child: _PrecisionEqFader(
                          value: g.clamp(-12.0, 12.0),
                          enabled: enabled,
                          tokens: tokens,
                          onChanged: (val) {
                            final next = gains.toList();
                            next[i] = val;
                            c.setEqualizer(true, next);
                          },
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        _bandLabels[i],
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                          color: tokens.ink3,
                        ),
                      ),
                    ],
                  ),
                );
              }),
            ),
          ),
        ),
      ],
    );
  }

  Widget _presetButton({
    required DreamTokens tokens,
    required GlassQuality quality,
    required String label,
    required bool active,
    required VoidCallback onTap,
  }) {
    return GlassToggle.button(
      value: active,
      label: label,
      activeColor: tokens.accent,
      minHeight: 30,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
      surfaceStyle: GlassSurfaceStyle.solid,
      labelStyle: TextStyle(
        fontFamily: kDreamFontFamily,
        fontFamilyFallback: kDreamFontFallback,
        fontSize: 12,
        fontWeight: FontWeight.w600,
        color: active ? tokens.onAccent : tokens.ink2,
      ),
      onChanged: (_) => onTap(),
    );
  }

  Widget _buildOnlineAccounts(
    BuildContext context,
    DreamTokens tokens,
    GlassQuality quality,
    bool perf,
  ) {
    final c = widget.controller;
    final s = c.settings;
    final qualityIdx = switch (s.onlineQuality) {
      'standard' => 0,
      'exhigh' => 1,
      'hires' => 3,
      _ => 2,
    };

    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        DreamCard(
          borderRadius: 16,
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(CupertinoIcons.waveform, size: 16, color: tokens.ink3),
                  const SizedBox(width: 8),
                  Text(
                    '在线音质',
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                      color: tokens.ink1,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              GlassSegmentedControl(
                segments: const [
                  GlassSegment(label: '128k'),
                  GlassSegment(label: '320k'),
                  GlassSegment(label: 'FLAC'),
                  GlassSegment(label: 'Hi-Res'),
                ],
                selectedIndex: qualityIdx,
                onSegmentSelected: (idx) {
                  final q = switch (idx) {
                    0 => 'standard',
                    1 => 'exhigh',
                    3 => 'hires',
                    _ => 'lossless',
                  };
                  c.updateSettings(onlineQuality: q);
                },
                height: 34,
                borderRadius: 17,
                useOwnLayer: true,
                quality: quality,
                backgroundColor: tokens.cardBg,
                indicatorColor: tokens.solidCardBg,
                selectedTextStyle: TextStyle(
                  fontFamily: kDreamFontFamily,
                  fontFamilyFallback: kDreamFontFallback,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: tokens.ink1,
                ),
                unselectedTextStyle: TextStyle(
                  fontFamily: kDreamFontFamily,
                  fontFamilyFallback: kDreamFontFallback,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w500,
                  color: tokens.ink3,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),

        DreamCard(
          borderRadius: 16,
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text(
                    '网易云音乐',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: tokens.ink1,
                    ),
                  ),
                  const SizedBox(width: 8),
                  _StatusBadge(
                    loggedIn: s.neteaseLoggedIn,
                    label: s.neteaseLoggedIn
                        ? (s.neteaseUser ?? '已登录')
                        : '未登录',
                    tokens: tokens,
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  DreamGlassButton(
                    variant: DreamButtonVariant.destructive,
                    icon: const Icon(CupertinoIcons.qrcode, size: 16),
                    label: '扫码',
                    padding: const EdgeInsets.symmetric(
                      horizontal: 15,
                      vertical: 8,
                    ),
                    performanceMode: perf,
                    onPressed: () => _openNeteaseQrDialog(context),
                  ),
                  DreamGlassButton(
                    variant: DreamButtonVariant.glass,
                    icon: const Icon(CupertinoIcons.lock, size: 15),
                    label: 'Cookie',
                    padding: const EdgeInsets.symmetric(
                      horizontal: 15,
                      vertical: 8,
                    ),
                    performanceMode: perf,
                    onPressed: () => _promptCookieDialog(
                      context,
                      title: '网易云 Cookie',
                      hint: 'MUSIC_U=...',
                      onSave: c.setNeteaseCookie,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),

        DreamCard(
          borderRadius: 16,
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text(
                    'QQ 音乐',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: tokens.ink1,
                    ),
                  ),
                  const SizedBox(width: 8),
                  _StatusBadge(
                    loggedIn: s.qqLoggedIn,
                    label: s.qqLoggedIn ? (s.qqUser ?? '已登录') : '未登录',
                    tokens: tokens,
                  ),
                ],
              ),
              const SizedBox(height: 12),
              DreamGlassButton(
                variant: DreamButtonVariant.glass,
                icon: const Icon(CupertinoIcons.lock, size: 15),
                label: 'Cookie',
                padding: const EdgeInsets.symmetric(
                  horizontal: 15,
                  vertical: 8,
                ),
                performanceMode: perf,
                onPressed: () => _promptCookieDialog(
                  context,
                  title: 'QQ 音乐 Cookie',
                  hint: 'uin=...; qm_keyst=...',
                  onSave: c.setQqCookie,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _StatusBadge extends StatelessWidget {
  final bool loggedIn;
  final String label;
  final DreamTokens tokens;

  const _StatusBadge({
    required this.loggedIn,
    required this.label,
    required this.tokens,
  });

  @override
  Widget build(BuildContext context) {
    final fg = loggedIn ? const Color(0xFF0B8A5B) : tokens.ink3;
    final bg = loggedIn ? const Color(0x220B8A5B) : tokens.cardBg;
    return DecoratedBox(
      decoration: ShapeDecoration(
        color: bg,
        shape: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.circular(10),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w600,
            color: fg,
          ),
        ),
      ),
    );
  }
}

class _PrecisionEqFader extends StatefulWidget {
  final double value;
  final bool enabled;
  final DreamTokens tokens;
  final ValueChanged<double> onChanged;

  const _PrecisionEqFader({
    required this.value,
    required this.enabled,
    required this.tokens,
    required this.onChanged,
  });

  @override
  State<_PrecisionEqFader> createState() => _PrecisionEqFaderState();
}

class _PrecisionEqFaderState extends State<_PrecisionEqFader> {
  final ValueNotifier<bool> _hovered = ValueNotifier<bool>(false);
  bool _dragging = false;

  @override
  void dispose() {
    _hovered.dispose();
    super.dispose();
  }

  void _handleY(double dy, double height) {
    if (height <= 12) return;
    final t = ((dy - 6) / (height - 12)).clamp(0.0, 1.0);
    final db = 12.0 - t * 24.0;
    widget.onChanged(db.clamp(-12.0, 12.0));
  }

  @override
  Widget build(BuildContext context) {
    final accent = widget.enabled ? widget.tokens.accent : widget.tokens.ink4;

    return LayoutBuilder(
      builder: (context, constraints) {
        final h = constraints.maxHeight;
        final usable = (h - 12).clamp(1.0, h);
        final norm = ((12.0 - widget.value) / 24.0).clamp(0.0, 1.0);
        final thumbY = 6 + norm * usable;
        final centerY = 6 + 0.5 * usable;
        final fillTop = thumbY < centerY ? thumbY : centerY;
        final fillH = (thumbY - centerY).abs();

        return MouseRegion(
          cursor: _dragging
              ? SystemMouseCursors.grabbing
              : SystemMouseCursors.click,
          onEnter: (_) => _hovered.value = true,
          onExit: (_) => _hovered.value = false,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapDown: (d) => _handleY(d.localPosition.dy, h),
            onVerticalDragStart: (d) {
              setState(() => _dragging = true);
              _handleY(d.localPosition.dy, h);
            },
            onVerticalDragUpdate: (d) => _handleY(d.localPosition.dy, h),
            onVerticalDragEnd: (_) => setState(() => _dragging = false),
            child: SizedBox(
              width: 30,
              height: h,
              child: Stack(
                alignment: Alignment.topCenter,
                children: [
                  Positioned(
                    top: 6,
                    bottom: 6,
                    child: Container(
                      width: 3,
                      decoration: BoxDecoration(
                        color: widget.tokens.track,
                        borderRadius: BorderRadius.circular(1.5),
                      ),
                    ),
                  ),
                  Positioned(
                    top: centerY - 0.5,
                    child: Container(
                      width: 9,
                      height: 1,
                      color: widget.tokens.hair,
                    ),
                  ),
                  if (fillH > 0.5)
                    Positioned(
                      top: fillTop,
                      height: fillH,
                      child: Container(
                        width: 3,
                        decoration: BoxDecoration(
                          color: accent,
                          borderRadius: BorderRadius.circular(1.5),
                        ),
                      ),
                    ),
                  ValueListenableBuilder<bool>(
                    valueListenable: _hovered,
                    builder: (_, isHovered, _) {
                      final knob = (isHovered || _dragging) ? 14.0 : 12.0;
                      return Positioned(
                        top: (thumbY - knob / 2).clamp(0.0, h - knob),
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 100),
                          width: knob,
                          height: knob,
                          decoration: BoxDecoration(
                            color: widget.tokens.solidCardBg,
                            shape: BoxShape.circle,
                            border: Border.all(color: accent, width: 2),
                            boxShadow: [
                              BoxShadow(
                                color: widget.tokens.shadowSoft,
                                blurRadius: 6,
                                offset: const Offset(0, 2),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _NeteaseQrDialog extends StatefulWidget {
  final QrLoginInit init;
  final bool performanceMode;
  final Future<void> Function() onConfirmed;

  const _NeteaseQrDialog({
    required this.init,
    required this.performanceMode,
    required this.onConfirmed,
  });

  @override
  State<_NeteaseQrDialog> createState() => _NeteaseQrDialogState();
}

class _NeteaseQrDialogState extends State<_NeteaseQrDialog> {
  Timer? _pollTimer;
  bool _polling = false;
  String _statusMsg = '扫码登录';

  @override
  void initState() {
    super.initState();
    _pollTimer = Timer.periodic(const Duration(seconds: 2), (_) => _poll());
  }

  Future<void> _poll() async {
    if (_polling) return;
    _polling = true;
    try {
      final res = await api.neteaseQrPoll(unikey: widget.init.unikey);
      if (!mounted) return;
      setState(() => _statusMsg = res.message);
      if (res.status == 'confirmed') {
        _pollTimer?.cancel();
        await widget.onConfirmed();
        if (mounted) Navigator.pop(context);
      } else if (res.status == 'expired') {
        _pollTimer?.cancel();
      }
    } catch (_) {
    } finally {
      _polling = false;
    }
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = DreamTokens.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 340),
          child: DreamGlassSurface(
            level: DreamGlassLevel.elevated,
            borderRadius: 26,
            performanceMode: widget.performanceMode,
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
                  '网易云音乐扫码',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                    color: tokens.ink1,
                  ),
                ),
                const SizedBox(height: 16),
                Center(
                  child: DecoratedBox(
                    decoration: ShapeDecoration(
                      color: CupertinoColors.white,
                      shape: RoundedSuperellipseBorder(
                        borderRadius: BorderRadius.circular(16),
                      ),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: QrImageView(
                        data: widget.init.qrUrl,
                        size: 196,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  _statusMsg,
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 13, color: tokens.ink2),
                ),
                const SizedBox(height: 16),
                DreamGlassButton(
                  variant: DreamButtonVariant.plain,
                  expand: true,
                  label: '关闭',
                  performanceMode: widget.performanceMode,
                  onPressed: () => Navigator.pop(context),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

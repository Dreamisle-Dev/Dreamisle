import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import 'package:dreamisle/state/player_controller.dart';
import 'package:dreamisle/theme/dream_tokens.dart';
import 'package:dreamisle/theme/liquid_glass_system.dart';

/// Centered Liquid Glass Playback Statistics Modal:
/// - Recessed KPI cards (total plays, daily average, library track count)
/// - Audio quality tier breakdown bar (Hi-Res / SQ / HQ / STD)
/// - Most-played song ranking with `GlassProgressIndicator.linear` (no scrollbars)
class StatsOverlay extends StatelessWidget {
  final PlayerController controller;
  final bool isCompact;

  const StatsOverlay({
    super.key,
    required this.controller,
    required this.isCompact,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = DreamTokens.of(context);
    final stats = controller.stats;
    final perf = controller.settings.performanceMode;
    final quality = DreamGlassQualityScope.resolve(
      context,
      performanceMode: perf,
    );
    final size = MediaQuery.sizeOf(context);

    return Padding(
      padding: EdgeInsets.fromLTRB(
        isCompact ? 12 : 24,
        12,
        isCompact ? 12 : 24,
        isCompact ? 136 : 142,
      ),
      child: Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: isCompact ? size.width - 24 : 680,
            maxHeight: (size.height - 200).clamp(360.0, 620.0),
          ),
          child: DreamGlassSurface(
            level: DreamGlassLevel.elevated,
            borderRadius: 24,
            performanceMode: perf,
            shadows: [
              BoxShadow(
                color: tokens.shadowSoft,
                blurRadius: 34,
                offset: const Offset(0, 10),
              ),
            ],
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(22, 16, 12, 12),
                  child: Row(
                    children: [
                      Icon(
                        CupertinoIcons.chart_bar_alt_fill,
                        size: 19,
                        color: tokens.ink1,
                      ),
                      const SizedBox(width: 8),
                      Text(
                        '播放统计',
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
                        iconSize: 14,
                        iconColor: tokens.ink2,
                        surfaceStyle: GlassSurfaceStyle.solid,
                        color: tokens.glassRecessedFill,
                        style: GlassButtonStyle.transparent,
                        onPressed: () =>
                            controller.setOverlay(ActiveOverlay.none),
                      ),
                    ],
                  ),
                ),
                GlassDivider(thickness: 0.7, height: 1, color: tokens.hair),
                if (stats == null)
                  Padding(
                    padding: const EdgeInsets.all(42),
                    child: GlassProgressIndicator.circular(
                      size: 28,
                      strokeWidth: 2.6,
                      color: tokens.accent,
                      useOwnLayer: false,
                      quality: quality,
                    ),
                  )
                else
                  Flexible(
                    child: ScrollConfiguration(
                      behavior: const DreamScrollBehavior(),
                      child: ListView(
                        padding: const EdgeInsets.all(20),
                        shrinkWrap: true,
                        children: [
                          Row(
                            children: [
                              _KpiCard(
                                label: '累计播放',
                                value: '${stats.totalPlays}',
                                tokens: tokens,
                              ),
                              const SizedBox(width: 10),
                              _KpiCard(
                                label: '日均播放',
                                value: stats.dailyAverage.toStringAsFixed(1),
                                tokens: tokens,
                              ),
                              const SizedBox(width: 10),
                              _KpiCard(
                                label: '本地曲库',
                                value: '${stats.totalTracks}',
                                tokens: tokens,
                              ),
                            ],
                          ),
                          const SizedBox(height: 18),
                          Text(
                            '本地音质分级',
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w600,
                              color: tokens.ink1,
                            ),
                          ),
                          const SizedBox(height: 10),
                          DreamCard(
                            borderRadius: 16,
                            padding: const EdgeInsets.all(14),
                            child: _TierBreakdown(
                              hires: stats.hiresCount,
                              sq: stats.sqCount,
                              hq: stats.hqCount,
                              other: stats.otherCount,
                              tokens: tokens,
                            ),
                          ),
                          const SizedBox(height: 20),
                          Text(
                            '最常播放',
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w600,
                              color: tokens.ink1,
                            ),
                          ),
                          const SizedBox(height: 10),
                          if (stats.ranking.isEmpty)
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 28),
                              child: Center(
                                child: Icon(
                                  CupertinoIcons.chart_bar,
                                  size: 36,
                                  color: tokens.ink4,
                                ),
                              ),
                            )
                          else
                            DreamCard(
                              borderRadius: 16,
                              padding: const EdgeInsets.symmetric(
                                vertical: 6,
                                horizontal: 6,
                              ),
                              child: Column(
                                children: stats.ranking
                                    .take(20)
                                    .toList()
                                    .asMap()
                                    .entries
                                    .map((entry) {
                                  final idx = entry.key;
                                  final item = entry.value;
                                  final maxPlays = stats.ranking.first.fullPlays
                                      .clamp(1, 1 << 30);
                                  final frac =
                                      (item.fullPlays / maxPlays).clamp(0.0, 1.0);
                                  return DreamPressable(
                                    borderRadius: 11,
                                    onTap: item.trackSnapshot == null
                                        ? null
                                        : () => controller.playSingleTrack(
                                            item.trackSnapshot!,
                                          ),
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                        vertical: 8,
                                        horizontal: 8,
                                      ),
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Row(
                                            children: [
                                              SizedBox(
                                                width: 24,
                                                child: Text(
                                                  '${idx + 1}',
                                                  style: TextStyle(
                                                    fontSize: 12,
                                                    fontWeight: FontWeight.w700,
                                                    color: idx < 3
                                                        ? tokens.accent
                                                        : tokens.ink4,
                                                    fontFeatures: const [
                                                      FontFeature
                                                          .tabularFigures(),
                                                    ],
                                                  ),
                                                ),
                                              ),
                                              Expanded(
                                                child: Text(
                                                  '${item.title} · ${item.artist}',
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: TextStyle(
                                                    fontSize: 13,
                                                    fontWeight: FontWeight.w500,
                                                    color: tokens.ink1,
                                                  ),
                                                ),
                                              ),
                                              const SizedBox(width: 8),
                                              Text(
                                                '${item.fullPlays} 次${item.loopPlays > 0 ? ' (循环 ${item.loopPlays})' : ''}',
                                                style: TextStyle(
                                                  fontSize: 11.5,
                                                  color: tokens.ink3,
                                                  fontFeatures: const [
                                                    FontFeature
                                                        .tabularFigures(),
                                                  ],
                                                ),
                                              ),
                                            ],
                                          ),
                                          const SizedBox(height: 6),
                                          Padding(
                                            padding: const EdgeInsets.only(
                                              left: 24,
                                            ),
                                            child: SizedBox(
                                              width: double.infinity,
                                              child:
                                                  GlassProgressIndicator.linear(
                                                value: frac,
                                                height: 5,
                                                minWidth: double.infinity,
                                                color: idx < 3
                                                    ? tokens.accent
                                                    : tokens.ink1
                                                        .withValues(alpha: 0.72),
                                                backgroundColor: tokens.track,
                                                useOwnLayer: false,
                                                quality: quality,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  );
                                }).toList(),
                              ),
                            ),
                        ],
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
}

class _KpiCard extends StatelessWidget {
  final String label;
  final String value;
  final DreamTokens tokens;

  const _KpiCard({
    required this.label,
    required this.value,
    required this.tokens,
  });

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: DreamCard(
        borderRadius: 16,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              value,
              style: TextStyle(
                fontSize: 24,
                fontWeight: FontWeight.w700,
                color: tokens.ink1,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            const SizedBox(height: 2),
            Text(label, style: TextStyle(fontSize: 12, color: tokens.ink3)),
          ],
        ),
      ),
    );
  }
}

class _TierBreakdown extends StatelessWidget {
  final int hires;
  final int sq;
  final int hq;
  final int other;
  final DreamTokens tokens;

  const _TierBreakdown({
    required this.hires,
    required this.sq,
    required this.hq,
    required this.other,
    required this.tokens,
  });

  @override
  Widget build(BuildContext context) {
    final total = (hires + sq + hq + other).clamp(1, 1 << 30);
    final tiers = [
      ('hires', hires),
      ('sq', sq),
      ('hq', hq),
      ('other', other),
    ];

    return Column(
      children: [
        ClipRSuperellipse(
          borderRadius: BorderRadius.circular(5),
          child: SizedBox(
            height: 9,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: tiers.where((t) => t.$2 > 0).map((t) {
                final style = tokens.tierStyle(t.$1);
                return Expanded(
                  flex: t.$2,
                  child: ColoredBox(color: style.$1),
                );
              }).toList(),
            ),
          ),
        ),
        const SizedBox(height: 11),
        Wrap(
          spacing: 14,
          runSpacing: 6,
          children: tiers.map((t) {
            final style = tokens.tierStyle(t.$1);
            final pct = ((t.$2 / total) * 100).round();
            return Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    color: style.$1,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 5),
                Text(
                  '${style.$4} ${t.$2} ($pct%)',
                  style: TextStyle(
                    fontSize: 12,
                    color: tokens.ink2,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            );
          }).toList(),
        ),
      ],
    );
  }
}

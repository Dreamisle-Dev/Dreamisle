import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import 'package:dreamisle/src/rust/models.dart';
import 'package:dreamisle/state/player_controller.dart';
import 'package:dreamisle/theme/dream_tokens.dart';
import 'package:dreamisle/theme/liquid_glass_system.dart';

/// Floating superellipse Liquid Glass Play Queue Drawer:
/// - Rounded floating card (`borderRadius: 22`) above the 130px player bar
/// - Invariant-topology Liquid Glass search capsule
/// - Genuine `GlassSegmentedControl` sort switcher (歌名 / 歌手 / 随机)
/// - Drag-to-reorder (`ReorderableList`) & A–Z# quick index rail without scrollbars
/// - `showGlassConfirmationDialog` for per-track actions & playlist picking
class QueueDrawerWidget extends StatefulWidget {
  final PlayerController controller;
  final bool isCompact;

  const QueueDrawerWidget({
    super.key,
    required this.controller,
    required this.isCompact,
  });

  @override
  State<QueueDrawerWidget> createState() => _QueueDrawerWidgetState();
}

class _QueueDrawerWidgetState extends State<QueueDrawerWidget> {
  final TextEditingController _searchCtrl = TextEditingController();
  final ScrollController _scrollCtrl = ScrollController();
  String _query = '';

  @override
  void dispose() {
    _searchCtrl.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  void _scrollToIndex(int index) {
    if (!_scrollCtrl.hasClients || index < 0) return;
    final target = (index * 60.0 - 120.0).clamp(
      0.0,
      _scrollCtrl.position.maxScrollExtent,
    );
    _scrollCtrl.animateTo(
      target,
      duration: const Duration(milliseconds: 280),
      curve: Curves.easeOutCubic,
    );
  }

  void _showTrackMenu(BuildContext context, Track track, int originalIdx) {
    final c = widget.controller;
    final subtitle =
        '${track.artist}${track.album != null ? ' · ${track.album}' : ''}';

    showGlassConfirmationDialog<void>(
      context: context,
      title: track.title,
      message: subtitle,
      cancelLabel: '取消',
      actions: [
        GlassConfirmationDialogAction(
          label: '下一首播放',
          icon: const Icon(CupertinoIcons.text_insert, size: 16),
          isPrimary: true,
          onPressed: () => c.playNextInQueue(track),
        ),
        if (c.playlists.isNotEmpty)
          GlassConfirmationDialogAction(
            label: '添加到歌单',
            icon: const Icon(CupertinoIcons.plus_square_on_square, size: 16),
            onPressed: () => _showPickPlaylistDialog(context, track),
          ),
        GlassConfirmationDialogAction(
          label: '从队列移除',
          icon: const Icon(CupertinoIcons.trash, size: 16),
          isDestructive: true,
          onPressed: () => c.removeFromQueue(originalIdx),
        ),
      ],
    );
  }

  void _showPickPlaylistDialog(BuildContext context, Track track) {
    final c = widget.controller;
    if (c.playlists.isEmpty) return;

    showGlassConfirmationDialog<void>(
      context: context,
      title: '添加到歌单',
      cancelLabel: '取消',
      actions: c.playlists
          .map(
            (pl) => GlassConfirmationDialogAction(
              label: '${pl.name} (${pl.tracks.length})',
              icon: const Icon(CupertinoIcons.music_note_list, size: 16),
              onPressed: () => c.addTrackToPlaylist(pl.id, track),
            ),
          )
          .toList(),
    );
  }

  int _sortIndexFor(SortMode mode) {
    switch (mode) {
      case SortMode.title:
      case SortMode.album:
      case SortMode.custom:
        return 0;
      case SortMode.artist:
        return 1;
      case SortMode.random:
        return 2;
    }
  }

  SortMode _sortModeAt(int idx) {
    switch (idx) {
      case 0:
        return SortMode.title;
      case 1:
        return SortMode.artist;
      default:
        return SortMode.random;
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = DreamTokens.of(context);
    final c = widget.controller;
    final perf = c.settings.performanceMode;
    final quality = DreamGlassQualityScope.resolve(context, performanceMode: perf);
    final snap = c.snapshot;
    final allQueue = c.queue;
    final curIdx = snap?.currentIndex ?? -1;
    final sortMode = snap?.sortMode ?? SortMode.title;
    final q = _query.trim().toLowerCase();

    final indexed = <(int, Track)>[];
    for (int i = 0; i < allQueue.length; i++) {
      final t = allQueue[i];
      if (q.isEmpty ||
          t.title.toLowerCase().contains(q) ||
          t.artist.toLowerCase().contains(q) ||
          (t.album ?? '').toLowerCase().contains(q)) {
        indexed.add((i, t));
      }
    }

    final showLetterRail = q.isEmpty &&
        (sortMode == SortMode.title || sortMode == SortMode.artist) &&
        c.queueLetterIndex.isNotEmpty;

    final drawerWidth = widget.isCompact
        ? (MediaQuery.sizeOf(context).width - 20).clamp(280.0, 420.0)
        : 378.0;

    return SizedBox(
      width: drawerWidth,
      child: DreamGlassSurface(
        level: DreamGlassLevel.regular,
        borderRadius: 22,
        performanceMode: perf,
        shadows: [
          BoxShadow(
            color: tokens.shadowSoft,
            blurRadius: 32,
            offset: const Offset(0, 10),
          ),
        ],
        child: Column(
          children: [
            // Header
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 14, 12, 10),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Text(
                              '播放队列',
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w700,
                                color: tokens.ink1,
                              ),
                            ),
                            const SizedBox(width: 8),
                            DecoratedBox(
                              decoration: ShapeDecoration(
                                color: tokens.glassRecessedFill,
                                shape: RoundedSuperellipseBorder(
                                  borderRadius: BorderRadius.circular(10),
                                ),
                              ),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 7,
                                  vertical: 2,
                                ),
                                child: Text(
                                  '${allQueue.length}',
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w600,
                                    color: tokens.ink3,
                                    fontFeatures: const [
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                        if (snap != null) ...[
                          const SizedBox(height: 2),
                          Text(
                            snap.activeQueue.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11.5,
                              color: tokens.ink4,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (curIdx >= 0 && q.isEmpty) ...[
                    GlassIconButton(
                      icon: const Icon(CupertinoIcons.location_fill),
                      size: 32,
                      iconSize: 14,
                      iconColor: tokens.ink2,
                      surfaceStyle: GlassSurfaceStyle.solid,
                      color: tokens.glassRecessedFill,
                      style: GlassButtonStyle.transparent,
                      onPressed: () => _scrollToIndex(curIdx),
                    ),
                    const SizedBox(width: 4),
                  ],
                  if (allQueue.isNotEmpty) ...[
                    GlassIconButton(
                      icon: const Icon(CupertinoIcons.trash),
                      size: 32,
                      iconSize: 14,
                      iconColor: tokens.ink3,
                      surfaceStyle: GlassSurfaceStyle.solid,
                      color: tokens.glassRecessedFill,
                      style: GlassButtonStyle.transparent,
                      onPressed: c.clearQueue,
                    ),
                    const SizedBox(width: 4),
                  ],
                  GlassIconButton(
                    icon: const Icon(CupertinoIcons.xmark),
                    size: 32,
                    iconSize: 14,
                    iconColor: tokens.ink2,
                    surfaceStyle: GlassSurfaceStyle.solid,
                    color: tokens.glassRecessedFill,
                    style: GlassButtonStyle.transparent,
                    onPressed: () => c.toggleQueueDrawer(false),
                  ),
                ],
              ),
            ),

            // Search bar (invariant tree topology per skill)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14),
              child: DreamGlassTextField(
                controller: _searchCtrl,
                placeholder: '搜索歌曲、歌手或专辑',
                prefixIcon: CupertinoIcons.search,
                height: 34,
                borderRadius: 17,
                performanceMode: perf,
                onChanged: (v) => setState(() => _query = v),
                onClear: () => setState(() => _query = ''),
              ),
            ),

            // Standalone Liquid Glass Segmented Control (never inside refractive GlassContainer)
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
              child: GlassSegmentedControl(
                segments: const [
                  GlassSegment(label: '歌名'),
                  GlassSegment(label: '歌手'),
                  GlassSegment(label: '随机'),
                ],
                selectedIndex: _sortIndexFor(sortMode),
                onSegmentSelected: (idx) => c.setQueueSortMode(_sortModeAt(idx)),
                height: 32,
                borderRadius: 12,
                backgroundColor: tokens.glassRecessedFill,
                indicatorColor: tokens.solidCardBg,
                selectedTextStyle: TextStyle(
                  fontFamily: kDreamFontFamily,
                  fontFamilyFallback: kDreamFontFallback,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: tokens.ink1,
                ),
                unselectedTextStyle: TextStyle(
                  fontFamily: kDreamFontFamily,
                  fontFamilyFallback: kDreamFontFallback,
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                  color: tokens.ink3,
                ),
                useOwnLayer: true,
                quality: quality,
              ),
            ),

            GlassDivider(thickness: 0.7, height: 1, color: tokens.hair),

            // Track list + optional A-Z# quick rail
            Expanded(
              child: indexed.isEmpty
                  ? Center(
                      child: Icon(
                        CupertinoIcons.music_note_list,
                        size: 36,
                        color: tokens.ink4,
                      ),
                    )
                  : ScrollConfiguration(
                      behavior: const DreamScrollBehavior(),
                      child: Row(
                        children: [
                          Expanded(
                            child: q.isEmpty
                                ? ReorderableList(
                                    controller: _scrollCtrl,
                                    padding: const EdgeInsets.symmetric(
                                      vertical: 6,
                                      horizontal: 6,
                                    ),
                                    itemCount: indexed.length,
                                    onReorderItem: (oldI, newI) {
                                      c.reorderQueue(oldI, newI);
                                    },
                                    proxyDecorator: (child, index, animation) {
                                      return DecoratedBox(
                                        decoration: ShapeDecoration(
                                          color: tokens.solidCardBg
                                              .withValues(alpha: 0.88),
                                          shape: RoundedSuperellipseBorder(
                                            borderRadius:
                                                BorderRadius.circular(12),
                                          ),
                                          shadows: [
                                            BoxShadow(
                                              color: tokens.shadowSoft,
                                              blurRadius: 16,
                                            ),
                                          ],
                                        ),
                                        child: child,
                                      );
                                    },
                                    itemBuilder: (context, i) {
                                      final (origIdx, track) = indexed[i];
                                      return _buildRow(
                                        context,
                                        tokens,
                                        quality,
                                        track,
                                        origIdx,
                                        origIdx == curIdx,
                                        reorderIndex: i,
                                      );
                                    },
                                  )
                                : ListView.builder(
                                    controller: _scrollCtrl,
                                    padding: const EdgeInsets.symmetric(
                                      vertical: 6,
                                      horizontal: 6,
                                    ),
                                    itemCount: indexed.length,
                                    itemBuilder: (context, i) {
                                      final (origIdx, track) = indexed[i];
                                      return _buildRow(
                                        context,
                                        tokens,
                                        quality,
                                        track,
                                        origIdx,
                                        origIdx == curIdx,
                                      );
                                    },
                                  ),
                          ),
                          if (showLetterRail)
                            SizedBox(
                              width: 20,
                              child: ListView(
                                padding:
                                    const EdgeInsets.symmetric(vertical: 6),
                                children: c.queueLetterIndex.map((item) {
                                  return DreamPressable(
                                    borderRadius: 6,
                                    onTap: () => _scrollToIndex(item.index),
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                          vertical: 2),
                                      child: Text(
                                        item.letter,
                                        textAlign: TextAlign.center,
                                        style: TextStyle(
                                          fontSize: 10,
                                          fontWeight: FontWeight.w600,
                                          color: tokens.ink4,
                                        ),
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
    );
  }

  Widget _buildRow(
    BuildContext context,
    DreamTokens tokens,
    GlassQuality quality,
    Track track,
    int origIdx,
    bool isCurrent, {
    int? reorderIndex,
  }) {
    final sourceBadge = track.source == TrackSource.netease
        ? '网易'
        : track.source == TrackSource.qqMusic
            ? 'QQ'
            : null;

    return SizedBox(
      key: ValueKey('q_${origIdx}_${track.id}'),
      height: 58,
      child: DreamPressable(
        borderRadius: 12,
        onTap: () => widget.controller.playQueueIndex(origIdx),
        onSecondaryTap: () => _showTrackMenu(context, track, origIdx),
        child: DecoratedBox(
          decoration: ShapeDecoration(
            color: isCurrent ? tokens.rowOn : const Color(0x00000000),
            shape: RoundedSuperellipseBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.only(left: 10, right: 6),
            child: Row(
              children: [
                if (reorderIndex != null)
                  ReorderableDragStartListener(
                    index: reorderIndex,
                    child: MouseRegion(
                      cursor: SystemMouseCursors.grab,
                      child: Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: Icon(
                          CupertinoIcons.line_horizontal_3,
                          size: 13,
                          color: tokens.ink4,
                        ),
                      ),
                    ),
                  ),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          if (isCurrent) ...[
                            Icon(
                              CupertinoIcons.waveform,
                              size: 13,
                              color: tokens.accent,
                            ),
                            const SizedBox(width: 5),
                          ],
                          Expanded(
                            child: Text(
                              track.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: isCurrent
                                    ? FontWeight.w700
                                    : FontWeight.w500,
                                color: isCurrent ? tokens.accent : tokens.ink1,
                              ),
                            ),
                          ),
                          if (sourceBadge != null) ...[
                            const SizedBox(width: 6),
                            DecoratedBox(
                              decoration: ShapeDecoration(
                                color: tokens.glassRecessedFill,
                                shape: RoundedSuperellipseBorder(
                                  borderRadius: BorderRadius.circular(5),
                                ),
                              ),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 5,
                                  vertical: 1.5,
                                ),
                                child: Text(
                                  sourceBadge,
                                  style: TextStyle(
                                    fontSize: 9.5,
                                    fontWeight: FontWeight.w600,
                                    color: tokens.ink3,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${track.artist}${track.album != null ? ' · ${track.album}' : ''}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 11.5, color: tokens.ink3),
                      ),
                    ],
                  ),
                ),
                GlassIconButton(
                  icon: const Icon(CupertinoIcons.ellipsis),
                  size: 30,
                  iconSize: 14,
                  iconColor: tokens.ink4,
                  surfaceStyle: GlassSurfaceStyle.solid,
                  color: const Color(0x00000000),
                  style: GlassButtonStyle.transparent,
                  onPressed: () => _showTrackMenu(context, track, origIdx),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import 'package:dreamisle/src/rust/models.dart';
import 'package:dreamisle/state/player_controller.dart';
import 'package:dreamisle/theme/dream_tokens.dart';
import 'package:dreamisle/theme/liquid_glass_system.dart';

/// Floating superellipse Liquid Glass Library & Playlists Drawer:
/// - Grouped navigation & playlists built on `GlassGroupedSection` + `GlassListTile`
/// - `DreamScrollBehavior` suppresses unwanted desktop scrollbars
/// - Interactive local folder tree & playlist CRUD via `showDreamGlassDialog` / `showGlassConfirmationDialog`
class LibraryDrawerWidget extends StatefulWidget {
  final PlayerController controller;
  final bool isCompact;

  const LibraryDrawerWidget({
    super.key,
    required this.controller,
    required this.isCompact,
  });

  @override
  State<LibraryDrawerWidget> createState() => _LibraryDrawerWidgetState();
}

class _LibraryDrawerWidgetState extends State<LibraryDrawerWidget> {
  String? _selectedPlaylistId;
  final Set<String> _expandedFolders = {};

  Future<void> _promptCreatePlaylist(BuildContext context) async {
    final ctrl = TextEditingController();
    final perf = widget.controller.settings.performanceMode;
    final name = await showDreamGlassDialog<String>(
      context: context,
      title: '新建歌单',
      performanceMode: perf,
      content: DreamGlassTextField(
        controller: ctrl,
        placeholder: '歌单名称',
        autofocus: true,
        performanceMode: perf,
        onSubmitted: (v) => Navigator.pop(context, v),
      ),
      actions: [
        DreamGlassButton(
          variant: DreamButtonVariant.filled,
          expand: true,
          label: '创建',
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
    if (name != null && name.trim().isNotEmpty) {
      await widget.controller.createPlaylist(name.trim());
    }
  }

  Future<void> _promptRenamePlaylist(
    BuildContext context,
    Playlist playlist,
  ) async {
    final ctrl = TextEditingController(text: playlist.name);
    final perf = widget.controller.settings.performanceMode;
    final name = await showDreamGlassDialog<String>(
      context: context,
      title: '重命名歌单',
      performanceMode: perf,
      content: DreamGlassTextField(
        controller: ctrl,
        placeholder: '歌单名称',
        autofocus: true,
        performanceMode: perf,
        onSubmitted: (v) => Navigator.pop(context, v),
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
    if (name != null && name.trim().isNotEmpty) {
      await widget.controller.renamePlaylist(playlist.id, name.trim());
    }
  }

  void _confirmDeletePlaylist(BuildContext context, Playlist pl) {
    showGlassConfirmationDialog<void>(
      context: context,
      title: '删除歌单',
      message: '确认删除“${pl.name}”吗？',
      cancelLabel: '取消',
      actions: [
        GlassConfirmationDialogAction(
          label: '删除',
          icon: const Icon(CupertinoIcons.trash, size: 16),
          isDestructive: true,
          onPressed: () async {
            setState(() => _selectedPlaylistId = null);
            await widget.controller.deletePlaylist(pl.id);
          },
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = DreamTokens.of(context);
    final c = widget.controller;
    final perf = c.settings.performanceMode;
    final quality = DreamGlassQualityScope.resolve(context, performanceMode: perf);
    final detailPl = _selectedPlaylistId == null
        ? null
        : c.playlists.where((p) => p.id == _selectedPlaylistId).firstOrNull;

    final drawerWidth = widget.isCompact
        ? (MediaQuery.sizeOf(context).width - 20).clamp(280.0, 390.0)
        : 344.0;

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
        child: detailPl != null
            ? _buildPlaylistDetail(context, tokens, quality, perf, detailPl)
            : _buildMainList(context, tokens, quality, perf),
      ),
    );
  }

  Widget _buildMainList(
    BuildContext context,
    DreamTokens tokens,
    GlassQuality quality,
    bool perf,
  ) {
    final c = widget.controller;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 14, 12, 10),
          child: Row(
            children: [
              Text(
                '曲库与歌单',
                style: TextStyle(
                  fontSize: 16,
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
                onPressed: () => c.toggleLibraryDrawer(false),
              ),
            ],
          ),
        ),
        GlassDivider(thickness: 0.7, height: 1, color: tokens.hair),
        Expanded(
          child: ScrollConfiguration(
            behavior: const DreamScrollBehavior(),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(12, 12, 12, 14),
              children: [
                GlassGroupedSection(
                  surfaceStyle: GlassSurfaceStyle.solid,
                  color: tokens.glassRecessedFill,
                  margin: EdgeInsets.zero,
                  shape: const LiquidRoundedSuperellipse(borderRadius: 16),
                  children: [
                    _navTile(
                      tokens: tokens,
                      icon: CupertinoIcons.music_note_2,
                      title: '全部本地歌曲',
                      trailingText: '${c.libraryTracks.length}',
                      onTap: () async {
                        if (c.libraryTracks.isEmpty) {
                          c.setOverlay(ActiveOverlay.settings);
                          return;
                        }
                        await c.setQueueAndPlay(
                          tracks: c.libraryTracks,
                          startIndex: 0,
                          activeQueue: const ActiveQueueInfo(
                            kind: ActiveQueueKind.library_,
                            title: '本地曲库',
                          ),
                          sortMode: SortMode.title,
                        );
                        c.toggleLibraryDrawer(false);
                      },
                    ),
                    _navTile(
                      tokens: tokens,
                      icon: CupertinoIcons.square_stack_3d_down_right,
                      title: '专辑墙',
                      trailingText: '${c.albums.length}',
                      onTap: () => c.setOverlay(ActiveOverlay.albums),
                    ),
                    _navTile(
                      tokens: tokens,
                      icon: CupertinoIcons.globe,
                      title: '网易云 / QQ 音乐',
                      onTap: () => c.setOverlay(ActiveOverlay.online),
                    ),
                    _navTile(
                      tokens: tokens,
                      icon: CupertinoIcons.chart_bar_alt_fill,
                      title: '播放统计',
                      onTap: () => c.setOverlay(ActiveOverlay.stats),
                    ),
                  ],
                ),

                const SizedBox(height: 16),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Row(
                    children: [
                      Text(
                        '自建歌单',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: tokens.ink4,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        '${c.playlists.length}',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: tokens.ink4,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                      const Spacer(),
                      DreamGlassButton(
                        variant: DreamButtonVariant.glass,
                        borderRadius: 12,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                        icon: Icon(
                          CupertinoIcons.plus,
                          size: 13,
                          color: tokens.accent,
                        ),
                        label: '新建',
                        performanceMode: perf,
                        onPressed: () => _promptCreatePlaylist(context),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 6),
                if (c.playlists.isNotEmpty)
                  GlassGroupedSection(
                    surfaceStyle: GlassSurfaceStyle.solid,
                    color: tokens.glassRecessedFill,
                    margin: EdgeInsets.zero,
                    shape: const LiquidRoundedSuperellipse(borderRadius: 16),
                    children: c.playlists
                        .map(
                          (pl) => _navTile(
                            tokens: tokens,
                            icon: CupertinoIcons.music_note_list,
                            title: pl.name,
                            trailingText: '${pl.tracks.length}',
                            onTap: () =>
                                setState(() => _selectedPlaylistId = pl.id),
                          ),
                        )
                        .toList(),
                  ),

                const SizedBox(height: 16),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Text(
                    '文件夹',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: tokens.ink4,
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                if (c.folderTree.isEmpty)
                  GlassGroupedSection(
                    surfaceStyle: GlassSurfaceStyle.solid,
                    color: tokens.glassRecessedFill,
                    margin: EdgeInsets.zero,
                    shape: const LiquidRoundedSuperellipse(borderRadius: 16),
                    children: [
                      _navTile(
                        tokens: tokens,
                        icon: CupertinoIcons.folder_badge_plus,
                        title: '添加音乐目录',
                        accent: true,
                        onTap: c.pickAndAddMusicFolder,
                      ),
                    ],
                  )
                else
                  DecoratedBox(
                    decoration: ShapeDecoration(
                      color: tokens.glassRecessedFill,
                      shape: RoundedSuperellipseBorder(
                        borderRadius: BorderRadius.circular(16),
                        side: BorderSide(
                          color: tokens.glassRecessedBorder,
                          width: 0.7,
                        ),
                      ),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        vertical: 6,
                        horizontal: 6,
                      ),
                      child: Column(
                        children: c.folderTree
                            .map((node) => _buildFolderNode(tokens, node, 0))
                            .toList(),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  GlassListTile _navTile({
    required DreamTokens tokens,
    required IconData icon,
    required String title,
    String? trailingText,
    bool accent = false,
    required VoidCallback onTap,
  }) {
    final fg = accent ? tokens.accent : tokens.ink1;
    final ic = accent ? tokens.accent : tokens.ink2;
    final style = TextStyle(
      fontFamily: kDreamFontFamily,
      fontFamilyFallback: kDreamFontFallback,
      fontSize: 13.5,
      fontWeight: FontWeight.w500,
      color: fg,
    );
    return GlassListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      leading: Icon(icon, size: 17, color: ic),
      titleStyle: style,
      title: Text(
        title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: style,
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (trailingText != null) ...[
            Text(
              trailingText,
              style: TextStyle(
                fontSize: 12,
                color: tokens.ink4,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            const SizedBox(width: 4),
          ],
          Icon(CupertinoIcons.chevron_right, size: 13, color: tokens.ink4),
        ],
      ),
      onTap: onTap,
    );
  }

  Widget _buildFolderNode(DreamTokens tokens, FolderNode node, int depth) {
    final hasChildren = node.children.isNotEmpty;
    final expanded = _expandedFolders.contains(node.path);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        DreamPressable(
          borderRadius: 11,
          onTap: () {
            widget.controller.playFolderSubtree(node.path, node.name);
            widget.controller.toggleLibraryDrawer(false);
          },
          child: Padding(
            padding: EdgeInsets.fromLTRB(10.0 + depth * 14.0, 8, 10, 8),
            child: Row(
              children: [
                if (hasChildren)
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () {
                      setState(() {
                        if (expanded) {
                          _expandedFolders.remove(node.path);
                        } else {
                          _expandedFolders.add(node.path);
                        }
                      });
                    },
                    child: Padding(
                      padding: const EdgeInsets.only(right: 5),
                      child: Icon(
                        expanded
                            ? CupertinoIcons.chevron_down
                            : CupertinoIcons.chevron_right,
                        size: 13,
                        color: tokens.ink3,
                      ),
                    ),
                  )
                else
                  const SizedBox(width: 18),
                Icon(CupertinoIcons.folder, size: 16, color: tokens.ink2),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    node.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 13.5, color: tokens.ink1),
                  ),
                ),
                Text(
                  '${node.totalCount}',
                  style: TextStyle(
                    fontSize: 11.5,
                    color: tokens.ink4,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
        ),
        if (expanded)
          ...node.children
              .map((child) => _buildFolderNode(tokens, child, depth + 1)),
      ],
    );
  }

  Widget _buildPlaylistDetail(
    BuildContext context,
    DreamTokens tokens,
    GlassQuality quality,
    bool perf,
    Playlist pl,
  ) {
    final c = widget.controller;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(10, 12, 12, 10),
          child: Row(
            children: [
              GlassIconButton(
                icon: const Icon(CupertinoIcons.chevron_back),
                size: 32,
                iconSize: 16,
                iconColor: tokens.ink1,
                surfaceStyle: GlassSurfaceStyle.solid,
                color: tokens.glassRecessedFill,
                style: GlassButtonStyle.transparent,
                onPressed: () => setState(() => _selectedPlaylistId = null),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      pl.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: tokens.ink1,
                      ),
                    ),
                    Text(
                      '${pl.tracks.length} 首',
                      style: TextStyle(fontSize: 11.5, color: tokens.ink3),
                    ),
                  ],
                ),
              ),
              GlassIconButton(
                icon: const Icon(CupertinoIcons.pencil),
                size: 32,
                iconSize: 15,
                iconColor: tokens.ink2,
                surfaceStyle: GlassSurfaceStyle.solid,
                color: tokens.glassRecessedFill,
                style: GlassButtonStyle.transparent,
                onPressed: () => _promptRenamePlaylist(context, pl),
              ),
              const SizedBox(width: 4),
              GlassIconButton(
                icon: const Icon(CupertinoIcons.trash),
                size: 32,
                iconSize: 15,
                iconColor: tokens.accent,
                surfaceStyle: GlassSurfaceStyle.solid,
                color: tokens.glassRecessedFill,
                style: GlassButtonStyle.transparent,
                onPressed: () => _confirmDeletePlaylist(context, pl),
              ),
            ],
          ),
        ),
        if (pl.tracks.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
            child: DreamGlassButton(
              variant: DreamButtonVariant.filled,
              expand: true,
              borderRadius: 14,
              icon: const Icon(CupertinoIcons.play_fill, size: 15),
              label: '播放全部',
              performanceMode: perf,
              onPressed: () {
                c.playPlaylist(pl.id);
                c.toggleLibraryDrawer(false);
              },
            ),
          ),
        GlassDivider(thickness: 0.7, height: 1, color: tokens.hair),
        Expanded(
          child: pl.tracks.isEmpty
              ? Center(
                  child: Icon(
                    CupertinoIcons.music_note_list,
                    size: 36,
                    color: tokens.ink4,
                  ),
                )
              : ScrollConfiguration(
                  behavior: const DreamScrollBehavior(),
                  child: ListView.builder(
                    padding: const EdgeInsets.symmetric(
                      vertical: 6,
                      horizontal: 8,
                    ),
                    itemCount: pl.tracks.length,
                    itemBuilder: (context, i) {
                      final t = pl.tracks[i];
                      return DreamPressable(
                        borderRadius: 11,
                        onTap: () {
                          c.playPlaylist(pl.id, startIndex: i);
                          c.toggleLibraryDrawer(false);
                        },
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 8,
                          ),
                          child: Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      t.title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 13.5,
                                        fontWeight: FontWeight.w500,
                                        color: tokens.ink1,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      t.artist,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        color: tokens.ink3,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              GlassIconButton(
                                icon: const Icon(CupertinoIcons.minus_circle),
                                size: 28,
                                iconSize: 15,
                                iconColor: tokens.ink4,
                                surfaceStyle: GlassSurfaceStyle.solid,
                                color: const Color(0x00000000),
                                style: GlassButtonStyle.transparent,
                                onPressed: () =>
                                    c.removeTrackFromPlaylist(pl.id, t.id),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
        ),
      ],
    );
  }
}
